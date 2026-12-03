import Foundation

/// The single gate every destructive action passes through (Trash, duplicates, auto-clean,
/// orphan cleanup). It resolves the real path and refuses anything that is not clearly the user's
/// own data or a regenerable cache.
public struct SafetyPolicy: Sendable {
    public enum Violation: Error, Equatable, CustomStringConvertible, Sendable {
        case notAbsolute
        case parentTraversal
        case tooShallow(String)
        case protectedPath(String)
        case outsideAllowedArea(String)

        public var description: String {
            switch self {
            case .notAbsolute: "path is not absolute"
            case .parentTraversal: "path contains .."
            case .tooShallow(let p): "\(p) is too close to the root"
            case .protectedPath(let p): "\(p) is protected"
            case .outsideAllowedArea(let p): "\(p) is outside the folders DiskTidy may change"
            }
        }
    }

    public var env: Env
    /// Extra roots the user picked in an open panel (an external drive, a project folder).
    public var allowedRoots: [String]
    /// The folder the current explorer scan started from. Never deletable itself.
    public var scanRoot: String?

    public init(env: Env, allowedRoots: [String] = [], scanRoot: String? = nil) {
        self.env = env
        self.allowedRoots = allowedRoots
        self.scanRoot = scanRoot
    }

    /// Returns the resolved URL if the action is allowed, otherwise throws why not.
    /// The leaf is not resolved, so trashing a symlink trashes the link rather than its target.
    @discardableResult
    public func check(_ url: URL) throws -> URL {
        let raw = url.path
        guard raw.hasPrefix("/") else { throw Violation.notAbsolute }
        if raw.split(separator: "/").contains("..") { throw Violation.parentTraversal }

        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let resolved = (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
        // Apps sit directly in /Applications (two components); everything else must be deeper.
        let minDepth = resolved.hasPrefix("/Applications/") ? 2 : 3
        if resolved.split(separator: "/").count < minDepth { throw Violation.tooShallow(resolved) }

        let home = env.home.resolvingSymlinksInPath().path
        func h(_ rel: String) -> String { home + "/" + rel }

        let exactDeny: Set<String> = [
            "/", "/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private", "/var",
            "/etc", "/Users", "/Volumes", "/opt", "/cores",
            home, h("Library"), h("Desktop"), h("Documents"), h("Downloads"), h("Movies"), h("Music"),
            h("Pictures"), h("Applications"), h("Public"), h(".Trash"),
        ]
        if exactDeny.contains(resolved) || resolved == scanRoot || allowedRoots.contains(resolved) {
            throw Violation.protectedPath(resolved)
        }
        // Credentials and cloud-synced data: deleting these is never a "cleanup".
        let denyTrees = [h(".ssh"), h(".gnupg"), h("Library/Keychains"), h("Library/Mobile Documents"),
                         h("Library/CloudStorage"), h("Library/Application Support/com.apple.TCC")]
        if denyTrees.contains(where: { resolved == $0 || resolved.hasPrefix($0 + "/") }) {
            throw Violation.protectedPath(resolved)
        }

        // Everything directly inside ~/Library (Application Support, Preferences, Caches, Containers…)
        // is a whole category, not an item. Only their contents can be removed.
        if parent == h("Library") || resolved == "/Applications/Utilities" { throw Violation.protectedPath(resolved) }
        // Apple's own apps are part of the system, wherever they sit.
        if let id = Self.appBundleID(at: resolved), id.lowercased().hasPrefix("com.apple.") {
            throw Violation.protectedPath(resolved)
        }

        let roots = [home, "/Applications"] + allowedRoots
        guard roots.contains(where: { resolved.hasPrefix($0 + "/") }) else {
            throw Violation.outsideAllowedArea(resolved)
        }
        return URL(fileURLWithPath: resolved)
    }

    public func isAllowed(_ url: URL) -> Bool { (try? check(url)) != nil }

    /// The bundle id of an `.app` at `path`, or nil if it isn't an app bundle.
    static func appBundleID(at path: String) -> String? {
        guard path.hasSuffix(".app") else { return nil }
        let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        return plist?["CFBundleIdentifier"] as? String
    }
}

public struct TrashRecord: Codable, Hashable, Sendable, Identifiable {
    public var original: String
    public var trashed: String
    public var bytes: Int64
    public var date: Date
    public var id: String { trashed }
}

public struct TrashFailure: Hashable, Sendable {
    public var path: String
    public var reason: String
}

/// Moves items to the Trash, logs every action, and can put things back.
public final class Trasher: @unchecked Sendable {
    public let env: Env
    public var policy: SafetyPolicy
    private let walker: TreeScanner
    /// Overridable so tests don't fill the real Trash.
    public var move: @Sendable (URL) throws -> URL = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return (result as URL?) ?? url
    }

    public init(env: Env, policy: SafetyPolicy, walker: TreeScanner = FTSWalker()) {
        self.env = env; self.policy = policy; self.walker = walker
    }

    /// `hints` (path → how to get it back) go into the removal log next to the size.
    public func trash(_ urls: [URL], hints: [String: String] = [:]) -> (done: [TrashRecord], failed: [TrashFailure]) {
        var done: [TrashRecord] = []
        var failed: [TrashFailure] = []
        for url in urls {
            do {
                let safe = try policy.check(url)
                guard FileManager.default.fileExists(atPath: safe.path) || isSymlink(safe) else {
                    failed.append(TrashFailure(path: url.path, reason: "no longer exists")); continue
                }
                let bytes = walker.size(of: safe.path)
                let trashed = try move(safe)
                let rec = TrashRecord(original: safe.path, trashed: trashed.path, bytes: bytes, date: env.now())
                done.append(rec)
                var fields: [String: Any] = ["action": "trash", "path": rec.original, "trashed": rec.trashed, "bytes": bytes]
                if let hint = hints[url.path] ?? hints[safe.path] { fields["restore"] = hint }
                log(fields)
            } catch {
                failed.append(TrashFailure(path: url.path, reason: "\(error)"))
                log(["action": "trash-refused", "path": url.path, "reason": "\(error)"])
            }
        }
        return (done, failed)
    }

    /// Puts an item back where it was. Refuses to overwrite anything.
    public func undo(_ rec: TrashRecord) throws {
        let original = URL(fileURLWithPath: rec.original)
        try policy.check(original)
        guard !FileManager.default.fileExists(atPath: rec.original) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: rec.trashed, toPath: rec.original)
        log(["action": "undo", "path": rec.original, "trashed": rec.trashed])
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    func log(_ fields: [String: Any]) { ActionLog.append(fields, file: "actions.log", env: env) }
}

/// Append-only JSON-lines log in ~/Library/Logs/DiskTidy.
public enum ActionLog {
    public static func append(_ fields: [String: Any], file: String, env: Env) {
        var f = fields
        f["time"] = ISO8601DateFormatter().string(from: env.now())
        guard let data = try? JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: env.logDir, withIntermediateDirectories: true)
        let url = env.logDir.appendingPathComponent(file)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data + Data("\n".utf8))
        } else {
            try? (data + Data("\n".utf8)).write(to: url)
        }
    }
}
