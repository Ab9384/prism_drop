import SwiftUI
import AppKit
import MediaEngine

/// Universal Capture / URL & Stream Inspector fallback when DOM injection is
/// blocked or the user pastes a direct `.m3u8`, `.mpd`, `.mp4`, or page URL.
struct URLInspectorSheet: View {
    @Bindable var store: DownloadStore
    var torrentStore: TorrentStore? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var showHeaders = false
    @State private var referer = ""
    @State private var cookie = ""
    @State private var authorization = ""
    @State private var validationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.title)
                    .foregroundStyle(.linearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 2) {
                    Text("URL & Stream Inspector")
                        .font(.title3.weight(.bold))
                    Text("Paste a direct media URL (.m3u8, .mpd, .mp4) or a web page URL.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("https://example.com/stream/master.m3u8", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                if let validationError {
                    Text(validationError).font(.caption).foregroundStyle(.red)
                }
            }

            DisclosureGroup("Session Headers (optional — for authenticated/gated streams)", isExpanded: $showHeaders) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Referer (e.g. https://site.example/watch)", text: $referer)
                        .textFieldStyle(.roundedBorder)
                    TextField("Cookie (name=value; …)", text: $cookie)
                        .textFieldStyle(.roundedBorder)
                    TextField("Authorization (e.g. Bearer …)", text: $authorization)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.top, 6)
            }
            .font(.callout)

            HStack {
                Button("Paste from Clipboard") {
                    if let s = NSPasteboard.general.string(forType: .string) {
                        urlText = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(GlassPillButtonStyle())

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    inspect()
                } label: {
                    Label("Inspect & Choose Quality", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(GlassPillButtonStyle(prominent: true))
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 500)
        .onAppear {
            if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               clip.hasPrefix("http://") || clip.hasPrefix("https://") || clip.lowercased().hasPrefix("magnet:?") {
                urlText = clip
            }
        }
    }

    private func inspect() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("magnet:?"), let torrentStore {
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                torrentStore.presentConfirmation(for: .magnet(trimmed))
            }
            return
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            validationError = "Please enter a valid http://, https://, or magnet:? URL."
            return
        }
        var headers: [String: String] = [:]
        if !referer.isEmpty { headers["Referer"] = referer }
        if !cookie.isEmpty { headers["Cookie"] = cookie }
        if !authorization.isEmpty { headers["Authorization"] = authorization }

        let stream = DetectedStream(url: url, context: RequestContext(headers: headers), source: "inspector")
        dismiss()
        // Present the quality picker right after dismissing the inspector
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            store.pendingPickerStream = stream
        }
    }
}
