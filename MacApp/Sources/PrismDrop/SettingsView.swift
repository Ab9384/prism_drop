import SwiftUI
import AppKit
import MediaEngine

struct SettingsView: View {
    @Bindable var store: DownloadStore
    @Bindable var vault: VaultManager
    @State private var limitMBps: Double = 0

    var body: some View {
        Form {
            Section("Downloads & Folders") {
                HStack {
                    Text("Downloads folder")
                    Spacer()
                    Text(store.defaultDirectory.path(percentEncoded: false))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { pickFolder(forTorrent: false) }
                }

                Toggle("Organize downloads into folders by file extension (MP4/, MKV/, MP3/, M4A/…)", isOn: $store.organizeByExtension)

                HStack {
                    Text("Torrents folder")
                    Spacer()
                    Text(store.torrentDirectory.path(percentEncoded: false))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { pickFolder(forTorrent: true) }
                }
                Text("Each torrent automatically creates its own subfolder inside the Torrents folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Stepper("Max concurrent downloads: \(store.maxConcurrent)", value: $store.maxConcurrent, in: 1...8)
                Stepper("Connections per download: \(store.defaultConnections)", value: $store.defaultConnections, in: 1...32)

                HStack {
                    Text("Speed limit")
                    Slider(value: $limitMBps, in: 0...50, step: 0.5) {
                        EmptyView()
                    }
                    .onChange(of: limitMBps) { _, val in
                        store.bandwidthLimitBytesPerSec = val <= 0 ? 0 : Int(val * 1024 * 1024)
                    }
                    Text(limitMBps <= 0 ? "Unlimited" : String(format: "%.1f MB/s", limitMBps))
                        .monospacedDigit()
                        .frame(width: 82, alignment: .trailing)
                }
            }

            Section("Incognito & Encrypted Vault (AES-256)") {
                Toggle("Global Incognito Mode (route new downloads to encrypted vault by default)", isOn: $store.incognitoEnabled)
                HStack {
                    Image(systemName: vault.isUnlocked ? "lock.open.fill" : "lock.shield.fill")
                        .foregroundStyle(vault.isUnlocked ? .green : VaultTheme.gold)
                    Text(vault.isInitialized
                         ? (vault.isUnlocked ? "Vault unlocked — auto-locks when its Finder window closes" : "Vault encrypted & locked (AES-256 APFS)")
                         : "No vault created yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if vault.isUnlocked {
                        Button("Open in Finder") { vault.openInDedicatedFinderWindow() }
                        Button("Lock Now") { Task { await vault.lock(force: false) } }
                    } else {
                        Button(vault.isInitialized ? "Unlock…" : "Create Vault…") { vault.showingAuthSheet = true }
                    }
                }
            }

            Section("Media Engine (FFmpeg)") {
                let detected = Muxer.locateFFmpeg(custom: store.customFFmpegPath.isEmpty ? nil : store.customFFmpegPath)
                HStack {
                    Image(systemName: detected != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(detected != nil ? .green : .orange)
                    Text(detected?.path ?? "FFmpeg not found — run `brew install ffmpeg`")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TextField("Custom FFmpeg binary path (optional)", text: $store.customFFmpegPath)
            }

            Section("Browser Integration & Compliance") {
                Text("Native Messaging Host ID: `com.prismdrop.host` (Chrome, Brave, Edge, Arc) · Safari App Extension: `com.prismdrop.app`.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("PrismDrop only downloads streams you are authorised to access. DRM-protected content (Widevine, FairPlay, PlayReady) is detected and never circumvented.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 470)
        .onAppear {
            limitMBps = Double(store.bandwidthLimitBytesPerSec) / (1024 * 1024)
        }
    }

    private func pickFolder(forTorrent: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            if forTorrent { store.torrentDirectory = url } else { store.defaultDirectory = url }
        }
    }
}
