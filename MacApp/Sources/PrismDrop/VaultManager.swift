import Foundation
import AppKit
import MediaEngine

/// Manages PrismDrop's AES-256 encrypted APFS sparsebundle Vault.
///
/// Security properties:
/// - Real kernel-level AES-256 encryption via macOS `hdiutil` (`APFS`, `SPARSEBUNDLE`).
/// - Vault bundle is stored hidden (`~/.vault.sparsebundle` + `chflags hidden`).
/// - Password is NEVER stored on disk; unlocking requires entering the password.
/// - Mounted with `-nobrowse` so it doesn't clutter the Desktop or Finder sidebar.
/// - "Open Vault in Finder" opens a dedicated Finder window and starts a live
///   watcher that automatically detaches & locks the vault the moment that Finder
///   window/tab is closed (without quitting Finder), as well as on sleep or quit.
@MainActor
@Observable
final class VaultManager {
    var isInitialized: Bool = false
    var isUnlocked: Bool = false
    var isBusy: Bool = false
    var statusMessage: String?
    var lastError: String?
    var isWatchingFinder: Bool = false

    /// Set by DownloadStore so auto-lock waits if an incognito download is actively writing.
    var hasActiveIncognitoDownloads: () -> Bool = { false }

    /// Pending action to run immediately after the user unlocks the vault.
    var showingAuthSheet = false
    private var pendingAfterUnlock: (() -> Void)?
    private var finderWatchTask: Task<Void, Never>?
    private var lockPendingAfterDownloads = false

    var vaultBundleURL: URL {
        let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSup.appending(path: "PrismDrop/.vault.sparsebundle")
    }

    var mountURL: URL {
        let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSup.appending(path: "PrismDrop/.vault-mount", directoryHint: .isDirectory)
    }

    var torrentsMountURL: URL {
        mountURL.appending(path: "Torrents", directoryHint: .isDirectory)
    }

    init() {
        refreshState()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.lock(force: true)
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lockSyncForTermination()
            }
        }
    }

    func refreshState() {
        isInitialized = FileManager.default.fileExists(atPath: vaultBundleURL.path)
        isUnlocked = isCurrentlyMounted()
    }

    private func isCurrentlyMounted() -> Bool {
        // Check if mountURL is an active mount point (device ID differs from parent)
        guard FileManager.default.fileExists(atPath: mountURL.path),
              let child = try? FileManager.default.attributesOfItem(atPath: mountURL.path)[.systemNumber] as? Int,
              let parent = try? FileManager.default.attributesOfItem(atPath: mountURL.deletingLastPathComponent().path)[.systemNumber] as? Int else {
            return false
        }
        return child != parent
    }

    /// Prompts the user to create or unlock the vault, then runs `action` once unlocked.
    func requireUnlocked(then action: @escaping () -> Void) {
        refreshState()
        if isUnlocked {
            action()
        } else {
            pendingAfterUnlock = action
            showingAuthSheet = true
        }
    }

    // MARK: Create & Unlock (AES-256)

    func createVault(password: String) async throws {
        guard password.count >= 6 else {
            throw NSError(domain: "PrismDropVault", code: 1, userInfo: [NSLocalizedDescriptionKey: "Password must be at least 6 characters."])
        }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        let parent = vaultBundleURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: vaultBundleURL.path) {
            try await unlock(password: password)
            return
        }

        let args = [
            "create",
            "-size", "500g",              // sparse: uses ~0 MB until files are added
            "-type", "SPARSEBUNDLE",
            "-fs", "APFS",
            "-volname", "PrismDrop Vault",
            "-encryption", "AES-256",
            "-stdinpass",
            vaultBundleURL.path
        ]
        let (ok, err) = try await runHdiutil(args: args, stdinPassword: password)
        guard ok else {
            lastError = err.isEmpty ? "Failed to create encrypted vault." : err
            throw NSError(domain: "PrismDropVault", code: 2, userInfo: [NSLocalizedDescriptionKey: lastError!])
        }

        // Hide the sparsebundle in Finder
        _ = try? await runProcess("/usr/bin/chflags", args: ["hidden", vaultBundleURL.path])
        isInitialized = true
        try await unlock(password: password)
    }

    func unlock(password: String) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)
        if isCurrentlyMounted() {
            isUnlocked = true
            finishUnlockCallback()
            return
        }

        let args = [
            "attach",
            vaultBundleURL.path,
            "-mountpoint", mountURL.path,
            "-nobrowse",
            "-stdinpass"
        ]
        let (ok, err) = try await runHdiutil(args: args, stdinPassword: password)
        guard ok else {
            let msg = err.localizedCaseInsensitiveContains("Authentication error")
                ? "Incorrect vault password."
                : (err.isEmpty ? "Could not unlock vault." : err)
            lastError = msg
            throw NSError(domain: "PrismDropVault", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        // Ensure Torrents subfolder exists inside the encrypted vault
        try? FileManager.default.createDirectory(at: torrentsMountURL, withIntermediateDirectories: true)
        isUnlocked = true
        statusMessage = "Vault unlocked (AES-256)"
        finishUnlockCallback()
    }

    private func finishUnlockCallback() {
        let cb = pendingAfterUnlock
        pendingAfterUnlock = nil
        showingAuthSheet = false
        cb?()
    }

    // MARK: Lock & Auto-Lock

    func lock(force: Bool = false) async {
        finderWatchTask?.cancel()
        finderWatchTask = nil
        isWatchingFinder = false

        guard isCurrentlyMounted() else {
            isUnlocked = false
            return
        }
        if !force && hasActiveIncognitoDownloads() {
            lockPendingAfterDownloads = true
            statusMessage = "Will auto-lock once incognito download finishes"
            return
        }

        isBusy = true
        defer { isBusy = false }
        lockPendingAfterDownloads = false

        // Close any Finder window still showing the vault first
        _ = try? await runAppleScript(closeVaultFinderWindowsScript())

        var args = ["detach", mountURL.path]
        if force { args.append("-force") }
        let (ok, _) = (try? await runHdiutil(args: args, stdinPassword: nil)) ?? (false, "")
        if !ok {
            _ = try? await runHdiutil(args: ["detach", "-force", mountURL.path], stdinPassword: nil)
        }
        isUnlocked = isCurrentlyMounted()
        statusMessage = isUnlocked ? "Could not unmount (file in use)" : "Vault locked"
    }

    func notifyIncognitoDownloadsChanged() {
        if lockPendingAfterDownloads && !hasActiveIncognitoDownloads() {
            Task { await lock(force: false) }
        }
    }

    private func lockSyncForTermination() {
        finderWatchTask?.cancel()
        guard isCurrentlyMounted() else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["detach", "-force", mountURL.path]
        try? p.run()
        p.waitUntilExit()
    }

    // MARK: Open Dedicated Finder Window + Tab/Window Close Watcher

    func openInDedicatedFinderWindow() {
        requireUnlocked { [weak self] in
            Task { @MainActor [weak self] in
                await self?.launchFinderWindowAndWatch()
            }
        }
    }

    private func launchFinderWindowAndWatch() async {
        guard isUnlocked else { return }
        let pathEsc = mountURL.path.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Finder"
            activate
            set vaultFolder to (POSIX file "\(pathEsc)") as alias
            set w to make new Finder window to vaultFolder
            set bounds of w to {160, 120, 1040, 700}
            return id of w
        end tell
        """
        let rawID = (try? await runAppleScript(script))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let windowID = rawID.flatMap(Int.init)
        startFinderCloseWatcher(windowID: windowID)
    }

    private func startFinderCloseWatcher(windowID: Int? = nil) {
        finderWatchTask?.cancel()
        isWatchingFinder = true
        statusMessage = "Vault open in Finder — auto-locks when closed"
        let targetPath = mountURL.path

        finderWatchTask = Task { [weak self] in
            // Give Finder ~2s to finish opening the window
            try? await Task.sleep(for: .seconds(2))
            var consecutiveMisses = 0
            while !Task.isCancelled {
                guard let self, self.isUnlocked else { break }
                let stillOpen = await self.isVaultOpenInAnyFinderWindow(targetPath: targetPath, windowID: windowID)
                if stillOpen {
                    consecutiveMisses = 0
                } else {
                    consecutiveMisses += 1
                    // Require 2 consecutive misses so navigating into subfolders never triggers a false lock
                    if consecutiveMisses >= 2 {
                        await self.lock(force: false)
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(1200))
            }
            await MainActor.run { [weak self] in
                self?.isWatchingFinder = false
            }
        }
    }

    private func isVaultOpenInAnyFinderWindow(targetPath: String, windowID: Int?) async -> Bool {
        let esc = targetPath.replacingOccurrences(of: "\"", with: "\\\"")
        let mountName = mountURL.lastPathComponent
        let winIDCheck: String
        if let windowID {
            winIDCheck = """
                try
                    if (id of w) is \(windowID) then
                        -- Tracked vault window still exists; verify it hasn't navigated away from the vault
                        set u to ""
                        try
                            set u to (URL of (target of w)) as text
                        end try
                        if u is "" or u contains "\(mountName)" or u contains "PrismDrop%20Vault" or u contains "PrismDrop Vault" then
                            set found to true
                            exit repeat
                        end if
                    end if
                end try
            """
        } else {
            winIDCheck = ""
        }

        let script = """
        tell application "Finder"
            set found to false
            repeat with w in Finder windows
                \(winIDCheck)
                try
                    set u to (URL of (target of w)) as text
                    if u contains "\(mountName)" or u contains "PrismDrop%20Vault" or u contains "PrismDrop Vault" then
                        set found to true
                        exit repeat
                    end if
                end try
                try
                    set p to POSIX path of (target of w as alias)
                    if p starts with "\(esc)" or p contains "\(mountName)" or p starts with "/Volumes/PrismDrop Vault" then
                        set found to true
                        exit repeat
                    end if
                end try
            end repeat
            return found
        end tell
        """
        let out = (try? await runAppleScript(script))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // If AppleScript Automation permission was denied (empty output), don't immediately lock out the user
        guard let out, !out.isEmpty else { return true }
        return out == "true"
    }

    private func closeVaultFinderWindowsScript() -> String {
        let esc = mountURL.path.replacingOccurrences(of: "\"", with: "\\\"")
        let mountName = mountURL.lastPathComponent
        return """
        tell application "Finder"
            repeat with w in (every Finder window)
                set shouldClose to false
                try
                    set u to (URL of (target of w)) as text
                    if u contains "\(mountName)" or u contains "PrismDrop%20Vault" or u contains "PrismDrop Vault" then
                        set shouldClose to true
                    end if
                end try
                if not shouldClose then
                    try
                        set p to POSIX path of (target of w as alias)
                        if p starts with "\(esc)" or p contains "\(mountName)" or p starts with "/Volumes/PrismDrop Vault" then
                            set shouldClose to true
                        end if
                    end try
                end if
                if shouldClose then
                    try
                        close w
                    end try
                end if
            end repeat
        end tell
        """
    }

    // MARK: Move Existing File Into Encrypted Vault

    /// Moves an already-downloaded file into `<Vault>/<EXT>/` (preserving extension categories)
    /// and removes the original from the public Downloads folder.
    func moveFileToVault(_ sourceURL: URL, organizeByExtension: Bool) throws -> URL {
        guard isUnlocked else {
            throw NSError(domain: "PrismDropVault", code: 4, userInfo: [NSLocalizedDescriptionKey: "Vault is locked."])
        }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw NSError(domain: "PrismDropVault", code: 5, userInfo: [NSLocalizedDescriptionKey: "File no longer exists on disk."])
        }
        let ext = sourceURL.pathExtension
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let destDir: URL
        if organizeByExtension, !ext.isEmpty {
            destDir = mountURL.appending(path: ext.uppercased(), directoryHint: .isDirectory)
        } else {
            destDir = mountURL
        }
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = DownloadRunner.uniqueURL(in: destDir, base: baseName, ext: ext.isEmpty ? "bin" : ext)

        // Cross-volume move: copy into encrypted APFS volume, then delete unencrypted original
        try FileManager.default.copyItem(at: sourceURL, to: destURL)
        try FileManager.default.removeItem(at: sourceURL)
        return destURL
    }

    // MARK: Subprocess Helpers

    private func runHdiutil(args: [String], stdinPassword: String?) async throws -> (Bool, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        let errPipe = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe

        if let stdinPassword {
            let inPipe = Pipe()
            p.standardInput = inPipe
            try p.run()
            if let data = (stdinPassword + "\0").data(using: .utf8) {
                inPipe.fileHandleForWriting.write(data)
            }
            try? inPipe.fileHandleForWriting.close()
        } else {
            try p.run()
        }

        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: (p.terminationStatus == 0, String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
    }

    private func runProcess(_ path: String, args: [String]) async throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                p.waitUntilExit()
                cont.resume(returning: p.terminationStatus == 0)
            }
        }
    }

    private func runAppleScript(_ source: String) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", source]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }
}
