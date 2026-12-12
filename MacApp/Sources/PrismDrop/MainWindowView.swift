import SwiftUI
import MediaEngine

enum AllCategoryTab: String, CaseIterable, Identifiable {
    case all = "All"
    case inProgress = "In Progress"
    case videos = "Videos"
    case audio = "Audio"
    case files = "Files"
    case torrents = "Torrents"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .all: "square.grid.2x2"
        case .inProgress: "arrow.down.circle.fill"
        case .videos: "film.fill"
        case .audio: "waveform"
        case .files: "doc.zipper"
        case .torrents: "arrow.triangle.2.circlepath.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .all: .blue
        case .inProgress: .blue
        case .videos: .cyan
        case .audio: .pink
        case .files: .indigo
        case .torrents: .purple
        }
    }
}

struct MainWindowView: View {
    @Bindable var store: DownloadStore
    @Bindable var torrentStore: TorrentStore
    @Bindable var vault: VaultManager
    var toggleHUD: () -> Void

    @State private var itemPendingDelete: DownloadItem?
    @State private var showingBatchDeleteConfirm = false
    @State private var selectedCategory: AllCategoryTab = .all
    @State private var selectionMode = false
    @State private var selectedIDs: Set<UUID> = []

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 260)
        } detail: {
            detailPane
        }
        .navigationTitle(store.incognitoEnabled ? "PrismDrop · Incognito" : "PrismDrop")
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "Search title, host, format…")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    toggleGlobalIncognito()
                } label: {
                    Label(
                        store.incognitoEnabled ? "Incognito On" : "Incognito",
                        systemImage: store.incognitoEnabled ? "eye.slash.fill" : "eye.slash"
                    )
                    .foregroundStyle(store.incognitoEnabled ? VaultTheme.gold : Color.primary)
                }
                .help(store.incognitoEnabled
                      ? "Global Incognito is ON (new downloads go to encrypted Vault)"
                      : "Enable Global Incognito mode")

                if store.selectedFilter != .torrents && store.selectedFilter != .vault {
                    Button {
                        withAnimation(.spring(duration: 0.2)) {
                            selectionMode.toggle()
                            if !selectionMode { selectedIDs.removeAll() }
                        }
                    } label: {
                        Label(selectionMode ? "Done" : "Select", systemImage: selectionMode ? "checkmark.circle.fill" : "checklist")
                    }
                    .help("Select downloads to move into the Encrypted Vault")
                }

                Menu {
                    Picker("Sort By", selection: $store.sortOrder) {
                        ForEach(DownloadSort.allCases) { opt in
                            Text(opt.rawValue).tag(opt)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .help("Sort downloads (\(store.sortOrder.rawValue))")

                Button {
                    store.showingURLInspector = true
                } label: {
                    Label("Add URL", systemImage: "plus.circle.fill")
                }
                .help("Paste a video, page, or magnet URL")

                Button {
                    torrentStore.showingAddTorrent = true
                } label: {
                    Label("Add Torrent", systemImage: "arrow.triangle.2.circlepath.circle")
                }
                .help("Add a magnet:? link or .torrent file")

                Button(action: toggleHUD) {
                    Label("Floating Grabber", systemImage: store.hudVisible ? "pip.fill" : "pip")
                }
                .help("Toggle the floating stream capture HUD")

                if store.activeCount > 0 {
                    Button {
                        store.pauseAll()
                    } label: {
                        Label("Pause All", systemImage: "pause.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $store.showingURLInspector) {
            URLInspectorSheet(store: store, torrentStore: torrentStore)
        }
        .sheet(isPresented: $torrentStore.showingAddTorrent) {
            AddTorrentSheet(torrentStore: torrentStore, defaultDirectory: store.defaultDirectory)
        }
        .sheet(isPresented: $vault.showingAuthSheet) {
            VaultAuthSheet(vault: vault)
        }
        .confirmationDialog(
            "Delete \"\(itemPendingDelete?.request.title ?? "Download")\"?",
            isPresented: Binding(
                get: { itemPendingDelete != nil },
                set: { if !$0 { itemPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = itemPendingDelete {
                Button("Remove from List (Keep File)") {
                    store.remove(item.id, deleteFile: false)
                    itemPendingDelete = nil
                }
                if let url = item.outputURL, FileManager.default.fileExists(atPath: url.path) {
                    Button("Move File to Trash & Remove", role: .destructive) {
                        store.remove(item.id, deleteFile: true)
                        itemPendingDelete = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    itemPendingDelete = nil
                }
            }
        } message: {
            Text("Choose whether to remove this entry from PrismDrop only, or also move the downloaded file to the Trash.")
        }
        .confirmationDialog(
            "Delete \(selectedIDs.count) Selected Download\(selectedIDs.count == 1 ? "" : "s")?",
            isPresented: $showingBatchDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove from List (Keep Files)") {
                for id in selectedIDs { store.remove(id, deleteFile: false) }
                selectedIDs.removeAll()
                selectionMode = false
            }
            Button("Move Files to Trash & Remove", role: .destructive) {
                for id in selectedIDs { store.remove(id, deleteFile: true) }
                selectedIDs.removeAll()
                selectionMode = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Choose whether to remove the selected entries from PrismDrop only, or also move their files to the Trash.")
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(SidebarFilter.allCases, selection: $store.selectedFilter) { filter in
                HStack {
                    Label(filter.rawValue, systemImage: filter.icon)
                    Spacer()
                    let c: Int = switch filter {
                    case .torrents: torrentStore.publicTorrents.count
                    case .all: store.count(for: .all) + torrentStore.publicTorrents.count
                    case .completed: store.count(for: .completed) + torrentStore.publicTorrents.filter(\.finished).count
                    case .vault: vault.isUnlocked ? (store.count(for: .vault) + torrentStore.vaultTorrents.count) : 0
                    default: store.count(for: filter)
                    }
                    if filter == .vault && !vault.isUnlocked {
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VaultTheme.gold.opacity(0.85))
                    } else if c > 0 {
                        Text("\(c)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .tag(filter)
            }
            .listStyle(.sidebar)

            // Live throughput glass widget at the bottom of the sidebar
            LiquidGlassCard(cornerRadius: 14, tint: .cyan) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "speedometer")
                            .foregroundStyle(.cyan)
                        Text("Live Speed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(Formatters.speed(store.totalBytesPerSecond))
                            .font(.caption.monospacedDigit().bold())
                    }
                    SpeedSparkline(samples: store.speedHistory)
                    if !store.detectedStreams.isEmpty {
                        Button(action: toggleHUD) {
                            HStack(spacing: 5) {
                                Circle().fill(.green).frame(width: 6, height: 6)
                                Text("\(store.detectedStreams.count) browser stream\(store.detectedStreams.count == 1 ? "" : "s") detected")
                                    .font(.caption2)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption2)
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
            .padding(10)
        }
    }

    // MARK: Detail List

    private var detailPane: some View {
        ZStack {
            // Ambient gradient behind glass cards so refraction feels alive
            LinearGradient(
                colors: [
                    Color.blue.opacity(0.08),
                    Color.cyan.opacity(0.04),
                    Color.purple.opacity(0.06),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if store.selectedFilter == .vault {
                VaultDetailView(store: store, torrentStore: torrentStore, vault: vault) { item in
                    AnyView(downloadCard(for: item))
                }
            } else if store.selectedFilter == .torrents {
                TorrentsListView(torrentStore: torrentStore, searchText: store.searchText)
            } else if store.selectedFilter == .all {
                categorizedDownloadsView(onlyCompleted: false)
            } else if store.selectedFilter == .completed {
                categorizedDownloadsView(onlyCompleted: true)
            } else if store.filteredItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(store.filteredItems) { item in
                            downloadCard(for: item)
                        }
                    }
                    .padding(18)
                }
            }

            // Floating elegant selection dock (Select All, Deselect, Move to Vault, Delete)
            if selectionMode {
                let visibleSelectable = currentVisibleSelectableIDs
                let allSelected = !visibleSelectable.isEmpty && visibleSelectable.isSubset(of: selectedIDs)
                VStack {
                    Spacer()
                    LiquidGlassCard(cornerRadius: 22, tint: VaultTheme.titanium) {
                        HStack(spacing: 10) {
                            Button {
                                withAnimation(.spring(duration: 0.2)) {
                                    if allSelected {
                                        selectedIDs.subtract(visibleSelectable)
                                    } else {
                                        selectedIDs.formUnion(visibleSelectable)
                                    }
                                }
                            } label: {
                                Label(
                                    allSelected ? "Deselect All" : "Select All (\(visibleSelectable.count))",
                                    systemImage: allSelected ? "checkmark.circle.badge.xmark" : "checkmark.circle.fill"
                                )
                            }
                            .buttonStyle(GlassPillButtonStyle())
                            .disabled(visibleSelectable.isEmpty)

                            Divider().frame(height: 18).opacity(0.4)

                            Text("\(selectedIDs.count) selected")
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(selectedIDs.isEmpty ? .secondary : .primary)

                            Spacer(minLength: 8)

                            Button {
                                moveSelectedToVault()
                            } label: {
                                Label("Move to Vault", systemImage: "lock.shield.fill")
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: VaultTheme.goldDeep))
                            .disabled(selectedIDs.isEmpty)

                            Button {
                                showingBatchDeleteConfirm = true
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: !selectedIDs.isEmpty, tint: .red))
                            .disabled(selectedIDs.isEmpty)

                            Button {
                                withAnimation(.spring(duration: 0.2)) {
                                    selectedIDs.removeAll()
                                    selectionMode = false
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                            }
                            .buttonStyle(GlassPillButtonStyle())
                            .help("Exit selection mode")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var currentVisibleSelectableIDs: Set<UUID> {
        let base = store.filteredItems.filter { !$0.isIncognito }
        if store.selectedFilter == .all || store.selectedFilter == .completed {
            let onlyCompleted = store.selectedFilter == .completed
            let inProgressIDs = onlyCompleted ? Set<UUID>() : Set(base.filter { $0.status == .downloading || $0.status == .queued || $0.status == .paused }.map(\.id))
            let filtered: [DownloadItem] = switch selectedCategory {
            case .all: base
            case .inProgress: base.filter { inProgressIDs.contains($0.id) }
            case .videos: base.filter { !inProgressIDs.contains($0.id) && $0.category == .video }
            case .audio: base.filter { !inProgressIDs.contains($0.id) && $0.category == .audio }
            case .files: base.filter { !inProgressIDs.contains($0.id) && $0.isGeneralFile }
            case .torrents: []
            }
            return Set(filtered.map(\.id))
        }
        return Set(base.map(\.id))
    }

    private func toggleGlobalIncognito() {
        if store.incognitoEnabled {
            store.incognitoEnabled = false
        } else {
            vault.requireUnlocked {
                store.incognitoEnabled = true
            }
        }
    }

    private func moveSelectedToVault() {
        let ids = selectedIDs
        vault.requireUnlocked {
            store.moveItemsToVault(ids, vault: vault)
            selectedIDs.removeAll()
            selectionMode = false
        }
    }

    private func moveSingleToVault(_ item: DownloadItem) {
        vault.requireUnlocked {
            store.moveItemsToVault([item.id], vault: vault)
        }
    }

    private var filteredTorrentsForAll: [TorrentItem] {
        let publicList = torrentStore.publicTorrents
        let base = store.searchText.isEmpty
            ? publicList
            : publicList.filter { $0.name.localizedCaseInsensitiveContains(store.searchText) }
        switch store.sortOrder {
        case .nameAsc: return base.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .nameDesc: return base.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending }
        case .sizeDesc: return base.sorted { $0.totalBytes > $1.totalBytes }
        default: return base
        }
    }

    @ViewBuilder
    private func categorizedDownloadsView(onlyCompleted: Bool) -> some View {
        let items = store.filteredItems
        let inProgress = onlyCompleted ? [] : items.filter { $0.status == .downloading || $0.status == .queued || $0.status == .paused }
        let inProgressIDs = Set(inProgress.map(\.id))
        let videos = items.filter { !inProgressIDs.contains($0.id) && $0.category == .video }
        let audios = items.filter { !inProgressIDs.contains($0.id) && $0.category == .audio }
        let files = items.filter { !inProgressIDs.contains($0.id) && $0.isGeneralFile }
        let torrents = onlyCompleted ? filteredTorrentsForAll.filter(\.finished) : filteredTorrentsForAll

        let tabs: [AllCategoryTab] = onlyCompleted ? [.all, .videos, .audio, .files, .torrents] : AllCategoryTab.allCases
        let activeTab: AllCategoryTab = tabs.contains(selectedCategory) ? selectedCategory : .all

        let counts: [AllCategoryTab: Int] = [
            .all: items.count + torrents.count,
            .inProgress: inProgress.count,
            .videos: videos.count,
            .audio: audios.count,
            .files: files.count,
            .torrents: torrents.count,
        ]

        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tabs) { tab in
                        let c = counts[tab] ?? 0
                        let isSelected = activeTab == tab
                        Button {
                            withAnimation(.spring(duration: 0.22)) {
                                selectedCategory = tab
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: tab.icon)
                                    .font(.caption.weight(.semibold))
                                Text(tab.rawValue)
                                if c > 0 {
                                    Text("\(c)")
                                        .font(.caption2.monospacedDigit().bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(isSelected ? Color.white.opacity(0.24) : Color.primary.opacity(0.1), in: Capsule())
                                }
                            }
                        }
                        .buttonStyle(GlassPillButtonStyle(prominent: isSelected, tint: tab.tint))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }

            Divider().opacity(0.4)

            if (counts[activeTab] ?? 0) == 0 {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        switch activeTab {
                        case .all:
                            ForEach(inProgress) { downloadCard(for: $0) }
                            ForEach(videos) { downloadCard(for: $0) }
                            ForEach(audios) { downloadCard(for: $0) }
                            ForEach(files) { downloadCard(for: $0) }
                            ForEach(torrents) { TorrentRowCard(item: $0, store: torrentStore) }
                        case .inProgress:
                            ForEach(inProgress) { downloadCard(for: $0) }
                        case .videos:
                            ForEach(videos) { downloadCard(for: $0) }
                        case .audio:
                            ForEach(audios) { downloadCard(for: $0) }
                        case .files:
                            ForEach(files) { downloadCard(for: $0) }
                        case .torrents:
                            ForEach(torrents) { TorrentRowCard(item: $0, store: torrentStore) }
                        }
                    }
                    .padding(18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func downloadCard(for item: DownloadItem) -> some View {
        let isSelected = selectionMode && selectedIDs.contains(item.id)
        return DownloadRowCard(
            item: item,
            progress: store.liveProgress[item.id],
            selectionMode: selectionMode && !item.isIncognito,
            isSelected: isSelected,
            onToggleSelect: {
                withAnimation(.spring(duration: 0.18)) {
                    if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                    else { selectedIDs.insert(item.id) }
                }
            },
            onPause: { store.pause(item.id) },
            onResume: { store.resume(item.id) },
            onRetry: { store.retry(item.id) },
            onReveal: {
                if item.isIncognito {
                    vault.openInDedicatedFinderWindow()
                } else {
                    store.revealInFinder(item)
                }
            },
            onMoveToVault: (!item.isIncognito && item.status == .completed) ? { moveSingleToVault(item) } : nil,
            onCopy: { store.copyURL(item) },
            onDelete: { itemPendingDelete = item }
        )
    }

    private var emptyState: some View {
        LiquidGlassCard(cornerRadius: 24, tint: .blue) {
            VStack(spacing: 14) {
                Image(systemName: "arrow.down.circle.dotted")
                    .font(.system(size: 46))
                    .foregroundStyle(.linearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom))
                Text(store.count(for: .all) == 0 ? "Ready to Grab Videos" : "No Matching Downloads")
                    .font(.title3.weight(.semibold))
                Text("Play a video in Chrome, Brave, or Safari and click the floating Download pill, or paste any stream/page URL directly.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                HStack(spacing: 10) {
                    Button {
                        store.showingURLInspector = true
                    } label: {
                        Label("Inspect URL…", systemImage: "link.badge.plus")
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: true))

                    Button(action: toggleHUD) {
                        Label("Open Floating HUD", systemImage: "pip")
                    }
                    .buttonStyle(GlassPillButtonStyle())
                }
            }
            .padding(28)
        }
        .padding(32)
    }
}

// MARK: - Individual Download Card

private struct DownloadRowCard: View {
    var item: DownloadItem
    var progress: DownloadProgress?
    var selectionMode: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: (() -> Void)? = nil
    var onPause: () -> Void
    var onResume: () -> Void
    var onRetry: () -> Void
    var onReveal: () -> Void
    var onMoveToVault: (() -> Void)? = nil
    var onCopy: () -> Void
    var onDelete: () -> Void

    @State private var isHovered = false

    private var tint: Color {
        if isSelected { return VaultTheme.gold }
        switch item.status {
        case .downloading: return .blue
        case .completed: return .green
        case .failed: return .red
        case .paused: return .orange
        case .queued: return .secondary
        }
    }

    var body: some View {
        LiquidGlassCard(cornerRadius: 16, tint: isSelected ? VaultTheme.titanium : (item.status == .downloading ? .blue : nil)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    if selectionMode {
                        ZStack {
                            Circle()
                                .strokeBorder(isSelected ? VaultTheme.gold : Color.secondary.opacity(0.45), lineWidth: 1.8)
                                .background(Circle().fill(isSelected ? VaultTheme.gold : Color.clear))
                                .frame(width: 22, height: 22)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.black)
                            }
                        }
                        .transition(.scale.combined(with: .opacity))
                    }

                    // Format glyph
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tint.opacity(0.15))
                            .frame(width: 40, height: 40)
                        Image(systemName: item.category.icon)
                            .font(.system(size: 17, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(tint)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.request.title)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            GlassBadge(text: item.qualityBadge, color: tint)
                            GlassBadge(text: item.request.stream.kind.badge, color: .secondary)
                            if case .aes128 = item.request.protection {
                                GlassBadge(text: "AES-128", color: .teal)
                            }
                        }

                        HStack(spacing: 10) {
                            Text(item.request.stream.displayHost)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(statusSubtitle)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(item.status == .failed ? .red : .secondary)
                        }
                    }
                }

                // Segmented progress bar when active or paused
                if item.status == .downloading || item.status == .paused || item.status == .queued {
                    let frac = progress?.fraction ?? item.lastFraction
                    SegmentProgressBar(
                        chunkMap: progress?.chunkMap ?? [],
                        fallbackFraction: frac,
                        tint: item.status == .paused ? .orange : .blue
                    )
                }

                // Bottom metrics + action pills
                HStack(spacing: 8) {
                    if let p = progress, item.status == .downloading {
                        Label(Formatters.speed(p.bytesPerSecond), systemImage: "bolt.fill")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.cyan)
                        Text("ETA \(Formatters.eta(p.eta))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if p.activeConnections > 0 {
                            Text("\(p.activeConnections) conn")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    } else if let err = item.errorMessage, item.status == .failed {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }

                    Spacer()

                    switch item.status {
                    case .downloading, .queued:
                        Button(action: onPause) { Label("Pause", systemImage: "pause.fill") }
                            .buttonStyle(GlassPillButtonStyle())
                    case .paused:
                        Button(action: onResume) { Label("Resume", systemImage: "play.fill") }
                            .buttonStyle(GlassPillButtonStyle(prominent: true))
                    case .failed:
                        Button(action: onRetry) { Label("Retry", systemImage: "arrow.clockwise") }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: .orange))
                    case .completed:
                        if let url = item.outputURL, FileManager.default.fileExists(atPath: url.path) {
                            let action = primaryOpenAction(for: url)
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label(action.title, systemImage: action.icon)
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: action.tint))
                            Button(action: onReveal) { Label(item.isIncognito ? "Open Vault in Finder" : "Reveal in Finder", systemImage: item.isIncognito ? "lock.open" : "folder") }
                                .buttonStyle(GlassPillButtonStyle())
                            if let onMoveToVault {
                                Button(action: onMoveToVault) { Image(systemName: "lock.shield") }
                                    .buttonStyle(GlassPillButtonStyle())
                                    .help("Move file to Encrypted Vault")
                            }
                        } else {
                            GlassBadge(text: "FILE MISSING", color: .orange)
                            Button(action: onRetry) { Label("Re-download", systemImage: "arrow.clockwise") }
                                .buttonStyle(GlassPillButtonStyle())
                        }
                    }

                    Button(action: onCopy) { Image(systemName: "doc.on.doc") }
                        .buttonStyle(GlassPillButtonStyle())
                        .help("Copy stream URL")

                    Button(action: onDelete) { Image(systemName: "trash") }
                        .buttonStyle(GlassPillButtonStyle())
                        .help("Remove from list")
                }
            }
            .padding(14)
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(VaultTheme.gold.opacity(0.85), lineWidth: 1.8)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
            }
        }
        .scaleEffect(isSelected ? 0.992 : 1)
        .animation(.spring(duration: 0.2), value: isSelected)
        .onHover { isHovered = $0 }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture {
            if selectionMode { onToggleSelect?() }
        }
    }

    private func primaryOpenAction(for url: URL) -> (title: String, icon: String, tint: Color) {
        let ext = url.pathExtension.lowercased()
        if item.category == .video || item.category == .audio || [
            "mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "flv", "wmv",
            "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "aiff"
        ].contains(ext) {
            return ("Play", "play.fill", .green)
        }
        if ["pkg", "mpkg"].contains(ext) {
            return ("Install", "shippingbox.fill", .blue)
        }
        if ["dmg", "iso"].contains(ext) {
            return ("Mount", "opticaldiscdrive.fill", .blue)
        }
        if ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar"].contains(ext) {
            return ("Extract", "archivebox.fill", .indigo)
        }
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tiff", "bmp", "icns"].contains(ext) {
            return ("View", "eye.fill", .cyan)
        }
        if ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf", "csv", "epub", "pages", "numbers", "key"].contains(ext) {
            return ("Open", "doc.text.fill", .blue)
        }
        return ("Open", "arrow.up.forward.app.fill", .blue)
    }

    private var statusSubtitle: String {
        switch item.status {
        case .queued: return "Queued"
        case .paused:
            return "Paused · \(Formatters.bytes(item.lastBytesReceived)) (\(Int(item.lastFraction * 100))%)"
        case .completed:
            if let url = item.outputURL,
               let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) {
                return "Completed · \(Formatters.bytes(size))"
            }
            return "Completed"
        case .failed:
            return "Failed"
        case .downloading:
            guard let p = progress else { return "Preparing…" }
            switch p.phase {
            case .preparing: return "Preparing…"
            case .muxing: return "Muxing audio & video with FFmpeg…"
            case .finalizing: return "Finalizing…"
            case .downloading:
                if let total = p.totalBytes {
                    return "\(Formatters.bytes(p.bytesReceived)) / \(Formatters.bytes(total)) (\(Int(p.fraction * 100))%)"
                } else if p.segmentsTotal > 0 {
                    return "Segment \(p.segmentsDone)/\(p.segmentsTotal) · \(Formatters.bytes(p.bytesReceived))"
                }
                return Formatters.bytes(p.bytesReceived)
            }
        }
    }
}
