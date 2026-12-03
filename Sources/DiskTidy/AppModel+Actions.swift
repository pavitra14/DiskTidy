import AppKit
import Foundation
import SwiftUI
import UserNotifications
import DiskTidyCore

// Everything that changes something on disk, plus notifications and the URL scheme.
extension AppModel {
    // MARK: Trash (one path for everything)

    /// Moves paths to the Trash through the safety gate. Root-owned apps fall back to Finder, which
    /// asks for a password; those can only be restored with Finder's Put Back.
    func moveToTrash(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        let env = self.env
        let policy = SafetyPolicy(env: env, allowedRoots: extraAllowedRoots, scanRoot: explorerScan?.root)
        let trasher = Trasher(env: env, policy: policy)
        let urls = paths.map { URL(fileURLWithPath: $0) }
        // How to get each thing back, if we know, goes into the removal log next to its size.
        var hints: [String: String] = [:]
        for s in allSuggestions { for i in s.items { if let h = i.hint { hints[i.path] = h } } }
        for p in projects { for a in p.artifacts where hints[a.path] == nil { hints[a.path] = "\(a.kind): \(a.hint)" } }
        let (done, failed) = await Task.detached { trasher.trash(urls, hints: hints) }.value

        var finderTrashed: [String] = []
        var reallyFailed: [TrashFailure] = []
        for f in failed {
            let looksLikePermission = f.reason.contains("513") || f.reason.lowercased().contains("permission")
            if f.path.hasPrefix("/Applications/"), looksLikePermission, policy.isAllowed(URL(fileURLWithPath: f.path)),
               finderTrash(f.path) {
                finderTrashed.append(f.path)
            } else {
                reallyFailed.append(f)
            }
        }

        let removed = done.map(\.original) + finderTrashed
        applyTrashed(removed, records: done)
        let freed = done.reduce(Int64(0)) { $0 + $1.bytes }
        if !removed.isEmpty {
            var message = "Moved \(removed.count) item\(removed.count == 1 ? "" : "s") to the Trash"
            if freed > 0 { message += " (\(formatBytes(freed)))" }
            if !finderTrashed.isEmpty { message += ". Restore apps with Put Back in the Trash." }
            showToast(message, undo: done)
        }
        if !reallyFailed.isEmpty {
            let why = reallyFailed[0].reason
            showToast("Couldn't move \(reallyFailed.count) item\(reallyFailed.count == 1 ? "" : "s"): \(why)", isError: true)
        }
        disk = DiskInfo.current()
    }

    /// Finder can trash root-owned apps (after a password prompt). Returns true on success.
    private func finderTrash(_ path: String) -> Bool {
        var error: NSDictionary?
        NSAppleScript(source: Shell.finderTrashScript([path]))?.executeAndReturnError(&error)
        return error == nil
    }

    /// Updates every list that might mention a path that is now gone, without rescanning.
    private func applyTrashed(_ paths: [String], records: [TrashRecord]) {
        guard !paths.isEmpty else { return }
        let gone = Set(paths)
        func isGone(_ p: String) -> Bool { gone.contains { p == $0 || p.hasPrefix($0 + "/") } }

        hoveredSuggestionID = nil
        withAnimation(.easeOut(duration: 0.3)) {
            // Cleanup suggestions: drop removed items; a suggestion with nothing left disappears.
            var updated: [Suggestion] = []
            for var s in allSuggestions {
                guard !s.items.isEmpty else { updated.append(s); continue }
                s.items.removeAll { isGone($0.path) }
                if s.items.isEmpty { continue }
                s.bytes = s.items.reduce(0) { $0 + $1.bytes }
                updated.append(s)
            }
            allSuggestions = updated

            // Projects: take removed build output out of the totals.
            for i in projects.indices {
                let gone = projects[i].artifacts.filter { isGone($0.path) }
                guard !gone.isEmpty else { continue }
                let removed = gone.reduce(Int64(0)) { $0 + $1.bytes }
                projects[i].artifacts.removeAll { isGone($0.path) }
                projects[i].totalBytes = max(0, projects[i].totalBytes - removed)
            }

            largeFiles.removeAll { isGone($0.path) }
            for g in dupeGroups.indices { dupeGroups[g].files.removeAll { isGone($0.path) } }
            dupeGroups.removeAll { $0.files.count < 2 }

            // Explorer: subtract from the saved scan so sizes stay right without a rescan.
            if let scan = explorerScan, let idx = index {
                for r in records where r.original.hasPrefix(scan.root == "/" ? "/" : scan.root + "/") {
                    idx.removeEntry(scan: scan.id, path: r.original, bytes: r.bytes)
                }
                explorerEntries.removeAll { isGone($0.path) }
            }
        }
        if explorerScan != nil { reloadEntries() }
    }

    func undo(_ records: [TrashRecord]) async {
        let env = self.env
        let trasher = Trasher(env: env, policy: SafetyPolicy(env: env, allowedRoots: extraAllowedRoots))
        let failed = await Task.detached { () -> Int in
            var n = 0
            for r in records { do { try trasher.undo(r) } catch { n += 1 } }
            return n
        }.value
        dismissToast()
        showToast(failed == 0 ? "Put \(records.count) item\(records.count == 1 ? "" : "s") back." :
                    "Restored \(records.count - failed); \(failed) couldn't be put back.", isError: failed > 0)
        explorerStale = explorerScan != nil
        Task { await refreshSuggestions() }   // suggestions only: no new home snapshot
    }

    func trashSelected(of s: Suggestion, paths: Set<String>) async {
        await moveToTrash(s.items.map(\.path).filter { paths.contains($0) })
    }

    // MARK: Terminal

    func cancelDuplicates() { dupeToken?.cancel() }

    func runInTerminal(_ command: String) {
        var error: NSDictionary?
        NSAppleScript(source: Shell.terminalScript(running: command))?.executeAndReturnError(&error)
    }

    private var allSafeCommand: String { safeSuggestions.filter { $0.items.isEmpty }.map(\.command).joined(separator: "; ") }

    func copyAllSafe() { copyToPasteboard(allSafeCommand) }

    /// Opens Terminal with every safe command, after the user confirms the exact list.
    func runAllSafe() {
        let items = safeSuggestions.filter { $0.items.isEmpty }
        guard !items.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Run \(items.count) safe cleanup\(items.count == 1 ? "" : "s")?"
        alert.informativeText = items.map { "• \($0.title) (\(formatBytes($0.bytes)))" }.joined(separator: "\n")
            + "\n\nThey run in Terminal so you can watch."
        alert.addButton(withTitle: "Run in Terminal")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { runInTerminal(allSafeCommand) }
    }

    // MARK: Duplicates

    func chooseDuplicateFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Search"
        panel.message = "Choose folders to search for duplicate files."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        dupeRoots = panel.urls.map { $0.standardizedFileURL }
        dupeGroups = []; dupeSearched = false
    }

    func findDuplicates() async {
        guard !isFindingDupes, !dupeRoots.isEmpty else { return }
        isFindingDupes = true
        dupeStatus = "Comparing files…"
        let roots = dupeRoots
        let token = CancelToken()
        dupeToken = token
        let groups = await Task.detached { DuplicateFinder().find(roots: roots, cancel: token) }.value
        dupeToken = nil
        if token.isCancelled {
            isFindingDupes = false; dupeStatus = ""
            showToast("Search cancelled. Nothing was changed.")
            return
        }
        withAnimation(.spring(duration: 0.4)) {
            dupeGroups = groups
            dupeKeep = Dictionary(uniqueKeysWithValues: groups.compactMap { g in
                g.files.min { $0.mtime < $1.mtime }.map { (g.id, $0.path) }   // keep the oldest: usually the original
            })
        }
        dupeSearched = true
        isFindingDupes = false
        dupeStatus = ""
    }

    func keepPath(for g: DuplicateGroup) -> String { dupeKeep[g.id] ?? g.files.first?.path ?? "" }

    /// Keep one copy, move the rest to the Trash.
    func trashDuplicates(_ g: DuplicateGroup) async {
        let keep = keepPath(for: g)
        await moveToTrash(g.files.map(\.path).filter { $0 != keep })
    }

    /// Advanced: replace the other copies with APFS clones of the kept one (same content, no extra space).
    func replaceWithClones(_ g: DuplicateGroup) async {
        let keep = URL(fileURLWithPath: keepPath(for: g))
        let others = g.files.map { URL(fileURLWithPath: $0.path) }.filter { $0 != keep }
        let policy = SafetyPolicy(env: env, allowedRoots: extraAllowedRoots)
        let (ok, failed) = await Task.detached { () -> (Int, [String]) in
            var ok = 0; var failed: [String] = []
            for o in others {
                do { try DuplicateFinder().cloneReplace(keep: keep, replace: o, policy: policy); ok += 1 }
                catch { failed.append("\(error)") }
            }
            return (ok, failed)
        }.value
        if ok > 0 { withAnimation { dupeGroups.removeAll { $0.id == g.id } } }
        if failed.isEmpty { showToast("Replaced \(ok) cop\(ok == 1 ? "y" : "ies") with clones. Both names still work.") }
        else { showToast("\(ok) replaced, \(failed.count) skipped: \(failed[0])", isError: true) }
        disk = DiskInfo.current()
    }

    // MARK: Auto-clean

    func runAutoCleanIfEnabled() async {
        guard settings.autoClean.enabled, !settings.autoClean.ruleIDs.isEmpty else { return }
        let env = self.env, rules = self.rules, config = settings.autoClean
        let results = await Task.detached { AutoCleaner(env: env, rules: rules).run(config: config, dryRun: false) }.value
        lastAutoClean = results
        let freed = results.reduce(Int64(0)) { $0 + $1.freed }
        if freed > 0 { showToast("Auto-clean freed \(formatBytes(freed)).") }
    }

    var autoCleanEligible: [Rule] { AutoCleaner(env: env, rules: rules).eligible() }

    // MARK: Notifications

    private var canNotify: Bool { Bundle.main.bundleIdentifier != nil }

    func requestNotificationPermission() {
        guard canNotify else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func postNotification() {
        guard canNotify else { return }
        let decision = NotificationPolicy.decide(enabled: settings.notifications, totalFound: totalFound, free: disk.free,
                                                 total: disk.total, hasSuggestions: !suggestions.isEmpty, growthAlert: devGrower != nil)
        guard decision.notify else { return }
        let lowDisk = decision.lowDisk
        let content = UNMutableNotificationContent()
        content.title = lowDisk ? "Your disk is getting full" : "Weekly disk check"
        if let g = devGrower, let growth = g.growth {
            content.title = "\(g.title) is growing"
            content.body = "It grew \(formatBytes(growth)) since the last scan. \(formatBytes(totalReclaimable)) can be cleared safely. Open DiskTidy to review."
        } else {
            content.body = "\(formatBytes(totalFound)) can be reclaimed (\(formatBytes(totalReclaimable)) safely). Open DiskTidy to review."
        }
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: URL scheme: disktidy://scan, disktidy://open/<section>

    func handle(url: URL) {
        guard url.scheme == "disktidy" else { return }
        switch url.host {
        case "scan":
            openWindowToken += 1
            section = .cleanup
            Task { await scan() }
        case "open":
            let name = url.pathComponents.dropFirst().first ?? ""
            if let s = AppSection.from(urlName: name) { section = s }
            openWindowToken += 1
        default:
            break
        }
    }
}
