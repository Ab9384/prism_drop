import Foundation

/// Global token-bucket bandwidth limiter shared by every connection.
public actor BandwidthLimiter {
    public static let shared = BandwidthLimiter()

    private var bytesPerSecond: Int?      // nil = unlimited
    private var tokens: Double = 0
    private var lastRefill = ContinuousClock.now

    public init(bytesPerSecond: Int? = nil) { self.bytesPerSecond = bytesPerSecond }

    public func setLimit(_ bps: Int?) {
        bytesPerSecond = (bps ?? 0) > 0 ? bps : nil
        tokens = 0
        lastRefill = .now
    }

    public var limit: Int? { bytesPerSecond }

    /// Suspends the caller until `count` bytes may be consumed.
    public func consume(_ count: Int) async {
        guard let rate = bytesPerSecond, count > 0 else { return }
        refill(rate)
        tokens -= Double(count)
        if tokens < 0 {
            let wait = -tokens / Double(rate)
            try? await Task.sleep(for: .seconds(min(wait, 5)))
        }
    }

    private func refill(_ rate: Int) {
        let now = ContinuousClock.now
        let elapsed = (now - lastRefill) / .seconds(1)
        lastRefill = now
        tokens = min(Double(rate), tokens + elapsed * Double(rate))   // ≤1s burst
    }
}

/// Snapshot published to the UI ~4×/second.
public struct DownloadProgress: Sendable, Equatable {
    public enum Phase: String, Sendable, Codable { case preparing, downloading, muxing, finalizing }

    public var phase: Phase = .preparing
    public var bytesReceived: Int64 = 0
    public var totalBytes: Int64?
    public var fraction: Double = 0
    public var bytesPerSecond: Double = 0
    public var segmentsDone = 0
    public var segmentsTotal = 0
    public var activeConnections = 0
    /// Coarse completion map (≤ 48 buckets) for the IDM-style segment bar.
    public var chunkMap: [Double] = []

    public init() {}

    public var eta: TimeInterval? {
        guard bytesPerSecond > 1, fraction > 0, fraction < 1 else { return nil }
        if let total = totalBytes, total > 0 { return Double(total - bytesReceived) / bytesPerSecond }
        // Segmented streams: extrapolate from fraction.
        let estTotal = Double(bytesReceived) / fraction
        return (estTotal - Double(bytesReceived)) / bytesPerSecond
    }
}

/// Per-track resumable state persisted between launches.
public struct TrackResumeState: Codable, Sendable, Equatable {
    public var totalBytes: Int64?
    public var pieceSize: Int64?
    public var completed: Set<Int> = []
    public var pieceCount: Int = 0
    public var bytesDone: Int64 = 0
    public var finished = false
    public init() {}
}

public struct ResumeState: Codable, Sendable, Equatable {
    public var workDirectory: URL
    public var tracks: [String: TrackResumeState] = [:]
    public init(workDirectory: URL) { self.workDirectory = workDirectory }
}

/// Aggregates bytes from all tracks/connections and computes a smoothed speed.
actor ProgressAggregator {
    struct Track { var bytes: Int64 = 0; var total: Int64?; var units = 0; var unitsTotal = 0; var map: [Double] = []; var resume = TrackResumeState() }

    private var tracks: [String: Track] = [:]
    private var phase: DownloadProgress.Phase = .preparing
    private var active = 0
    private var lastBytes: Int64 = 0
    private var lastTick = ContinuousClock.now
    private var speed: Double = 0
    private var muxFraction: Double = 0

    func setPhase(_ p: DownloadProgress.Phase) { phase = p }
    func setMuxFraction(_ f: Double) { muxFraction = f }
    func connection(_ delta: Int) { active += delta }

    func configure(track: String, total: Int64?, unitsTotal: Int, resume: TrackResumeState) {
        var t = tracks[track] ?? Track()
        t.total = total; t.unitsTotal = unitsTotal; t.resume = resume
        t.bytes = resume.bytesDone; t.units = resume.completed.count
        t.map = Array(repeating: 0, count: min(48, max(unitsTotal, 1)))
        for u in resume.completed { mark(&t, unit: u) }
        tracks[track] = t
    }

    func add(track: String, bytes: Int) { tracks[track, default: Track()].bytes += Int64(bytes) }

    func complete(track: String, unit: Int, bytes: Int64? = nil) {
        guard var t = tracks[track] else { return }
        if t.resume.completed.insert(unit).inserted { t.units += 1; mark(&t, unit: unit) }
        t.resume.bytesDone = t.bytes
        tracks[track] = t
    }

    func finish(track: String) {
        guard var t = tracks[track] else { return }
        t.resume.finished = true
        t.resume.bytesDone = t.bytes
        tracks[track] = t
    }

    func resumeState(_ track: String) -> TrackResumeState? { tracks[track]?.resume }
    func allResume() -> [String: TrackResumeState] { tracks.mapValues(\.resume) }

    private func mark(_ t: inout Track, unit: Int) {
        guard !t.map.isEmpty, t.unitsTotal > 0 else { return }
        let bucket = min(t.map.count - 1, unit * t.map.count / t.unitsTotal)
        let perBucket = Double(t.unitsTotal) / Double(t.map.count)
        t.map[bucket] = min(1, t.map[bucket] + 1 / max(perBucket, 1))
    }

    func snapshot() -> DownloadProgress {
        let now = ContinuousClock.now
        let bytes = tracks.values.reduce(0) { $0 + $1.bytes }
        let dt = (now - lastTick) / .seconds(1)
        if dt >= 0.2 {
            let instant = Double(bytes - lastBytes) / dt
            speed = speed == 0 ? instant : speed * 0.7 + instant * 0.3
            lastBytes = bytes; lastTick = now
        }
        var p = DownloadProgress()
        p.phase = phase
        p.bytesReceived = bytes
        let totals = tracks.values.map(\.total)
        p.totalBytes = totals.allSatisfy({ $0 != nil }) && !totals.isEmpty ? totals.reduce(0) { $0 + ($1 ?? 0) } : nil
        p.segmentsDone = tracks.values.reduce(0) { $0 + $1.units }
        p.segmentsTotal = tracks.values.reduce(0) { $0 + $1.unitsTotal }
        p.activeConnections = active
        p.bytesPerSecond = max(0, speed)
        p.chunkMap = tracks.sorted { $0.key < $1.key }.first?.value.map ?? []
        switch phase {
        case .preparing: p.fraction = 0
        case .downloading:
            if let total = p.totalBytes, total > 0 { p.fraction = min(1, Double(bytes) / Double(total)) }
            else if p.segmentsTotal > 0 { p.fraction = Double(p.segmentsDone) / Double(p.segmentsTotal) }
        case .muxing: p.fraction = 1; p.bytesPerSecond = 0
        case .finalizing: p.fraction = 1; p.bytesPerSecond = 0
        }
        _ = muxFraction
        return p
    }
}
