import Foundation
import Darwin

public struct FolderEntry: Identifiable, Hashable, Sendable {
    public var path: String
    public var name: String
    public var bytes: Int64
    public var isDirectory: Bool
    public var kind: FileKind
    /// The remainder of the folder's total that isn't one of the listed items (hard links, unreadable
    /// items, rounding), so the rows always add up to the folder's size.
    public var isOther: Bool
    public var id: String { path }

    public init(path: String, name: String, bytes: Int64, isDirectory: Bool, kind: FileKind = .other, isOther: Bool = false) {
        self.path = path; self.name = name; self.bytes = bytes; self.isDirectory = isDirectory; self.kind = kind; self.isOther = isOther
    }
}

public enum FolderListing {
    /// The device a scan of `root` walked. "Entire disk" walks the Data volume, not the sealed system volume.
    public static func device(forScanRoot root: String) -> dev_t? {
        var st = stat()
        let target = root == "/" ? ExplorerScanner.dataVolume : root
        return lstat(target, &st) == 0 ? st.st_dev : nil
    }

    /// Lists one folder for the explorer. Folder sizes come from the saved scan; files are measured
    /// live by allocated size (`st_blocks`), not logical size. Folders smaller than the index
    /// threshold weren't stored, so they're measured on the spot (they're tiny by definition).
    /// `onlyDevice`: the device the scan walked. Children on any other volume (the sealed system volume
    /// when browsing "/", a mounted drive) were never measured, so they are left out rather than sized
    /// live, which for `/System` would mean walking the whole system volume.
    public static func list(path: String, scan: Int64, index: Index, walker: TreeScanner = FTSWalker(),
                            onlyDevice: dev_t? = nil) -> (entries: [FolderEntry], total: Int64) {
        let indexed = Dictionary(uniqueKeysWithValues: index.children(scan: scan, of: path).map { ($0.path, $0.bytes) })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        var entries: [FolderEntry] = []
        for name in names {
            let full = (path == "/" ? "" : path) + "/" + name
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            if let onlyDevice, st.st_dev != onlyDevice, indexed[full] == nil { continue }
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            if isDir {
                let bytes = indexed[full] ?? walker.size(of: full)
                entries.append(FolderEntry(path: full, name: name, bytes: bytes, isDirectory: true))
            } else {
                entries.append(FolderEntry(path: full, name: name, bytes: Int64(st.st_blocks) * 512, isDirectory: false,
                                           kind: FileKind.classify(path: full)))
            }
        }
        let listed = entries.reduce(Int64(0)) { $0 + $1.bytes }
        let total = max(index.dir(scan: scan, path: path)?.bytes ?? listed, 0)
        if total > listed + 4096 {
            entries.append(FolderEntry(path: path + "#other", name: "Other items", bytes: total - listed, isDirectory: false, isOther: true))
        }
        entries.sort { $0.bytes > $1.bytes }
        return (entries, max(total, listed))
    }
}
