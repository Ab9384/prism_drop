import Foundation

/// Orchestrates one download job: resolve tracks → parallel track downloads
/// (multi-connection or segmented) → mux/convert → move into place.
///
/// Pausing = cancelling the Swift Task; the last `ResumeState` checkpoint lets a
/// later `run` continue where it stopped (completed pieces/segments are kept).
public struct DownloadRunner: Sendable {
    let client: HTTPClient
    let limiter: BandwidthLimiter
    let ffmpegPath: String?

    public init(client: HTTPClient = .shared, limiter: BandwidthLimiter = .shared, ffmpegPath: String? = nil) {
        self.client = client; self.limiter = limiter; self.ffmpegPath = ffmpegPath
    }

    public static var workRoot: URL {
        URL.cachesDirectory.appending(path: "PrismDrop/Work", directoryHint: .isDirectory)
    }

    public func run(_ request: DownloadRequest, jobID: UUID, resume: ResumeState?,
                    onProgress: @escaping @Sendable (DownloadProgress) -> Void,
                    onCheckpoint: @escaping @Sendable (ResumeState) -> Void) async throws -> URL {
        if case .drm(let systems) = request.protection { throw MediaEngineError.drmProtected(systems) }

        // Fast path: dynamic JS-player sites (YouTube, Vimeo, etc.) downloaded via bundled yt-dlp + ffmpeg
        if case .ytdlp(let pageURL, let primaryID, let infoJSONPath, let primaryBytes) = (request.format.isAudioOnly
            ? (request.audio?.source ?? request.video?.source)
            : request.video?.source) {
            return try await runYTDLP(
                request: request,
                pageURL: pageURL,
                primaryFormatID: primaryID,
                infoJSONPath: infoJSONPath,
                primaryExpectedBytes: primaryBytes,
                onProgress: onProgress
            )
        }

        let workDir = resume?.workDirectory ?? Self.workRoot.appending(path: jobID.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let aggregator = ProgressAggregator()
        let context = request.stream.context

        // UI ticker
        let ticker = Task {
            while !Task.isCancelled {
                onProgress(await aggregator.snapshot())
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { ticker.cancel() }

        // Which tracks do we need?
        var jobs: [(name: String, source: TrackSource)] = []
        if request.format.isAudioOnly {
            guard let src = request.audio?.source ?? request.video?.source else { throw MediaEngineError.noMediaFound }
            jobs.append(("b-audio", src))
        } else {
            guard let v = request.video else { throw MediaEngineError.noMediaFound }
            jobs.append(("a-video", v.source))
            if let a = request.audio?.source, a != v.source { jobs.append(("b-audio", a)) }
        }

        let checkpoint: CheckpointHandler = {
            var state = ResumeState(workDirectory: workDir)
            state.tracks = await aggregator.allResume()
            onCheckpoint(state)
        }

        await aggregator.setPhase(.downloading)
        let files: [String: URL] = try await withThrowingTaskGroup(of: (String, URL).self) { group in
            for job in jobs {
                group.addTask {
                    let url = try await downloadTrack(job.source, name: job.name, request: request, context: context,
                                                      workDir: workDir, aggregator: aggregator,
                                                      resume: resume?.tracks[job.name], checkpoint: checkpoint)
                    return (job.name, url)
                }
            }
            var out: [String: URL] = [:]
            for try await (name, url) in group { out[name] = url }
            return out
        }
        await checkpoint()

        // Mux / convert (or direct move for general files & Original format)
        await aggregator.setPhase(.muxing)
        let video = request.format.isAudioOnly ? nil : files["a-video"]
        let audio = files["b-audio"]
        let primary = (video ?? audio)!
        let ext: String
        if let explicitExt = request.fileExtension, !explicitExt.isEmpty, request.format == .original {
            ext = explicitExt.lowercased()
        } else {
            ext = Muxer.outputExtension(format: request.format, primaryInput: primary, hasSeparateAudio: video != nil && audio != nil)
        }
        let output = Self.uniqueURL(in: request.destinationDirectory, base: Self.sanitize(request.title), ext: ext)
        try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)
        if request.stream.kind == .file && request.format == .original {
            try FileManager.default.moveItem(at: primary, to: output)
        } else {
            let duration = request.stream.durationHint
            try await Muxer(ffmpegPath: ffmpegPath).process(video: video, audio: audio, format: request.format,
                                                             output: output, duration: duration) { _ in }
        }

        await aggregator.setPhase(.finalizing)
        onProgress(await aggregator.snapshot())
        try? FileManager.default.removeItem(at: workDir)
        return output
    }

    private func downloadTrack(_ source: TrackSource, name: String, request: DownloadRequest, context: RequestContext,
                               workDir: URL, aggregator: ProgressAggregator, resume: TrackResumeState?,
                               checkpoint: @escaping CheckpointHandler) async throws -> URL {
        switch source {
        case .progressive(let url):
            let ext = request.fileExtension?.lowercased() ?? (url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased())
            let file = workDir.appending(path: "\(name).\(ext)")
            if resume?.finished == true, FileManager.default.fileExists(atPath: file.path) { return file }
            try await ProgressiveDownloader(client: client, limiter: limiter)
                .download(url: url, context: context, to: file, connections: request.connections, track: name,
                          aggregator: aggregator, resume: resume, checkpoint: checkpoint)
            return file

        case .hlsPlaylist(let url):
            let plan = try await HLSResolver.plan(for: url, context: context, client: client)
            return try await downloadPlan(plan, name: name, request: request, context: context, workDir: workDir,
                                          aggregator: aggregator, resume: resume, checkpoint: checkpoint)

        case .segmented(let plan):
            return try await downloadPlan(plan, name: name, request: request, context: context, workDir: workDir,
                                          aggregator: aggregator, resume: resume, checkpoint: checkpoint)

        case .ytdlp:
            throw MediaEngineError.noMediaFound
        }
    }

    // MARK: Bundled yt-dlp runner (YouTube & dynamic JS-player sites)

    private func runYTDLP(request: DownloadRequest, pageURL: URL, primaryFormatID: String,
                          infoJSONPath: String?, primaryExpectedBytes: Int64?,
                          onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> URL {
        guard let ytdlp = MediaProber.locateYTDLP() else {
            throw MediaEngineError.invalidManifest("Bundled yt-dlp binary not found.")
        }
        try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)

        let ext: String = request.format == .original ? "mp4" : request.format.rawValue
        let output = Self.uniqueURL(in: request.destinationDirectory, base: Self.sanitize(request.title), ext: ext)

        let fragments = max(4, min(request.connections, 16))
        var args = ["--newline", "--no-playlist", "--no-warnings",
                    "--concurrent-fragments", "\(fragments)",
                    "--http-chunk-size", "10M",
                    "--progress-template",
                    "download:PDPROG|%(info.format_id)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.fragment_index)s|%(progress.fragment_count)s"]

        if let ffmpeg = Muxer.locateFFmpeg(custom: ffmpegPath) {
            args += ["--ffmpeg-location", ffmpeg.path]
        }
        for nodePath in ["/opt/homebrew/bin/node", "/usr/local/bin/node"] where FileManager.default.isExecutableFile(atPath: nodePath) {
            args += ["--js-runtimes", "node:\(nodePath)"]
            break
        }
        if let ua = request.stream.context["User-Agent"] { args += ["--user-agent", ua] }
        if let ref = request.stream.context["Referer"] { args += ["--referer", ref] }

        var expectedTotalBytes: Int64 = primaryExpectedBytes ?? 0
        if request.format.isAudioOnly {
            let selector = request.audio != nil ? "\(primaryFormatID)/bestaudio/best" : "bestaudio/best"
            args += ["-f", selector, "-x", "--audio-format", ext, "--audio-quality", "0"]
        } else {
            var audioID: String?
            var audioBytes: Int64 = 0
            if case .ytdlp(_, let aid, _, let ab)? = request.audio?.source {
                audioID = aid
                audioBytes = ab ?? 0
            }
            let selector: String
            if let audioID, request.video?.hasMuxedAudio != true {
                selector = "\(primaryFormatID)+\(audioID)/\(primaryFormatID)+bestaudio/\(primaryFormatID)/best"
                expectedTotalBytes += audioBytes
            } else {
                selector = "\(primaryFormatID)+bestaudio/\(primaryFormatID)/best"
            }
            args += ["-f", selector, "--merge-output-format", ext]
        }

        let baseNoExt = output.deletingPathExtension().path
        args += ["-o", "\(baseNoExt).%(ext)s"]

        // Use cached info.json if still fresh (< 2 hours) for instant start (skips 5s re-extraction!)
        let useCachedInfo: Bool
        if let infoJSONPath,
           let attrs = try? FileManager.default.attributesOfItem(atPath: infoJSONPath),
           let mod = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mod) < 7200 {
            args += ["--load-info-json", infoJSONPath]
            useCachedInfo = true
        } else {
            args.append(pageURL.absoluteString)
            useCachedInfo = false
        }
        _ = useCachedInfo

        var initial = DownloadProgress()
        initial.phase = .downloading
        initial.totalBytes = expectedTotalBytes > 0 ? expectedTotalBytes : nil
        onProgress(initial)

        let process = Process()
        process.executableURL = ytdlp
        process.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Monotonic progress tracker across multi-stream (video + audio) downloads
        final class YTProgressTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var currentTrackID = ""
            private var completedBytes: Int64 = 0
            private var lastTrackBytes: Int64 = 0
            private var maxFraction: Double = 0
            private var knownTotal: Int64

            init(expectedTotal: Int64) { self.knownTotal = expectedTotal }

            func update(trackID: String, dl: Int64, tot: Int64, est: Int64, spd: Double, fragIdx: Int, fragCnt: Int) -> DownloadProgress {
                lock.lock(); defer { lock.unlock() }
                if !trackID.isEmpty && !currentTrackID.isEmpty && trackID != currentTrackID {
                    completedBytes += lastTrackBytes
                    lastTrackBytes = 0
                }
                if !trackID.isEmpty { currentTrackID = trackID }
                lastTrackBytes = max(lastTrackBytes, dl)

                let totalReceived = completedBytes + lastTrackBytes
                let trackTotal = tot > 0 ? tot : (est > 0 ? est : 0)
                let effectiveTotal = max(knownTotal, completedBytes + trackTotal)
                if effectiveTotal > knownTotal { knownTotal = effectiveTotal }

                var frac: Double = 0
                if effectiveTotal > 0 {
                    frac = min(0.99, Double(totalReceived) / Double(effectiveTotal))
                } else if fragCnt > 0 {
                    frac = min(0.99, Double(fragIdx) / Double(fragCnt))
                }
                maxFraction = max(maxFraction, frac)

                var p = DownloadProgress()
                p.phase = .downloading
                p.bytesReceived = totalReceived
                p.totalBytes = effectiveTotal > 0 ? effectiveTotal : nil
                p.fraction = maxFraction
                p.bytesPerSecond = max(0, spd)
                p.segmentsDone = fragIdx
                p.segmentsTotal = fragCnt
                p.activeConnections = 1
                return p
            }
        }

        let tracker = YTProgressTracker(expectedTotal: expectedTotalBytes)
        let errLog = LogBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in errLog.append(h.availableData) }
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") {
                if line.hasPrefix("PDPROG|") {
                    let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                    guard parts.count >= 8 else { continue }
                    let tid = String(parts[1])
                    let dl = Int64(Double(parts[2]) ?? 0)
                    let tot = Int64(Double(parts[3]) ?? 0)
                    let est = Int64(Double(parts[4]) ?? 0)
                    let spd = Double(parts[5]) ?? 0
                    let fIdx = Int(parts[6]) ?? 0
                    let fCnt = Int(parts[7]) ?? 0
                    onProgress(tracker.update(trackID: tid, dl: dl, tot: tot, est: est, spd: spd, fragIdx: fIdx, fragCnt: fCnt))
                } else if line.contains("[Merger]") || line.contains("[ExtractAudio]") {
                    var p = DownloadProgress()
                    p.phase = .muxing
                    p.fraction = 1
                    onProgress(p)
                }
            }
        }

        let exitCode: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                process.terminationHandler = { p in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(returning: p.terminationStatus)
                }
                do { try process.run() } catch { cont.resume(throwing: error) }
            }
        } onCancel: {
            process.terminate()
        }

        guard exitCode == 0 else {
            throw MediaEngineError.ffmpegFailed(String(errLog.string.suffix(500)))
        }

        var done = DownloadProgress()
        done.phase = .finalizing
        done.fraction = 1
        onProgress(done)

        if FileManager.default.fileExists(atPath: output.path) { return output }
        // Fallback if yt-dlp chose a slightly different extension
        let dir = request.destinationDirectory
        let prefix = output.deletingPathExtension().lastPathComponent
        if let match = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .first(where: { $0.deletingPathExtension().lastPathComponent == prefix }) {
            return match
        }
        return output
    }

    private func downloadPlan(_ plan: SegmentPlan, name: String, request: DownloadRequest, context: RequestContext,
                              workDir: URL, aggregator: ProgressAggregator, resume: TrackResumeState?,
                              checkpoint: @escaping CheckpointHandler) async throws -> URL {
        let file = workDir.appending(path: "\(name).\(plan.containerHint)")
        if resume?.finished == true, FileManager.default.fileExists(atPath: file.path) { return file }
        try await SegmentDownloader(client: client, limiter: limiter)
            .download(plan: plan, context: context, workDir: workDir, track: name, output: file,
                      connections: request.connections, aggregator: aggregator, resume: resume, checkpoint: checkpoint)
        return file
    }

    // MARK: Filenames

    public static func sanitize(_ title: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleaned = title.components(separatedBy: illegal)
            .joined(separator: " ")
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return cleaned.isEmpty ? "Video" : String(cleaned.prefix(180))
    }

    public static func uniqueURL(in dir: URL, base: String, ext: String) -> URL {
        var candidate = dir.appending(path: "\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appending(path: "\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }
}
