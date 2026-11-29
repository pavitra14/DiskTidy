import Foundation
import CoreServices

/// Everything a scan needs to know about the machine. Tests build one that points at a temp
/// folder with a fake clock, so no test ever touches the real home directory.
public struct Env: Sendable {
    public var home: URL
    public var applicationDirs: [URL]
    public var now: @Sendable () -> Date
    /// Asks LaunchServices whether any app with this bundle id is registered anywhere on the Mac.
    /// Tests default to "no", the real one is used by `Env.live`.
    public var isRegistered: @Sendable (String) -> Bool

    public init(home: URL, applicationDirs: [URL]? = nil, now: @escaping @Sendable () -> Date = { Date() },
                isRegistered: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.home = home
        self.applicationDirs = applicationDirs ?? [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications"),
        ]
        self.now = now
        self.isRegistered = isRegistered
    }

    public static var live: Env {
        Env(home: FileManager.default.homeDirectoryForCurrentUser, isRegistered: { id in
            guard let urls = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] else { return false }
            return !urls.isEmpty
        })
    }

    public var supportDir: URL { home.appendingPathComponent("Library/Application Support/DiskTidy") }
    /// Under Application Support, not ~/Library/Logs: the "User logs" cleanup would otherwise delete our own action log.
    public var logDir: URL { supportDir.appendingPathComponent("logs") }
    public var userRulesDir: URL { supportDir.appendingPathComponent("rules.d") }

    public func path(_ relative: String) -> String { home.appendingPathComponent(relative).path }

    /// Expands a leading `~` and, if the path contains `*` or `?`, globs it.
    public func expand(_ raw: String) -> [String] {
        var p = raw
        if p == "~" { p = home.path } else if p.hasPrefix("~/") { p = home.path + String(p.dropFirst(1)) }
        guard p.contains("*") || p.contains("?") else { return [p] }
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(p, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }

    /// `/Users/me/Library` → `~/Library`.
    public func abbreviate(_ p: String) -> String {
        p == home.path ? "~" : (p.hasPrefix(home.path + "/") ? "~" + p.dropFirst(home.path.count) : p)
    }
}
