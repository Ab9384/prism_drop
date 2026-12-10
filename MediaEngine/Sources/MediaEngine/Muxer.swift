import Foundation

/// Muxes separate video/audio tracks and converts containers via FFmpeg.
///
/// Strategy (fastest first): stream-copy everything → copy video + re-encode audio
/// → full transcode. Stream copy is lossless and near-instant.
public struct Muxer: Sendable {
    public let ffmpeg: URL?

    public init(ffmpegPath: String? = nil) { ffmpeg = Muxer.locateFFmpeg(custom: ffmpegPath) }

    /// Bundled binary (Contents/Resources/ffmpeg) → user setting → Homebrew → PATH.
    public static func locateFFmpeg(custom: String? = nil) -> URL? {
        var candidates: [String] = []
        if let custom, !custom.isEmpty { candidates.append((custom as NSString).expandingTildeInPath) }
        if let bundled = Bundle.main.url(forResource: "ffmpeg", withExtension: nil) { candidates.append(bundled.path) }
        candidates += ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/ffmpeg" }
        }
        return candidates.lazy.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Output extension for a format given the primary input file.
    public static func outputExtension(format: OutputFormat, primaryInput: URL, hasSeparateAudio: Bool) -> String {
        guard format == .original else { return format.rawValue }
        if hasSeparateAudio { return "mkv" }
        let ext = primaryInput.pathExtension.lowercased()
        return ext.isEmpty || ext == "bin" ? "mp4" : ext
    }

    public func process(video: URL?, audio: URL?, format: OutputFormat, output: URL, duration: Double?,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let primary = video ?? audio else { throw MediaEngineError.noMediaFound }
        let singleInput = (video == nil) != (audio == nil)
        // Always run FFmpeg for .mp3 so non-MP3 audio payloads (e.g. AAC/Opus under a .mp3 URL)
        // and extracted video audio get proper LAME MP3 frames + ID3v2.3 + Xing headers.
        let needsWork = format == .mp3 || !(singleInput && (format == .original || primary.pathExtension.lowercased() == format.rawValue))

        guard needsWork else {
            try FileManager.default.moveItem(at: primary, to: output)
            return
        }
        guard let ffmpeg else { throw MediaEngineError.ffmpegMissing }

        var lastError = ""
        for pass in passes(for: format) {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: output)
            let args = arguments(video: video, audio: audio, format: format, output: output, pass: pass)
            let (ok, log) = try await run(ffmpeg, args, duration: duration, progress: progress)
            if ok { return }
            lastError = log
        }
        throw MediaEngineError.ffmpegFailed(String(lastError.suffix(600)))
    }

    enum Pass { case copy, copyVideoEncodeAudio, transcode }

    func passes(for format: OutputFormat) -> [Pass] {
        switch format {
        case .mp3: [.transcode]
        case .m4a: [.copy, .transcode]
        default: [.copy, .copyVideoEncodeAudio, .transcode]
        }
    }

    func arguments(video: URL?, audio: URL?, format: OutputFormat, output: URL, pass: Pass) -> [String] {
        var a = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats"]
        if let video { a += ["-i", video.path] }
        if let audio { a += ["-i", audio.path] }

        if format.isAudioOnly {
            a += ["-map", "0:a:0", "-vn"]
        } else if video != nil && audio != nil {
            a += ["-map", "0:v:0", "-map", "1:a:0"]
        } else {
            a += ["-map", "0:v:0?", "-map", "0:a:0?"]
        }

        switch (format, pass) {
        case (.mp3, _):
            a += ["-c:a", "libmp3lame", "-b:a", "192k", "-ar", "44100", "-ac", "2", "-id3v2_version", "3", "-write_xing", "1", "-f", "mp3"]
        case (.m4a, .copy):
            a += ["-c:a", "copy"]
        case (.m4a, _):
            a += ["-c:a", "aac", "-b:a", "192k"]
        case (_, .copy):
            a += ["-c", "copy"]
        case (.webm, .copyVideoEncodeAudio):
            a += ["-c:v", "copy", "-c:a", "libopus", "-b:a", "160k"]
        case (_, .copyVideoEncodeAudio):
            a += ["-c:v", "copy", "-c:a", "aac", "-b:a", "192k"]
        case (.webm, .transcode):
            a += ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-c:a", "libopus", "-b:a", "160k"]
        case (_, .transcode):
            a += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-c:a", "aac", "-b:a", "192k"]
        }
        if format == .mp4 || format == .mov || format == .m4a { a += ["-movflags", "+faststart"] }
        a.append(output.path)
        return a
    }

    private func run(_ exe: URL, _ args: [String], duration: Double?, progress: @escaping @Sendable (Double) -> Void) async throws -> (Bool, String) {
        let process = Process()
        process.executableURL = exe
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        out.fileHandleForReading.readabilityHandler = { h in
            guard let duration, duration > 0, let s = String(data: h.availableData, encoding: .utf8) else { return }
            for line in s.split(separator: "\n") where line.hasPrefix("out_time_us=") {
                if let us = Double(line.dropFirst("out_time_us=".count)) { progress(min(1, us / 1_000_000 / duration)) }
            }
        }
        let errLog = LogBuffer()
        err.fileHandleForReading.readabilityHandler = { h in errLog.append(h.availableData) }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Bool, String), Error>) in
                process.terminationHandler = { p in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    cont.resume(returning: (p.terminationStatus == 0, errLog.string))
                }
                do { try process.run() } catch { cont.resume(throwing: error) }
            }
        } onCancel: {
            process.terminate()
        }
    }
}

final class LogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); if data.count > 64_000 { data = data.suffix(32_000) }; lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}
