import SwiftUI
import AppKit
import MediaEngine

/// Dedicated floating/key window controller so the Download Options dialog
/// ALWAYS appears on the user's active Space—even if the main PrismDrop window
/// is closed, minimized, or behind another app.
@MainActor
final class QualityPickerWindowController {
    private var window: NSWindow?
    private let store: DownloadStore
    private let vault: VaultManager

    init(store: DownloadStore, vault: VaultManager) {
        self.store = store
        self.vault = vault
    }

    func present(stream: DetectedStream) {
        let closeAction: () -> Void = { [weak self] in
            self?.window?.orderOut(nil)
            self?.store.pendingPickerStream = nil
        }

        let rootView = QualityPickerSheet(stream: stream, store: store, vault: vault, onClose: closeAction)
            .id(stream.id)

        if let existing = window {
            existing.contentView = NSHostingView(rootView: rootView)
            existing.setContentSize(NSSize(width: 560, height: 540))
        } else {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 540),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "PrismDrop — Download Options"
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

struct QualityPickerSheet: View {
    var stream: DetectedStream
    @Bindable var store: DownloadStore
    @Bindable var vault: VaultManager
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @State private var info: MediaInfo?
    @State private var errorText: String?

    @State private var title: String = ""
    @State private var selectedVideoID: String?
    @State private var selectedAudioID: String?
    @State private var format: OutputFormat = .mp4
    @State private var destination: URL = URL.homeDirectory.appending(path: "Downloads")
    @State private var connections: Int = 16
    @State private var useIncognito: Bool = false
    @State private var showingVaultUnlock = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if loading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Inspecting stream manifest & available tracks…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(stream.url.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else if let errorText {
                LiquidGlassCard(cornerRadius: 14, tint: .red) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Could Not Inspect Stream", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.red)
                        Text(errorText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let info {
                content(for: info)
            }

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 560)
        .task {
            destination = store.defaultDirectory
            connections = store.defaultConnections
            useIncognito = store.incognitoEnabled
            await probe()
        }
        .sheet(isPresented: $showingVaultUnlock) {
            VaultAuthSheet(vault: vault)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 40, height: 40)
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Download Options")
                    .font(.title3.weight(.bold))
                HStack(spacing: 6) {
                    GlassBadge(text: stream.kind.badge, color: .blue)
                    GlassBadge(text: stream.source.uppercased(), color: .secondary)
                    if let d = Formatters.duration(info?.duration ?? stream.durationHint) {
                        Text(d).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if let len = info?.contentLength {
                        Text("· \(Formatters.bytes(len))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
        }
    }

    // MARK: Track & Format Selector

    @ViewBuilder
    private func content(for info: MediaInfo) -> some View {
        // Protection banner (DRM or AES-128)
        switch info.protection {
        case .drm:
            LiquidGlassCard(cornerRadius: 14, tint: .orange) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DRM-Protected Stream")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text(info.protection.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
        case .aes128:
            LiquidGlassCard(cornerRadius: 12, tint: .teal) {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill").foregroundStyle(.teal)
                    Text("Session-authorised HLS AES-128 encryption detected — will decrypt locally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
            }
        case .clear:
            EmptyView()
        }

        // Filename
        VStack(alignment: .leading, spacing: 5) {
            Text("Filename").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField("File name", text: $title)
                .textFieldStyle(.roundedBorder)
        }

        if info.isGeneralFile {
            // Clean IDM-style File Download info card
            LiquidGlassCard(cornerRadius: 14, tint: .blue) {
                HStack(spacing: 12) {
                    Image(systemName: info.fileCategory.icon)
                        .font(.title2)
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(info.fileCategory.displayName)
                                .font(.headline)
                            if let ext = info.suggestedExtension, !ext.isEmpty {
                                GlassBadge(text: ext.uppercased(), color: .blue)
                            }
                            GlassBadge(
                                text: info.acceptsRanges ? "MULTI-SOCKET RESUME" : "SINGLE STREAM",
                                color: info.acceptsRanges ? .green : .orange
                            )
                        }
                        Text(info.contentLength.map { "Size: \(Formatters.bytes($0))" } ?? "Size: Unknown until download starts")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
            }
        } else {
            // Output Format (Video vs Audio-Only)
            VStack(alignment: .leading, spacing: 6) {
                Text("Output Container / Format").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        let allFormats = info.isAudioOnly
                            ? ([OutputFormat.original] + OutputFormat.audioFormats)
                            : OutputFormat.videoFormats + OutputFormat.audioFormats
                        ForEach(allFormats) { fmt in
                            Button {
                                format = fmt
                            } label: {
                                VStack(spacing: 1) {
                                    Text(fmt.displayName).font(.caption.weight(.bold))
                                    Text(fmt.subtitle).font(.system(size: 9.5)).opacity(0.8)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: format == fmt, tint: fmt.isAudioOnly ? .purple : .blue))
                        }
                    }
                }
            }
        }

        // Video quality list
        if !info.isGeneralFile && !format.isAudioOnly && !info.videoVariants.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Video Quality").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(info.videoVariants) { v in
                            let selected = selectedVideoID == v.id
                            Button {
                                selectedVideoID = v.id
                            } label: {
                                HStack {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? .blue : .secondary)
                                    Text(v.qualityLabel).font(.body.weight(.semibold))
                                    if let tier = v.tierBadge {
                                        GlassBadge(text: tier, color: tier == "4K" ? .purple : .blue)
                                    }
                                    if !v.codecLabel.isEmpty {
                                        GlassBadge(text: v.codecLabel, color: .secondary)
                                    }
                                    Spacer()
                                    if let br = v.bitrateLabel {
                                        Text(br).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    if !v.hasMuxedAudio {
                                        Text("+ auto-mux audio")
                                            .font(.caption2)
                                            .foregroundStyle(.teal)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(selected ? Color.blue.opacity(0.14) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 165)
            }
        }

        // Audio track picker (when separate audio tracks exist)
        if !info.audioTracks.isEmpty {
            HStack {
                Text("Audio Track").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $selectedAudioID) {
                    ForEach(info.audioTracks) { track in
                        Text(track.label).tag(Optional(track.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 280)
            }
        }

        // Per-download Incognito Vault override (exemption to global setting)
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

        // Destination & Connections
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save To").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack {
                    let baseDir = useIncognito ? vault.mountURL : destination
                    let displayDir = useIncognito
                        ? "🔒 PrismDrop Vault/\(store.organizeByExtension ? (format == .original ? (info.suggestedExtension ?? "mp4") : format.rawValue).uppercased() : "")"
                        : store.resolvedDirectory(base: baseDir, format: format, fallbackExt: info.suggestedExtension ?? "mp4").path(percentEncoded: false)
                    Text(displayDir)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(useIncognito ? VaultTheme.gold : .secondary)
                    if !useIncognito {
                        Button("Choose…") { pickFolder() }
                            .buttonStyle(GlassPillButtonStyle())
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("Connections: \(connections)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Stepper("", value: $connections, in: 1...32).labelsHidden()
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let info, !info.resolvedStream.context.headers.isEmpty {
                Label("\(info.resolvedStream.context.headers.count) session headers forwarded", systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { closeDialog() }
                .keyboardShortcut(.cancelAction)

            Button {
                startDownload()
            } label: {
                Label("Download", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(GlassPillButtonStyle(prominent: true))
            .disabled(info == nil || info?.protection.isDownloadable == false)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Actions

    private func probe() async {
        loading = true
        errorText = nil
        do {
            let result = try await MediaProber().probe(stream)
            info = result
            title = result.title
            selectedVideoID = result.videoVariants.first?.id
            selectedAudioID = result.audioTracks.first(where: \.isDefault)?.id ?? result.audioTracks.first?.id
            if result.isGeneralFile { format = .original }
            else if result.isAudioOnly { format = result.suggestedExtension != nil ? .original : .m4a }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { destination = url }
    }

    private func startDownload() {
        guard let info, info.protection.isDownloadable else { return }
        if useIncognito && !vault.isUnlocked {
            showingVaultUnlock = true
            return
        }
        let video = info.videoVariants.first { $0.id == selectedVideoID } ?? info.videoVariants.first
        let audio = info.audioTracks.first { $0.id == selectedAudioID } ?? info.audioTracks.first
        let baseDir = useIncognito ? vault.mountURL : destination
        let targetDir = store.resolvedDirectory(base: baseDir, format: format, fallbackExt: info.suggestedExtension ?? "mp4")
        let req = DownloadRequest(
            stream: info.resolvedStream,
            title: title.isEmpty ? info.title : title,
            video: video,
            audio: audio,
            format: format,
            destinationDirectory: targetDir,
            connections: connections,
            protection: info.protection,
            fileExtension: info.suggestedExtension
        )
        store.enqueue(req, isIncognito: useIncognito)
        closeDialog()
    }

    private func closeDialog() {
        if let onClose { onClose() } else { dismiss() }
    }
}
