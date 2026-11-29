import Foundation
import SQLite3

public struct ScanInfo: Hashable, Sendable, Identifiable {
    public var id: Int64
    public var root: String
    public var started: Date
    public var finished: Date
    public var totalBytes: Int64
    public var fileCount: Int
    public var skippedCount: Int
    public var variant: ScanVariant
    public var fullDiskAccess: Bool

    public init(id: Int64, root: String, started: Date, finished: Date, totalBytes: Int64, fileCount: Int,
                skippedCount: Int, variant: ScanVariant, fullDiskAccess: Bool) {
        self.id = id; self.root = root; self.started = started; self.finished = finished
        self.totalBytes = totalBytes; self.fileCount = fileCount; self.skippedCount = skippedCount
        self.variant = variant; self.fullDiskAccess = fullDiskAccess
    }
}

/// Scans are only comparable with scans of the same kind: the weekly background scan skips
/// Desktop and Documents, a full explorer scan doesn't.
public enum ScanVariant: String, Sendable, Codable { case full, background }

public struct FolderChange: Hashable, Sendable, Identifiable {
    public var path: String
    public var oldBytes: Int64
    public var newBytes: Int64
    public var delta: Int64 { newBytes - oldBytes }
    public var id: String { path }
    public init(path: String, oldBytes: Int64, newBytes: Int64) { self.path = path; self.oldBytes = oldBytes; self.newBytes = newBytes }
}

public enum IndexError: Error { case open(String), sql(String) }

/// SQLite store of scans: folder totals, the largest files, and what we skipped. One transaction
/// per scan, WAL mode, schema versioned, only the latest few scans per root kept.
public final class Index: @unchecked Sendable {
    public static let schemaVersion: Int32 = 2
    public static let keepScansPerRoot = 8

    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(url: URL?) throws {
        if let url { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        guard sqlite3_open(url?.path ?? ":memory:", &db) == SQLITE_OK else {
            throw IndexError.open(String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_busy_timeout(db, 5000)   // the app and the CLI share this file
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
        try migrate()
    }

    deinit { sqlite3_close(db) }

    public static func defaultURL(env: Env) -> URL { env.supportDir.appendingPathComponent("index.sqlite") }

    // MARK: Schema

    private func migrate() throws {
        var version: Int32 = 0
        try query("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        guard version < Self.schemaVersion else { return }
        // The index is a cache: an older layout is simply rebuilt by the next scan.
        if version > 0 { try exec("DROP TABLE IF EXISTS skipped; DROP TABLE IF EXISTS files; DROP TABLE IF EXISTS dirs; DROP TABLE IF EXISTS scans;") }
        try exec("""
        CREATE TABLE IF NOT EXISTS scans(
            id INTEGER PRIMARY KEY, root TEXT NOT NULL, started REAL NOT NULL, finished REAL NOT NULL,
            total_bytes INTEGER NOT NULL, file_count INTEGER NOT NULL, skipped_count INTEGER NOT NULL,
            variant TEXT NOT NULL DEFAULT 'full', fda INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS dirs(
            scan_id INTEGER NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
            path TEXT NOT NULL, parent TEXT NOT NULL, bytes INTEGER NOT NULL, files INTEGER NOT NULL,
            PRIMARY KEY(scan_id, path)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS dirs_parent ON dirs(scan_id, parent);
        CREATE TABLE IF NOT EXISTS files(
            scan_id INTEGER NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
            path TEXT NOT NULL, bytes INTEGER NOT NULL, mtime REAL NOT NULL,
            PRIMARY KEY(scan_id, path)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS files_bytes ON files(scan_id, bytes DESC);
        CREATE TABLE IF NOT EXISTS skipped(
            scan_id INTEGER NOT NULL REFERENCES scans(id) ON DELETE CASCADE, path TEXT NOT NULL, reason TEXT NOT NULL);
        PRAGMA user_version = \(Self.schemaVersion);
        """)
    }

    // MARK: Writing

    @discardableResult
    public func save(_ r: WalkResult, started: Date, finished: Date, variant: ScanVariant = .full,
                     fullDiskAccess: Bool = false) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            let scanID = try insertScan(r, started: started, finished: finished, variant: variant, fda: fullDiskAccess)
            try insertRows(r, scanID: scanID)
            try prune(root: r.root, variant: variant)
            try exec("COMMIT")
            return scanID
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func insertScan(_ r: WalkResult, started: Date, finished: Date, variant: ScanVariant, fda: Bool) throws -> Int64 {
        let st = try prepare("INSERT INTO scans(root,started,finished,total_bytes,file_count,skipped_count,variant,fda) VALUES(?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(st) }
        bind(st, 1, r.root); sqlite3_bind_double(st, 2, started.timeIntervalSince1970)
        sqlite3_bind_double(st, 3, finished.timeIntervalSince1970)
        sqlite3_bind_int64(st, 4, r.totalBytes); sqlite3_bind_int64(st, 5, Int64(r.fileCount))
        sqlite3_bind_int64(st, 6, Int64(r.skipped.count))
        bind(st, 7, variant.rawValue); sqlite3_bind_int(st, 8, fda ? 1 : 0)
        guard sqlite3_step(st) == SQLITE_DONE else { throw IndexError.sql(String(cString: sqlite3_errmsg(db))) }
        return sqlite3_last_insert_rowid(db)
    }

    private func insertRows(_ r: WalkResult, scanID: Int64) throws {
        let d = try prepare("INSERT OR REPLACE INTO dirs(scan_id,path,parent,bytes,files) VALUES(?,?,?,?,?)")
        defer { sqlite3_finalize(d) }
        for rec in r.dirs {
            sqlite3_reset(d)
            sqlite3_bind_int64(d, 1, scanID); bind(d, 2, rec.path); bind(d, 3, rec.parent)
            sqlite3_bind_int64(d, 4, rec.bytes); sqlite3_bind_int64(d, 5, Int64(rec.files))
            guard sqlite3_step(d) == SQLITE_DONE else { throw IndexError.sql(String(cString: sqlite3_errmsg(db))) }
        }
        let f = try prepare("INSERT OR REPLACE INTO files(scan_id,path,bytes,mtime) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(f) }
        for rec in r.topFiles {
            sqlite3_reset(f)
            sqlite3_bind_int64(f, 1, scanID); bind(f, 2, rec.path)
            sqlite3_bind_int64(f, 3, rec.bytes); sqlite3_bind_double(f, 4, rec.mtime)
            guard sqlite3_step(f) == SQLITE_DONE else { throw IndexError.sql(String(cString: sqlite3_errmsg(db))) }
        }
        let s = try prepare("INSERT INTO skipped(scan_id,path,reason) VALUES(?,?,?)")
        defer { sqlite3_finalize(s) }
        for rec in r.skipped {
            sqlite3_reset(s)
            sqlite3_bind_int64(s, 1, scanID); bind(s, 2, rec.path); bind(s, 3, rec.reason)
            guard sqlite3_step(s) == SQLITE_DONE else { throw IndexError.sql(String(cString: sqlite3_errmsg(db))) }
        }
    }

    /// Keeps the newest few scans per root *and variant*, so a stream of background snapshots can never
    /// push the user's full Explorer scan out of the index.
    private func prune(root: String, variant: ScanVariant) throws {
        let st = try prepare("""
            DELETE FROM scans WHERE root = ?1 AND variant = ?3 AND id NOT IN
            (SELECT id FROM scans WHERE root = ?1 AND variant = ?3 ORDER BY id DESC LIMIT ?2)
            """)
        defer { sqlite3_finalize(st) }
        bind(st, 1, root); sqlite3_bind_int(st, 2, Int32(Self.keepScansPerRoot)); bind(st, 3, variant.rawValue)
        guard sqlite3_step(st) == SQLITE_DONE else { throw IndexError.sql(String(cString: sqlite3_errmsg(db))) }
    }

    // MARK: Reading

    public func scans(root: String? = nil) -> [ScanInfo] {
        lock.lock(); defer { lock.unlock() }
        var out: [ScanInfo] = []
        let sql = "SELECT id,root,started,finished,total_bytes,file_count,skipped_count,variant,fda FROM scans "
            + (root == nil ? "" : "WHERE root = ? ") + "ORDER BY id DESC"
        guard let st = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(st) }
        if let root { bind(st, 1, root) }
        while sqlite3_step(st) == SQLITE_ROW {
            out.append(ScanInfo(id: sqlite3_column_int64(st, 0), root: text(st, 1),
                                started: Date(timeIntervalSince1970: sqlite3_column_double(st, 2)),
                                finished: Date(timeIntervalSince1970: sqlite3_column_double(st, 3)),
                                totalBytes: sqlite3_column_int64(st, 4), fileCount: Int(sqlite3_column_int64(st, 5)),
                                skippedCount: Int(sqlite3_column_int64(st, 6)),
                                variant: ScanVariant(rawValue: text(st, 7)) ?? .full,
                                fullDiskAccess: sqlite3_column_int(st, 8) != 0))
        }
        return out
    }

    public func children(scan: Int64, of parent: String) -> [DirRecord] {
        lock.lock(); defer { lock.unlock() }
        var out: [DirRecord] = []
        guard let st = try? prepare("SELECT path,parent,bytes,files FROM dirs WHERE scan_id=? AND parent=? AND path<>? ORDER BY bytes DESC") else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, scan); bind(st, 2, parent); bind(st, 3, parent)
        while sqlite3_step(st) == SQLITE_ROW {
            out.append(DirRecord(path: text(st, 0), parent: text(st, 1), bytes: sqlite3_column_int64(st, 2),
                                 files: Int(sqlite3_column_int64(st, 3))))
        }
        return out
    }

    public func dir(scan: Int64, path: String) -> DirRecord? {
        lock.lock(); defer { lock.unlock() }
        guard let st = try? prepare("SELECT path,parent,bytes,files FROM dirs WHERE scan_id=? AND path=?") else { return nil }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, scan); bind(st, 2, path)
        guard sqlite3_step(st) == SQLITE_ROW else { return nil }
        return DirRecord(path: text(st, 0), parent: text(st, 1), bytes: sqlite3_column_int64(st, 2), files: Int(sqlite3_column_int64(st, 3)))
    }

    public func topFiles(scan: Int64, limit: Int = 500) -> [FileRecord] {
        lock.lock(); defer { lock.unlock() }
        var out: [FileRecord] = []
        guard let st = try? prepare("SELECT path,bytes,mtime FROM files WHERE scan_id=? ORDER BY bytes DESC LIMIT ?") else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, scan); sqlite3_bind_int(st, 2, Int32(limit))
        while sqlite3_step(st) == SQLITE_ROW {
            out.append(FileRecord(path: text(st, 0), bytes: sqlite3_column_int64(st, 1), mtime: sqlite3_column_double(st, 2)))
        }
        return out
    }

    public func skipped(scan: Int64) -> [SkippedPath] {
        lock.lock(); defer { lock.unlock() }
        var out: [SkippedPath] = []
        guard let st = try? prepare("SELECT path,reason FROM skipped WHERE scan_id=?") else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, scan)
        while sqlite3_step(st) == SQLITE_ROW { out.append(SkippedPath(path: text(st, 0), reason: text(st, 1))) }
        return out
    }

    // MARK: Editing a saved scan

    /// After something was moved to the Trash: drop it (and anything inside it) from the scan and
    /// subtract its size from every folder above it, so the explorer stays right without a rescan.
    public func removeEntry(scan: Int64, path: String, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        // Prefix tests use substr(), not LIKE, because paths may contain % and _.
        let statements = [
            "UPDATE dirs SET bytes = MAX(0, bytes - ?3) WHERE scan_id = ?1 AND substr(?2, 1, length(path) + 1) = path || '/'",
            "DELETE FROM dirs WHERE scan_id = ?1 AND (path = ?2 OR substr(path, 1, length(?2) + 1) = ?2 || '/')",
            "DELETE FROM files WHERE scan_id = ?1 AND (path = ?2 OR substr(path, 1, length(?2) + 1) = ?2 || '/')",
        ]
        for sql in statements {
            guard let st = try? prepare(sql) else { continue }
            sqlite3_bind_int64(st, 1, scan); bind(st, 2, path)
            if sql.hasPrefix("UPDATE") { sqlite3_bind_int64(st, 3, bytes) }
            sqlite3_step(st)
            sqlite3_finalize(st)
        }
    }

    // MARK: Diff

    /// Folders that grew or shrank the most between two scans of the same root. A folder is dropped
    /// if one of its children explains most of its change, so the answer is the most specific folder.
    public func changes(old: Int64, new: Int64, minDelta: Int64 = 10 << 20, limit: Int = 40) -> [FolderChange] {
        lock.lock(); defer { lock.unlock() }
        var all: [String: FolderChange] = [:]
        var parentOf: [String: String] = [:]

        func load(_ sql: String, _ body: (OpaquePointer) -> Void) {
            guard let st = try? prepare(sql) else { return }
            defer { sqlite3_finalize(st) }
            sqlite3_bind_int64(st, 1, new); sqlite3_bind_int64(st, 2, old)
            while sqlite3_step(st) == SQLITE_ROW { body(st) }
        }
        // Present in the new scan (maybe new, maybe grown or shrunk).
        load("""
            SELECT n.path, n.parent, n.bytes, COALESCE(o.bytes, 0) FROM dirs n
            LEFT JOIN dirs o ON o.scan_id = ?2 AND o.path = n.path WHERE n.scan_id = ?1
            """) { st in
            let c = FolderChange(path: text(st, 0), oldBytes: sqlite3_column_int64(st, 3), newBytes: sqlite3_column_int64(st, 2))
            all[c.path] = c; parentOf[c.path] = text(st, 1)
        }
        // Present only in the old scan (removed, or shrank below the recording threshold).
        load("""
            SELECT o.path, o.parent, o.bytes FROM dirs o
            LEFT JOIN dirs n ON n.scan_id = ?1 AND n.path = o.path WHERE o.scan_id = ?2 AND n.path IS NULL
            """) { st in
            let c = FolderChange(path: text(st, 0), oldBytes: sqlite3_column_int64(st, 2), newBytes: 0)
            all[c.path] = c; parentOf[c.path] = text(st, 1)
        }
        // Anything skipped in either scan (Full Disk Access granted in between, a folder the background
        // scan leaves out) can't be compared. It still takes part in "which child explains the parent",
        // but is never reported as growth itself.
        var skippedPaths: [String] = []
        for scan in [old, new] {
            guard let st = try? prepare("SELECT path FROM skipped WHERE scan_id=?") else { continue }
            sqlite3_bind_int64(st, 1, scan)
            while sqlite3_step(st) == SQLITE_ROW { skippedPaths.append(text(st, 0)) }
            sqlite3_finalize(st)
        }
        // Remove what a skipped folder contributed from every folder above it, so a folder that only
        // "grew" because we could finally read Mail isn't reported either.
        for s in skippedPaths {
            guard let skippedChange = all[s] else { continue }
            var ancestor = parentOf[s]
            while let a = ancestor, a != s, var c = all[a] {
                c.newBytes -= skippedChange.delta
                all[a] = c
                let next = parentOf[a]
                ancestor = next == a ? nil : next
            }
        }
        return Differ.mostSpecific(all.values, parentOf: parentOf, minDelta: minDelta, limit: limit) { path in
            skippedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }

    /// What to compare: the latest scan of `root` against the newest scan of the same variant that is at
    /// least `minAgeDays` older, so "Scan now" twice doesn't compare you with a minute ago. If nothing is
    /// that old yet, the oldest comparable scan is used.
    public func comparablePair(root: String, minAgeDays: Double = 6) -> (old: ScanInfo, new: ScanInfo)? {
        let all = scans(root: root)                         // newest first
        guard let latest = all.first else { return nil }
        let same = all.dropFirst().filter { $0.variant == latest.variant }
        let threshold = latest.finished.addingTimeInterval(-minAgeDays * 86_400)
        guard let baseline = same.first(where: { $0.finished <= threshold }) ?? same.last else { return nil }
        return (baseline, latest)
    }

    // MARK: SQLite helpers

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
            throw IndexError.sql(String(cString: sqlite3_errmsg(db)))
        }
        return st
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let m = err.map { String(cString: $0) } ?? "unknown"; sqlite3_free(err)
            throw IndexError.sql(m)
        }
    }

    private func query(_ sql: String, row: (OpaquePointer) -> Void) throws {
        let st = try prepare(sql)
        defer { sqlite3_finalize(st) }
        while sqlite3_step(st) == SQLITE_ROW { row(st) }
    }

    private func bind(_ st: OpaquePointer?, _ i: Int32, _ s: String) {
        sqlite3_bind_text(st, i, s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func text(_ st: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }
}

public enum Differ {
    /// Keeps folders whose change isn't mostly explained by a single child, largest change first.
    public static func mostSpecific(_ changes: some Collection<FolderChange>, parentOf: [String: String],
                                    minDelta: Int64, limit: Int, exclude: (String) -> Bool = { _ in false }) -> [FolderChange] {
        var bestChild: [String: Int64] = [:]   // parent path → largest |delta| among its children
        for c in changes {
            guard let p = parentOf[c.path], p != c.path else { continue }
            bestChild[p] = max(bestChild[p] ?? 0, abs(c.delta))
        }
        return changes
            .filter { abs($0.delta) >= minDelta && !exclude($0.path) }
            .filter { Double(bestChild[$0.path] ?? 0) < 0.8 * Double(abs($0.delta)) }
            .sorted { abs($0.delta) > abs($1.delta) }
            .prefix(limit).map { $0 }
    }
}
