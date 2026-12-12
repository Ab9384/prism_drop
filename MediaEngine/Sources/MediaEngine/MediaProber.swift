import Foundation

/// Turns a detected URL (manifest, file, or web page) into a `MediaInfo`
/// listing the selectable video/audio tracks and protection status.
public struct MediaProber: Sendable {
    let client: HTTPClient

    public init(client: HTTPClient = .shared) { self.client = client }

    public func probe(_ stream: DetectedStream, depth: Int = 0) async throws -> MediaInfo {
        var stream = stream
        // If a browser sent a static UI sound (like youtube.com/s/search/audio/failure.mp3)
        // while the user is on a YouTube watch page, promote to the watch page URL.
        if let pageURL = stream.pageURL, Self.prefersYTDLP(pageURL), !Self.prefersYTDLP(stream.url) || stream.url.path.hasPrefix("/s/") {
            stream.url = pageURL
            stream.kind = .page
        }
        var kind = Self.prefersYTDLP(stream.url) ? .page : stream.kind

        // Fast-path: for YouTube / known JS-player hosts, skip the wasted HTTP range sniff and go straight to probePage.
        var sniffedResponse: HTTPURLResponse?
        if !Self.prefersYTDLP(stream.url), (kind == .unknown || kind == .page) {
            let (head, resp) = try await client.data(stream.url, context: stream.context, range: 0...4095)
            sniffedResponse = resp
            let prefix = String(decoding: head.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let mime = resp.mimeType ?? ""
            let hasAttachment = resp.suggestedFilenameFromDisposition != nil
            if prefix.hasPrefix("#EXTM3U") { kind = .hls }
            else if prefix.contains("<MPD") { kind = .dash }
            else if hasAttachment {
                let dispExt = (resp.suggestedFilenameFromDisposition! as NSString).pathExtension.lowercased()
                let cat = FileCategory.classify(ext: dispExt, mime: mime)
                kind = (cat == .video || cat == .audio) ? .progressive : .file
            } else {
                kind = StreamKind.guess(url: resp.url ?? stream.url, mime: mime)
            }
            if kind == .unknown {
                kind = (prefix.lowercased().contains("<html") || prefix.lowercased().contains("<!doctype")) ? .page : .file
            }
            stream.mimeType = stream.mimeType ?? resp.mimeType
        }
        stream.kind = kind

        let info: MediaInfo
        do {
            switch kind {
            case .hls: info = try await probeHLS(stream)
            case .dash: info = try await probeDASH(stream)
            case .progressive, .file, .unknown: info = try await probeProgressive(stream, head: sniffedResponse)
            case .page:
                guard depth < 2 else { throw MediaEngineError.noMediaFound }
                return try await probePage(stream, depth: depth)
            }
        } catch {
            // If probing the primary URL failed, try any alternate streams captured from the same tab/frame.
            if depth == 0 && !stream.alternates.isEmpty {
                for altURL in stream.alternates.prefix(4) {
                    var alt = stream
                    alt.url = altURL
                    alt.kind = StreamKind.guess(url: altURL)
                    alt.alternates = []
                    if let resolved = try? await probe(alt, depth: 1) {
                        return resolved
                    }
                }
            }
            throw error
        }

        // EME key systems seen by the browser extension override "clear".
        if !stream.drmHint.isEmpty, info.protection == .clear {
            var copy = info
            copy.protection = .drm(stream.drmHint)
            return copy
        }
        return info
    }

    // MARK: HLS

    func probeHLS(_ stream: DetectedStream) async throws -> MediaInfo {
        let (text, resp) = try await client.text(stream.url, context: stream.context)
        let base = resp.url ?? stream.url
        let title = Self.title(for: stream, response: resp)

        switch try HLSParser.parse(text, baseURL: base, queryTemplates: stream.context.queryTemplates) {
        case .media(let media):
            let protection: ProtectionStatus = !media.drm.isEmpty ? .drm(media.drm) : (media.usesAES128 ? .aes128 : .clear)
            let variant = VideoVariant(id: "hls-source", source: .hlsPlaylist(base))
            return MediaInfo(title: title, kind: .hls, videoVariants: [variant], audioTracks: [],
                             protection: protection, duration: media.plan.totalDuration, contentLength: nil,
                             isLive: media.plan.isLive, resolvedStream: stream)

        case .master(let master):
            // Audio renditions (separate playlists) → selectable tracks.
            var seenAudio = Set<String>()
            let audio: [AudioTrack] = master.renditions.filter { $0.type == "AUDIO" && $0.uri != nil }.compactMap { r in
                let key = "\(r.groupID)|\(r.name)|\(r.language ?? "")"
                guard seenAudio.insert(key).inserted else { return nil }
                return AudioTrack(id: key, name: r.name, language: r.language, isDefault: r.isDefault,
                                  source: .hlsPlaylist(r.uri!))
            }
            let audioGroups = Set(master.renditions.filter { $0.type == "AUDIO" && $0.uri != nil }.map(\.groupID))

            var variants: [VideoVariant] = master.variants.enumerated().map { idx, v in
                let codecs = v.codecs?.lowercased() ?? ""
                let audioOnly = v.height == nil && !codecs.isEmpty && !codecs.contains("avc") && !codecs.contains("hvc")
                    && !codecs.contains("hev") && !codecs.contains("av01") && !codecs.contains("vp09")
                _ = audioOnly
                let separateAudio = v.audioGroup.map { audioGroups.contains($0) } ?? false
                return VideoVariant(id: "hls-\(idx)", width: v.width, height: v.height,
                                    bandwidth: v.averageBandwidth ?? v.bandwidth, frameRate: v.frameRate, codecs: v.codecs,
                                    audioGroup: v.audioGroup, hasMuxedAudio: !separateAudio, source: .hlsPlaylist(v.uri))
            }
            variants = Self.dedupeAndSort(variants)

            // DRM is usually declared in the media playlist, so peek at the top variant.
            var drm = master.drm
            var usesAES = false
            var duration: Double?
            var live = false
            if case .hlsPlaylist(let url)? = variants.first?.source {
                if let (mText, mResp) = try? await client.text(url, context: stream.context),
                   case .media(let media)? = try? HLSParser.parse(mText, baseURL: mResp.url ?? url) {
                    drm += media.drm
                    usesAES = media.usesAES128
                    duration = media.plan.totalDuration
                    live = media.plan.isLive
                }
            }
            let protection: ProtectionStatus = !drm.isEmpty ? .drm(Array(Set(drm))) : (usesAES ? .aes128 : .clear)
            return MediaInfo(title: title, kind: .hls, videoVariants: variants, audioTracks: audio,
                             protection: protection, duration: duration, contentLength: nil, isLive: live,
                             resolvedStream: stream)
        }
    }

    // MARK: DASH

    func probeDASH(_ stream: DetectedStream) async throws -> MediaInfo {
        let (data, resp) = try await client.data(stream.url, context: stream.context)
        let manifest = try DASHParser.parse(data, manifestURL: resp.url ?? stream.url)
        let video = Self.dedupeAndSort(manifest.representations.filter { $0.contentType == "video" }.map {
            VideoVariant(id: "dash-\($0.id)", width: $0.width, height: $0.height, bandwidth: $0.bandwidth,
                         frameRate: $0.frameRate, codecs: $0.codecs, mimeType: $0.mimeType, hasMuxedAudio: false,
                         source: $0.source)
        })
        let audio = manifest.representations.filter { $0.contentType == "audio" }
            .sorted { ($0.bandwidth ?? 0) > ($1.bandwidth ?? 0) }
            .enumerated().map { idx, r in
                AudioTrack(id: "dash-\(r.id)", name: r.label ?? Self.audioCodecName(r.codecs), language: r.language,
                           bandwidth: r.bandwidth, codecs: r.codecs, isDefault: idx == 0, source: r.source)
            }
        let protection: ProtectionStatus = manifest.drm.isEmpty ? .clear : .drm(manifest.drm)
        return MediaInfo(title: Self.title(for: stream, response: resp), kind: .dash, videoVariants: video, audioTracks: audio,
                         protection: protection, duration: manifest.duration, contentLength: nil,
                         isLive: manifest.isLive, resolvedStream: stream)
    }

    // MARK: Progressive & General Files

    func probeProgressive(_ stream: DetectedStream, head: HTTPURLResponse?) async throws -> MediaInfo {
        let resp: HTTPURLResponse
        if let head { resp = head } else { resp = try await client.data(stream.url, context: stream.context, range: 0...0).1 }
        let finalURL = resp.url ?? stream.url
        let mime = resp.mimeType ?? stream.mimeType ?? ""
        let dispName = resp.suggestedFilenameFromDisposition
        let dispExt = dispName.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        let urlExt = finalURL.pathExtension.lowercased()
        let ext = !dispExt.isEmpty ? dispExt : (!urlExt.isEmpty ? urlExt : Self.extensionFromMIME(mime))
        let category = FileCategory.classify(ext: ext, mime: mime)

        let source = TrackSource.progressive(finalURL)
        let size = resp.totalResourceLength ?? stream.sizeHint
        let resolvedKind: StreamKind = (category == .video || category == .audio) ? .progressive : .file
        var resolvedStream = stream
        resolvedStream.kind = resolvedKind
        resolvedStream.mimeType = mime.isEmpty ? stream.mimeType : mime

        let video = category == .audio ? [] : [VideoVariant(id: "file", mimeType: mime, source: source)]
        let audio = category == .audio ? [AudioTrack(id: "file", name: "Original audio", isDefault: true, source: source)] : []
        return MediaInfo(
            title: Self.title(for: resolvedStream, response: resp),
            kind: resolvedKind,
            videoVariants: video,
            audioTracks: audio,
            protection: .clear,
            duration: stream.durationHint,
            contentLength: size,
            isLive: false,
            resolvedStream: resolvedStream,
            suggestedExtension: ext.isEmpty ? nil : ext,
            acceptsRanges: resp.acceptsRanges
        )
    }

    static func extensionFromMIME(_ mime: String) -> String {
        switch mime.lowercased().split(separator: ";").first.map(String.init) ?? "" {
        case "video/mp4": return "mp4"
        case "video/webm": return "webm"
        case "video/quicktime": return "mov"
        case "video/x-matroska": return "mkv"
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/ogg": return "ogg"
        case "application/pdf": return "pdf"
        case "application/zip", "application/x-zip-compressed": return "zip"
        case "application/gzip", "application/x-gzip": return "gz"
        case "application/x-7z-compressed": return "7z"
        case "application/vnd.rar", "application/x-rar-compressed": return "rar"
        case "application/x-apple-diskimage": return "dmg"
        case "application/vnd.android.package-archive": return "apk"
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/webp": return "webp"
        default: return ""
        }
    }

    // MARK: Page fallback (URL & Stream Inspector + yt-dlp for YouTube/JS players)

    /// Scans HTML for og:video, <video>/<source> tags and inline manifest URLs.
    /// Falls back to `yt-dlp --dump-single-json` for dynamic JS players (YouTube, etc.).
    func probePage(_ stream: DetectedStream, depth: Int) async throws -> MediaInfo {
        // Ultra-fast native YouTube Innertube probe (~0.4s vs 8-15s yt-dlp cold start)
        if let videoID = Self.extractYouTubeVideoID(stream.url),
           let fastInfo = try? await probeYouTubeFast(videoID: videoID, stream: stream) {
            return fastInfo
        }

        // For known JS-player hosts (YouTube fallback, Vimeo, etc.), go straight to yt-dlp if installed.
        if Self.prefersYTDLP(stream.url), let info = try await probeWithYTDLP(stream) {
            return info
        }

        let (html, resp) = try await client.text(stream.url, context: stream.context)
        let candidates = Self.extractMediaURLs(fromHTML: html, base: resp.url ?? stream.url)
        let pageTitle = stream.pageTitle ?? Self.htmlTitle(html)
        var ctx = stream.context
        if ctx["Referer"] == nil { ctx = ctx.merging(RequestContext(headers: ["Referer": stream.url.absoluteString])) }

        var lastError: Error = MediaEngineError.noMediaFound
        for url in candidates.prefix(6) {
            do {
                let child = DetectedStream(url: url, pageURL: stream.url, pageTitle: pageTitle, context: ctx,
                                           source: stream.source, drmHint: stream.drmHint)
                return try await probe(child, depth: depth + 1)
            } catch { lastError = error }
        }

        if let info = try await probeWithYTDLP(stream) {
            return info
        }

        // Try embedded <iframe src="..."> players (e.g. VOE, Vimeo, Streamtape, Dood) via yt-dlp / HTML.
        for iframeURL in Self.extractIframeURLs(fromHTML: html, base: resp.url ?? stream.url).prefix(4) {
            let child = DetectedStream(url: iframeURL, pageURL: stream.url, pageTitle: pageTitle, context: ctx,
                                       source: stream.source, drmHint: stream.drmHint)
            if let info = try? await probeWithYTDLP(child) {
                return info
            }
        }
        throw lastError
    }

    static func extractIframeURLs(fromHTML html: String, base: URL) -> [URL] {
        guard let re = try? NSRegularExpression(pattern: #"<iframe[^>]+src=["']([^"']+)["']"#, options: [.caseInsensitive]) else {
            return []
        }
        var out: [URL] = []
        var seen = Set<String>()
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range(at: 1), in: html) else { continue }
            let raw = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
            guard let u = URL(string: raw, relativeTo: base)?.absoluteURL,
                  let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  seen.insert(u.absoluteString).inserted else { continue }
            out.append(u)
        }
        return out
    }

    static func prefersYTDLP(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased()
        let hosts = ["youtube.com", "youtu.be", "music.youtube.com", "vimeo.com", "dailymotion.com", "twitch.tv", "x.com", "twitter.com", "reddit.com", "instagram.com", "tiktok.com", "soundcloud.com"]
        return hosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    public static func locateYTDLP() -> URL? {
        var candidates: [String] = []
        if let bundled = Bundle.main.url(forResource: "yt-dlp", withExtension: nil) { candidates.append(bundled.path) }
        candidates += ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "/opt/local/bin/yt-dlp"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/yt-dlp" }
        }
        return candidates.lazy.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func extractYouTubeVideoID(_ url: URL) -> String? {
        let host = (url.host() ?? "").lowercased()
        let isYT = host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
        guard isYT else { return nil }
        if host == "youtu.be" {
            let id = url.pathComponents.dropFirst().first ?? ""
            return id.count == 11 ? id : nil
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "v" })?.value,
           v.count == 11 {
            return v
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0].lowercased()), parts[1].count == 11 {
            return parts[1]
        }
        return nil
    }

    /// Native Swift YouTube Innertube probe (~0.4s) — avoids yt-dlp's 8-15s Python + JS startup
    /// and returns direct HTTPS progressive tracks with exact byte sizes for 16-socket downloads.
    func probeYouTubeFast(videoID: String, stream: DetectedStream) async throws -> MediaInfo? {
        let iosUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
        let payload: [String: Any] = [
            "videoId": videoID,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "en",
                    "gl": "US"
                ]
            ],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(iosUA, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let playability = (json["playabilityStatus"] as? [String: Any])?["status"] as? String ?? ""
        guard playability == "OK",
              let streamingData = json["streamingData"] as? [String: Any] else {
            return nil
        }

        let details = json["videoDetails"] as? [String: Any]
        let title = (details?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? stream.pageTitle ?? "YouTube Video"
        let duration = (details?["lengthSeconds"] as? String).flatMap(Double.init) ?? stream.durationHint
        let isLive = (details?["isLiveContent"] as? Bool) ?? false

        let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
        let muxed = streamingData["formats"] as? [[String: Any]] ?? []
        let allFormats = adaptive + muxed

        var videos: [VideoVariant] = []
        var audios: [AudioTrack] = []

        for f in allFormats {
            guard let urlStr = f["url"] as? String, URL(string: urlStr) != nil else { continue }
            let rawMime = (f["mimeType"] as? String ?? "")
            let mimeParts = rawMime.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            let baseMime = mimeParts.first?.lowercased() ?? ""
            var codecs: String?
            if let codecPart = mimeParts.first(where: { $0.lowercased().hasPrefix("codecs=") }) {
                codecs = codecPart
                    .dropFirst("codecs=".count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            }

            guard let itagInt = f["itag"] as? Int else { continue }
            let itag = String(itagInt)
            let bitrate = (f["averageBitrate"] as? Int) ?? (f["bitrate"] as? Int)
            let contentLength = (f["contentLength"] as? String).flatMap(Int64.init)
                ?? (f["contentLength"] as? Int64)
                ?? (f["contentLength"] as? Int).map(Int64.init)
            let isMuxed = muxed.contains { ($0["itag"] as? Int) == itagInt }
            // Probe is ~0.5s via Innertube, while actual download uses yt-dlp + exact itag & byte size
            // so YouTube's PO-token / GVS anti-403 handling completes 100% reliably.
            let trackSource: TrackSource = .ytdlp(
                pageURL: stream.url,
                formatID: itag,
                infoJSONPath: nil,
                expectedBytes: contentLength
            )

            if baseMime.hasPrefix("video/") {
                let width = f["width"] as? Int
                let height = f["height"] as? Int
                let fps = (f["fps"] as? Double) ?? (f["fps"] as? Int).map(Double.init)
                videos.append(VideoVariant(
                    id: "yt-ios-\(itag)",
                    width: width,
                    height: height,
                    bandwidth: bitrate,
                    frameRate: fps,
                    codecs: codecs,
                    mimeType: baseMime,
                    hasMuxedAudio: isMuxed,
                    source: trackSource
                ))
            } else if baseMime.hasPrefix("audio/") {
                let ext = baseMime.contains("mp4") ? "M4A" : (baseMime.contains("webm") ? "WEBM" : "")
                let codecName = Self.audioCodecName(codecs)
                let label = [codecName, ext.isEmpty ? nil : ext].compactMap { $0 }.joined(separator: " ")
                let lang = (f["audioTrack"] as? [String: Any])?["displayName"] as? String
                audios.append(AudioTrack(
                    id: "yt-ios-a-\(itag)",
                    name: label.isEmpty ? "Audio" : label,
                    language: lang,
                    bandwidth: bitrate,
                    codecs: codecs,
                    isDefault: false,
                    source: trackSource
                ))
            }
        }

        // Deduplicate & sort videos: highest resolution first, preferring MP4/H.264 or highest bitrate
        let sortedVideos = videos.sorted {
            let h0 = min($0.width ?? ($0.height ?? 0), $0.height ?? ($0.width ?? 0))
            let h1 = min($1.width ?? ($1.height ?? 0), $1.height ?? ($1.width ?? 0))
            if h0 != h1 { return h0 > h1 }
            let mp40 = ($0.mimeType ?? "").contains("mp4")
            let mp41 = ($1.mimeType ?? "").contains("mp4")
            if mp40 != mp41 { return mp40 }
            return ($0.bandwidth ?? 0) > ($1.bandwidth ?? 0)
        }
        var seenV = Set<String>()
        let finalVideos = sortedVideos.filter {
            seenV.insert("\($0.width ?? 0)x\($0.height ?? 0)|\(Int($0.frameRate ?? 0))|\($0.codecLabel)").inserted
        }

        // Prefer M4A/AAC (fast remux into MP4 without re-encoding) or highest bitrate audio
        var finalAudios = audios.sorted {
            let aac0 = ($0.codecs ?? "").lowercased().contains("mp4a")
            let aac1 = ($1.codecs ?? "").lowercased().contains("mp4a")
            if aac0 != aac1 { return aac0 }
            return ($0.bandwidth ?? 0) > ($1.bandwidth ?? 0)
        }
        if !finalAudios.isEmpty { finalAudios[0].isDefault = true }

        guard !finalVideos.isEmpty || !finalAudios.isEmpty else { return nil }

        var resolved = stream
        resolved.pageTitle = title
        resolved.durationHint = duration
        resolved.kind = .progressive

        return MediaInfo(
            title: title,
            kind: .progressive,
            videoVariants: finalVideos,
            audioTracks: finalAudios,
            protection: .clear,
            duration: duration,
            contentLength: nil,
            isLive: isLive,
            resolvedStream: resolved
        )
    }

    func probeWithYTDLP(_ stream: DetectedStream) async throws -> MediaInfo? {
        guard let exe = Self.locateYTDLP() else {
            if Self.prefersYTDLP(stream.url) {
                throw MediaEngineError.invalidManifest("This site uses a dynamic JS player. Install yt-dlp (`brew install yt-dlp`) to unlock YouTube and 1000+ sites.")
            }
            return nil
        }

        var args = ["--dump-single-json", "--no-playlist", "--no-warnings", "--skip-download"]
        for nodePath in ["/opt/homebrew/bin/node", "/usr/local/bin/node"] where FileManager.default.isExecutableFile(atPath: nodePath) {
            args += ["--js-runtimes", "node:\(nodePath)"]
            break
        }
        if let ua = stream.context["User-Agent"] { args += ["--user-agent", ua] }
        if let ref = stream.context["Referer"] { args += ["--referer", ref] }
        args.append(stream.url.absoluteString)

        let (ok, stdout, stderr) = try await Self.runTool(exe, args: args)
        guard ok, !stdout.isEmpty else {
            let errText = String(decoding: stderr, as: UTF8.self)
            if errText.localizedCaseInsensitiveContains("DRM") {
                throw MediaEngineError.drmProtected([.widevine])
            }
            return nil
        }

        guard let json = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any],
              let formats = json["formats"] as? [[String: Any]] else {
            return nil
        }

        // Cache info.json so DownloadRunner starts instantly with `--load-info-json`
        // instead of repeating the 5-second YouTube extraction a second time.
        let infoDir = URL.cachesDirectory.appending(path: "PrismDrop/InfoJSON", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: infoDir, withIntermediateDirectories: true)
        let infoFile = infoDir.appending(path: "\(UUID().uuidString).info.json")
        let cachedInfoPath: String? = ((try? stdout.write(to: infoFile, options: .atomic)) != nil) ? infoFile.path : nil

        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? stream.pageTitle ?? stream.displayHost
        let duration = (json["duration"] as? Double) ?? stream.durationHint
        let isLive = (json["is_live"] as? Bool) ?? false

        var videos: [(isHTTPS: Bool, variant: VideoVariant)] = []
        var audios: [(isHTTPS: Bool, track: AudioTrack)] = []
        var mergedHeaders = stream.context.headers

        for f in formats {
            guard let urlStr = f["url"] as? String, URL(string: urlStr) != nil else { continue }
            let proto = (f["protocol"] as? String ?? "").lowercased()
            // Skip storyboard/mhtml/dash fragment templates without direct media
            if proto == "mhtml" || proto == "storyboard" { continue }
            let vcodec = (f["vcodec"] as? String ?? "none").lowercased()
            let acodec = (f["acodec"] as? String ?? "none").lowercased()
            if vcodec == "none" && acodec == "none" { continue }

            if let httpHeaders = f["http_headers"] as? [String: String] {
                for (k, v) in httpHeaders where mergedHeaders[k] == nil { mergedHeaders[k] = v }
            }

            let fid = (f["format_id"] as? String) ?? UUID().uuidString
            let tbr = (f["tbr"] as? Double).map { Int($0 * 1000) }
            let abr = (f["abr"] as? Double).map { Int($0 * 1000) }
            let vbr = (f["vbr"] as? Double).map { Int($0 * 1000) }
            var expectedBytes: Int64? = (f["filesize"] as? Int64) ?? (f["filesize"] as? Int).map(Int64.init)
                ?? (f["filesize_approx"] as? Int64) ?? (f["filesize_approx"] as? Int).map(Int64.init)
            if expectedBytes == nil, let dur = duration, dur > 0, let rate = (vcodec != "none" ? (vbr ?? tbr) : (abr ?? tbr)) {
                expectedBytes = Int64(Double(rate) / 8.0 * dur)
            }
            let isHTTPS = proto == "https" || proto == "http"
            let source: TrackSource = .ytdlp(pageURL: stream.url, formatID: fid, infoJSONPath: cachedInfoPath, expectedBytes: expectedBytes)

            if vcodec != "none" {
                videos.append((isHTTPS, VideoVariant(
                    id: "yt-\(fid)",
                    width: f["width"] as? Int,
                    height: f["height"] as? Int,
                    bandwidth: vbr ?? tbr,
                    frameRate: f["fps"] as? Double,
                    codecs: vcodec,
                    mimeType: f["ext"].map { "video/\($0)" },
                    hasMuxedAudio: acodec != "none",
                    source: source
                )))
            } else if acodec != "none" {
                let ext = (f["ext"] as? String ?? "").uppercased()
                let name = [Self.audioCodecName(acodec), ext.isEmpty ? nil : ext].compactMap { $0 }.joined(separator: " ")
                audios.append((isHTTPS, AudioTrack(
                    id: "yt-a-\(fid)",
                    name: name.isEmpty ? "Audio" : name,
                    language: f["language"] as? String,
                    bandwidth: abr ?? tbr,
                    codecs: acodec,
                    isDefault: false,
                    source: source
                )))
            }
        }

        // Prefer direct `https` formats (exact byte sizes + faster chunked downloads) over `m3u8_native`
        let sortedVideos = videos
            .sorted {
                if ($0.variant.height ?? 0) != ($1.variant.height ?? 0) { return ($0.variant.height ?? 0) > ($1.variant.height ?? 0) }
                if $0.isHTTPS != $1.isHTTPS { return $0.isHTTPS }
                return ($0.variant.bandwidth ?? 0) > ($1.variant.bandwidth ?? 0)
            }
            .map(\.variant)
        var seenV = Set<String>()
        let finalVideos = sortedVideos.filter {
            seenV.insert("\($0.height ?? 0)|\(Int($0.frameRate ?? 0))|\($0.codecLabel)").inserted
        }

        var finalAudios = audios
            .sorted {
                if $0.isHTTPS != $1.isHTTPS { return $0.isHTTPS }
                return ($0.track.bandwidth ?? 0) > ($1.track.bandwidth ?? 0)
            }
            .map(\.track)
        if !finalAudios.isEmpty { finalAudios[0].isDefault = true }
        guard !finalVideos.isEmpty || !finalAudios.isEmpty else { return nil }

        var resolved = stream
        resolved.context = RequestContext(headers: mergedHeaders)
        resolved.pageTitle = title
        resolved.durationHint = duration
        resolved.kind = .progressive

        var estTotal: Int64? = nil
        if case .ytdlp(_, _, _, let vb)? = finalVideos.first?.source {
            var sum = vb ?? 0
            if finalVideos.first?.hasMuxedAudio != true, case .ytdlp(_, _, _, let ab)? = finalAudios.first?.source {
                sum += ab ?? 0
            }
            if sum > 0 { estTotal = sum }
        }

        return MediaInfo(
            title: title,
            kind: .progressive,
            videoVariants: finalVideos,
            audioTracks: finalAudios,
            protection: .clear,
            duration: duration,
            contentLength: estTotal,
            isLive: isLive,
            resolvedStream: resolved
        )
    }

    static func runTool(_ exe: URL, args: [String]) async throws -> (Bool, Data, Data) {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try p.run()
                        let outData = out.fileHandleForReading.readDataToEndOfFile()
                        let errData = err.fileHandleForReading.readDataToEndOfFile()
                        p.waitUntilExit()
                        cont.resume(returning: (p.terminationStatus == 0, outData, errData))
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            p.terminate()
        }
    }

    public static func extractMediaURLs(fromHTML html: String, base: URL) -> [URL] {
        let patterns = [
            #"<meta[^>]+property=["']og:video(?::secure_url|:url)?["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:video(?::secure_url|:url)?["']"#,
            #"<(?:video|source)[^>]+src=["']([^"']+)["']"#,
            #"["'](https?:\\?/\\?/[^"'\s<>]+?\.(?:m3u8|mpd)(?:\?[^"'\s<>]*)?)["']"#,
            #"["'](https?:\\?/\\?/[^"'\s<>]+?\.(?:mp4|webm|mov|m4v)(?:\?[^"'\s<>]*)?)["']"#,
        ]
        var found: [URL] = []
        var seen = Set<String>()
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let r = Range(m.range(at: 1), in: html) else { continue }
                let raw = String(html[r]).replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&")
                guard !raw.hasPrefix("blob:"), let u = URL(string: raw, relativeTo: base)?.absoluteURL,
                      seen.insert(u.absoluteString).inserted else { continue }
                found.append(u)
            }
        }
        // Prefer manifests (adaptive, all qualities) over single files.
        return found.sorted { rank($0) < rank($1) }
    }

    static func rank(_ u: URL) -> Int {
        switch u.pathExtension.lowercased() {
        case "m3u8": u.absoluteString.lowercased().contains("master") ? 0 : 1
        case "mpd": 2
        default: 3
        }
    }

    // MARK: Utilities

    static func dedupeAndSort(_ variants: [VideoVariant]) -> [VideoVariant] {
        var seen = Set<String>()
        return variants
            .sorted { ($0.height ?? 0, $0.frameRate ?? 0, $0.bandwidth ?? 0) > ($1.height ?? 0, $1.frameRate ?? 0, $1.bandwidth ?? 0) }
            .filter { seen.insert("\($0.height ?? 0)|\(Int($0.frameRate ?? 0))|\($0.codecLabel)|\($0.bandwidth ?? 0)").inserted }
    }

    static func audioCodecName(_ codecs: String?) -> String {
        guard let c = codecs?.lowercased() else { return "Audio" }
        if c.hasPrefix("mp4a") { return "AAC" }
        if c.hasPrefix("opus") { return "Opus" }
        if c.hasPrefix("ec-3") { return "Dolby Digital+" }
        if c.hasPrefix("ac-3") { return "Dolby Digital" }
        return c
    }

    static func htmlTitle(_ html: String) -> String? {
        for p in [#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#, #"<title[^>]*>([^<]+)</title>"#] {
            if let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
               let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let r = Range(m.range(at: 1), in: html) {
                let t = String(html[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'") }
            }
        }
        return nil
    }

    public static func title(for stream: DetectedStream, response: HTTPURLResponse?) -> String {
        if let t = stream.pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !t.isEmpty, !isGenericTitle(t) {
            return t
        }
        if let slug = titleFromURLSlug(stream.pageURL), !isGenericTitle(slug) {
            return slug
        }
        if let f = response?.suggestedFilenameFromDisposition {
            let base = (f as NSString).deletingPathExtension
            if !base.isEmpty, !isGenericTitle(base) { return base }
        }
        let name = (stream.url.lastPathComponent as NSString).deletingPathExtension
        if !name.isEmpty, !isGenericTitle(name) { return name }
        return stream.pageURL?.host() ?? stream.url.host() ?? "Video"
    }

    static func titleFromURLSlug(_ url: URL?) -> String? {
        guard let url else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let last = parts.last else { return nil }
        let cleaned = (last as NSString).deletingPathExtension
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 4 else { return nil }
        return cleaned.capitalized
    }

    static func isGenericTitle(_ s: String) -> Bool {
        let lower = s.lowercased()
        let generic: Set<String> = ["master", "index", "playlist", "manifest", "video", "video player", "player", "embed", "stream", "chunklist", "untitled"]
        if generic.contains(lower) { return true }
        // Embedded CDN player titles (e.g. "Watch TID0066369.mp4 - VOE Content Delivery Network (CDN) & Video Cloud")
        if lower.contains("content delivery network") || lower.contains("(cdn)") || lower.contains("video cloud") { return true }
        if lower.hasPrefix("watch ") && (lower.contains(".mp4") || lower.contains(".mkv") || lower.contains(".m3u8")) { return true }
        // Bare hex/UUID hash (e.g. CDN object ID)
        if lower.count >= 12 && lower.allSatisfy({ $0.isHexDigit || $0 == "-" || $0 == "_" }) { return true }
        return false
    }
}
