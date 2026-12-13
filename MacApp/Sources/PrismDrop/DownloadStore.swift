import Foundation
import AppKit
import MediaEngine

// MARK: - Download Library Model

enum DownloadStatus: String, Codable, Sendable {
    case queued, downloading, paused, completed, failed
}

enum DownloadSort: String, CaseIterable, Identifiable {
    case newest = "Newest First"
    case oldest = "Oldest First"
    case nameAsc = "Name (A → Z)"
    case nameDesc = "Name (Z → A)"
    case sizeDesc = "Largest First"
    case status = "Status"

    var id: String { rawValue }
}

enum SidebarFilter: String, CaseIterable, Identifiable {
    case all = "All Downloads"
    case active = "Downloading"
    case completed = "Completed"
    case queued = "Queued"
    case video = "Videos"
    case audio = "Audio"
    case files = "Files"
    case torrents = "Torrents"
    case vault = "Vault"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .all: "tray.full"
        case .active: "arrow.down.circle"
        case .completed: "checkmark.circle"
        case .queued: "clock"
        case .video: "film"
        case .audio: "waveform"
        case .files: "doc.zipper"
        case .torrents: "arrow.triangle.2.circlepath.circle"
        case .vault: "lock.shield.fill"
        }
    }
}

struct DownloadItem: Identifiable, Codable, Sendable {
    var id: UUID
    var request: DownloadRequest
    var status: DownloadStatus
    var createdAt: Date
    var completedAt: Date?
    var outputURL: URL?
    var errorMessage: String?
    var resumeState: ResumeState?
    var lastBytesReceived: Int64 = 0
    var lastTotalBytes: Int64?
    var lastFraction: Double = 0
    var isIncognito: Bool = false

    init(id: UUID, request: DownloadRequest, status: DownloadStatus, createdAt: Date,
         completedAt: Date? = nil, outputURL: URL? = nil, errorMessage: String? = nil,
         resumeState: ResumeState? = nil, isIncognito: Bool = false) {
        self.id = id; self.request = request; self.status = status; self.createdAt = createdAt
        self.completedAt = completedAt; self.outputURL = outputURL; self.errorMessage = errorMessage
        self.resumeState = resumeState; self.isIncognito = isIncognito
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        request = try c.decode(DownloadRequest.self, forKey: .request)
        status = try c.decode(DownloadStatus.self, forKey: .status)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        outputURL = try c.decodeIfPresent(URL.self, forKey: .outputURL)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        resumeState = try c.decodeIfPresent(ResumeState.self, forKey: .resumeState)
        lastBytesReceived = try c.decodeIfPresent(Int64.self, forKey: .lastBytesReceived) ?? 0
        lastTotalBytes = try c.decodeIfPresent(Int64.self, forKey: .lastTotalBytes)
        lastFraction = try c.decodeIfPresent(Double.self, forKey: .lastFraction) ?? 0
        isIncognito = try c.decodeIfPresent(Bool.self, forKey: .isIncognito) ?? false
    }

    var category: FileCategory { request.resolvedCategory }
    var isAudioOnly: Bool { category == .audio }
    var isGeneralFile: Bool { category != .video && category != .audio }

    var qualityBadge: String {
        if isGeneralFile {
            let ext = (request.fileExtension ?? outputURL?.pathExtension ?? request.stream.url.pathExtension).uppercased()
            return ext.isEmpty ? "FILE" : ext
        }
        if request.format.isAudioOnly { return request.format.displayName }
        let q = request.video?.qualityLabel ?? "Original"
        if request.format == .original, let ext = request.fileExtension, !ext.isEmpty {
            return "\(q) · \(ext.uppercased())"
        }
        return "\(q) · \(request.format.displayName)"
    }
}

// MARK: - Central Observable Store

@MainActor
@Observable
final class DownloadStore {
    var items: [DownloadItem] = []
    var liveProgress: [UUID: DownloadProgress] = [:]
    var speedHistory: [Double] = Array(repeating: 0, count: 32)
    var detectedStreams: [DetectedStream] = []

    // UI presentation state
    var selectedFilter: SidebarFilter = .all
    var sortOrder: DownloadSort = .newest
    var searchText: String = ""
    var pendingPickerStream: DetectedStream? {
        didSet {
            if let stream = pendingPickerStream {
                onPresentPicker?(stream)
            }
        }
    }
    var onPresentPicker: ((DetectedStream) -> Void)?
    var onMagnetGrab: ((String) -> Void)?
    var extraSpeedBps: (() -> Double)?
    var showingURLInspector = false
    var hudVisible = false

    // User preferences
    var defaultDirectory: URL {
        didSet { savePrefs() }
    }
    var organizeByExtension: Bool {
        didSet { savePrefs() }
    }
    var torrentDirectory: URL {
        didSet { savePrefs() }
    }
    var incognitoEnabled: Bool {
        didSet { savePrefs() }
    }
    var onIncognitoActivityChanged: (() -> Void)?
    var isVaultUnlocked: () -> Bool = { false }
    var maxConcurrent: Int {
        didSet { savePrefs(); scheduleQueue() }
    }
    var defaultConnections: Int {
        didSet { savePrefs() }
    }
    /// 0 = unlimited; otherwise bytes/sec
    var bandwidthLimitBytesPerSec: Int {
        didSet {
            savePrefs()
            let limit = bandwidthLimitBytesPerSec
            Task { await BandwidthLimiter.shared.setLimit(limit > 0 ? limit : nil) }
        }
    }
    var customFFmpegPath: String {
        didSet { savePrefs() }
    }

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var lastProgressUIUpdate: [UUID: CFAbsoluteTime] = [:]
    private var ipcServer: IPCServer?
    private var speedTimer: Task<Void, Never>?

    init() {
        let ud = UserDefaults.standard
        let fallbackDownloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL.homeDirectory.appending(path: "Downloads")
        if let savedDir = ud.string(forKey: "defaultDirectory") {
            defaultDirectory = URL(fileURLWithPath: savedDir)
        } else {
            defaultDirectory = fallbackDownloads
        }
        organizeByExtension = ud.object(forKey: "organizeByExtension") as? Bool ?? true
        if let savedTorrentDir = ud.string(forKey: "torrentDirectory") {
            torrentDirectory = URL(fileURLWithPath: savedTorrentDir)
        } else {
            torrentDirectory = fallbackDownloads.appending(path: "Torrents", directoryHint: .isDirectory)
        }
        incognitoEnabled = ud.object(forKey: "incognitoEnabled") as? Bool ?? false
        maxConcurrent = ud.object(forKey: "maxConcurrent") as? Int ?? 3
        defaultConnections = ud.object(forKey: "defaultConnections") as? Int ?? 16
        bandwidthLimitBytesPerSec = ud.object(forKey: "bandwidthLimitBytesPerSec") as? Int ?? 0
        customFFmpegPath = ud.string(forKey: "customFFmpegPath") ?? ""

        loadLibrary()
        let limit = bandwidthLimitBytesPerSec
        Task { await BandwidthLimiter.shared.setLimit(limit > 0 ? limit : nil) }

        startIPC()
        startSpeedSampler()
    }

    // MARK: Derived state

    var filteredItems: [DownloadItem] {
        let unlocked = isVaultUnlocked()
        let matched = items.filter { item in
            // Never expose vault/incognito items unless the Vault is unlocked AND the Vault tab is active
            if item.isIncognito && (!unlocked || selectedFilter != .vault) { return false }
            let matchesFilter: Bool = switch selectedFilter {
            case .all: true
            case .active: item.status == .downloading
            case .completed: item.status == .completed
            case .queued: item.status == .queued || item.status == .paused
            case .video: item.category == .video
            case .audio: item.category == .audio
            case .files: item.isGeneralFile
            case .torrents: false
            case .vault: item.isIncognito
            }
            guard matchesFilter else { return false }
            guard !searchText.isEmpty else { return true }
            return item.request.title.localizedCaseInsensitiveContains(searchText)
                || item.request.stream.displayHost.localizedCaseInsensitiveContains(searchText)
                || item.request.format.displayName.localizedCaseInsensitiveContains(searchText)
        }
        return sort(matched)
    }

    var hasActiveIncognitoDownloads: Bool {
        items.contains { $0.isIncognito && ($0.status == .downloading || $0.status == .queued) }
    }

    func sort(_ list: [DownloadItem]) -> [DownloadItem] {
        switch sortOrder {
        case .newest: return list.sorted { $0.createdAt > $1.createdAt }
        case .oldest: return list.sorted { $0.createdAt < $1.createdAt }
        case .nameAsc: return list.sorted { $0.request.title.localizedCaseInsensitiveCompare($1.request.title) == .orderedAscending }
        case .nameDesc: return list.sorted { $0.request.title.localizedCaseInsensitiveCompare($1.request.title) == .orderedDescending }
        case .sizeDesc: return list.sorted { effectiveSize($0) > effectiveSize($1) }
        case .status:
            let rank: [DownloadStatus: Int] = [.downloading: 0, .queued: 1, .paused: 2, .failed: 3, .completed: 4]
            return list.sorted { (rank[$0.status] ?? 9, $0.createdAt) < (rank[$1.status] ?? 9, $1.createdAt) }
        }
    }

    func effectiveSize(_ item: DownloadItem) -> Int64 {
        if let url = item.outputURL,
           let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) {
            return sz
        }
        return item.lastTotalBytes ?? item.lastBytesReceived
    }

    var totalBytesPerSecond: Double {
        let unlocked = isVaultUnlocked()
        let httpSpeed = activeTasks.keys.reduce(0.0) { acc, id in
            if !unlocked, let item = items.first(where: { $0.id == id }), item.isIncognito {
                return acc
            }
            return acc + (liveProgress[id]?.bytesPerSecond ?? 0)
        }
        return httpSpeed + (extraSpeedBps?() ?? 0)
    }

    var activeCount: Int {
        let unlocked = isVaultUnlocked()
        return items.filter { $0.status == .downloading && (unlocked || !$0.isIncognito) }.count
    }

    func count(for filter: SidebarFilter) -> Int {
        let publicItems = items.filter { !$0.isIncognito }
        switch filter {
        case .all: return publicItems.count
        case .active: return publicItems.filter { $0.status == .downloading }.count
        case .completed: return publicItems.filter { $0.status == .completed }.count
        case .queued: return publicItems.filter { $0.status == .queued || $0.status == .paused }.count
        case .video: return publicItems.filter { $0.category == .video }.count
        case .audio: return publicItems.filter { $0.category == .audio }.count
        case .files: return publicItems.filter(\.isGeneralFile).count
        case .torrents: return 0
        case .vault: return isVaultUnlocked() ? items.filter(\.isIncognito).count : 0
        }
    }

    // MARK: IPC & Browser Ingestion

    private func startIPC() {
        let server = IPCServer { [weak self] message in
            Task { @MainActor [weak self] in
                self?.handleBrowserMessage(message)
            }
        }
        server.start()
        ipcServer = server
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.ipcServer?.stop() }
        }
    }

    func handleOpenURL(_ url: URL) {
        if let msg = IPCServer.decodeURLScheme(url) {
            handleBrowserMessage(msg)
        }
    }

    func handleBrowserMessage(_ msg: BrowserMessage) {
        if msg.type == "magnet", let magnet = msg.preferredUrl, !magnet.isEmpty {
            onMagnetGrab?(magnet)
            return
        }

        let incoming = msg.toDetectedStreams()
        for stream in incoming {
            detectedStreams.removeAll { $0.url == stream.url }
            detectedStreams.insert(stream, at: 0)
        }
        if detectedStreams.count > 40 {
            detectedStreams = Array(detectedStreams.prefix(40))
        }

        if msg.type == "grab", let primary = incoming.first {
            NSApp.activate(ignoringOtherApps: true)
            pendingPickerStream = primary
        }
    }

    // MARK: Enqueue & Control

    func enqueue(_ request: DownloadRequest, isIncognito: Bool = false) {
        let item = DownloadItem(id: UUID(), request: request, status: .queued, createdAt: .now, isIncognito: isIncognito)
        items.insert(item, at: 0)
        if isIncognito {
            detectedStreams.removeAll { $0.url == request.stream.url }
        }
        saveLibrary()
        scheduleQueue()
    }

    @discardableResult
    func moveItemsToVault(_ ids: Set<UUID>, vault: VaultManager) -> (movedFiles: Int, movedRecords: Int, failed: Int) {
        guard vault.isUnlocked else { return (0, 0, 0) }
        var movedFiles = 0
        var movedRecords = 0
        var failed = 0
        for idx in items.indices where ids.contains(items[idx].id) {
            guard !items[idx].isIncognito else { continue }
            let streamURL = items[idx].request.stream.url
            if let url = items[idx].outputURL, FileManager.default.fileExists(atPath: url.path) {
                do {
                    let newURL = try vault.moveFileToVault(url, organizeByExtension: organizeByExtension)
                    items[idx].outputURL = newURL
                    items[idx].request.destinationDirectory = newURL.deletingLastPathComponent()
                    items[idx].isIncognito = true
                    detectedStreams.removeAll { $0.url == streamURL }
                    movedFiles += 1
                } catch {
                    failed += 1
                }
            } else {
                // Entry has no local file on disk (e.g. failed or already moved/deleted) —
                // still move the record into the Vault so it disappears from public views.
                items[idx].isIncognito = true
                detectedStreams.removeAll { $0.url == streamURL }
                movedRecords += 1
            }
        }
        if movedFiles > 0 || movedRecords > 0 { saveLibrary() }
        return (movedFiles, movedRecords, failed)
    }

    /// Scans the unlocked Vault volume and registers any files on disk (e.g. from Import Files… or Finder)
    /// that aren't already tracked in `items`.
    func syncVaultDiskFiles(vault: VaultManager) {
        guard vault.isUnlocked else { return }
        let fm = FileManager.default
        let mount = vault.mountURL
        let torrentsPath = vault.torrentsMountURL.path
        guard let enumerator = fm.enumerator(
            at: mount,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let knownPaths = Set(items.compactMap { $0.outputURL?.standardizedFileURL.path })
        var added = 0

        for case let fileURL as URL in enumerator {
            if fileURL.path.hasPrefix(torrentsPath) { continue }
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey]),
                  vals.isRegularFile == true else { continue }
            let stdPath = fileURL.standardizedFileURL.path
            guard !knownPaths.contains(stdPath) else { continue }

            let ext = fileURL.pathExtension.lowercased()
            let title = fileURL.deletingPathExtension().lastPathComponent
            let size = Int64(vals.fileSize ?? 0)
            let created = vals.creationDate ?? .now
            let stream = DetectedStream(url: fileURL, pageTitle: title, kind: .progressive, source: "vault")
            let req = DownloadRequest(
                stream: stream,
                title: title,
                video: nil,
                audio: nil,
                format: .original,
                destinationDirectory: fileURL.deletingLastPathComponent(),
                fileExtension: ext.isEmpty ? nil : ext
            )
            var item = DownloadItem(
                id: UUID(),
                request: req,
                status: .completed,
                createdAt: created,
                completedAt: created,
                outputURL: fileURL,
                isIncognito: true
            )
            item.lastBytesReceived = size
            item.lastTotalBytes = size
            item.lastFraction = 1
            items.insert(item, at: 0)
            added += 1
        }
        if added > 0 { saveLibrary() }
    }

    func pause(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        lastProgressUIUpdate.removeValue(forKey: id)
        if let idx = items.firstIndex(where: { $0.id == id }), items[idx].status == .downloading || items[idx].status == .queued {
            if let p = liveProgress[id] {
                items[idx].lastBytesReceived = p.bytesReceived
                items[idx].lastTotalBytes = p.totalBytes
                items[idx].lastFraction = p.fraction
            }
            items[idx].status = .paused
            saveLibrary()
        }
        scheduleQueue()
    }

    func pauseAll() {
        for id in Array(activeTasks.keys) { pause(id) }
        for idx in items.indices where items[idx].status == .queued { items[idx].status = .paused }
        saveLibrary()
    }

    func resume(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .queued
        items[idx].errorMessage = nil
        saveLibrary()
        scheduleQueue()
    }

    func retry(_ id: UUID) {
        resume(id)
    }

    func remove(_ id: UUID, deleteFile: Bool = false) {
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        if let item = items.first(where: { $0.id == id }) {
            if let work = item.resumeState?.workDirectory {
                try? FileManager.default.removeItem(at: work)
            }
            if deleteFile, let outputURL = item.outputURL, FileManager.default.fileExists(atPath: outputURL.path) {
                try? FileManager.default.trashItem(at: outputURL, resultingItemURL: nil)
            }
        }
        items.removeAll { $0.id == id }
        liveProgress.removeValue(forKey: id)
        saveLibrary()
        scheduleQueue()
    }

    func revealInFinder(_ item: DownloadItem) {
        if let url = item.outputURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(item.request.destinationDirectory)
        }
    }

    func copyURL(_ item: DownloadItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.request.stream.url.absoluteString, forType: .string)
    }

    private func scheduleQueue() {
        while activeTasks.count < max(1, maxConcurrent),
              let nextIdx = items.lastIndex(where: { $0.status == .queued }) {
            let item = items[nextIdx]
            items[nextIdx].status = .downloading
            items[nextIdx].errorMessage = nil
            startTask(for: item)
        }
        saveLibrary()
    }

    private func startTask(for item: DownloadItem) {
        let id = item.id
        let request = item.request
        let resume = item.resumeState
        let ffmpegPath = customFFmpegPath.isEmpty ? nil : customFFmpegPath

        activeTasks[id] = Task { [weak self] in
            let runner = DownloadRunner(ffmpegPath: ffmpegPath)
            do {
                let outputURL = try await runner.run(
                    request,
                    jobID: id,
                    resume: resume,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            guard let idx = self.items.firstIndex(where: { $0.id == id }),
                                  self.items[idx].status == .downloading else { return }
                            let now = CFAbsoluteTimeGetCurrent()
                            let prevPhase = self.liveProgress[id]?.phase
                            let lastTick = self.lastProgressUIUpdate[id] ?? 0
                            // Throttle UI progress updates to ~10 Hz (always flush phase changes immediately)
                            // and NEVER mutate `self.items` on every tick (prevents thrashing LazyVStack/sorting).
                            guard prevPhase != progress.phase || (now - lastTick) >= 0.1 else { return }
                            self.lastProgressUIUpdate[id] = now
                            self.liveProgress[id] = progress
                        }
                    },
                    onCheckpoint: { [weak self] state in
                        Task { @MainActor [weak self] in
                            guard let self, let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
                            self.items[idx].resumeState = state
                            self.saveLibrary()
                        }
                    }
                )
                self?.finish(id: id, outputURL: outputURL)
            } catch is CancellationError {
                // Paused or removed by user
            } catch {
                self?.fail(id: id, message: error.localizedDescription)
            }
        }
    }

    private func finish(id: UUID, outputURL: URL) {
        activeTasks[id] = nil
        lastProgressUIUpdate.removeValue(forKey: id)
        if let idx = items.firstIndex(where: { $0.id == id }) {
            if let p = liveProgress[id] {
                items[idx].lastBytesReceived = p.totalBytes ?? p.bytesReceived
                items[idx].lastTotalBytes = p.totalBytes
            }
            items[idx].status = .completed
            items[idx].outputURL = outputURL
            items[idx].completedAt = .now
            items[idx].lastFraction = 1
            items[idx].resumeState = nil
        }
        liveProgress.removeValue(forKey: id)
        saveLibrary()
        scheduleQueue()
        onIncognitoActivityChanged?()
    }

    private func fail(id: UUID, message: String) {
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        lastProgressUIUpdate.removeValue(forKey: id)
        if let idx = items.firstIndex(where: { $0.id == id }) {
            if let p = liveProgress[id] {
                items[idx].lastBytesReceived = p.bytesReceived
                items[idx].lastTotalBytes = p.totalBytes
                items[idx].lastFraction = p.fraction
            }
            items[idx].status = .failed
            items[idx].errorMessage = message
        }
        liveProgress.removeValue(forKey: id)
        saveLibrary()
        scheduleQueue()
        onIncognitoActivityChanged?()
    }

    private func startSpeedSampler() {
        speedTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { break }
                let bps = self.totalBytesPerSecond
                self.speedHistory.removeFirst()
                self.speedHistory.append(bps)
            }
        }
    }

    // MARK: Persistence

    private var libraryURL: URL {
        let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSup.appending(path: "PrismDrop/library.json")
    }

    private func saveLibrary() {
        do {
            try FileManager.default.createDirectory(at: libraryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: libraryURL, options: .atomic)
        } catch {}
    }

    private func loadLibrary() {
        guard let data = try? Data(contentsOf: libraryURL),
              var decoded = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        // Downloads interrupted by quit resume as paused so the user stays in control.
        for i in decoded.indices where decoded[i].status == .downloading {
            decoded[i].status = .paused
        }
        items = decoded
    }

    func resolvedDirectory(base: URL, format: OutputFormat, fallbackExt: String = "mp4") -> URL {
        guard organizeByExtension else { return base }
        let ext = (format == .original ? fallbackExt : format.rawValue).uppercased()
        return base.appending(path: ext.isEmpty ? "VIDEO" : ext, directoryHint: .isDirectory)
    }

    private func savePrefs() {
        let ud = UserDefaults.standard
        ud.set(defaultDirectory.path, forKey: "defaultDirectory")
        ud.set(organizeByExtension, forKey: "organizeByExtension")
        ud.set(torrentDirectory.path, forKey: "torrentDirectory")
        ud.set(incognitoEnabled, forKey: "incognitoEnabled")
        ud.set(maxConcurrent, forKey: "maxConcurrent")
        ud.set(defaultConnections, forKey: "defaultConnections")
        ud.set(bandwidthLimitBytesPerSec, forKey: "bandwidthLimitBytesPerSec")
        ud.set(customFFmpegPath, forKey: "customFFmpegPath")
    }
}
