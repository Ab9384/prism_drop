import SwiftUI
import AppKit
import MediaEngine

/// Manages a non-activating floating Liquid Glass NSPanel (always-on-top HUD)
/// that surfaces live detected streams from Safari, Chrome, Brave, etc.
@MainActor
final class FloatingHUDController {
    private var panel: NSPanel?
    private let store: DownloadStore

    init(store: DownloadStore) {
        self.store = store
    }

    func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            store.hudVisible = false
        } else {
            show()
        }
    }

    func show() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.contentView = NSHostingView(rootView: FloatingHUDView(store: store, onClose: { [weak self] in
                self?.panel?.orderOut(nil)
                self?.store.hudVisible = false
            }))
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                p.setFrameOrigin(NSPoint(x: f.maxX - 340, y: f.maxY - 220))
            }
            panel = p
        }
        panel?.orderFront(nil)
        store.hudVisible = true
    }
}

struct FloatingHUDView: View {
    @Bindable var store: DownloadStore
    var onClose: () -> Void
    @State private var expanded = true

    var body: some View {
        LiquidGlassCard(cornerRadius: 20, tint: .blue) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.detectedStreams.isEmpty ? Color.secondary : Color.green)
                        .frame(width: 8, height: 8)
                    Text("PrismDrop Capture")
                        .font(.caption.weight(.bold))
                    Spacer()
                    Button {
                        withAnimation(.spring(duration: 0.25)) { expanded.toggle() }
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.plain)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.plain)
                }

                if expanded {
                    if store.detectedStreams.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform.badge.magnifyingglass")
                                .foregroundStyle(.secondary)
                            Text("Listening for videos in Chrome, Brave & Safari…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(store.detectedStreams.prefix(5)) { stream in
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(stream.pageTitle ?? stream.displayHost)
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                            HStack(spacing: 4) {
                                                GlassBadge(text: stream.kind.badge, color: .blue)
                                                Text(stream.source.capitalized)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                if !stream.drmHint.isEmpty {
                                                    GlassBadge(text: "DRM", color: .orange)
                                                }
                                            }
                                        }
                                        Spacer()
                                        Button("Grab") {
                                            NSApp.activate(ignoringOtherApps: true)
                                            store.pendingPickerStream = stream
                                        }
                                        .buttonStyle(GlassPillButtonStyle(prominent: true))
                                    }
                                    .padding(8)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                        .frame(maxHeight: 200)
                    }

                    HStack {
                        Button {
                            NSApp.activate(ignoringOtherApps: true)
                            store.showingURLInspector = true
                        } label: {
                            Label("Paste URL", systemImage: "link")
                        }
                        .buttonStyle(GlassPillButtonStyle())
                        Spacer()
                        if store.activeCount > 0 {
                            Text(Formatters.speed(store.totalBytesPerSecond))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.cyan)
                        }
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 310)
    }
}
