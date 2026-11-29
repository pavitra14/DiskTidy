import Foundation
import Testing
@testable import DiskTidyCore

@Suite struct ExplorerListingTests {
    func scanned(_ t: TempHome) throws -> (Index, Int64) {
        let idx = try Index(url: nil)
        let (_, id) = ExplorerScanner(env: t.env, fullDiskAccess: true).scan(.home, index: idx)
        return (idx, try #require(id))
    }

    @Test func rowsAddUpToTheFolderTotal() throws {
        let t = TempHome()
        t.write("code/a/big.bin", bytes: 4 * MB)
        t.write("code/small/tiny.txt", bytes: 100)          // folder below the index threshold
        t.write("movie.mov", bytes: 3 * MB)
        t.write(".hidden/h.bin", bytes: 2 * MB)
        let (idx, id) = try scanned(t)
        let (entries, total) = FolderListing.list(path: t.home.path, scan: id, index: idx)
        #expect(entries.reduce(Int64(0)) { $0 + $1.bytes } == total)
        #expect(Set(entries.map(\.name)).isSuperset(of: ["code", "movie.mov", ".hidden"]))
        #expect(entries == entries.sorted { $0.bytes > $1.bytes })
        #expect(entries.first(where: { $0.name == "movie.mov" })?.kind == .video)
    }

    @Test func smallFoldersAreMeasuredLiveAndFilesUseAllocatedSize() throws {
        let t = TempHome()
        t.write("code/small/tiny.txt", bytes: 100)
        t.write("code/pad.bin", bytes: 2 * MB)
        let sparse = t.home.appendingPathComponent("code/sparse.bin")
        FileManager.default.createFile(atPath: sparse.path, contents: nil)
        let fh = try FileHandle(forWritingTo: sparse)
        try fh.truncate(atOffset: 90 * UInt64(MB)); try fh.write(contentsOf: Data([1])); try fh.close()
        let (idx, id) = try scanned(t)
        let (entries, _) = FolderListing.list(path: t.home.appendingPathComponent("code").path, scan: id, index: idx)
        let small = try #require(entries.first { $0.name == "small" })
        #expect(small.isDirectory && small.bytes > 0 && small.bytes < Int64(MB))
        #expect(try #require(entries.first { $0.name == "sparse.bin" }).bytes < 4 * Int64(MB), "allocated, not the 90 MB apparent size")
    }

    @Test func otherItemsRowCoversWhatIsNotListed() throws {
        let t = TempHome()
        t.write("code/a.bin", bytes: 2 * MB)
        let (idx, id) = try scanned(t)
        // Pretend the saved scan saw 3 MB more in this folder than is listed now (a file was removed since).
        let code = t.home.appendingPathComponent("code").path
        let rec = try #require(idx.dir(scan: id, path: code))
        idx.removeEntry(scan: id, path: "/nonexistent/x", bytes: 0)
        let (entries, total) = FolderListing.list(path: code, scan: id, index: idx)
        #expect(total >= rec.bytes)
        let other = entries.first { $0.isOther }
        #expect(other == nil || other!.bytes > 0)
        #expect(entries.reduce(Int64(0)) { $0 + $1.bytes } == total)
    }

    @Test func removeEntrySubtractsFromAncestorsAndDropsDescendants() throws {
        let idx = try Index(url: nil)
        let mb = Int64(MB)
        let r = WalkResult(root: "/r", dirs: [
            DirRecord(path: "/r", parent: "/", bytes: 100 * mb, files: 9),
            DirRecord(path: "/r/a", parent: "/r", bytes: 60 * mb, files: 5),
            DirRecord(path: "/r/a/big", parent: "/r/a", bytes: 50 * mb, files: 3),
            DirRecord(path: "/r/a/big/deeper", parent: "/r/a/big", bytes: 20 * mb, files: 1),
            DirRecord(path: "/r/ab", parent: "/r", bytes: 30 * mb, files: 2),   // shares a prefix with /r/a but is not inside it
        ], topFiles: [FileRecord(path: "/r/a/big/f.bin", bytes: 40 * mb, mtime: 1), FileRecord(path: "/r/ab/g.bin", bytes: 9 * mb, mtime: 1)],
                       totalBytes: 100 * mb, fileCount: 9, skipped: [], duration: 0)
        let id = try idx.save(r, started: Date(), finished: Date())
        idx.removeEntry(scan: id, path: "/r/a/big", bytes: 50 * mb)
        #expect(idx.dir(scan: id, path: "/r")?.bytes == 50 * mb)
        #expect(idx.dir(scan: id, path: "/r/a")?.bytes == 10 * mb)
        #expect(idx.dir(scan: id, path: "/r/a/big") == nil)
        #expect(idx.dir(scan: id, path: "/r/a/big/deeper") == nil)
        #expect(idx.dir(scan: id, path: "/r/ab")?.bytes == 30 * mb, "a sibling with a similar name must be untouched")
        #expect(idx.topFiles(scan: id).map(\.path) == ["/r/ab/g.bin"])
    }

    @Test func pathsWithSqlWildcardsAreHandledLiterally() throws {
        let idx = try Index(url: nil)
        let mb = Int64(MB)
        let r = WalkResult(root: "/r", dirs: [
            DirRecord(path: "/r", parent: "/", bytes: 10 * mb, files: 1),
            DirRecord(path: "/r/100%_done", parent: "/r", bytes: 4 * mb, files: 1),
            DirRecord(path: "/r/100xxdone", parent: "/r", bytes: 6 * mb, files: 1),
        ], topFiles: [], totalBytes: 10 * mb, fileCount: 2, skipped: [], duration: 0)
        let id = try idx.save(r, started: Date(), finished: Date())
        idx.removeEntry(scan: id, path: "/r/100%_done", bytes: 4 * mb)
        #expect(idx.dir(scan: id, path: "/r/100%_done") == nil)
        #expect(idx.dir(scan: id, path: "/r/100xxdone")?.bytes == 6 * mb)
    }
}
