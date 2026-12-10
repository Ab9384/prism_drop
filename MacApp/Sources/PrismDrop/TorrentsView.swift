import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MediaEngine

// MARK: - Dedicated Floating Confirmation Window (uTorrent-style Add Torrent Dialog)

@MainActor
final class TorrentConfirmWindowController {
    private var window: NSWindow?
    private let torrentStore: TorrentStore
    private let downloadStore: DownloadStore
    private let vault: VaultManager

    init(torrentStore: TorrentStore, downloadStore: DownloadStore, vault: VaultManager) {
        self.torrentStore = torrentStore
        self.downloadStore = downloadStore
        self.vault = vault
    }

    func present(source: PendingTorrentSource) {
        let closeAction: () -> Void = { [weak self] in
            self?.window?.orderOut(nil)
        }
        let rootView = TorrentConfirmSheet(
            source: source,
            torrentStore: torrentStore,
            downloadStore: downloadStore,
            vault: vault,
            onClose: closeAction
        )
        .id(source.id)

        if let existing = window {
            existing.contentView = NSHostingView(rootView: rootView)
            existing.setContentSize(NSSize(width: 560, height: 500))
        } else {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "PrismDrop — Add Torrent"
            win.titlebarAppearsTransparent = true
            win.isReleasedWhenClosed = false
            win.level = .floating
            win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            win.contentView = NSHostingView(rootView: rootView)
            win.center()
            window = win
        }

        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct TorrentConfirmSheet: View {
    var source: PendingTorrentSource
    @Bindable var torrentStore: TorrentStore
    @Bindable var downloadStore: DownloadStore
    @Bindable var vault: VaultManager
    var onClose: () -> Void

    @State private var loading = true
    @State private var preview: TorrentPreview?
    @State private var errorMsg: String?
    @State private var selectedFileIDs: Set<Int> = []
    @State private var destination: URL = URL.homeDirectory.appending(path: "Downloads")
    @State private var starting = false
    @State private var useIncognito = false
    @State private var showingVaultUnlock = false

    private var torrentSubfolder: URL {
        let folderName = DownloadRunner.sanitize(preview?.name ?? source.initialTitle)
        let base = useIncognito ? vault.torrentsMountURL : destination
        return base.appending(path: folderName, directoryHint: .isDirectory)
    }

    private var selectedBytes: Int64 {
        guard let preview else { return 0 }
        return preview.files.filter { selectedFileIDs.contains($0.id) }.reduce(0) { $0 + $1.length }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [.purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 40, height: 40)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(preview?.name ?? source.initialTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        GlassBadge(text: "TORRENT", color: .purple)
                        if let preview {
                            Text("\(preview.files.count) file\(preview.files.count == 1 ? "" : "s") · \(Formatters.bytes(selectedBytes)) selected")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else if loading {
                            Text("Fetching metadata from peers & DHT…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
            }

            if loading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Connecting to DHT / trackers to inspect files & size…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("You can also click Download Now to start immediately without waiting.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if let errorMsg {
                LiquidGlassCard(cornerRadius: 14, tint: .orange) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Metadata Preview Unavailable", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("You can still click Download Torrent to add it and let PrismDrop fetch metadata in the background.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let preview {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Files to Download")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Select All") { selectedFileIDs = Set(preview.files.map(\.id)) }
                            .buttonStyle(.link).font(.caption)
                        Button("None") { selectedFileIDs.removeAll() }
                            .buttonStyle(.link).font(.caption)
                    }

                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(preview.files) { file in
                                let isOn = selectedFileIDs.contains(file.id)
                                Button {
                                    if isOn { selectedFileIDs.remove(file.id) } else { selectedFileIDs.insert(file.id) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isOn ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(isOn ? .purple : .secondary)
                                        Text(file.name)
                                            .font(.caption)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(Formatters.bytes(file.length))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isOn ? Color.purple.opacity(0.12) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 200)

                    if !preview.infoHash.isEmpty {
                        Text("Info Hash: \(preview.infoHash)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            // Per-torrent Incognito Vault override
            LiquidGlassCard(cornerRadius: 12, tint: useIncognito ? VaultTheme.titanium : nil) {
                HStack {
                    Toggle(isOn: $useIncognito) {
                        HStack(spacing: 6) {
                            Image(systemName: useIncognito ? "lock.shield.fill" : "eye.slash")
                                .foregroundStyle(useIncognito ? VaultTheme.gold : .secondary)
                            Text("Save to Encrypted Vault (Incognito)")
                                .font(.callout.weight(.medium))
                        }
                    }
                    .toggleStyle(.switch)
                    Spacer()
                    if useIncognito {
                        GlassBadge(text: vault.isUnlocked ? "UNLOCKED" : "LOCKED", color: vault.isUnlocked ? .green : VaultTheme.gold)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            // Save destination (dedicated per-torrent subfolder inside Torrents folder or Vault)
            HStack {
                Text("Save To").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(useIncognito
                     ? "🔒 PrismDrop Vault/Torrents/\(DownloadRunner.sanitize(preview?.name ?? source.initialTitle))"
                     : torrentSubfolder.path(percentEncoded: false))
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(useIncognito ? VaultTheme.gold : .secondary)
                Spacer()
                if !useIncognito {
                    Button("Choose…") { pickFolder() }
                        .buttonStyle(GlassPillButtonStyle())
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    confirmDownload()
                } label: {
                    if starting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(loading ? "Download Now" : "Download Torrent", systemImage: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(GlassPillButtonStyle(prominent: true, tint: .purple))
                .disabled(starting || (preview != nil && selectedFileIDs.isEmpty))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .task {
            destination = downloadStore.torrentDirectory
            useIncognito = downloadStore.incognitoEnabled
            do {
                let p = try await torrentStore.inspect(source)
                preview = p
                selectedFileIDs = Set(p.files.map(\.id))
            } catch {
                errorMsg = error.localizedDescription
            }
            loading = false
        }
        .sheet(isPresented: $showingVaultUnlock) {
            VaultAuthSheet(vault: vault)
        }
    }

    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { destination = u }
    }

    private func confirmDownload() {
        if useIncognito && !vault.isUnlocked {
            showingVaultUnlock = true
            return
        }
        starting = true
        let onlyFiles: [Int]?
        if let preview, selectedFileIDs.count < preview.files.count {
            onlyFiles = selectedFileIDs.sorted()
        } else {
            onlyFiles = nil
        }
        let targetFolder = torrentSubfolder
        try? FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        Task {
            do {
                try await torrentStore.startDownload(source, outputFolder: targetFolder, onlyFiles: onlyFiles)
                downloadStore.selectedFilter = useIncognito ? .vault : .torrents
                onClose()
            } catch {
                errorMsg = error.localizedDescription
            }
            starting = false
        }
    }
}

// MARK: - Torrents List View

struct TorrentsListView: View {
    @Bindable var torrentStore: TorrentStore
    var searchText: String

    private var filtered: [TorrentItem] {
        let base = torrentStore.publicTorrents
        guard !searchText.isEmpty else { return base }
        return base.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        Group {
            if filtered.isEmpty {
                LiquidGlassCard(cornerRadius: 24, tint: .purple) {
                    VStack(spacing: 14) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle")
                            .font(.system(size: 46))
                            .foregroundStyle(.linearGradient(colors: [.purple, .blue], startPoint: .top, endPoint: .bottom))
                        Text("BitTorrent Ready")
                            .font(.title3.weight(.semibold))
                        Text("Click any magnet:? link in Brave or Safari, drop a .torrent file here, or paste a magnet link to inspect files and download.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                        HStack(spacing: 10) {
                            Button {
                                torrentStore.showingAddTorrent = true
                            } label: {
                                Label("Add Magnet / .torrent…", systemImage: "plus.circle.fill")
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: .purple))

                            Button {
                                openTorrentFileDialog()
                            } label: {
                                Label("Open .torrent File", systemImage: "doc.badge.plus")
                            }
                            .buttonStyle(GlassPillButtonStyle())
                        }
                    }
                    .padding(28)
                }
                .padding(32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(filtered) { item in
                            TorrentRowCard(item: item, store: torrentStore)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.pathExtension.lowercased() == "torrent" else { return }
                    Task { @MainActor in
                        torrentStore.presentConfirmation(for: .file(url))
                    }
                }
            }
            return true
        }
    }

    private func openTorrentFileDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let ut = UTType(filenameExtension: "torrent") {
            panel.allowedContentTypes = [ut]
        }
        if panel.runModal() == .OK, let url = panel.url {
            torrentStore.presentConfirmation(for: .file(url))
        }
    }
}

struct TorrentRowCard: View {
    var item: TorrentItem
    var store: TorrentStore

    private var tint: Color {
        if item.error != nil { return .red }
        if item.state == "paused" { return .orange }
        if item.finished { return .green }
        return .purple
    }

    var body: some View {
        LiquidGlassCard(cornerRadius: 16, tint: item.state == "live" ? tint : nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(tint.opacity(0.16))
                            .frame(width: 42, height: 42)
                        Image(systemName: item.finished ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(tint)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.name)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            GlassBadge(text: item.displayState.uppercased(), color: tint)
                            GlassBadge(text: "TORRENT", color: .purple)
                        }

                        HStack(spacing: 10) {
                            Text("\(Formatters.bytes(item.progressBytes)) / \(item.totalBytes > 0 ? Formatters.bytes(item.totalBytes) : "—") (\(Int(item.fraction * 100))%)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text("·").foregroundStyle(.tertiary)
                            Text("Peers \(item.peersLive)/\(item.peersSeen)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text("·").foregroundStyle(.tertiary)
                            Text(String(format: "Ratio %.2f", item.ratio))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                SegmentProgressBar(chunkMap: [], fallbackFraction: item.fraction, tint: tint)

                HStack(spacing: 10) {
                    if let err = item.error {
                        Text(err).font(.caption).foregroundStyle(.red).lineLimit(1)
                    } else {
                        Label(item.downloadSpeedText, systemImage: "arrow.down")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.cyan)
                        Label(item.uploadSpeedText, systemImage: "arrow.up")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.green)
                        if let eta = item.etaText, !item.finished {
                            Text("ETA \(eta)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if item.state == "paused" {
                        Button { Task { await store.start(item.id) } } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .buttonStyle(GlassPillButtonStyle(prominent: true, tint: .purple))
                    } else {
                        Button { Task { await store.pause(item.id) } } label: {
                            Label(item.finished ? "Stop Seeding" : "Pause", systemImage: "pause.fill")
                        }
                        .buttonStyle(GlassPillButtonStyle())
                    }

                    Button { store.revealInFinder(item) } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(GlassPillButtonStyle())
                    .help("Reveal in Finder")

                    Button { store.copyMagnet(item) } label: {
                        Image(systemName: "link")
                    }
                    .buttonStyle(GlassPillButtonStyle())
                    .help("Copy Magnet Link")

                    Menu {
                        Button("Remove Torrent (Keep Files)") { Task { await store.forget(item.id) } }
                        Button("Delete Torrent & Files", role: .destructive) { Task { await store.deleteWithFiles(item.id) } }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 28)
                }
            }
            .padding(14)
        }
    }
}

// MARK: - Manual Add Sheet (routes through the confirmation dialog!)

struct AddTorrentSheet: View {
    @Bindable var torrentStore: TorrentStore
    var defaultDirectory: URL
    @Environment(\.dismiss) private var dismiss

    @State private var magnetText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.title)
                    .foregroundStyle(.linearGradient(colors: [.purple, .blue], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Torrent / Magnet")
                        .font(.title3.weight(.bold))
                    Text("Paste a magnet:? link or choose a local .torrent file to inspect its files before downloading.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            TextField("magnet:?xt=urn:btih:…", text: $magnetText)
                .textFieldStyle(.roundedBorder)

            HStack {
                Button {
                    pickTorrentFile()
                } label: {
                    Label("Open .torrent File…", systemImage: "doc.badge.plus")
                }
                .buttonStyle(GlassPillButtonStyle())

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    let m = magnetText.trimmingCharacters(in: .whitespacesAndNewlines)
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(100))
                        torrentStore.presentConfirmation(for: .magnet(m))
                    }
                } label: {
                    Label("Inspect & Download…", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(GlassPillButtonStyle(prominent: true, tint: .purple))
                .disabled(magnetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 500)
        .onAppear {
            if !torrentStore.prefilledMagnet.isEmpty {
                magnetText = torrentStore.prefilledMagnet
                torrentStore.prefilledMagnet = ""
            } else if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      clip.lowercased().hasPrefix("magnet:?") {
                magnetText = clip
            }
        }
    }

    private func pickTorrentFile() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        if let ut = UTType(filenameExtension: "torrent") { p.allowedContentTypes = [ut] }
        guard p.runModal() == .OK, let url = p.url else { return }
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            torrentStore.presentConfirmation(for: .file(url))
        }
    }
}
