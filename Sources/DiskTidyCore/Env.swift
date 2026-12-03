import Foundation
import CoreServices
import Darwin

/// Everything a scan needs to know about the machine. Tests build one that points at a temp
/// folder with a fake clock, so no test ever touches the real home directory.
public struct Env: Sendable {
    public var home: URL
    public var applicationDirs: [URL]
    public var now: @Sendable () -> Date
    /// Asks LaunchServices whether any app with this bundle id is registered anywhere on the Mac.
    /// Tests default to "no", the real one is used by `Env.live`.
    public var isRegistered: @Sendable (String) -> Bool
    /// True if a process with this executable name (`Xcode`, `com.docker.backend`) is running right now.
    /// Tests default to "no", so they never depend on what the machine happens to be running.
    public var isRunning: @Sendable (String) -> Bool

    public init(home: URL, applicationDirs: [URL]? = nil, now: @escaping @Sendable () -> Date = { Date() },
                isRegistered: @escaping @Sendable (String) -> Bool = { _ in false },
                isRunning: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.home = home
        self.applicationDirs = applicationDirs ?? [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications"),
        ]
        self.now = now
        self.isRegistered = isRegistered
        self.isRunning = isRunning
    }

    public static var live: Env {
        Env(home: FileManager.default.homeDirectoryForCurrentUser, isRegistered: { id in
            guard let urls = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] else { return false }
            return !urls.isEmpty
        }, isRunning: { name in RunningProcesses.contains(name) })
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

/// Names of the executables running right now, read once every few seconds however many rules ask.
enum RunningProcesses {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stamp = Date.distantPast
    nonisolated(unsafe) private static var names = Set<String>()

    static func contains(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if Date().timeIntervalSince(stamp) > 5 { names = snapshot(); stamp = Date() }
        return names.contains(name)
    }

    static func snapshot() -> Set<String> {
        let count = Int(proc_listallpids(nil, 0))
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: count + 64)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var out = Set<String>()
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(max(0, got)) where pid > 0 {
            let n = proc_pidpath(pid, &buf, UInt32(buf.count))
            if n > 0 { out.insert((String(cString: buf) as NSString).lastPathComponent) }
        }
        return out
    }
}
