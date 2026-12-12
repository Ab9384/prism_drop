import Foundation

// MARK: - Universal file categories

public enum FileCategory: String, Codable, Sendable, CaseIterable {
    case video, audio, document, archive, app, image, other

    public var displayName: String {
        switch self {
        case .video: "Videos"
        case .audio: "Audio"
        case .document: "Documents"
        case .archive: "Archives"
        case .app: "Apps & Disks"
        case .image: "Images"
        case .other: "Other Files"
        }
    }

    public var icon: String {
        switch self {
        case .video: "film"
        case .audio: "waveform"
        case .document: "doc.text"
        case .archive: "archivebox"
        case .app: "shippingbox"
        case .image: "photo"
        case .other: "doc"
        }
    }

    public static func classify(ext: String, mime: String? = nil) -> FileCategory {
        let e = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let m = (mime ?? "").lowercased()
        if ["mp4", "m4v", "mkv", "mov", "webm", "avi", "flv", "wmv", "ts", "m3u8", "mpd"].contains(e) || m.hasPrefix("video/") || m.contains("mpegurl") || m.contains("dash+xml") {
            return .video
        }
        if ["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "aiff", "wma"].contains(e) || m.hasPrefix("audio/") {
            return .audio
        }
        if ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"].contains(e) || m.contains("zip") || m.contains("tar") || m.contains("gzip") || m.contains("7z") || m.contains("rar") {
            return .archive
        }
        if ["dmg", "pkg", "iso", "img", "apk", "ipa", "exe", "msi", "deb", "rpm", "appimage"].contains(e) || m.contains("apple-diskimage") || m.contains("x-msdownload") || m.contains("android.package") {
            return .app
        }
        if ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "epub", "csv", "txt", "rtf", "md", "pages", "numbers", "key"].contains(e) || m.contains("pdf") || m.contains("word") || m.contains("spreadsheet") || m.contains("presentation") {
            return .document
        }
        if ["png", "jpg", "jpeg", "webp", "gif", "svg", "heic", "tiff", "bmp", "psd", "raw"].contains(e) || m.hasPrefix("image/") {
            return .image
        }
        return .other
    }
}

// MARK: - Stream classification

/// How a media or file resource is delivered.
public enum StreamKind: String, Codable, Sendable, CaseIterable {
    case progressive   // single video/audio file (HTTP range-capable)
    case file          // general binary/archive/document/installer file (IDM universal download)
    case hls           // .m3u8 (master or media playlist)
    case dash          // .mpd
    case page          // an HTML page that may embed media
    case unknown

    public var badge: String {
        switch self {
        case .progressive: "MEDIA"
        case .file: "FILE"
        case .hls: "HLS"
        case .dash: "DASH"
        case .page: "PAGE"
        case .unknown: "?"
        }
    }

    /// Best-effort classification from URL / MIME type.
    public static func guess(url: URL, mime: String? = nil) -> StreamKind {
        let m = (mime ?? "").lowercased()
        if m.contains("mpegurl") { return .hls }
        if m.contains("dash+xml") { return .dash }
        if m.hasPrefix("video/") || m.hasPrefix("audio/") { return .progressive }
        if m.contains("text/html") { return .page }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "m3u8", "m3u": return .hls
        case "mpd": return .dash
        case "mp4", "m4v", "webm", "mov", "mkv", "m4a", "mp3", "aac", "ogg", "opus", "flac", "wav", "avi": return .progressive
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "dmg", "pkg", "iso", "img",
             "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "epub", "csv",
             "apk", "ipa", "exe", "msi", "deb", "rpm", "png", "jpg", "jpeg", "webp", "gif", "psd":
            return .file
        case "html", "htm", "php", "": return .unknown
        default:
            if !m.isEmpty && !m.hasPrefix("text/") { return .file }
            return .unknown
        }
    }
}

// MARK: - DRM / protection

/// Content-protection systems we can *detect* (never circumvent).
public enum DRMSystem: String, Codable, Sendable, CaseIterable {
    case widevine, fairplay, playready, clearkey
    case sampleAES = "sample-aes"
    case cenc       // generic MPEG-CENC signalling without a known system

    public var displayName: String {
        switch self {
        case .widevine: "Google Widevine"
        case .fairplay: "Apple FairPlay"
        case .playready: "Microsoft PlayReady"
        case .clearkey: "W3C ClearKey"
        case .sampleAES: "HLS SAMPLE-AES"
        case .cenc: "Common Encryption (CENC)"
        }
    }

    /// DASH ContentProtection schemeIdUri / HLS KEYFORMAT → system.
    public static func from(identifier raw: String) -> DRMSystem? {
        let s = raw.lowercased()
        if s.contains("edef8ba9-79d6-4ace-a3c8-27dcd51d21ed") || s.contains("widevine") { return .widevine }
        if s.contains("9a04f079-9840-4286-ab92-e65be0885f95") || s.contains("playready") { return .playready }
        if s.contains("94ce86fb-07ff-4f43-adb8-93d2fa968ca2") || s.contains("streamingkeydelivery") || s.contains("fairplay") || s.hasPrefix("skd:") { return .fairplay }
        if s.contains("e2719d58-a985-b3c9-781a-b030af78d30e") || s.contains("1077efec-c0b2-4d02-ace3-3c1e52e2fb4b") || s.contains("clearkey") { return .clearkey }
        if s.contains("urn:mpeg:dash:mp4protection:2011") { return .cenc }
        return nil
    }
}

public enum ProtectionStatus: Codable, Sendable, Equatable, Hashable {
    /// Plain, unencrypted media.
    case clear
    /// Standard HLS `EXT-X-KEY:METHOD=AES-128` whose key is served to the authorised session.
    case aes128
    /// Hardware/CDM-backed DRM. PrismDrop will not attempt to download or decrypt.
    case drm([DRMSystem])

    public var isDownloadable: Bool {
        if case .drm = self { return false }
        return true
    }

    public var explanation: String {
        switch self {
        case .clear:
            return "Unencrypted stream."
        case .aes128:
            return "Standard HLS AES-128 encryption. The key is delivered to your signed-in session, so PrismDrop decrypts segments locally using the same authorised request headers."
        case .drm(let systems):
            let names = systems.map(\.displayName).joined(separator: ", ")
            return "This stream is protected by \(names.isEmpty ? "DRM" : names). Decryption keys live inside a protected Content Decryption Module and are bound to licensed playback. PrismDrop does not circumvent DRM; use the provider's official offline/download feature instead."
        }
    }
}

// MARK: - Session-aware request context

/// Request headers captured from the browser so token/cookie/referer-gated
/// (but non-DRM) streams download exactly as the authorised page loaded them.
public struct RequestContext: Codable, Sendable, Hashable {
    public var headers: [String: String]
    /// Per-extension signed query strings captured from browser requests
    /// (e.g. `"hls2.videos.sproutvideo.com|.key": "Policy=...&Signature=..."`).
    public var queryTemplates: [String: String]

    public init(headers: [String: String] = [:], queryTemplates: [String: String] = [:]) {
        self.headers = RequestContext.sanitize(headers)
        self.queryTemplates = queryTemplates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        headers = RequestContext.sanitize(try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:])
        queryTemplates = try c.decodeIfPresent([String: String].self, forKey: .queryTemplates) ?? [:]
    }

    /// Only headers that are meaningful for media fetches are forwarded.
    /// Hop-by-hop and range/encoding headers are owned by the downloader.
    static let blocked: Set<String> = [
        "host", "range", "content-length", "connection", "accept-encoding",
        "if-range", "if-none-match", "if-modified-since", "upgrade", "te",
        "transfer-encoding", "keep-alive", "proxy-authorization",
    ]

    static func sanitize(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in raw {
            let key = k.trimmingCharacters(in: .whitespaces)
            let lower = key.lowercased()
            guard !key.isEmpty, !blocked.contains(lower), !lower.hasPrefix(":"),
                  !lower.hasPrefix("sec-fetch") else { continue }
            out[key] = v
        }
        return out
    }

    public subscript(name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func merging(_ other: RequestContext) -> RequestContext {
        RequestContext(
            headers: headers.merging(other.headers) { _, new in new },
            queryTemplates: queryTemplates.merging(other.queryTemplates) { _, new in new }
        )
    }

    public func apply(to request: inout URLRequest) {
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if self["User-Agent"] == nil {
            request.setValue(RequestContext.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        // We pass cookies explicitly; never mix with a shared cookie jar.
        request.httpShouldHandleCookies = false
    }

    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
}

// MARK: - Detected stream (what the browser/HUD/inspector hands to the app)

public struct DetectedStream: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var url: URL
    public var pageURL: URL?
    public var pageTitle: String?
    public var kind: StreamKind
    public var mimeType: String?
    public var context: RequestContext
    public var source: String           // chrome, brave, safari, manual, share, clipboard…
    public var detectedAt: Date
    public var drmHint: [DRMSystem]     // EME key systems observed in the page
    public var thumbnailURL: URL?
    public var durationHint: Double?
    public var sizeHint: Int64?
    /// Other candidate URLs from the same page/frame (best-first) used as fallbacks.
    public var alternates: [URL]

    public init(id: UUID = UUID(), url: URL, pageURL: URL? = nil, pageTitle: String? = nil,
                kind: StreamKind? = nil, mimeType: String? = nil, context: RequestContext = .init(),
                source: String = "manual", detectedAt: Date = .now, drmHint: [DRMSystem] = [],
                thumbnailURL: URL? = nil, durationHint: Double? = nil, sizeHint: Int64? = nil,
                alternates: [URL] = []) {
        self.id = id
        self.url = url
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.kind = kind ?? StreamKind.guess(url: url, mime: mimeType)
        self.mimeType = mimeType
        self.context = context
        self.source = source
        self.detectedAt = detectedAt
        self.drmHint = drmHint
        self.thumbnailURL = thumbnailURL
        self.durationHint = durationHint
        self.sizeHint = sizeHint
        self.alternates = alternates
    }

    public var displayHost: String { url.host() ?? url.absoluteString }
}

// MARK: - Segments & track sources

public struct SegmentKey: Codable, Sendable, Hashable {
    public var method: String          // "AES-128"
    public var uri: URL?
    public var iv: Data?               // nil ⇒ derive from media sequence number
}

public struct MediaSegment: Codable, Sendable, Hashable {
    public var url: URL
    public var byteRange: ClosedRange<Int64>?
    public var duration: Double
    public var sequence: Int
    public var key: SegmentKey?

    public init(url: URL, byteRange: ClosedRange<Int64>? = nil, duration: Double = 0, sequence: Int = 0, key: SegmentKey? = nil) {
        self.url = url; self.byteRange = byteRange; self.duration = duration; self.sequence = sequence; self.key = key
    }
}

/// A fully-resolved list of segments for one track.
public struct SegmentPlan: Codable, Sendable, Hashable {
    public var initSegment: MediaSegment?
    public var segments: [MediaSegment]
    /// File extension for the concatenated stream ("ts", "mp4", "webm", "aac", …).
    public var containerHint: String
    public var isLive: Bool

    public var totalDuration: Double { segments.reduce(0) { $0 + $1.duration } }
}

public enum TrackSource: Codable, Sendable, Hashable {
    /// Single file fetched with multi-connection HTTP range requests.
    case progressive(URL)
    /// HLS media playlist, resolved (and re-resolved on resume, for rotating tokens) at download time.
    case hlsPlaylist(URL)
    /// Pre-resolved segment list (DASH SegmentTemplate/SegmentList/Timeline).
    case segmented(SegmentPlan)
    /// Dynamic JS-player site (YouTube, Vimeo, etc.) downloaded via bundled yt-dlp + bundled ffmpeg.
    case ytdlp(pageURL: URL, formatID: String, infoJSONPath: String? = nil, expectedBytes: Int64? = nil)
}

// MARK: - Tracks

public struct VideoVariant: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var width: Int?
    public var height: Int?
    public var bandwidth: Int?
    public var frameRate: Double?
    public var codecs: String?
    public var mimeType: String?
    /// HLS AUDIO group id this variant expects (EXT-X-MEDIA).
    public var audioGroup: String?
    /// True when the variant already contains an audio stream (muxed HLS / progressive).
    public var hasMuxedAudio: Bool
    public var source: TrackSource

    public init(id: String, width: Int? = nil, height: Int? = nil, bandwidth: Int? = nil, frameRate: Double? = nil,
                codecs: String? = nil, mimeType: String? = nil, audioGroup: String? = nil, hasMuxedAudio: Bool = true,
                source: TrackSource) {
        self.id = id; self.width = width; self.height = height; self.bandwidth = bandwidth; self.frameRate = frameRate
        self.codecs = codecs; self.mimeType = mimeType; self.audioGroup = audioGroup; self.hasMuxedAudio = hasMuxedAudio
        self.source = source
    }

    /// Short-edge pixel dimension (handles both 16:9 landscape and 9:16 portrait Shorts cleanly).
    private var standardResolution: Int? {
        switch (width, height) {
        case let (w?, h?): return min(w, h)
        case let (_, h?): return h
        case let (w?, _): return w
        default: return nil
        }
    }

    /// "2160p60 · 4K", "1080p", "Original"…
    public var qualityLabel: String {
        guard let h = standardResolution else { return bandwidth.map { "\(Self.formatBitrate($0))" } ?? "Original" }
        var label = "\(h)p"
        if let fps = frameRate, fps > 31 { label += "\(Int(fps.rounded()))" }
        return label
    }

    public var tierBadge: String? {
        guard let h = standardResolution else { return nil }
        switch h {
        case 2000...: return "4K"
        case 1400..<2000: return "2K"
        case 1000..<1400: return "HD"
        case 700..<1000: return "HD"
        default: return nil
        }
    }

    public var codecLabel: String {
        guard let c = codecs?.lowercased() else { return "" }
        if c.contains("av01") { return "AV1" }
        if c.contains("vp09") || c.contains("vp9") { return "VP9" }
        if c.contains("hvc1") || c.contains("hev1") { return "HEVC" }
        if c.contains("avc1") || c.contains("avc3") { return "H.264" }
        return c.components(separatedBy: ",").first ?? ""
    }

    static func formatBitrate(_ bps: Int) -> String {
        bps >= 1_000_000 ? String(format: "%.1f Mbps", Double(bps) / 1_000_000) : "\(bps / 1000) kbps"
    }
    public var bitrateLabel: String? { bandwidth.map(Self.formatBitrate) }
}

public struct AudioTrack: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var language: String?
    public var bandwidth: Int?
    public var codecs: String?
    public var isDefault: Bool
    /// nil ⇒ audio is muxed inside the chosen video variant.
    public var source: TrackSource?

    public init(id: String, name: String, language: String? = nil, bandwidth: Int? = nil, codecs: String? = nil,
                isDefault: Bool = false, source: TrackSource?) {
        self.id = id; self.name = name; self.language = language; self.bandwidth = bandwidth
        self.codecs = codecs; self.isDefault = isDefault; self.source = source
    }

    public var label: String {
        var parts = [name]
        if let language, !name.localizedCaseInsensitiveContains(language) { parts.append(language.uppercased()) }
        if let b = bandwidth { parts.append(VideoVariant.formatBitrate(b)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Probe result

public struct MediaInfo: Codable, Sendable {
    public var title: String
    public var kind: StreamKind
    public var videoVariants: [VideoVariant]     // best-first
    public var audioTracks: [AudioTrack]
    public var protection: ProtectionStatus
    public var duration: Double?
    public var contentLength: Int64?
    public var isLive: Bool
    public var resolvedStream: DetectedStream
    public var suggestedExtension: String?
    public var acceptsRanges: Bool
    public var isAudioOnly: Bool { videoVariants.isEmpty && !audioTracks.isEmpty }
    public var isGeneralFile: Bool { kind == .file }
    public var fileCategory: FileCategory {
        FileCategory.classify(ext: suggestedExtension ?? resolvedStream.url.pathExtension, mime: resolvedStream.mimeType)
    }

    public init(title: String, kind: StreamKind, videoVariants: [VideoVariant], audioTracks: [AudioTrack],
                protection: ProtectionStatus, duration: Double?, contentLength: Int64?, isLive: Bool,
                resolvedStream: DetectedStream, suggestedExtension: String? = nil, acceptsRanges: Bool = true) {
        self.title = title; self.kind = kind; self.videoVariants = videoVariants; self.audioTracks = audioTracks
        self.protection = protection; self.duration = duration; self.contentLength = contentLength
        self.isLive = isLive; self.resolvedStream = resolvedStream
        self.suggestedExtension = suggestedExtension; self.acceptsRanges = acceptsRanges
    }
}

// MARK: - Output

public enum OutputFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case mp4, mkv, mov, webm, m4a, mp3, original

    public var id: String { rawValue }
    public var isAudioOnly: Bool { self == .m4a || self == .mp3 }
    public var displayName: String {
        switch self {
        case .original: "Original"
        default: rawValue.uppercased()
        }
    }
    public var subtitle: String {
        switch self {
        case .mp4: "Best compatibility"
        case .mkv: "Any codec, multi-track"
        case .mov: "QuickTime / Final Cut"
        case .webm: "Web / VP9 + Opus"
        case .m4a: "AAC audio only"
        case .mp3: "MP3 audio only"
        case .original: "No remux"
        }
    }
    public static var videoFormats: [OutputFormat] { [.mp4, .mkv, .mov, .webm, .original] }
    public static var audioFormats: [OutputFormat] { [.m4a, .mp3] }
}

/// Everything needed to (re)start a download.
public struct DownloadRequest: Codable, Sendable, Hashable {
    public var stream: DetectedStream
    public var title: String
    public var video: VideoVariant?
    public var audio: AudioTrack?
    public var format: OutputFormat
    public var destinationDirectory: URL
    public var connections: Int
    public var protection: ProtectionStatus
    public var fileExtension: String?

    public init(stream: DetectedStream, title: String, video: VideoVariant?, audio: AudioTrack?, format: OutputFormat,
                destinationDirectory: URL, connections: Int = 16, protection: ProtectionStatus = .clear,
                fileExtension: String? = nil) {
        self.stream = stream; self.title = title; self.video = video; self.audio = audio; self.format = format
        self.destinationDirectory = destinationDirectory; self.connections = connections; self.protection = protection
        self.fileExtension = fileExtension
    }

    public var resolvedCategory: FileCategory {
        if format.isAudioOnly { return .audio }
        if stream.kind == .hls || stream.kind == .dash { return .video }
        let ext = (format == .original ? (fileExtension ?? stream.url.pathExtension) : format.rawValue)
        return FileCategory.classify(ext: ext, mime: stream.mimeType)
    }
}

// MARK: - Errors

public enum MediaEngineError: LocalizedError, Sendable {
    case httpStatus(Int, URL)
    case drmProtected([DRMSystem])
    case unsupportedEncryption(String)
    case noMediaFound
    case invalidManifest(String)
    case ffmpegMissing
    case ffmpegFailed(String)
    case liveStreamUnsupported
    case expiredOrForbidden(URL)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code, let url): "Server returned HTTP \(code) for \(url.host() ?? url.absoluteString)."
        case .drmProtected(let s): ProtectionStatus.drm(s).explanation
        case .unsupportedEncryption(let m): "Unsupported encryption method: \(m)."
        case .noMediaFound: "No downloadable media was found at this address."
        case .invalidManifest(let why): "Could not parse the stream manifest: \(why)"
        case .ffmpegMissing: "FFmpeg is required to merge/convert this stream. Install it with `brew install ffmpeg` or set its path in Settings."
        case .ffmpegFailed(let log): "FFmpeg failed: \(log)"
        case .liveStreamUnsupported: "Live streams without an end are not supported yet."
        case .expiredOrForbidden(let url): "Access denied for \(url.host() ?? "the server"). The signed URL or session may have expired — replay the video in the browser and grab it again."
        case .cancelled: "Cancelled."
        }
    }
}
