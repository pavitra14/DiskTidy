import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import DiskTidyCore

enum AppSection: String, CaseIterable, Identifiable {
    case cleanup, explorer, treemap, largeFiles, duplicates, changes, systemData, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanup: "Cleanup"
        case .explorer: "Explorer"
        case .treemap: "Treemap"
        case .largeFiles: "Large files"
        case .duplicates: "Duplicates"
        case .changes: "Changes"
        case .systemData: "System Data"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .cleanup: "sparkles"
        case .explorer: "folder"
        case .treemap: "square.grid.3x3.fill"
        case .largeFiles: "doc.badge.ellipsis"
        case .duplicates: "square.on.square"
        case .changes: "chart.line.uptrend.xyaxis"
        case .systemData: "internaldrive"
        case .settings: "gearshape"
        }
    }

    /// Matches `disktidy://open/<name>`.
    static func from(urlName: String) -> AppSection? {
        let n = urlName.lowercased().replacingOccurrences(of: "-", with: "")
        return allCases.first { $0.rawValue.lowercased() == n || $0.title.lowercased().replacingOccurrences(of: " ", with: "") == n }
    }
}

struct Settings: Codable, Equatable {
    var scanIntervalDays = 7
    var notifications = true
    var appUnusedDays = 90
    var projectStaleDays = 60
    var downloadOldDays = 60
    var autoClean = AutoCleanConfig()
}

struct ChangeRange: Equatable {
    var old: ScanInfo
    var new: ScanInfo
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // UserDefaults keys. These match earlier versions, so history and snoozes carry over.
    static let lastScanKey = "lastScanDate"
    static let sizesKey = "previousSizes"
    static let snoozedKey = "snoozedUntil"
    static let historyKey = "freeSpaceHistory"
    static let settingsKey = "settings.v1"

    @ObservationIgnored let env: Env
    @ObservationIgnored let isPreview: Bool
    @ObservationIgnored var index: Index?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored var entriesGeneration = 0

    // Navigation
    var section: AppSection = .cleanup
    /// Bumped to ask the always-present menu bar label to open the main window.
    var openWindowToken = 0

    // Rules
    var rules: [Rule] = []
    var ruleProblems: [String] = []

    // Cleanup
    var allSuggestions: [Suggestion] = []
    var scanSkipped: [SkippedPath] = []
    var isScanning = false
    var scanStatus = ""
    var disk = DiskInfo.current()
    var history: [HistoryPoint] = []
    var lastScan: Date?
    var snoozed: [String: Date] = [:]
    var categoryFilter: Category?
    /// The suggestion under the pointer: its slice of the storage bar lights up.
    var hoveredSuggestionID: String?
    var fullDiskAccess = FullDiskAccess.isGranted()
    var settings = Settings()
    var launchAtLogin = false
    var lastAutoClean: [AutoCleanResult] = []
    var toast: Toast?

    // Explorer
    var explorerScan: ScanInfo?
    var explorerScope: ExplorerScanner.Scope = .home
    var explorerPath = ""
    var explorerEntries: [FolderEntry] = []
    var explorerTotal: Int64 = 0
    var explorerSkipped: [SkippedPath] = []
    var isExploring = false
    var exploreProgress: WalkProgress?
    var explorerStale = false
    var largeFiles: [LargeFile] = []

    // Changes
    var changes: [FolderChange] = []
    var changeRange: ChangeRange?

    // Duplicates
    var dupeRoots: [URL] = []
    var dupeGroups: [DuplicateGroup] = []
    var dupeKeep: [String: String] = [:]
    var isFindingDupes = false
    var dupeStatus = ""
    var dupeSearched = false

    // System Data and volumes
    var systemData: SystemDataReport?
    var isAnalyzingSystem = false
    var volumes: [VolumeInfo] = []

    init(env: Env = .live, preview: Bool = false) {
        self.env = env
        self.isPreview = preview
        guard !preview else { return }
        let (rules, problems) = RuleLoader.loadAll(env: env, builtInURL: RuleLoader.locateBuiltIn())
        self.rules = rules
        self.ruleProblems = problems
        self.index = try? Index(url: Index.defaultURL(env: env))
        self.lastScan = UserDefaults.standard.object(forKey: Self.lastScanKey) as? Date
        self.snoozed = Self.loadSnoozed()
        self.history = Self.loadHistory()
        self.settings = Self.loadSettings()
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        self.volumes = Volumes.mounted()
    }

    // MARK: Derived

    var thresholds: Thresholds {
        var t = Thresholds.fromEnvironment()
        t.appUnusedDays = settings.appUnusedDays
        t.projectStaleDays = settings.projectStaleDays
        t.downloadOldDays = settings.downloadOldDays
        return t
    }

    var nextScan: Date? { lastScan?.addingTimeInterval(Double(settings.scanIntervalDays) * 86_400) }

    var suggestions: [Suggestion] {
        let now = Date()
        return allSuggestions.filter { (snoozed[$0.id] ?? .distantPast) <= now }
    }
    var visibleSuggestions: [Suggestion] {
        guard let c = categoryFilter else { return suggestions }
        return suggestions.filter { $0.category == c }
    }
    var hiddenCount: Int { allSuggestions.count - suggestions.count }

    /// The list is grouped, not tagged: the top few safe items under "Start here", the rest below.
    var startHere: [Suggestion] { visibleSuggestions.filter { recommendedIDs.contains($0.id) } }
    var moreToReview: [Suggestion] { visibleSuggestions.filter { !recommendedIDs.contains($0.id) } }
    var clearableSegments: [StorageBar.Segment] { safeSuggestions.map { StorageBar.Segment(id: $0.id, bytes: $0.bytes) } }
    var safeSuggestions: [Suggestion] { suggestions.filter { $0.risk == .safe && $0.bytes > 0 } }
    var totalReclaimable: Int64 { safeSuggestions.reduce(0) { $0 + $1.bytes } }
    var totalFound: Int64 { suggestions.reduce(0) { $0 + $1.bytes } }

    /// The top three safe, worthwhile items by score.
    var recommendedIDs: Set<String> {
        Set(suggestions.filter { $0.risk == .safe && $0.bytes >= RuleLoader.minimumBytes }.prefix(3).map(\.id))
    }

    var fastestGrower: Suggestion? {
        suggestions.filter { ($0.growth ?? 0) > 50 << 20 }.max { ($0.growth ?? 0) < ($1.growth ?? 0) }
    }

    var trendText: String? {
        guard history.count >= 2, let last = history.last else { return nil }
        let prev = history[history.count - 2]
        let delta = last.free - prev.free
        let days = Int(last.date.timeIntervalSince(prev.date) / 86_400)
        let since = days == 0 ? "the previous scan today" : "\(days) day\(days == 1 ? "" : "s") ago"
        return "Free space \(delta >= 0 ? "up" : "down") \(formatBytes(abs(delta))) since \(since)"
    }

    /// Categories present in the current suggestions, with their totals, for the filter chips.
    var categoryTotals: [(category: Category, count: Int, bytes: Int64)] {
        Category.allCases.compactMap { c in
            let items = suggestions.filter { $0.category == c }
            return items.isEmpty ? nil : (c, items.count, items.reduce(0) { $0 + $1.bytes })
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isPreview else { return }
        requestNotificationPermission()
        restoreLatestExplore()
        checkSchedule()
        // Wake hourly; the scan itself only runs once the interval has passed.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSchedule() }
        }
    }

    private func checkSchedule() {
        if let next = nextScan, next > Date() { return }
        Task { await scan(weekly: true) }
    }

    func refreshAccessState() {
        guard !isPreview else { return }
        fullDiskAccess = FullDiskAccess.isGranted()
        volumes = Volumes.mounted()
        disk = DiskInfo.current()
    }

    // MARK: Scanning

    func scan(weekly: Bool = false) async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false; scanStatus = "" }
        refreshAccessState()

        scanStatus = "Checking known locations…"
        await refreshSuggestions()

        scanStatus = "Measuring your home folder…"
        await takeBackgroundSnapshot()

        recordHistory()
        lastScan = Date()
        UserDefaults.standard.set(lastScan, forKey: Self.lastScanKey)
        if weekly {
            await runAutoCleanIfEnabled()
            postNotification()
        }
    }

    /// Re-runs only the cleanup suggestions (no home snapshot, no history point). Used after Undo.
    func refreshSuggestions() async {
        let env = self.env, rules = self.rules, th = thresholds, fda = fullDiskAccess
        let report = await Task.detached { CleanupScanner(env: env, rules: rules, thresholds: th, fullDiskAccess: fda).scan() }.value
        applyReport(report)
    }

    /// Folders outside the home folder the user has chosen to work in (a picked drive or folder, duplicate-search
    /// roots). Never "/" itself. The safety policy still refuses these roots themselves.
    var extraAllowedRoots: [String] {
        var roots = dupeRoots.map(\.path)
        if let r = explorerScan?.root, r != "/", !r.hasPrefix(env.home.path + "/"), r != env.home.path { roots.append(r) }
        return roots
    }

    private func applyReport(_ report: ScanReport) {
        var found = report.suggestions
        // Compare with the previous scan so we can show what's growing.
        let previous = UserDefaults.standard.dictionary(forKey: Self.sizesKey) as? [String: Int64] ?? [:]
        for i in found.indices {
            if let old = previous[found[i].id] { found[i].growth = found[i].bytes - old }
        }
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.bytes) }), forKey: Self.sizesKey)
        found.sort { $0.score > $1.score }
        withAnimation(.spring(duration: 0.5)) {
            allSuggestions = found
            scanSkipped = report.skipped
        }
        disk = DiskInfo.current()
    }

    /// The weekly (and "Scan now") home snapshot. Skips Desktop and Documents so an unattended scan
    /// never triggers a privacy prompt, and powers the Changes view.
    private func takeBackgroundSnapshot() async {
        guard let idx = index else { return }
        let env = self.env, fda = fullDiskAccess
        _ = await Task.detached {
            ExplorerScanner(env: env, fullDiskAccess: fda).scan(.home, variant: .background, index: idx, progress: nil)
        }.value
        refreshChanges()
    }

    func refreshChanges() {
        guard let idx = index, let pair = idx.comparablePair(root: env.home.path) else {
            changes = []; changeRange = nil; return
        }
        changeRange = ChangeRange(old: pair.old, new: pair.new)
        changes = idx.changes(old: pair.old.id, new: pair.new.id)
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

    static func loadSnoozed() -> [String: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: snoozedKey) as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    static func saveSnoozed(_ d: [String: Date]) {
        UserDefaults.standard.set(d.mapValues { $0.timeIntervalSince1970 }, forKey: snoozedKey)
    }

    // MARK: History and settings

    static func loadHistory() -> [HistoryPoint] {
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
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: Self.historyKey) }
    }

    static func loadSettings() -> Settings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }

    func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Login item change failed: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Toasts

    func showToast(_ message: String, isError: Bool = false, undo: [TrashRecord] = []) {
        let t = Toast(message: message, isError: isError, undoRecords: undo)
        withAnimation(.spring(duration: 0.4)) { toast = t }
        let id = t.id
        Task {
            try? await Task.sleep(for: .seconds(8))
            if self.toast?.id == id { withAnimation(.easeOut(duration: 0.3)) { self.toast = nil } }
        }
    }

    func dismissToast() { withAnimation(.easeOut(duration: 0.25)) { toast = nil } }
}
