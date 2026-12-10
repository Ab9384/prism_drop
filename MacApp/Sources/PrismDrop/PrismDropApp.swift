import SwiftUI
import AppKit

@MainActor
final class PrismDropAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: DownloadStore?
    weak var torrentStore: TorrentStore?
    private var queuedURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if store != nil {
                route(url)
            } else {
                queuedURLs.append(url)
            }
        }
    }

    func flushQueuedURLs() {
        guard store != nil, !queuedURLs.isEmpty else { return }
        let pending = queuedURLs
        queuedURLs.removeAll()
        for url in pending { route(url) }
    }

    func route(_ url: URL) {
        if url.scheme?.lowercased() == "magnet", let ts = torrentStore {
            ts.presentConfirmation(for: .magnet(url.absoluteString))
        } else if url.isFileURL && url.pathExtension.lowercased() == "torrent", let ts = torrentStore {
            ts.presentConfirmation(for: .file(url))
        } else {
            store?.handleOpenURL(url)
        }
    }
}

@main
struct PrismDropApp: App {
    @NSApplicationDelegateAdaptor(PrismDropAppDelegate.self) private var appDelegate
    @State private var store: DownloadStore
    @State private var torrentStore: TorrentStore
    @State private var vault: VaultManager
    @State private var hud: FloatingHUDController
    @State private var pickerController: QualityPickerWindowController
    @State private var torrentConfirmController: TorrentConfirmWindowController

    init() {
        let s = DownloadStore()
        let v = VaultManager()
        let t = TorrentStore(defaultDownloadFolder: { s.torrentDirectory })
        let h = FloatingHUDController(store: s)
        let p = QualityPickerWindowController(store: s, vault: v)
        let tc = TorrentConfirmWindowController(torrentStore: t, downloadStore: s, vault: v)
        s.onPresentPicker = { stream in
            p.present(stream: stream)
        }
        s.onMagnetGrab = { magnet in
            tc.present(source: .magnet(magnet))
        }
        s.isVaultUnlocked = {
            v.isUnlocked
        }
        t.vaultMountPath = v.mountURL.path
        t.isVaultUnlocked = {
            v.isUnlocked
        }
        s.extraSpeedBps = {
            t.visibleDownloadBps
        }
        v.hasActiveIncognitoDownloads = {
            s.hasActiveIncognitoDownloads || t.hasActiveVaultTorrents
        }
        s.onIncognitoActivityChanged = {
            v.notifyIncognitoDownloadsChanged()
        }
        t.onPresentConfirm = { source in
            tc.present(source: source)
        }
        _store = State(initialValue: s)
        _torrentStore = State(initialValue: t)
        _vault = State(initialValue: v)
        _hud = State(initialValue: h)
        _pickerController = State(initialValue: p)
        _torrentConfirmController = State(initialValue: tc)
    }

    var body: some Scene {
        WindowGroup("PrismDrop", id: "main") {
            MainWindowView(store: store, torrentStore: torrentStore, vault: vault, toggleHUD: { hud.toggle() })
                .frame(minWidth: 780, minHeight: 500)
                .onAppear {
                    appDelegate.store = store
                    appDelegate.torrentStore = torrentStore
                    appDelegate.flushQueuedURLs()
                }
                .onOpenURL { url in
                    appDelegate.store = store
                    appDelegate.torrentStore = torrentStore
                    appDelegate.route(url)
                }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Inspect URL…") {
                    store.showingURLInspector = true
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("Add Torrent / Magnet…") {
                    store.selectedFilter = .torrents
                    torrentStore.showingAddTorrent = true
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Button(store.hudVisible ? "Hide Floating Grabber" : "Show Floating Grabber") {
                    hud.toggle()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.activeCount > 0
                     ? "\(store.activeCount) active · \(Formatters.speed(store.totalBytesPerSecond))"
                     : "PrismDrop Ready")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)

                Divider()

                Button("Inspect URL…") {
                    NSApp.activate(ignoringOtherApps: true)
                    store.showingURLInspector = true
                }
                Button(store.hudVisible ? "Hide Floating HUD" : "Show Floating HUD") {
                    hud.toggle()
                }
                if store.activeCount > 0 {
                    Button("Pause All Downloads") {
                        store.pauseAll()
                    }
                }

                if !store.detectedStreams.isEmpty {
                    Divider()
                    Text("Detected Streams")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    ForEach(store.detectedStreams.prefix(4)) { stream in
                        Button("\(stream.kind.badge): \(stream.pageTitle ?? stream.displayHost)") {
                            NSApp.activate(ignoringOtherApps: true)
                            store.pendingPickerStream = stream
                        }
                    }
                }

                Button(store.incognitoEnabled ? "Disable Incognito Mode" : "Enable Incognito Mode") {
                    if store.incognitoEnabled {
                        store.incognitoEnabled = false
                    } else {
                        NSApp.activate(ignoringOtherApps: true)
                        vault.requireUnlocked { store.incognitoEnabled = true }
                    }
                }
                if vault.isUnlocked {
                    Button("Open Vault in Finder") { vault.openInDedicatedFinderWindow() }
                    Button("Lock Vault Now") { Task { await vault.lock(force: false) } }
                }

                Divider()
                Button("Quit PrismDrop") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .padding(6)
        } label: {
            Image(systemName: store.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
        }

        Settings {
            SettingsView(store: store, vault: vault)
        }
    }
}
