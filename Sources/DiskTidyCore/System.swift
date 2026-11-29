import Foundation
import Darwin

// MARK: - Full Disk Access

public enum FullDiskAccess {
    public static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    /// Full Disk Access is granted if we can open the system TCC database for reading.
    public static func isGranted() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }
}

// MARK: - Volumes

public struct VolumeInfo: Identifiable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var total: Int64
    public var free: Int64
    public var isInternal: Bool
    public var isBoot: Bool
    public var id: String { path }
    public var used: Int64 { total - free }
}

public enum Volumes {
    public static func mounted() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.volumeIsLocal == true, v.volumeIsBrowsable != false,
                  !url.path.hasPrefix("/System/Volumes") else { continue }
            out.append(VolumeInfo(name: v.volumeName ?? url.lastPathComponent, path: url.path,
                                  total: Int64(v.volumeTotalCapacity ?? 0),
                                  free: v.volumeAvailableCapacityForImportantUsage ?? 0,
                                  isInternal: v.volumeIsInternal ?? false, isBoot: url.path == "/"))
        }
        return out.sorted { ($0.isBoot ? 0 : 1, $0.name) < ($1.isBoot ? 0 : 1, $1.name) }
    }
}

// MARK: - System Data explainer

public struct SystemDataItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var detail: String
    /// nil means we couldn't measure it (see `needsAccess`).
    public var bytes: Int64?
    public var needsAccess: Bool
    public init(id: String, label: String, detail: String, bytes: Int64?, needsAccess: Bool) {
        self.id = id; self.label = label; self.detail = detail; self.bytes = bytes; self.needsAccess = needsAccess
    }
}

public struct SystemDataReport: Sendable {
    public var disk: DiskInfo
    public var items: [SystemDataItem]
    public var snapshotCount: Int
    public init(disk: DiskInfo, items: [SystemDataItem], snapshotCount: Int) {
        self.disk = disk; self.items = items; self.snapshotCount = snapshotCount
    }
    public var measuredBytes: Int64 { items.compactMap(\.bytes).reduce(0, +) }
}

/// "System Data" in macOS storage settings is a catch-all. This lists what we can measure that
/// usually lives in it, and says plainly what we can't see.
public struct SystemDataAnalyzer: Sendable {
    public var env: Env
    public var walker: TreeScanner
    /// The per-user temp folder's parent (`/var/folders/xx/yyyy`). Injectable for tests.
    public var tempRoot: String
    public var fullDiskAccess: Bool

    public init(env: Env, walker: TreeScanner = FTSWalker(),
                tempRoot: String = (NSTemporaryDirectory() as NSString).deletingLastPathComponent,
                fullDiskAccess: Bool = FullDiskAccess.isGranted()) {
        self.env = env; self.walker = walker; self.tempRoot = tempRoot; self.fullDiskAccess = fullDiskAccess
    }

    public func analyze() -> SystemDataReport {
        let spec: [(id: String, label: String, detail: String, paths: [String])] = [
            ("user-caches", "Your caches", "App caches in ~/Library/Caches.", ["~/Library/Caches"]),
            ("system-caches", "System caches", "Shared caches in /Library/Caches.", ["/Library/Caches"]),
            ("temp", "Temporary files", "Per-user temp and cache folders under /var/folders.", [tempRoot]),
            ("logs", "Logs", "User and system logs.", ["~/Library/Logs", "/Library/Logs", "/private/var/log"]),
            ("swap", "Virtual memory", "Swap files macOS uses when memory is full. Managed by the system.", ["/private/var/vm"]),
            ("xcode", "Xcode and simulators", "DerivedData, device support, archives and simulators.",
             ["~/Library/Developer/Xcode", "~/Library/Developer/CoreSimulator"]),
            ("backups", "Device backups", "iPhone and iPad backups made by Finder.", ["~/Library/Application Support/MobileSync"]),
            ("mail", "Mail", "Messages and attachments stored by Mail.", ["~/Library/Mail"]),
            ("messages", "Messages", "Message history and attachments.", ["~/Library/Messages"]),
            ("docker", "Docker", "Docker Desktop's disk image and data.", ["~/Library/Containers/com.docker.docker"]),
        ]
        var items: [SystemDataItem] = []
        let protected = WalkOptions.protectedFolders(env: env)
        for s in spec {
            var total: Int64 = 0
            var existing = false
            var blocked = false
            for raw in s.paths {
                for p in env.expand(raw) where FileManager.default.fileExists(atPath: p) {
                    existing = true
                    // Another app's container or the user's Mail: reading it from here would pop a privacy
                    // prompt, so without Full Disk Access we say so instead of looking.
                    let isProtected = protected.contains { p == $0 || p.hasPrefix($0 + "/") }
                    if (isProtected && !fullDiskAccess) || access(p, R_OK) != 0 { blocked = true; continue }
                    total += walker.size(of: p)
                }
            }
            guard existing else { continue }
            items.append(SystemDataItem(id: s.id, label: s.label, detail: s.detail,
                                        bytes: blocked && total == 0 ? nil : total, needsAccess: blocked))
        }
        items.sort { ($0.bytes ?? -1) > ($1.bytes ?? -1) }

        let snaps = Shell.run(["/usr/bin/tmutil", "listlocalsnapshots", "/"], home: env.home)?
            .stdout.split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }.count ?? 0
        return SystemDataReport(disk: DiskInfo.current(), items: items, snapshotCount: snaps)
    }
}

// MARK: - Explorer scan (walk + remap + save)

public struct ExplorerScanner: Sendable {
    public enum Scope: Hashable, Sendable {
        case home
        case wholeDisk
        case folder(String)
    }

    public static let dataVolume = "/System/Volumes/Data"

    public var env: Env
    public var walker: TreeScanner
    public var fullDiskAccess: Bool

    public init(env: Env, walker: TreeScanner = FTSWalker(), fullDiskAccess: Bool = FullDiskAccess.isGranted()) {
        self.env = env; self.walker = walker; self.fullDiskAccess = fullDiskAccess
    }

    public func rootPath(for scope: Scope) -> String {
        switch scope {
        case .home: env.home.path
        case .wholeDisk: "/"
        case .folder(let p): p
        }
    }

    /// Walks the scope, rewrites Data-volume paths back to the paths users know, and optionally
    /// stores the result in the index. "Entire disk" walks `/System/Volumes/Data` directly because
    /// `FTS_XDEV` from `/` would stop at the firmlinks.
    public func scan(_ scope: Scope, variant: ScanVariant = .full, index: Index?,
                     progress: (@Sendable (WalkProgress) -> Void)? = nil) -> (result: WalkResult, scanID: Int64?) {
        var options = WalkOptions()
        let walkRoot = scope == .wholeDisk ? Self.dataVolume : rootPath(for: scope)
        func addSkips(_ paths: [String], reason: String) {
            for p in paths {
                options.skip[p] = reason
                if scope == .wholeDisk { options.skip[Self.dataVolume + p] = reason }
            }
        }
        if !fullDiskAccess { addSkips(Array(WalkOptions.protectedFolders(env: env)), reason: "needs Full Disk Access") }
        // The weekly scan runs unattended, so it must not wander into folders that trigger privacy prompts.
        if variant == .background {
            addSkips([env.path("Desktop"), env.path("Documents")], reason: "not part of the background scan")
        }
        let started = env.now()
        var result = walker.scan(root: URL(fileURLWithPath: walkRoot), options: options, progress: progress)
        if scope == .wholeDisk { result = Self.remap(result, stripping: Self.dataVolume) }
        if result.skipped.count > 2000 { result.skipped = Array(result.skipped.prefix(2000)) }
        let id = result.cancelled ? nil : try? index?.save(result, started: started, finished: env.now(), variant: variant, fullDiskAccess: fullDiskAccess)
        return (result, id)
    }

    /// `/System/Volumes/Data/Users/me` → `/Users/me`; the volume root itself becomes `/`.
    static func remap(_ r: WalkResult, stripping prefix: String) -> WalkResult {
        func fix(_ p: String) -> String {
            if p == prefix { return "/" }
            return p.hasPrefix(prefix + "/") ? String(p.dropFirst(prefix.count)) : p
        }
        var out = r
        out.root = fix(r.root)
        out.dirs = r.dirs.map { DirRecord(path: fix($0.path), parent: fix($0.parent), bytes: $0.bytes, files: $0.files) }
        out.topFiles = r.topFiles.map { FileRecord(path: fix($0.path), bytes: $0.bytes, mtime: $0.mtime) }
        out.skipped = r.skipped.map { SkippedPath(path: fix($0.path), reason: $0.reason) }
        return out
    }
}
