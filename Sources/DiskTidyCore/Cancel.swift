import Foundation

/// Cooperative cancellation for the synchronous scanners. The UI flips it from the main thread; the
/// walker and scanners look at it as they go and stop early. Anything produced after it is set must be
/// discarded by the caller, so a cancelled scan never saves or shows partial numbers.
public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    public init() {}

    public func cancel() {
        lock.lock(); flag = true; lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }
}

/// Pure helpers for list interaction, kept out of the views so they can be tested.
public enum ListNavigation {
    /// The id one step up (`-1`) or down (`+1`) from `current`, clamped to the ends. With nothing
    /// focused, down starts at the first row and up at the last.
    public static func move(from current: String?, in ids: [String], by delta: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let i = ids.firstIndex(of: current) else { return delta >= 0 ? ids.first : ids.last }
        return ids[min(max(i + delta, 0), ids.count - 1)]
    }
}

public enum BarFocus {
    /// Whether the storage bar should dim its other slices: only when the highlighted row is itself a
    /// slice. Hovering a row that isn't on the bar (a Review or Careful item) must leave the bar alone.
    public static func isFocusing(_ highlighted: String?, among ids: [String]) -> Bool {
        guard let highlighted else { return false }
        return ids.contains(highlighted)
    }
}

public enum NotificationPolicy {
    /// Interrupt only when it's worth it: a lot to reclaim, or the disk is getting full.
    /// A developer folder that grows by this much between scans is worth a heads-up on its own.
    public static let growthAlertBytes: Int64 = 2 << 30

    public static func decide(enabled: Bool, totalFound: Int64, free: Int64, total: Int64, hasSuggestions: Bool,
                              threshold: Int64 = 2 << 30, lowDiskFraction: Double = 0.15,
                              growthAlert: Bool = false) -> (notify: Bool, lowDisk: Bool) {
        let low = total > 0 && Double(free) / Double(total) < lowDiskFraction
        guard enabled, hasSuggestions else { return (false, low) }
        return (totalFound >= threshold || low || growthAlert, low)
    }
}

public extension Shell {
    /// AppleScript that opens Terminal and runs `command`. Backslashes and quotes are escaped for an
    /// AppleScript string literal.
    static func terminalScript(running command: String) -> String {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "tell application \"Terminal\"\n activate\n do script \"\(escaped)\"\nend tell"
    }

    /// AppleScript asking Finder to move `paths` to the Trash.
    static func finderTrashScript(_ paths: [String]) -> String {
        func lit(_ p: String) -> String {
            "POSIX file \"" + p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let list = paths.map(lit).joined(separator: ", ")
        return "tell application \"Finder\" to delete " + (paths.count == 1 ? list : "{\(list)}")
    }
}
