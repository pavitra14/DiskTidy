import Foundation

public enum Risk: String, Codable, CaseIterable, Sendable {
    case safe       // regenerated automatically
    case review     // fine, but look first
    case careful    // may delete data you want

    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// How costly it is to get something back once it's gone. Deliberately qualitative: real times vary
/// too much between machines to quote minutes.
public enum Rebuild: String, Codable, CaseIterable, Sendable {
    case fast       // seconds
    case minutes    // a build or a download
    case slow       // a long build, a large download, or a rebuilt VM

    public var label: String {
        switch self {
        case .fast: "Back in seconds"
        case .minutes: "Back in minutes"
        case .slow: "Slow to get back"
        }
    }
}

public enum Category: String, Codable, CaseIterable, Sendable {
    case system, devtools, ai, apps, downloads, projects, backups, other

    public var label: String {
        switch self {
        case .system: "System"
        case .devtools: "Developer"
        case .ai: "AI models"
        case .apps: "Apps"
        case .downloads: "Downloads"
        case .projects: "Projects"
        case .backups: "Backups"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .system: "gearshape"
        case .devtools: "hammer"
        case .ai: "cpu"
        case .apps: "square.grid.2x2"
        case .downloads: "arrow.down.circle"
        case .projects: "folder"
        case .backups: "externaldrive"
        case .other: "ellipsis.circle"
        }
    }
}

/// One concrete thing a suggestion would remove (a file or folder), shown as a checklist in the UI.
public struct SuggestionItem: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var bytes: Int64
    /// How to get it back, written to the removal log so you can rebuild later.
    public var hint: String?
    public var id: String { path }
    public init(path: String, bytes: Int64, hint: String? = nil) { self.path = path; self.bytes = bytes; self.hint = hint }
}

public struct Suggestion: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let command: String
    public var bytes: Int64
    public let risk: Risk
    public let category: Category
    /// Concrete items, when we can list them. These can be moved to the Trash from inside the app.
    public var items: [SuggestionItem]
    /// Change in size since the previous scan, if known.
    public var growth: Int64?
    /// True when `bytes` is an upper bound or couldn't be measured exactly.
    public var estimated: Bool
    /// True when a built-in auto-clean action exists for this suggestion.
    public var autoCleanable: Bool
    /// What it costs to regenerate, when known.
    public var rebuild: Rebuild?
    /// Name of a running tool that uses this (`Xcode`): clearing it now could disturb work in progress.
    public var busyWith: String?

    public init(id: String, title: String, detail: String, command: String, bytes: Int64,
                risk: Risk, category: Category, items: [SuggestionItem] = [], growth: Int64? = nil,
                estimated: Bool = false, autoCleanable: Bool = false, rebuild: Rebuild? = nil, busyWith: String? = nil) {
        self.id = id; self.title = title; self.detail = detail; self.command = command
        self.bytes = bytes; self.risk = risk; self.category = category; self.items = items
        self.growth = growth; self.estimated = estimated; self.autoCleanable = autoCleanable
        self.rebuild = rebuild; self.busyWith = busyWith
    }

    /// Local ranking, no network involved: big, safe and growing floats to the top.
    public var score: Double {
        let weight: Double
        switch risk { case .safe: weight = 1.0; case .review: weight = 0.5; case .careful: weight = 0.2 }
        let growing = (growth ?? 0) > 50 * 1024 * 1024 ? 1.3 : 1.0
        return Double(bytes) * weight * growing
    }
}

public struct HistoryPoint: Codable, Hashable, Identifiable, Sendable {
    public var date: Date
    public var free: Int64
    public var total: Int64
    public var id: Date { date }
    public init(date: Date, free: Int64, total: Int64) { self.date = date; self.free = free; self.total = total }
}

public struct DiskInfo: Sendable {
    public var total: Int64
    public var free: Int64
    /// Space macOS can reclaim on its own (purgeable), included in `free`.
    public var purgeable: Int64
    public var used: Int64 { total - free }
    public init(total: Int64, free: Int64, purgeable: Int64 = 0) {
        self.total = total; self.free = free; self.purgeable = purgeable
    }

    public static func current(path: String = "/") -> DiskInfo {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        let v = try? url.resourceValues(forKeys: keys)
        let total = Int64(v?.volumeTotalCapacity ?? 0)
        let important = v?.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(v?.volumeAvailableCapacity ?? 0)
        return DiskInfo(total: total, free: important, purgeable: max(0, important - plain))
    }
}

/// A folder we could not read, and why. Surfaced in the UI so a zero is never silent.
public struct SkippedPath: Codable, Hashable, Sendable {
    public var path: String
    public var reason: String
    public init(path: String, reason: String) { self.path = path; self.reason = reason }
}

public struct ScanReport: Sendable {
    public var suggestions: [Suggestion]
    public var skipped: [SkippedPath]
    public var duration: TimeInterval
    public var cancelled: Bool = false
    /// Every repository and build-output folder found under the project roots.
    public var projects: [DevProject] = []
}

public func formatBytes(_ b: Int64) -> String {
    b == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
