import Foundation
import CryptoKit
import Darwin

public struct DuplicateFile: Hashable, Sendable, Identifiable {
    public var path: String
    public var mtime: Double
    public var id: String { path }
    public init(path: String, mtime: Double) { self.path = path; self.mtime = mtime }
}

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public var id: String           // full-content SHA-256
    public var size: Int64
    public var files: [DuplicateFile]
    public init(id: String, size: Int64, files: [DuplicateFile]) { self.id = id; self.size = size; self.files = files }
    /// Upper bound: APFS clones of each other already share storage and would free less.
    public var reclaimable: Int64 { size * Int64(max(0, files.count - 1)) }
}

public enum DuplicateError: Error, Equatable {
    case notRegularFile(String), differentVolume, hardLinked(String), sizeMismatch, contentsDiffer, cloneUnsupported(Int32), failed(String)
}

public struct DuplicateFinder: Sendable {
    public var minSize: Int64 = 1 << 20
    public var skipFolderNames: Set<String> = [".git", "node_modules", ".Trash", ".svn", ".hg"]

    public init(minSize: Int64 = 1 << 20) { self.minSize = minSize }

    private struct Candidate { var path: String; var mtime: Double }

    /// Size → first/last 64 KB hash → full SHA-256. Files that are hard links to each other are one
    /// file (no space to save), so only one of them is listed.
    public func find(roots: [URL], progress: (@Sendable (String) -> Void)? = nil, cancel: CancelToken? = nil) -> [DuplicateGroup] {
        var bySize: [Int64: [Candidate]] = [:]
        var seenInodes = Set<String>()
        let fm = FileManager.default
        for root in roots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in en {
                if cancel?.isCancelled == true { return [] }
                if skipFolderNames.contains(url.lastPathComponent) { en.skipDescendants(); continue }
                var st = stat()
                guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                let size = Int64(st.st_size)
                guard size >= minSize else { continue }
                if st.st_nlink > 1, !seenInodes.insert("\(st.st_dev):\(st.st_ino)").inserted { continue }
                let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                bySize[size, default: []].append(Candidate(path: url.path, mtime: mtime))
            }
        }

        let sameSize: [(Int64, [Candidate])] = bySize.filter { $0.value.count > 1 }.map { ($0.key, $0.value) }
        let found: [[DuplicateGroup]] = parallelMap(sameSize) { (entry: (Int64, [Candidate])) -> [DuplicateGroup] in
            let (size, list) = entry
            var partial: [String: [Candidate]] = [:]
            for c in list {
                if cancel?.isCancelled == true { return [] }
                guard let h = try? Self.hash(path: c.path, partial: true, size: size) else { continue }
                partial[h, default: []].append(c)
            }
            var groups: [DuplicateGroup] = []
            for (_, cands) in partial where cands.count > 1 {
                var full: [String: [Candidate]] = [:]
                for c in cands {
                    if cancel?.isCancelled == true { return [] }
                    progress?(c.path)
                    guard let h = try? Self.hash(path: c.path, partial: false, size: size) else { continue }
                    full[h, default: []].append(c)
                }
                for (h, same) in full where same.count > 1 {
                    let files = same.sorted { $0.path < $1.path }.map { DuplicateFile(path: $0.path, mtime: $0.mtime) }
                    groups.append(DuplicateGroup(id: h, size: size, files: files))
                }
            }
            return groups
        }
        if cancel?.isCancelled == true { return [] }
        return found.flatMap { $0 }.sorted { $0.reclaimable > $1.reclaimable }
    }

    static func hash(path: String, partial: Bool, size: Int64) throws -> String {
        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? fh.close() }
        var hasher = SHA256()
        let chunk = 64 * 1024
        if partial && size > Int64(chunk * 2) {
            if let d = try fh.read(upToCount: chunk) { hasher.update(data: d) }
            try fh.seek(toOffset: UInt64(size) - UInt64(chunk))
            if let d = try fh.read(upToCount: chunk) { hasher.update(data: d) }
        } else {
            while let d = try fh.read(upToCount: 1 << 20), !d.isEmpty { hasher.update(data: d) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Replaces `replace` with an APFS clone of `keep`: same content, no extra space, both files stay.
    /// Safety: same volume, neither is hard-linked elsewhere, contents are re-hashed immediately before,
    /// the clone is made beside the target and swapped in with an atomic rename, and the replaced
    /// file's permissions, attributes and modification time are carried over.
    public func cloneReplace(keep: URL, replace: URL, policy: SafetyPolicy) throws {
        try policy.check(replace)
        var a = stat(), b = stat()
        guard lstat(keep.path, &a) == 0, (a.st_mode & S_IFMT) == S_IFREG else { throw DuplicateError.notRegularFile(keep.path) }
        guard lstat(replace.path, &b) == 0, (b.st_mode & S_IFMT) == S_IFREG else { throw DuplicateError.notRegularFile(replace.path) }
        guard a.st_dev == b.st_dev else { throw DuplicateError.differentVolume }
        guard b.st_nlink == 1 else { throw DuplicateError.hardLinked(replace.path) }
        guard a.st_size == b.st_size else { throw DuplicateError.sizeMismatch }
        let ha = try Self.hash(path: keep.path, partial: false, size: Int64(a.st_size))
        let hb = try Self.hash(path: replace.path, partial: false, size: Int64(b.st_size))
        guard ha == hb else { throw DuplicateError.contentsDiffer }

        let tmp = replace.deletingLastPathComponent().appendingPathComponent(".disktidy-clone-\(UUID().uuidString)")
        guard clonefile(keep.path, tmp.path, 0) == 0 else { throw DuplicateError.cloneUnsupported(errno) }
        func cleanup() { unlink(tmp.path) }
        guard copyfile(replace.path, tmp.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            cleanup(); throw DuplicateError.failed("could not copy metadata")
        }
        // Keep the replaced file's modification time so it still looks like the file it was.
        var times = [timeval(tv_sec: b.st_atimespec.tv_sec, tv_usec: Int32(b.st_atimespec.tv_nsec / 1000)),
                     timeval(tv_sec: b.st_mtimespec.tv_sec, tv_usec: Int32(b.st_mtimespec.tv_nsec / 1000))]
        utimes(tmp.path, &times)
        guard rename(tmp.path, replace.path) == 0 else { cleanup(); throw DuplicateError.failed("rename failed: \(errno)") }
    }
}
