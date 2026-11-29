import Foundation
import Darwin

public struct DirRecord: Hashable, Sendable {
    public var path: String
    public var parent: String
    public var bytes: Int64
    public var files: Int
    public init(path: String, parent: String, bytes: Int64, files: Int) {
        self.path = path; self.parent = parent; self.bytes = bytes; self.files = files
    }
}

public struct FileRecord: Hashable, Sendable {
    public var path: String
    public var bytes: Int64
    public var mtime: Double
    public init(path: String, bytes: Int64, mtime: Double) { self.path = path; self.bytes = bytes; self.mtime = mtime }
}

public struct WalkProgress: Sendable {
    public var files: Int
    public var bytes: Int64
    public var current: String
}

public struct WalkOptions: Sendable {
    /// How many of the largest files to keep.
    public var topFiles = 500
    /// Folders smaller than this are not recorded individually (they still count toward their parents).
    public var minDirBytes: Int64 = 1 << 20
    /// Absolute folder paths to skip, each with the reason reported back (e.g. "needs Full Disk Access").
    public var skip: [String: String] = [:]
    public var crossVolumes = false
    public init() {}
}

public struct WalkResult: Sendable {
    public var root: String
    public var dirs: [DirRecord]
    public var topFiles: [FileRecord]
    public var totalBytes: Int64
    public var fileCount: Int
    public var skipped: [SkippedPath]
    public var duration: TimeInterval
    /// True when a cancel token stopped the walk. The numbers are then partial and must be discarded.
    public var cancelled: Bool = false
}

/// Anything that can measure a folder tree. `FTSWalker` is the default; a faster engine can replace
/// it without touching callers.
public protocol TreeScanner: Sendable {
    func scan(root: URL, options: WalkOptions, progress: (@Sendable (WalkProgress) -> Void)?) -> WalkResult
    func size(of path: String) -> Int64
}

/// `fts(3)` walker. Size is allocated size (`st_blocks * 512`), hard links are counted once,
/// symlinks are never followed and, unless asked, other volumes are not entered.
/// APFS clones are counted at full size, exactly as `du` does, and can't be detected cheaply.
public final class FTSWalker: TreeScanner, @unchecked Sendable {
    /// When set and cancelled, walks stop within a few hundred entries and results are partial.
    public var cancel: CancelToken?

    public init(cancel: CancelToken? = nil) { self.cancel = cancel }

    // MARK: Shared state

    private final class HardLinks: @unchecked Sendable {
        private struct Key: Hashable { var dev: Int32; var ino: UInt64 }
        private var seen = Set<Key>()
        private let lock = NSLock()
        /// True the first time an inode is seen.
        func firstSighting(dev: Int32, ino: UInt64) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return seen.insert(Key(dev: dev, ino: ino)).inserted
        }
    }

    private final class Counter: @unchecked Sendable {
        private var files = 0
        private var bytes: Int64 = 0
        private let lock = NSLock()
        func add(files f: Int, bytes b: Int64) -> (Int, Int64) {
            lock.lock(); defer { lock.unlock() }
            files += f; bytes += b
            return (files, bytes)
        }
    }

    private struct Partial {
        var bytes: Int64 = 0
        var files = 0
        var dirs: [DirRecord] = []
        var top: [FileRecord] = []
        var skipped: [SkippedPath] = []
    }

    // MARK: Public API

    public func size(of path: String) -> Int64 {
        var o = WalkOptions()
        o.topFiles = 0
        return walk(path: path, options: o, links: HardLinks(), counter: Counter(), collect: false, progress: nil).bytes
    }

    public func scan(root: URL, options: WalkOptions, progress: (@Sendable (WalkProgress) -> Void)? = nil) -> WalkResult {
        let start = Date()
        let rootPath = root.path
        let links = HardLinks()
        let counter = Counter()
        let children = (try? FileManager.default.contentsOfDirectory(atPath: rootPath)) ?? []
        if cancel?.isCancelled == true {
            return WalkResult(root: rootPath, dirs: [], topFiles: [], totalBytes: 0, fileCount: 0, skipped: [], duration: 0, cancelled: true)
        }

        var partials = [Partial](repeating: Partial(), count: children.count)
        let lock = NSLock()
        partials.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: children.count) { i in
                let child = (rootPath == "/" ? "" : rootPath) + "/" + children[i]
                let p = walk(path: child, options: options, links: links, counter: counter, collect: true, progress: progress)
                lock.lock(); base[i] = p; lock.unlock()
            }
        }

        var st = stat()
        var rootOwn: Int64 = 0
        if lstat(rootPath, &st) == 0 { rootOwn = Int64(st.st_blocks) * 512 }

        var total = rootOwn, files = 0
        var dirs: [DirRecord] = []
        var top: [FileRecord] = []
        var skipped: [SkippedPath] = []
        if children.isEmpty, access(rootPath, R_OK) != 0 { skipped.append(SkippedPath(path: rootPath, reason: "no access")) }
        for p in partials {
            total += p.bytes; files += p.files
            dirs.append(contentsOf: p.dirs); top.append(contentsOf: p.top); skipped.append(contentsOf: p.skipped)
        }
        dirs.append(DirRecord(path: rootPath, parent: Self.dirname(rootPath), bytes: total, files: files))
        top.sort { $0.bytes > $1.bytes }
        if top.count > options.topFiles { top.removeLast(top.count - options.topFiles) }
        return WalkResult(root: rootPath, dirs: dirs, topFiles: top, totalBytes: total, fileCount: files,
                          skipped: skipped, duration: Date().timeIntervalSince(start), cancelled: cancel?.isCancelled == true)
    }

    // MARK: Walk one subtree

    static func dirname(_ p: String) -> String {
        guard let i = p.lastIndex(of: "/") else { return "/" }
        return i == p.startIndex ? "/" : String(p[..<i])
    }

    private func walk(path: String, options: WalkOptions, links: HardLinks, counter: Counter,
                      collect: Bool, progress: (@Sendable (WalkProgress) -> Void)?) -> Partial {
        var out = Partial()
        guard let cpath = strdup(path) else { return out }
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        var flags = FTS_PHYSICAL | FTS_NOCHDIR
        if !options.crossVolumes { flags |= FTS_XDEV }
        guard let fts = fts_open(&argv, flags, nil) else {
            out.skipped.append(SkippedPath(path: path, reason: "cannot open"))
            return out
        }
        defer { fts_close(fts) }

        // Running totals per directory depth: level 0 is the subtree root.
        var stackBytes = [Int64](repeating: 0, count: 64)
        var stackFiles = [Int](repeating: 0, count: 64)
        var topMin: Int64 = 0
        var lastReport = 0
        var current = path
        var localFiles = 0
        var localBytes: Int64 = 0
        var ticks = 0

        while let ent = fts_read(fts) {
            ticks &+= 1
            if ticks & 0xFF == 0, cancel?.isCancelled == true { break }
            let info = Int32(ent.pointee.fts_info)
            let level = Int(ent.pointee.fts_level)
            if level >= stackBytes.count {
                stackBytes.append(contentsOf: [Int64](repeating: 0, count: level + 1 - stackBytes.count))
                stackFiles.append(contentsOf: [Int](repeating: 0, count: level + 1 - stackFiles.count))
            }

            switch info {
            case FTS_D:
                let p = String(cString: ent.pointee.fts_path)
                current = p
                if let reason = options.skip[p] {
                    fts_set(fts, ent, FTS_SKIP)
                    out.skipped.append(SkippedPath(path: p, reason: reason))
                }
                stackBytes[level] = ent.pointee.fts_statp.map { Int64($0.pointee.st_blocks) * 512 } ?? 0
                stackFiles[level] = 0

            case FTS_DP:
                let total = stackBytes[level], files = stackFiles[level]
                if level > 0 {
                    stackBytes[level - 1] += total
                    stackFiles[level - 1] += files
                } else {
                    out.bytes = total; out.files = files
                }
                if collect && (total >= options.minDirBytes || level == 0) {
                    let p = String(cString: ent.pointee.fts_path)
                    out.dirs.append(DirRecord(path: p, parent: Self.dirname(p), bytes: total, files: files))
                }

            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let st = ent.pointee.fts_statp else { continue }
                var blocks = Int64(st.pointee.st_blocks) * 512
                if st.pointee.st_nlink > 1, !links.firstSighting(dev: st.pointee.st_dev, ino: st.pointee.st_ino) {
                    blocks = 0   // another path to a file we've already counted
                }
                if level == 0 { out.bytes += blocks; out.files += 1 }
                else { stackBytes[level - 1] += blocks; stackFiles[level - 1] += 1 }
                localFiles += 1; localBytes += blocks

                if collect, options.topFiles > 0, info == FTS_F, blocks > 0, blocks >= topMin {
                    let mtime = Double(st.pointee.st_mtimespec.tv_sec) + Double(st.pointee.st_mtimespec.tv_nsec) / 1e9
                    out.top.append(FileRecord(path: String(cString: ent.pointee.fts_path), bytes: blocks, mtime: mtime))
                    if out.top.count > options.topFiles * 2 {
                        out.top.sort { $0.bytes > $1.bytes }
                        out.top.removeLast(out.top.count - options.topFiles)
                        topMin = out.top.last?.bytes ?? 0
                    }
                }
                if let progress, localFiles - lastReport >= 8192 {
                    let (f, b) = counter.add(files: localFiles - lastReport, bytes: localBytes)
                    lastReport = localFiles; localBytes = 0
                    progress(WalkProgress(files: f, bytes: b, current: current))
                }

            case FTS_DNR, FTS_ERR:
                out.skipped.append(SkippedPath(path: String(cString: ent.pointee.fts_path),
                                               reason: ent.pointee.fts_errno == EACCES || ent.pointee.fts_errno == EPERM
                                                   ? "no access" : "unreadable"))
            default:
                break
            }
        }
        if progress != nil { _ = counter.add(files: localFiles - lastReport, bytes: localBytes) }
        if collect, out.top.count > options.topFiles {
            out.top.sort { $0.bytes > $1.bytes }
            out.top.removeLast(out.top.count - options.topFiles)
        }
        return out
    }
}

public extension WalkOptions {
    /// Folders macOS protects behind Full Disk Access. Without it, walking them would either fail
    /// or pop permission dialogs for other apps' data, so they are skipped and reported.
    static func protectedFolders(env: Env) -> Set<String> {
        let rel = ["Library/Mail", "Library/Messages", "Library/Safari", "Library/Containers",
                   "Library/Group Containers", "Library/Calendars", "Library/Application Support/AddressBook",
                   "Library/Application Support/CallHistoryDB", "Library/HomeKit", "Library/Suggestions",
                   "Library/IdentityServices", "Library/Metadata/CoreSpotlight", "Library/PersonalizationPortrait"]
        return Set(rel.map { env.path($0) })
    }
}
