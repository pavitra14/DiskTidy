import Foundation
import CoreServices

/// Settings for the "unused" heuristics.
enum Thresholds {
    // DISKTIDY_APP_DAYS lets you tune (or test) the cutoff without rebuilding.
    static let appUnusedDays = Int(ProcessInfo.processInfo.environment["DISKTIDY_APP_DAYS"] ?? "") ?? 90
    static let appMinBytes: Int64 = 50 * 1024 * 1024
    static let downloadOldDays = 60
    static let installerDays = 7
    static let projectStaleDays = Int(ProcessInfo.processInfo.environment["DISKTIDY_PROJECT_DAYS"] ?? "") ?? 60
    static let projectMinBytes: Int64 = 50 * 1024 * 1024
}

extension Scanner {
    // MARK: Unused apps

    /// Apps in /Applications and ~/Applications that Spotlight says haven't been opened recently.
    /// Deleting goes through Finder, so the app lands in the Trash and can be restored.
    static func unusedApps() -> [Suggestion] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(Thresholds.appUnusedDays) * 86_400)
        let dirs = ["/Applications", home.appendingPathComponent("Applications").path]
        var out: [Suggestion] = []

        for dir in dirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names where name.hasSuffix(".app") {
                let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
                // Skip Apple's own apps, and anything we can't identify.
                guard let bid = Bundle(url: url)?.bundleIdentifier, !bid.hasPrefix("com.apple.") else { continue }
                // Never suggest removing ourselves.
                guard bid != Bundle.main.bundleIdentifier else { continue }

                let attrs = spotlightDates(url)
                // Last opened; if never opened, fall back to when it was installed.
                guard let reference = attrs.lastUsed ?? attrs.added ?? creationDate(url),
                      reference < cutoff else { continue }

                let bytes = size(of: url.path)
                guard bytes >= Thresholds.appMinBytes else { continue }

                let days = Int(Date().timeIntervalSince(reference) / 86_400)
                let when = attrs.lastUsed != nil ? "Last opened \(days) days ago." : "Never opened; installed \(days) days ago."
                let appName = String(name.dropLast(".app".count))

                // Data the app left in ~/Library. It's removed along with the app, permanently.
                let left = leftovers(appName: appName, bundleID: bid)
                let leftBytes = left.map { size(of: $0) }.reduce(0, +)
                var command = trashCommand(for: url.path)
                var detail = "\(when) The app goes to the Trash (restorable)."
                if !left.isEmpty {
                    command += " && rm -rf " + left.map(shellQuote).joined(separator: " ")
                    detail += " Also permanently removes \(formatBytes(leftBytes)) of its data in ~/Library."
                }
                out.append(Suggestion(id: "app-" + bid, title: appName, detail: detail,
                                      command: command, bytes: bytes + leftBytes, risk: .review))
            }
        }
        return out
    }

    private static func spotlightDates(_ url: URL) -> (lastUsed: Date?, added: Date?) {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return (nil, nil) }
        let used = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        let added = MDItemCopyAttribute(item, kMDItemDateAdded) as? Date
        return (used, added)
    }

    private static func creationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    /// `osascript` one-liner asking Finder to move a path to the Trash.
    private static func trashCommand(for path: String) -> String {
        let appleScriptSafe = path.replacingOccurrences(of: "\\", with: "\\\\")
                                  .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Finder\" to delete POSIX file \"\(appleScriptSafe)\""
        return "osascript -e '" + script.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Downloads

    /// Two buckets: stale installers (.dmg/.pkg), and everything else that hasn't been touched in a while.
    /// The commands move items to the Trash instead of deleting them.
    static func staleDownloads() -> [Suggestion] {
        let fm = FileManager.default
        let dir = home.appendingPathComponent("Downloads")
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }

        let now = Date()
        var installers: [URL] = []
        var old: [URL] = []
        for url in items {
            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { continue }
            let ageDays = now.timeIntervalSince(modified) / 86_400
            let ext = url.pathExtension.lowercased()
            if ext == "dmg" || ext == "pkg" {
                if ageDays > Double(Thresholds.installerDays) { installers.append(url) }
            } else if ageDays > Double(Thresholds.downloadOldDays) {
                old.append(url)
            }
        }

        var out: [Suggestion] = []
        let installerBytes = installers.map { size(of: $0.path) }.reduce(0, +)
        if installerBytes >= Rules.minimumBytes {
            out.append(Suggestion(
                id: "dl-installers", title: "Old installers in Downloads (\(installers.count))",
                detail: ".dmg and .pkg files older than \(Thresholds.installerDays) days. Already installed, so rarely needed. Moves them to the Trash.",
                command: "find ~/Downloads -maxdepth 1 -type f \\( -name '*.dmg' -o -name '*.pkg' \\) -mtime +\(Thresholds.installerDays) -exec mv -n {} ~/.Trash/ \\;",
                bytes: installerBytes, risk: .safe))
        }
        let oldBytes = old.map { size(of: $0.path) }.reduce(0, +)
        if oldBytes >= Rules.minimumBytes {
            out.append(Suggestion(
                id: "dl-old", title: "Untouched Downloads (\(old.count) items)",
                detail: "Files and folders not modified in \(Thresholds.downloadOldDays)+ days, excluding installers. Moves them to the Trash.",
                command: "find ~/Downloads -mindepth 1 -maxdepth 1 ! -name '.*' ! -name '*.dmg' ! -name '*.pkg' -mtime +\(Thresholds.downloadOldDays) -exec mv -n {} ~/.Trash/ \\;",
                bytes: oldBytes, risk: .review))
        }
        return out
    }
}
