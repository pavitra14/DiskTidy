import Foundation
import Testing
@testable import DiskTidyCore

@Suite struct WalkerTests {
    /// Builds a tree with every awkward case: nesting, a hard link, a sparse file and a clone.
    func makeTree(_ t: TempHome) -> URL {
        let root = t.mkdir("tree")
        t.write("a/one.bin", bytes: 3 * MB, in: root)
        t.write("a/b/two.bin", bytes: 5 * MB, in: root)
        t.write("c/three.bin", bytes: 2 * MB, in: root)
        t.write("empty/.keep", bytes: 1, in: root)
        // Hard link: the same data under a second name must be counted once.
        try! FileManager.default.linkItem(at: root.appendingPathComponent("a/one.bin"),
                                          to: root.appendingPathComponent("c/one-link.bin"))
        // Sparse file: 50 MB apparent size, almost no blocks.
        let sparse = root.appendingPathComponent("sparse.bin")
        FileManager.default.createFile(atPath: sparse.path, contents: nil)
        let fh = try! FileHandle(forWritingTo: sparse)
        try! fh.truncate(atOffset: 50 * UInt64(MB))
        try! fh.write(contentsOf: Data([1]))
        try! fh.close()
        // Clone (APFS copy-on-write): both tools count it at full size.
        _ = Shell.run(["/bin/cp", "-c", root.appendingPathComponent("a/b/two.bin").path,
                       root.appendingPathComponent("c/two-clone.bin").path])
        return root
    }

    @Test func sizeMatchesDu() {
        let t = TempHome()
        let root = makeTree(t)
        let ours = FTSWalker().size(of: root.path) / 1024
        let du = duKB(root.path)
        #expect(abs(ours - du) <= 8, "ours \(ours) KB vs du \(du) KB")
    }

    @Test func hardLinksAreCountedOnce() {
        let t = TempHome()
        let dir = t.mkdir("links")
        t.write("orig.bin", bytes: 4 * MB, in: dir)
        let one = FTSWalker().size(of: dir.path)
        try! FileManager.default.linkItem(at: dir.appendingPathComponent("orig.bin"), to: dir.appendingPathComponent("link.bin"))
        let two = FTSWalker().size(of: dir.path)
        #expect(abs(two - one) < 64 * 1024, "a second name for the same inode must not add 4 MB")
    }

    @Test func sparseFilesUseAllocatedSize() {
        let t = TempHome()
        let dir = t.mkdir("sparse")
        let f = dir.appendingPathComponent("s.bin")
        FileManager.default.createFile(atPath: f.path, contents: nil)
        let fh = try! FileHandle(forWritingTo: f)
        try! fh.truncate(atOffset: 80 * UInt64(MB))
        try! fh.write(contentsOf: Data([1]))
        try! fh.close()
        #expect(FTSWalker().size(of: dir.path) < 4 * Int64(MB))
    }

    @Test func scanProducesConsistentTotalsAndRecords() {
        let t = TempHome()
        let root = makeTree(t)
        var o = WalkOptions(); o.minDirBytes = 0
        let r = FTSWalker().scan(root: root, options: o, progress: nil)
        #expect(abs(r.totalBytes / 1024 - duKB(root.path)) <= 8)
        let byPath = Dictionary(uniqueKeysWithValues: r.dirs.map { ($0.path, $0) })
        #expect(byPath[root.path]?.bytes == r.totalBytes)
        // A parent is at least the sum of its recorded children.
        for d in r.dirs {
            let kids = r.dirs.filter { $0.parent == d.path && $0.path != d.path }.reduce(Int64(0)) { $0 + $1.bytes }
            #expect(d.bytes >= kids, "\(d.path)")
        }
        #expect(r.topFiles.first?.path.hasSuffix("two.bin") == true || r.topFiles.first?.path.hasSuffix("two-clone.bin") == true)
        #expect(r.topFiles == r.topFiles.sorted { $0.bytes > $1.bytes })
    }

    @Test func skipSetIsHonouredAndReported() {
        let t = TempHome()
        let root = t.mkdir("skiptree")
        t.write("keep/a.bin", bytes: 2 * MB, in: root)
        t.write("secret/b.bin", bytes: 6 * MB, in: root)
        var o = WalkOptions(); o.skip = [root.appendingPathComponent("secret").path: "needs Full Disk Access"]
        let r = FTSWalker().scan(root: root, options: o, progress: nil)
        #expect(r.totalBytes < 4 * Int64(MB))
        #expect(r.skipped.contains { $0.path.hasSuffix("secret") })
    }

    @Test func unreadableFoldersAreReportedNotSilentlyZero() throws {
        let t = TempHome()
        let root = t.mkdir("locked")
        t.write("open/a.bin", bytes: MB, in: root)
        let locked = t.mkdir("closed", in: root)
        t.write("x.bin", bytes: MB, in: locked)
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        guard getuid() != 0 else { return }  // root can read anything
        let r = FTSWalker().scan(root: root, options: WalkOptions(), progress: nil)
        #expect(r.skipped.contains { $0.path.hasSuffix("closed") })
    }

    @Test func topFilesAreBounded() {
        let t = TempHome()
        let root = t.mkdir("many")
        for i in 0..<30 { t.write("f\(i).bin", bytes: (i + 1) * 100_000, in: root) }
        var o = WalkOptions(); o.topFiles = 5
        let r = FTSWalker().scan(root: root, options: o, progress: nil)
        #expect(r.topFiles.count == 5)
        #expect(r.topFiles.first?.path.hasSuffix("f29.bin") == true)
    }
}
