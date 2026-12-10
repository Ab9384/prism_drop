import SwiftUI
import AppKit

/// Password creation / unlock sheet for PrismDrop's AES-256 Encrypted Vault.
struct VaultAuthSheet: View {
    @Bindable var vault: VaultManager
    @Environment(\.dismiss) private var dismiss

    private enum Field: Hashable { case password, confirm }

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var showPassword = false
    @State private var showConfirm = false
    @State private var errorText: String?
    @State private var attemptedSubmit = false
    @FocusState private var focusedField: Field?

    private var isSetup: Bool { !vault.isInitialized }

    // MARK: - Live Validation

    private var hasMinLength: Bool { password.count >= 6 }
    private var hasNoEdgeSpaces: Bool { password == password.trimmingCharacters(in: .whitespaces) }
    private var hasMixedStrength: Bool {
        let hasLetter = password.rangeOfCharacter(from: .letters) != nil
        let hasDigitOrSymbol = password.rangeOfCharacter(from: .decimalDigits) != nil
            || password.rangeOfCharacter(from: .punctuationCharacters.union(.symbols)) != nil
        return hasLetter && hasDigitOrSymbol
    }
    private var passwordsMatch: Bool { !confirmPassword.isEmpty && password == confirmPassword }
    private var showMismatchError: Bool {
        isSetup && (!confirmPassword.isEmpty || attemptedSubmit) && password != confirmPassword
    }
    private var showLengthError: Bool {
        isSetup && (!password.isEmpty || attemptedSubmit) && !hasMinLength
    }
    private var showSpaceError: Bool {
        isSetup && !password.isEmpty && !hasNoEdgeSpaces
    }

    private var strengthLevel: Int {
        guard !password.isEmpty else { return 0 }
        if password.count < 6 { return 1 }
        var score = 2
        if password.count >= 8 && hasMixedStrength { score = 3 }
        if password.count >= 12 && hasMixedStrength
            && password.rangeOfCharacter(from: .uppercaseLetters) != nil
            && password.rangeOfCharacter(from: .lowercaseLetters) != nil {
            score = 4
        }
        return score
    }

    private var strengthLabel: String {
        switch strengthLevel {
        case 1: "Too short"
        case 2: "Fair"
        case 3: "Good"
        case 4: "Strong"
        default: ""
        }
    }

    private var strengthColor: Color {
        switch strengthLevel {
        case 1: .red
        case 2: .orange
        case 3: VaultTheme.gold
        case 4: .green
        default: .secondary
        }
    }

    private var canSubmit: Bool {
        guard !vault.isBusy else { return false }
        if isSetup {
            return hasMinLength && hasNoEdgeSpaces && passwordsMatch
        } else {
            return !password.isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            // MARK: Hero Header
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(VaultTheme.gold.opacity(0.14))
                        .frame(width: 72, height: 72)
                        .blur(radius: 10)

                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [VaultTheme.graphite, Color(red: 0.10, green: 0.11, blue: 0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [VaultTheme.gold.opacity(0.75), VaultTheme.goldDeep.opacity(0.25)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1.2
                                )
                        )
                        .frame(width: 56, height: 56)
                        .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)

                    Image(systemName: isSetup ? "lock.shield.fill" : "key.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [VaultTheme.gold, VaultTheme.goldDeep],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }

                VStack(spacing: 5) {
                    Text(isSetup ? "Create Encrypted Vault" : "Unlock Encrypted Vault")
                        .font(.title3.weight(.bold))

                    HStack(spacing: 6) {
                        GlassBadge(text: "AES-256 APFS", color: VaultTheme.gold)
                        GlassBadge(text: isSetup ? "ZERO-KNOWLEDGE" : "AUTO-LOCK", color: VaultTheme.titanium)
                    }

                    Text(isSetup
                         ? "Your password encrypts the vault locally and is never stored or recoverable."
                         : "Enter your vault password. The vault auto-locks when its Finder window closes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .padding(.top, 4)

            // MARK: Password Fields & Live Validation
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(isSetup ? "Vault Password" : "Password")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if isSetup && !password.isEmpty {
                            Text(strengthLabel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(strengthColor)
                        }
                    }

                    VaultPasswordField(
                        placeholder: isSetup ? "At least 6 characters" : "Enter vault password",
                        icon: "key.fill",
                        text: $password,
                        isRevealed: $showPassword,
                        isFocused: focusedField == .password,
                        state: passwordFieldState,
                        onSubmit: {
                            if isSetup {
                                focusedField = .confirm
                            } else {
                                submit()
                            }
                        }
                    )
                    .focused($focusedField, equals: .password)
                    .onChange(of: password) { _, _ in
                        if errorText != nil { errorText = nil }
                    }

                    if isSetup {
                        // 4-segment strength bar
                        HStack(spacing: 5) {
                            ForEach(1...4, id: \.self) { idx in
                                Capsule()
                                    .fill(idx <= strengthLevel ? strengthColor : Color.primary.opacity(0.10))
                                    .frame(height: 3.5)
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: strengthLevel)
                        .padding(.top, 2)

                        // Inline validation checklist
                        VStack(alignment: .leading, spacing: 4) {
                            ValidationRow(
                                text: "At least 6 characters",
                                met: hasMinLength,
                                showError: showLengthError
                            )
                            if showSpaceError {
                                ValidationRow(
                                    text: "Remove leading or trailing spaces",
                                    met: false,
                                    showError: true
                                )
                            } else {
                                ValidationRow(
                                    text: "Mix letters with numbers or symbols (recommended)",
                                    met: hasMixedStrength,
                                    showError: false,
                                    optional: true
                                )
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                if isSetup {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Confirm Password")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if passwordsMatch {
                                Label("Matches", systemImage: "checkmark.circle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                            } else if showMismatchError {
                                Label("Doesn't match", systemImage: "xmark.circle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.red)
                            }
                        }

                        VaultPasswordField(
                            placeholder: "Re-enter vault password",
                            icon: "checkmark.shield.fill",
                            text: $confirmPassword,
                            isRevealed: $showConfirm,
                            isFocused: focusedField == .confirm,
                            state: confirmFieldState,
                            onSubmit: { submit() }
                        )
                        .focused($focusedField, equals: .confirm)
                        .onChange(of: confirmPassword) { _, _ in
                            if errorText != nil { errorText = nil }
                        }
                    }
                }
            }

            // MARK: Error Banner
            if let errorText {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.32), lineWidth: 1)
                )
            }

            Divider().opacity(0.35)

            // MARK: Action Bar
            HStack(spacing: 10) {
                if vault.isBusy {
                    ProgressView().controlSize(.small)
                    Text(isSetup ? "Creating AES-256 vault…" : "Unlocking…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    vault.showingAuthSheet = false
                    dismiss()
                }
                .buttonStyle(GlassPillButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button {
                    submit()
                } label: {
                    Label(isSetup ? "Create & Unlock" : "Unlock Vault", systemImage: "lock.open.fill")
                }
                .buttonStyle(GlassPillButtonStyle(prominent: true, tint: VaultTheme.goldDeep))
                .opacity(canSubmit ? 1 : 0.45)
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                focusedField = .password
            }
        }
    }

    private var passwordFieldState: VaultFieldState {
        if showLengthError || showSpaceError || (!isSetup && errorText != nil) { return .error }
        if isSetup && hasMinLength && hasNoEdgeSpaces { return .valid }
        return .neutral
    }

    private var confirmFieldState: VaultFieldState {
        if showMismatchError { return .error }
        if passwordsMatch { return .valid }
        return .neutral
    }

    private func submit() {
        attemptedSubmit = true
        errorText = nil

        if isSetup {
            guard hasMinLength else {
                errorText = "Password must be at least 6 characters."
                focusedField = .password
                return
            }
            guard hasNoEdgeSpaces else {
                errorText = "Password cannot start or end with spaces."
                focusedField = .password
                return
            }
            guard passwordsMatch else {
                errorText = "Passwords do not match."
                focusedField = .confirm
                return
            }
        } else if password.isEmpty {
            errorText = "Please enter your vault password."
            focusedField = .password
            return
        }

        Task {
            do {
                if isSetup {
                    try await vault.createVault(password: password)
                } else {
                    try await vault.unlock(password: password)
                }
                password = ""
                confirmPassword = ""
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

// MARK: - Vault Auth Field Components

private enum VaultFieldState { case neutral, valid, error }

private struct VaultPasswordField: View {
    let placeholder: String
    let icon: String
    @Binding var text: String
    @Binding var isRevealed: Bool
    let isFocused: Bool
    let state: VaultFieldState
    let onSubmit: () -> Void

    private var borderColor: Color {
        switch state {
        case .error: return .red.opacity(0.8)
        case .valid: return isFocused ? VaultTheme.gold.opacity(0.9) : .green.opacity(0.55)
        case .neutral: return isFocused ? VaultTheme.gold.opacity(0.9) : Color.primary.opacity(0.14)
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isFocused ? VaultTheme.gold : .secondary)
                .frame(width: 16)

            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 13.5))
            .onSubmit(onSubmit)

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRevealed ? "Hide password" : "Show password")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isFocused || state == .error ? 1.4 : 1)
        )
        .shadow(color: isFocused ? VaultTheme.gold.opacity(0.18) : .clear, radius: 5)
        .animation(.easeInOut(duration: 0.16), value: isFocused)
        .animation(.easeInOut(duration: 0.16), value: state)
    }
}

private struct ValidationRow: View {
    let text: String
    let met: Bool
    let showError: Bool
    var optional: Bool = false

    private var iconColor: Color {
        if met { return .green }
        if showError { return .red }
        return Color.secondary.opacity(0.6)
    }

    private var labelColor: Color {
        if met { return Color.primary.opacity(0.85) }
        if showError { return .red }
        return .secondary
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: met ? "checkmark.circle.fill" : (showError ? "xmark.circle.fill" : "circle"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconColor)
            Text(text)
                .font(.caption2)
                .foregroundStyle(labelColor)
        }
    }
}

/// Dedicated Vault view shown when "Vault" is selected in the sidebar.
struct VaultDetailView: View {
    @Bindable var store: DownloadStore
    @Bindable var torrentStore: TorrentStore
    @Bindable var vault: VaultManager
    var downloadCard: (DownloadItem) -> AnyView

    @State private var importMessage: String?
    @State private var vaultCategory: AllCategoryTab = .all

    private var allVaultItems: [DownloadItem] {
        guard vault.isUnlocked else { return [] }
        return store.sort(store.items.filter { item in
            guard item.isIncognito else { return false }
            guard !store.searchText.isEmpty else { return true }
            return item.request.title.localizedCaseInsensitiveContains(store.searchText)
                || item.request.format.displayName.localizedCaseInsensitiveContains(store.searchText)
        })
    }

    private var allVaultTorrents: [TorrentItem] {
        guard vault.isUnlocked else { return [] }
        let base = torrentStore.vaultTorrents
        guard !store.searchText.isEmpty else { return base }
        return base.filter { $0.name.localizedCaseInsensitiveContains(store.searchText) }
    }

    private var inProgressVaultItems: [DownloadItem] {
        allVaultItems.filter { $0.status == .downloading || $0.status == .queued || $0.status == .paused }
    }

    private var vaultItems: [DownloadItem] {
        switch vaultCategory {
        case .inProgress: inProgressVaultItems
        case .videos: allVaultItems.filter { $0.category == .video }
        case .audio: allVaultItems.filter { $0.category == .audio }
        case .files: allVaultItems.filter(\.isGeneralFile)
        case .torrents: []
        case .all: allVaultItems
        }
    }

    private var displayedVaultTorrents: [TorrentItem] {
        switch vaultCategory {
        case .all, .torrents: allVaultTorrents
        case .inProgress: allVaultTorrents.filter { !$0.finished }
        default: []
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Vault status & controls bar (clean 2-row layout so title & badges never wrap)
            LiquidGlassCard(cornerRadius: 16, tint: vault.isUnlocked ? VaultTheme.titanium : nil) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [VaultTheme.graphite, Color(red: 0.11, green: 0.12, blue: 0.15)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(VaultTheme.gold.opacity(0.45), lineWidth: 1)
                                )
                                .frame(width: 42, height: 42)
                            Image(systemName: vault.isUnlocked ? "lock.open.fill" : "lock.shield.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(
                                    LinearGradient(colors: [VaultTheme.gold, VaultTheme.goldDeep], startPoint: .top, endPoint: .bottom)
                                )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                Text("Encrypted Vault")
                                    .font(.headline.weight(.bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                GlassBadge(text: "AES-256", color: VaultTheme.gold)
                                GlassBadge(
                                    text: vault.isUnlocked ? "UNLOCKED" : "LOCKED",
                                    color: vault.isUnlocked ? .green : VaultTheme.titanium
                                )
                                if vault.isWatchingFinder {
                                    GlassBadge(text: "AUTO-LOCK", color: .cyan)
                                }
                            }
                            Text(importMessage ?? vault.statusMessage ?? (vault.isUnlocked
                                 ? "Encrypted at rest with AES-256 APFS. Auto-locks when its Finder window closes."
                                 : "Enter your password to unlock. Auto-locks when its Finder window closes or Mac sleeps."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 8)

                        if !vault.isUnlocked {
                            Button {
                                vault.showingAuthSheet = true
                            } label: {
                                Label(vault.isInitialized ? "Unlock Vault" : "Set Up Vault", systemImage: "lock.open.fill")
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: VaultTheme.goldDeep))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if vault.isUnlocked {
                        Divider().opacity(0.3)

                        HStack(spacing: 8) {
                            Button {
                                vault.openInDedicatedFinderWindow()
                            } label: {
                                Label("Open in Finder", systemImage: "macwindow")
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: VaultTheme.goldDeep))
                            .fixedSize(horizontal: true, vertical: false)

                            Button {
                                importExternalFiles()
                            } label: {
                                Label("Import Files…", systemImage: "tray.and.arrow.down")
                            }
                            .buttonStyle(GlassPillButtonStyle())
                            .fixedSize(horizontal: true, vertical: false)

                            Spacer()

                            Button {
                                Task { await vault.lock(force: false) }
                            } label: {
                                Label("Lock Vault", systemImage: "lock.fill")
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: true, tint: VaultTheme.graphite))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .padding(14)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.4)

            if !vault.isUnlocked {
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(VaultTheme.gold.opacity(0.12))
                            .frame(width: 84, height: 84)
                            .overlay(Circle().strokeBorder(VaultTheme.gold.opacity(0.32), lineWidth: 1))
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(
                                LinearGradient(colors: [VaultTheme.gold, VaultTheme.goldDeep], startPoint: .top, endPoint: .bottom)
                            )
                    }
                    Text(vault.isInitialized ? "Vault Is Locked" : "No Encrypted Vault Yet")
                        .font(.title3.weight(.semibold))
                    Text("Incognito downloads are hidden while locked and encrypted with AES-256. Unlock to view, play, or open in a dedicated Finder window.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    Button {
                        vault.showingAuthSheet = true
                    } label: {
                        Label(vault.isInitialized ? "Unlock with Password" : "Create AES-256 Vault", systemImage: "key.fill")
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: true, tint: VaultTheme.goldDeep))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if allVaultItems.isEmpty && allVaultTorrents.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "lock.open.desktopcomputer")
                        .font(.system(size: 42))
                        .foregroundStyle(VaultTheme.gold)
                    Text("Vault Is Empty")
                        .font(.title3.weight(.semibold))
                    Text("Turn on Incognito mode in the toolbar, toggle \"Save to Encrypted Vault\" on any download, or move existing downloads into the vault.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Horizontal category strip inside Vault (always pinned to top)
                let vTabs: [AllCategoryTab] = AllCategoryTab.allCases
                let vCounts: [AllCategoryTab: Int] = [
                    .all: allVaultItems.count + allVaultTorrents.count,
                    .inProgress: inProgressVaultItems.count + allVaultTorrents.filter { !$0.finished }.count,
                    .videos: allVaultItems.filter { $0.category == .video }.count,
                    .audio: allVaultItems.filter { $0.category == .audio }.count,
                    .files: allVaultItems.filter(\.isGeneralFile).count,
                    .torrents: allVaultTorrents.count,
                ]
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(vTabs) { tab in
                            let c = vCounts[tab] ?? 0
                            let isSel = vaultCategory == tab
                            Button {
                                withAnimation(.spring(duration: 0.2)) { vaultCategory = tab }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: tab.icon).font(.caption.weight(.semibold))
                                    Text(tab.rawValue)
                                    if c > 0 {
                                        Text("\(c)")
                                            .font(.caption2.monospacedDigit().bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(isSel ? Color.white.opacity(0.24) : Color.primary.opacity(0.1), in: Capsule())
                                    }
                                }
                            }
                            .buttonStyle(GlassPillButtonStyle(prominent: isSel, tint: VaultTheme.goldDeep))
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }

                if vaultItems.isEmpty && displayedVaultTorrents.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: vaultCategory.icon)
                            .font(.system(size: 34))
                            .foregroundStyle(VaultTheme.titanium)
                        Text("No \(vaultCategory.rawValue) in Vault")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(vaultItems) { item in
                                downloadCard(item)
                            }
                            ForEach(displayedVaultTorrents) { torrent in
                                TorrentRowCard(item: torrent, store: torrentStore)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 18)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if vault.isUnlocked { store.syncVaultDiskFiles(vault: vault) }
        }
        .onChange(of: vault.isUnlocked) { _, unlocked in
            if unlocked { store.syncVaultDiskFiles(vault: vault) }
        }
    }

    private func importExternalFiles() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.prompt = "Move to Vault"
        guard p.runModal() == .OK else { return }
        var moved = 0
        for url in p.urls {
            if (try? vault.moveFileToVault(url, organizeByExtension: store.organizeByExtension)) != nil {
                moved += 1
            }
        }
        if moved > 0 {
            store.syncVaultDiskFiles(vault: vault)
            importMessage = "Moved \(moved) file\(moved == 1 ? "" : "s") into the encrypted vault."
        }
    }
}
