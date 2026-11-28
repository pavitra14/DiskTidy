import AppKit
import Foundation
import Observation
import ServiceManagement
import UserNotifications

@MainActor
@Observable
final class AppModel {
    static let interval: TimeInterval = 7 * 24 * 60 * 60
    private static let lastScanKey = "lastScanDate"
    private static let sizesKey = "previousSizes"
    private static let snoozedKey = "snoozedUntil"
    private static let historyKey = "freeSpaceHistory"
    /// Only interrupt the user when there's something worth their time.
    private static let notifyThreshold: Int64 = 2 * 1024 * 1024 * 1024
    private static let lowDiskFraction = 0.15
    private static let growthThreshold: Int64 = 50 * 1024 * 1024

    var allSuggestions: [Suggestion] = []
    var disk = Scanner.diskInfo()
    var isScanning = false
    var lastScan: Date? = UserDefaults.standard.object(forKey: AppModel.lastScanKey) as? Date
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var snoozed: [String: Date] = AppModel.loadSnoozed()
    var history: [HistoryPoint] = AppModel.loadHistory()
    var folders: [FolderUsage] = []
    var isAnalyzingFolders = false
    var foldersLoaded = false

    private var timer: Timer?

    // MARK: Derived state

    var nextScan: Date? { lastScan?.addingTimeInterval(Self.interval) }

    /// Suggestions the user hasn't snoozed or dismissed, best first.
    var suggestions: [Suggestion] {
        let now = Date()
        return allSuggestions.filter { (snoozed[$0.id] ?? .distantPast) <= now }
    }
    var hiddenCount: Int { allSuggestions.count - suggestions.count }

    /// Safe items with a known size: what "clear all safe" would touch.
    var safeSuggestions: [Suggestion] { suggestions.filter { $0.risk == .safe && $0.bytes > 0 } }
    var totalReclaimable: Int64 { safeSuggestions.reduce(0) { $0 + $1.bytes } }

    /// Top three safe, worthwhile items by score.
    var recommendedIDs: Set<String> {
        Set(suggestions.filter { $0.risk == .safe && $0.bytes >= Rules.minimumBytes }.prefix(3).map(\.id))
    }

    var fastestGrower: Suggestion? {
        suggestions.filter { ($0.growth ?? 0) > Self.growthThreshold }.max { ($0.growth ?? 0) < ($1.growth ?? 0) }
    }

    var trendText: String? {
        guard history.count >= 2, let last = history.last else { return nil }
        let prev = history[history.count - 2]
        let delta = last.free - prev.free
        let days = Int(last.date.timeIntervalSince(prev.date) / 86_400)
        let since = days == 0 ? "the previous scan today" : "\(days) day\(days == 1 ? "" : "s") ago"
        return "Free space \(delta >= 0 ? "up" : "down") \(formatBytes(abs(delta))) since \(since)"
    }

    // MARK: Lifecycle

    func start() {
        requestNotificationPermission()
        checkSchedule()
        // Wake hourly; the scan itself only runs once 7 days have passed.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSchedule() }
        }
    }

    private func checkSchedule() {
        if let next = nextScan, next > Date() { return }
        Task { await scan(notify: true) }
    }

    func scan(notify: Bool = false) async {
        guard !isScanning else { return }
        isScanning = true
        var found = await Scanner.scan()

        // Compare with the previous scan so we can show what's growing.
        let previous = UserDefaults.standard.dictionary(forKey: Self.sizesKey) as? [String: Int64] ?? [:]
        for i in found.indices {
            if let old = previous[found[i].id] { found[i].growth = found[i].bytes - old }
        }
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.bytes) }),
                                  forKey: Self.sizesKey)
        found.sort { $0.score > $1.score }

        allSuggestions = found
        disk = Scanner.diskInfo()
        recordHistory()
        lastScan = Date()
        UserDefaults.standard.set(lastScan, forKey: Self.lastScanKey)
        isScanning = false
        if notify { postNotification() }
    }

    func analyzeFolders() async {
        guard !isAnalyzingFolders else { return }
        isAnalyzingFolders = true
        folders = await Scanner.biggestFolders()
        foldersLoaded = true
        isAnalyzingFolders = false
    }

    // MARK: Snooze / dismiss

    func snooze(_ s: Suggestion, days: Int = 30) {
        snoozed[s.id] = Date().addingTimeInterval(Double(days) * 86_400)
        Self.saveSnoozed(snoozed)
    }

    func neverSuggest(_ s: Suggestion) {
        snoozed[s.id] = .distantFuture
        Self.saveSnoozed(snoozed)
    }

    func resetHidden() {
        snoozed = [:]
        Self.saveSnoozed(snoozed)
    }

    private static func loadSnoozed() -> [String: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: snoozedKey) as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    private static func saveSnoozed(_ d: [String: Date]) {
        UserDefaults.standard.set(d.mapValues { $0.timeIntervalSince1970 }, forKey: snoozedKey)
    }

    // MARK: History

    private static func loadHistory() -> [HistoryPoint] {
        guard let data = UserDefaults.standard.data(forKey: historyKey) else { return [] }
        return (try? JSONDecoder().decode([HistoryPoint].self, from: data)) ?? []
    }

    private func recordHistory() {
        let point = HistoryPoint(date: Date(), free: disk.free, total: disk.total)
        // Repeated manual scans within an hour just update the latest point.
        if let last = history.last, point.date.timeIntervalSince(last.date) < 3600 {
            history[history.count - 1] = point
        } else {
            history.append(point)
        }
        history = Array(history.suffix(60))
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }

    // MARK: Actions

    func runInTerminal(_ command: String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var allSafeCommand: String { safeSuggestions.map(\.command).joined(separator: "; ") }

    func copyAllSafe() { copy(allSafeCommand) }

    /// Opens Terminal with every safe command, after the user confirms the exact list.
    func runAllSafe() {
        let items = safeSuggestions
        guard !items.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Run \(items.count) safe cleanup\(items.count == 1 ? "" : "s")?"
        alert.informativeText = items.map { "• \($0.title) (\(formatBytes($0.bytes)))" }.joined(separator: "\n")
            + "\n\nThey run in Terminal so you can watch. About \(formatBytes(totalReclaimable)) will be freed."
        alert.addButton(withTitle: "Run in Terminal")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { runInTerminal(allSafeCommand) }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Login item change failed: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Notifications

    private var canNotify: Bool { Bundle.main.bundleIdentifier != nil }

    private func requestNotificationPermission() {
        guard canNotify else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func postNotification() {
        guard canNotify, !suggestions.isEmpty else { return }
        let total = suggestions.reduce(0) { $0 + $1.bytes }
        let lowDisk = disk.total > 0 && Double(disk.free) / Double(disk.total) < Self.lowDiskFraction
        guard total >= Self.notifyThreshold || lowDisk else { return }
        let content = UNMutableNotificationContent()
        content.title = lowDisk ? "Your disk is getting full" : "Weekly disk check"
        content.body = "\(formatBytes(total)) can be reclaimed (\(formatBytes(totalReclaimable)) safely). Open DiskTidy for the commands."
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
