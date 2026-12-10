import Foundation
import AppKit

// MARK: - Torrent Models

struct TorrentItem: Identifiable, Sendable, Equatable {
    var id: Int
    var infoHash: String
    var name: String
    var outputFolder: String
    var state: String          // initializing, live, paused, error
    var progressBytes: Int64
    var totalBytes: Int64
    var uploadedBytes: Int64
    var downloadBps: Double
    var uploadBps: Double
    var downloadSpeedText: String
    var uploadSpeedText: String
    var peersLive: Int
    var peersSeen: Int
    var etaText: String?
    var finished: Bool
    var error: String?

    var fraction: Double {
        guard totalBytes > 0 else { return finished ? 1 : 0 }
        return min(1, Double(progressBytes) / Double(totalBytes))
    }

    var ratio: Double {
        guard progressBytes > 0 else { return 0 }
        return Double(uploadedBytes) / Double(progressBytes)
    }

    var displayState: String {
        if let error, !error.isEmpty { return "Error" }
        if state == "paused" { return "Paused" }
        if finished { return state == "live" ? "Seeding" : "Completed" }
        if state == "initializing" { return "Metadata…" }
        return "Downloading"
    }
}

struct TorrentFileEntry: Identifiable, Sendable, Hashable {
    var id: Int                // 0-based index expected by rqbit's `only_files`
    var name: String
    var length: Int64
}

struct TorrentPreview: Sendable {
    var name: String
    var infoHash: String
    var files: [TorrentFileEntry]
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.length } }
}

enum PendingTorrentSource: Identifiable, Sendable {
    case magnet(String)
    case file(URL)

    var id: String {
        switch self {
        case .magnet(let m): "m:\(m)"
        case .file(let u): "f:\(u.path)"
        }
    }

    var initialTitle: String {
        switch self {
        case .file(let u): return u.deletingPathExtension().lastPathComponent
        case .magnet(let m):
            if let comps = URLComponents(string: m),
               let dn = comps.queryItems?.first(where: { $0.name == "dn" })?.value,
               !dn.isEmpty {
                return dn.replacingOccurrences(of: "+", with: " ")
            }
            return "Magnet Torrent"
        }
    }
}

// MARK: - rqbit REST DTOs

private struct RqbitListResponse: Decodable {
    struct Entry: Decodable {
        var id: Int
        var info_hash: String
        var name: String?
        var output_folder: String?
    }
    var torrents: [Entry]
}

private struct RqbitStatsResponse: Decodable {
    struct Speed: Decodable {
        var mbps: Double?
        var human_readable: String?
    }
    struct DurationVal: Decodable {
        var human_readable: String?
    }
    struct PeerStats: Decodable {
        var live: Int?
        var seen: Int?
    }
    struct LiveStats: Decodable {
        struct Snapshot: Decodable {
            var uploaded_bytes: Int64?
            var peer_stats: PeerStats?
        }
        var snapshot: Snapshot?
        var download_speed: Speed?
        var upload_speed: Speed?
        var time_remaining: DurationVal?
    }
    var state: String?
    var progress_bytes: Int64?
    var total_bytes: Int64?
    var finished: Bool?
    var error: String?
    var live: LiveStats?
}

private struct RqbitInspectResponse: Decodable {
    struct Details: Decodable {
        struct FileItem: Decodable {
            var name: String
            var length: Int64
        }
        var info_hash: String?
        var name: String?
        var files: [FileItem]?
    }
    var details: Details?
}

// MARK: - Observable BitTorrent Manager (backed by bundled `rqbit`)

@MainActor
@Observable
final class TorrentStore {
    var torrents: [TorrentItem] = []
    var isEngineReady = false
    var engineError: String?
    var showingAddTorrent = false
    var prefilledMagnet: String = ""
    var onPresentConfirm: ((PendingTorrentSource) -> Void)?
    var vaultMountPath: String = ""
    var isVaultUnlocked: () -> Bool = { false }

    private let port = 3039
    private var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    private var daemonProcess: Process?
    private var pollTask: Task<Void, Never>?
    private var defaultDownloadFolder: () -> URL

    init(defaultDownloadFolder: @escaping () -> URL) {
        self.defaultDownloadFolder = defaultDownloadFolder
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopDaemon() }
        }
        startDaemonIfNeeded()
        startPolling()
    }

    func isVaultTorrent(_ item: TorrentItem) -> Bool {
        guard !vaultMountPath.isEmpty else { return false }
        return item.outputFolder.hasPrefix(vaultMountPath)
    }

    var publicTorrents: [TorrentItem] {
        torrents.filter { !isVaultTorrent($0) }
    }

    var vaultTorrents: [TorrentItem] {
        torrents.filter { isVaultTorrent($0) }
    }

    var hasActiveVaultTorrents: Bool {
        vaultTorrents.contains { !$0.finished && ($0.state == "live" || $0.state == "initializing") }
    }

    var visibleDownloadBps: Double {
        let list = isVaultUnlocked() ? torrents : publicTorrents
        return list.reduce(0) { $0 + $1.downloadBps }
    }

    var totalDownloadBps: Double { visibleDownloadBps }
    var totalUploadBps: Double {
        let list = isVaultUnlocked() ? torrents : publicTorrents
        return list.reduce(0) { $0 + $1.uploadBps }
    }
    var activeCount: Int {
        let list = isVaultUnlocked() ? torrents : publicTorrents
        return list.filter { $0.state == "live" || $0.state == "initializing" }.count
    }

    func presentConfirmation(for source: PendingTorrentSource) {
        onPresentConfirm?(source)
    }

    // MARK: Daemon Lifecycle

    static func locateRqbit() -> URL? {
        var candidates: [String] = []
        if let bundled = Bundle.main.url(forResource: "rqbit", withExtension: nil) {
            candidates.append(bundled.path)
        }
        candidates.append("/Users/abhishek/Developer/PrismDrop/Vendor/rqbit")
        return candidates.lazy.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func startDaemonIfNeeded() {
        if daemonProcess?.isRunning == true { return }
        guard let exe = Self.locateRqbit() else {
            engineError = "Bundled BitTorrent engine (rqbit) not found."
            return
        }

        let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let persistDir = appSup.appending(path: "PrismDrop/TorrentsState", directoryHint: .isDirectory)
        let outDir = defaultDownloadFolder()
        try? FileManager.default.createDirectory(at: persistDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = exe
        p.arguments = [
            "--http-api-listen-addr", "127.0.0.1:\(port)",
            "server", "start",
            "--persistence-location", persistDir.path,
            outDir.path
        ]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            daemonProcess = p
            engineError = nil
        } catch {
            engineError = "Could not start BitTorrent engine: \(error.localizedDescription)"
        }
    }

    func stopDaemon() {
        pollTask?.cancel()
        if let p = daemonProcess, p.isRunning { p.terminate() }
        daemonProcess = nil
    }

    // MARK: Polling

    private func startPolling() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func refresh() async {
        do {
            let (data, resp) = try await URLSession.shared.data(from: baseURL.appending(path: "torrents"))
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            isEngineReady = true
            let list = try JSONDecoder().decode(RqbitListResponse.self, from: data)
            var updated: [TorrentItem] = []
            for entry in list.torrents {
                let statsURL = baseURL.appending(path: "torrents/\(entry.id)/stats/v1")
                let stats = try? await fetchStats(statsURL)
                // rqbit reports `mbps` in MiB/s (1 MiB = 1,048,576 bytes), NOT Megabits/s!
                let dlMiBps = stats?.live?.download_speed?.mbps ?? 0
                let ulMiBps = stats?.live?.upload_speed?.mbps ?? 0
                let dlBps = dlMiBps * 1_048_576.0
                let ulBps = ulMiBps * 1_048_576.0
                updated.append(TorrentItem(
                    id: entry.id,
                    infoHash: entry.info_hash,
                    name: entry.name?.isEmpty == false ? entry.name! : entry.info_hash,
                    outputFolder: entry.output_folder ?? defaultDownloadFolder().path,
                    state: stats?.state ?? "live",
                    progressBytes: stats?.progress_bytes ?? 0,
                    totalBytes: stats?.total_bytes ?? 0,
                    uploadedBytes: stats?.live?.snapshot?.uploaded_bytes ?? 0,
                    downloadBps: dlBps,
                    uploadBps: ulBps,
                    downloadSpeedText: stats?.live?.download_speed?.human_readable ?? Formatters.speed(dlBps),
                    uploadSpeedText: stats?.live?.upload_speed?.human_readable ?? Formatters.speed(ulBps),
                    peersLive: stats?.live?.snapshot?.peer_stats?.live ?? 0,
                    peersSeen: stats?.live?.snapshot?.peer_stats?.seen ?? 0,
                    etaText: stats?.live?.time_remaining?.human_readable,
                    finished: stats?.finished ?? false,
                    error: stats?.error
                ))
            }
            torrents = updated.reversed()
        } catch {
            // Daemon still booting
        }
    }

    private func fetchStats(_ url: URL) async throws -> RqbitStatsResponse {
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(RqbitStatsResponse.self, from: data)
    }

    // MARK: Inspect (list_only=true — fetches metadata & file list before downloading)

    func inspect(_ source: PendingTorrentSource) async throws -> TorrentPreview {
        startDaemonIfNeeded()
        try await waitUntilReady()
        var comps = URLComponents(url: baseURL.appending(path: "torrents"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "list_only", value: "true")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        switch source {
        case .magnet(let m):
            req.httpBody = Data(m.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        case .file(let url):
            req.httpBody = try Data(contentsOf: url)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(decoding: data, as: UTF8.self)
            throw NSError(domain: "PrismDropTorrent", code: 3, userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "Could not fetch torrent metadata" : msg])
        }
        let decoded = try JSONDecoder().decode(RqbitInspectResponse.self, from: data)
        let details = decoded.details
        let files = (details?.files ?? []).enumerated().map { idx, f in
            TorrentFileEntry(id: idx, name: f.name, length: f.length)
        }
        return TorrentPreview(
            name: details?.name?.isEmpty == false ? details!.name! : source.initialTitle,
            infoHash: details?.info_hash ?? "",
            files: files
        )
    }

    // MARK: Add & Control

    func startDownload(_ source: PendingTorrentSource, outputFolder: URL? = nil, onlyFiles: [Int]? = nil) async throws {
        startDaemonIfNeeded()
        try await waitUntilReady()
        let folder = outputFolder ?? defaultDownloadFolder()
        var items = [
            URLQueryItem(name: "output_folder", value: folder.path),
            URLQueryItem(name: "overwrite", value: "true"),
        ]
        if let onlyFiles, !onlyFiles.isEmpty {
            items.append(URLQueryItem(name: "only_files", value: onlyFiles.map(String.init).joined(separator: ",")))
        }
        var comps = URLComponents(url: baseURL.appending(path: "torrents"), resolvingAgainstBaseURL: false)!
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        switch source {
        case .magnet(let m):
            req.httpBody = Data(m.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        case .file(let url):
            req.httpBody = try Data(contentsOf: url)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(decoding: data, as: UTF8.self)
            throw NSError(domain: "PrismDropTorrent", code: 1, userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "Failed to add torrent" : msg])
        }
        await refresh()
    }

    func addMagnet(_ magnet: String, outputFolder: URL? = nil) async throws {
        try await startDownload(.magnet(magnet), outputFolder: outputFolder)
    }

    func addTorrentFile(_ fileURL: URL, outputFolder: URL? = nil) async throws {
        try await startDownload(.file(fileURL), outputFolder: outputFolder)
    }

    private func waitUntilReady() async throws {
        for _ in 0..<25 {
            if isEngineReady { return }
            await refresh()
            if isEngineReady { return }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    func pause(_ id: Int) async { await post("torrents/\(id)/pause") }
    func start(_ id: Int) async { await post("torrents/\(id)/start") }
    func forget(_ id: Int) async { await post("torrents/\(id)/forget") }
    func deleteWithFiles(_ id: Int) async { await post("torrents/\(id)/delete") }

    private func post(_ path: String) async {
        var req = URLRequest(url: baseURL.appending(path: path))
        req.httpMethod = "POST"
        _ = try? await URLSession.shared.data(for: req)
        await refresh()
    }

    func revealInFinder(_ item: TorrentItem) {
        let dir = URL(fileURLWithPath: item.outputFolder)
        let candidate = dir.appending(path: item.name)
        if FileManager.default.fileExists(atPath: candidate.path) {
            NSWorkspace.shared.activateFileViewerSelecting([candidate])
        } else {
            NSWorkspace.shared.open(dir)
        }
    }

    func copyMagnet(_ item: TorrentItem) {
        let magnet = "magnet:?xt=urn:btih:\(item.infoHash)&dn=\(item.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? item.name)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(magnet, forType: .string)
    }
}
