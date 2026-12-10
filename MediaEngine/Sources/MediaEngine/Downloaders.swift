import Foundation

// MARK: - Streaming fetch (per-task delegate → AsyncThrowingStream)

/// Streams a single HTTP response body chunk-by-chunk so we can write to disk,
/// report progress and apply throttling without buffering whole pieces.
final class StreamingFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let requireRange: Bool
    private let url: URL

    private init(continuation: AsyncThrowingStream<Data, Error>.Continuation, requireRange: Bool, url: URL) {
        self.continuation = continuation; self.requireRange = requireRange; self.url = url
    }

    static func start(_ request: URLRequest, session: URLSession, requireRange: Bool) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let fetch = StreamingFetch(continuation: continuation, requireRange: requireRange, url: request.url!)
            let task = session.dataTask(with: request)
            task.delegate = fetch
            continuation.onTermination = { _ in task.cancel() }
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.allow); return }
        do {
            try HTTPClient.validate(http, url: url)
            if requireRange && http.statusCode != 206 { throw RangeNotHonoured() }
            completionHandler(.allow)
        } catch {
            continuation.finish(throwing: error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, (error as? URLError)?.code == .cancelled { continuation.finish(throwing: CancellationError()) }
        else { continuation.finish(throwing: error) }
    }
}

struct RangeNotHonoured: Error {}

/// Thread-safe positional writes (pwrite) so many connections can fill one file.
struct PositionalFile: Sendable {
    let fd: Int32

    init(url: URL, size: Int64?) throws {
        fd = open(url.path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        if let size { ftruncate(fd, off_t(size)) }
    }

    func write(_ data: Data, at offset: Int64) throws {
        try data.withUnsafeBytes { raw in
            var written = 0
            while written < raw.count {
                let n = pwrite(fd, raw.baseAddress! + written, raw.count - written, off_t(offset) + off_t(written))
                guard n > 0 else { throw CocoaError(.fileWriteOutOfSpace) }
                written += n
            }
        }
    }

    func close() { _ = Darwin.close(fd) }
}

/// Hands out piece indices to worker connections (dynamic segmentation à la IDM:
/// fast connections simply take more pieces).
actor WorkQueue {
    private var pending: [Int]
    init(_ items: [Int]) { pending = items.reversed() }
    func next() -> Int? { pending.popLast() }
}

typealias CheckpointHandler = @Sendable () async -> Void

// MARK: - Progressive multi-connection downloader

struct ProgressiveDownloader: Sendable {
    let client: HTTPClient
    let limiter: BandwidthLimiter

    func download(url: URL, context: RequestContext, to file: URL, connections: Int, track: String,
                  aggregator: ProgressAggregator, resume: TrackResumeState?, checkpoint: @escaping CheckpointHandler) async throws {
        // Probe size + range support with a 1-byte request.
        let probe = try await client.data(url, context: context, range: 0...0).1
        let total = probe.totalResourceLength
        guard let total, total > 0, probe.statusCode == 206 else {
            try await singleStream(url: url, context: context, to: file, track: track, total: total, aggregator: aggregator)
            return
        }

        var state = resume ?? TrackResumeState()
        if state.totalBytes != total || !FileManager.default.fileExists(atPath: file.path) {
            state = TrackResumeState()   // size changed or temp file gone → restart cleanly
            try? FileManager.default.removeItem(at: file)
        }
        let pieceSize = state.pieceSize ?? Self.pieceSize(total: total, connections: connections)
        let pieceCount = Int((total + pieceSize - 1) / pieceSize)
        state.totalBytes = total; state.pieceSize = pieceSize; state.pieceCount = pieceCount
        state.bytesDone = state.completed.reduce(Int64(0)) { acc, i in
            acc + (min(total, Int64(i + 1) * pieceSize) - Int64(i) * pieceSize)
        }

        await aggregator.configure(track: track, total: total, unitsTotal: pieceCount, resume: state)
        let out = try PositionalFile(url: file, size: total)
        defer { out.close() }

        let queue = WorkQueue((0..<pieceCount).filter { !state.completed.contains($0) })
        let workerCount = max(1, min(connections, 32, pieceCount))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    // Dedicated URLSession per worker -> dedicated TCP socket (avoids HTTP/2 single-socket throttling)
                    let workerSession = client.makeWorkerSession()
                    defer { workerSession.invalidateAndCancel() }
                    await aggregator.connection(1)
                    defer { Task { await aggregator.connection(-1) } }
                    while let piece = await queue.next() {
                        try Task.checkCancellation()
                        let start = Int64(piece) * pieceSize
                        let end = min(total, start + pieceSize) - 1
                        try await fetchPiece(url: url, context: context, range: start...end, out: out,
                                             session: workerSession, track: track, aggregator: aggregator)
                        await aggregator.complete(track: track, unit: piece)
                        await checkpoint()
                    }
                }
            }
            try await group.waitForAll()
        }
        await aggregator.finish(track: track)
    }

    private func fetchPiece(url: URL, context: RequestContext, range: ClosedRange<Int64>, out: PositionalFile,
                            session: URLSession, track: String, aggregator: ProgressAggregator) async throws {
        var attempt = 0
        while true {
            var offset = range.lowerBound
            var pendingReport = 0
            do {
                let req = client.request(url, context: context, range: range)
                for try await chunk in StreamingFetch.start(req, session: session, requireRange: true) {
                    let usable = chunk.prefix(Int(range.upperBound - offset + 1))
                    if !usable.isEmpty {
                        try out.write(Data(usable), at: offset)
                        offset += Int64(usable.count)
                        pendingReport += usable.count
                        // Batch actor updates every ~256 KB to avoid per-packet actor overhead
                        if pendingReport >= 262_144 {
                            await aggregator.add(track: track, bytes: pendingReport)
                            await limiter.consume(pendingReport)
                            pendingReport = 0
                        }
                    }
                }
                if pendingReport > 0 {
                    await aggregator.add(track: track, bytes: pendingReport)
                    await limiter.consume(pendingReport)
                    pendingReport = 0
                }
                guard offset > range.upperBound else { throw URLError(.networkConnectionLost) }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let e as MediaEngineError {
                throw e   // 403/expired etc. — retrying won't help
            } catch {
                let reported = Int(offset - range.lowerBound) - pendingReport
                if reported > 0 { await aggregator.add(track: track, bytes: -reported) }
                attempt += 1
                if attempt > 5 { throw error }
                try await Task.sleep(for: .milliseconds(500 * attempt))
            }
        }
    }

    /// Servers without range support: one sequential connection, no resume.
    private func singleStream(url: URL, context: RequestContext, to file: URL, track: String, total: Int64?,
                              aggregator: ProgressAggregator) async throws {
        try? FileManager.default.removeItem(at: file)
        await aggregator.configure(track: track, total: total, unitsTotal: 1, resume: TrackResumeState())
        await aggregator.connection(1)
        defer { Task { await aggregator.connection(-1) } }
        let out = try PositionalFile(url: file, size: nil)
        defer { out.close() }
        var offset: Int64 = 0
        for try await chunk in StreamingFetch.start(client.request(url, context: context), session: client.session, requireRange: false) {
            try out.write(chunk, at: offset)
            offset += Int64(chunk.count)
            await aggregator.add(track: track, bytes: chunk.count)
            await limiter.consume(chunk.count)
        }
        await aggregator.complete(track: track, unit: 0)
        await aggregator.finish(track: track)
    }

    static func pieceSize(total: Int64, connections: Int) -> Int64 {
        let target = total / Int64(max(1, connections) * 6)
        return min(4 << 20, max(512 << 10, target))
    }
}

// MARK: - Segment-list downloader (HLS / DASH)

actor KeyCache {
    private var keys: [URL: Data] = [:]
    func key(for url: URL, context: RequestContext, client: HTTPClient) async throws -> Data {
        if let k = keys[url] { return k }
        let (data, _) = try await client.data(url, context: context)
        guard data.count == 16 else { throw MediaEngineError.unsupportedEncryption("key at \(url.host() ?? "") is \(data.count) bytes, expected 16") }
        keys[url] = data
        return data
    }
}

struct SegmentDownloader: Sendable {
    let client: HTTPClient
    let limiter: BandwidthLimiter

    func download(plan: SegmentPlan, context: RequestContext, workDir: URL, track: String, output: URL,
                  connections: Int, aggregator: ProgressAggregator, resume: TrackResumeState?,
                  checkpoint: @escaping CheckpointHandler) async throws {
        guard !plan.segments.isEmpty else { throw plan.isLive ? MediaEngineError.liveStreamUnsupported : MediaEngineError.noMediaFound }
        let segDir = workDir.appending(path: "\(track)-segments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: segDir, withIntermediateDirectories: true)

        var state = resume ?? TrackResumeState()
        if state.pieceCount != plan.segments.count { state = TrackResumeState() }
        state.pieceCount = plan.segments.count
        // Drop "completed" entries whose files vanished.
        state.completed = state.completed.filter { FileManager.default.fileExists(atPath: segFile(segDir, $0).path) }
        state.bytesDone = state.completed.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: segFile(segDir, $1).path)[.size] as? Int64) ?? 0) }
        await aggregator.configure(track: track, total: nil, unitsTotal: plan.segments.count, resume: state)

        let keys = KeyCache()
        let initFile = segDir.appending(path: "init.mp4")
        if let initSeg = plan.initSegment, !FileManager.default.fileExists(atPath: initFile.path) {
            let data = try await fetch(initSeg, context: context, keys: keys)
            try data.write(to: initFile, options: .atomic)
        }

        let queue = WorkQueue(plan.segments.indices.filter { !state.completed.contains($0) })
        let workerCount = max(1, min(connections, 24, plan.segments.count))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    let workerSession = client.makeWorkerSession()
                    defer { workerSession.invalidateAndCancel() }
                    await aggregator.connection(1)
                    defer { Task { await aggregator.connection(-1) } }
                    while let idx = await queue.next() {
                        try Task.checkCancellation()
                        let data = try await fetch(plan.segments[idx], context: context, keys: keys, session: workerSession)
                        try data.write(to: segFile(segDir, idx), options: .atomic)
                        await aggregator.add(track: track, bytes: data.count)
                        await aggregator.complete(track: track, unit: idx)
                        await limiter.consume(data.count)
                        await checkpoint()
                    }
                }
            }
            try await group.waitForAll()
        }

        // Concatenate init + segments in order (valid for MPEG-TS, fMP4 and WebM clusters).
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        if plan.initSegment != nil { try handle.write(contentsOf: Data(contentsOf: initFile)) }
        for idx in plan.segments.indices {
            try Task.checkCancellation()
            try handle.write(contentsOf: Data(contentsOf: segFile(segDir, idx), options: .mappedIfSafe))
        }
        await aggregator.finish(track: track)
    }

    private func segFile(_ dir: URL, _ idx: Int) -> URL { dir.appending(path: String(format: "%06d.seg", idx)) }

    private func fetch(_ seg: MediaSegment, context: RequestContext, keys: KeyCache, session: URLSession? = nil) async throws -> Data {
        let raw: Data
        if let session {
            var attempt = 0
            while true {
                try Task.checkCancellation()
                do {
                    let req = client.request(seg.url, context: context, range: seg.byteRange)
                    let (data, resp) = try await session.data(for: req)
                    guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    try HTTPClient.validate(http, url: seg.url)
                    raw = data
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch let e as MediaEngineError {
                    if case .httpStatus(let code, _) = e, ((500...599).contains(code) || code == 429), attempt < 5 {
                        attempt += 1
                        try await Task.sleep(for: .milliseconds(400 * attempt))
                        continue
                    }
                    throw e
                } catch {
                    attempt += 1
                    if attempt > 5 { throw error }
                    try await Task.sleep(for: .milliseconds(400 * attempt))
                }
            }
        } else {
            raw = try await client.data(seg.url, context: context, range: seg.byteRange, retries: 5).0
        }
        guard let key = seg.key else { return raw }
        guard key.method == "AES-128", let keyURL = key.uri else { throw MediaEngineError.unsupportedEncryption(key.method) }
        let keyData = try await keys.key(for: keyURL, context: context, client: client)
        return try AES128.decrypt(raw, key: keyData, iv: key.iv ?? AES128.ivFromSequence(seg.sequence))
    }
}

// MARK: - HLS resolution at download time

enum HLSResolver {
    /// Re-fetches the media playlist (tokens in segment URLs may rotate between runs).
    static func plan(for url: URL, context: RequestContext, client: HTTPClient) async throws -> SegmentPlan {
        let (text, resp) = try await client.text(url, context: context)
        switch try HLSParser.parse(text, baseURL: resp.url ?? url, queryTemplates: context.queryTemplates) {
        case .media(let media):
            if !media.drm.isEmpty { throw MediaEngineError.drmProtected(media.drm) }
            return media.plan
        case .master(let master):
            if !master.drm.isEmpty { throw MediaEngineError.drmProtected(master.drm) }
            guard let best = master.variants.max(by: { ($0.bandwidth ?? 0) < ($1.bandwidth ?? 0) }) else {
                throw MediaEngineError.invalidManifest("master playlist without variants")
            }
            return try await plan(for: best.uri, context: context, client: client)
        }
    }
}
