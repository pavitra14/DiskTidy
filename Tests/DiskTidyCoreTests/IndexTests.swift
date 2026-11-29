import Foundation
import Testing
@testable import DiskTidyCore

@Suite struct IndexTests {
    func result(root: String, dirs: [(String, Int64)], files: [(String, Int64)] = [], skipped: [SkippedPath] = []) -> WalkResult {
        WalkResult(root: root,
                   dirs: dirs.map { DirRecord(path: $0.0, parent: FTSWalker.dirname($0.0), bytes: $0.1, files: 1) },
                   topFiles: files.map { FileRecord(path: $0.0, bytes: $0.1, mtime: 1000) },
                   totalBytes: dirs.first { $0.0 == root }?.1 ?? 0, fileCount: 3, skipped: skipped, duration: 0)
    }

    @Test func roundTrip() throws {
        let idx = try Index(url: nil)
        let r = result(root: "/r", dirs: [("/r", 300), ("/r/a", 200), ("/r/b", 100)],
                       files: [("/r/a/x", 150), ("/r/a/y", 50)], skipped: [SkippedPath(path: "/r/locked", reason: "no access")])
        let id = try idx.save(r, started: Date(), finished: Date())
        #expect(idx.scans(root: "/r").first?.id == id)
        #expect(idx.children(scan: id, of: "/r").map(\.path) == ["/r/a", "/r/b"])
        #expect(idx.dir(scan: id, path: "/r/a")?.bytes == 200)
        #expect(idx.topFiles(scan: id).map(\.bytes) == [150, 50])
        #expect(idx.skipped(scan: id).first?.reason == "no access")
    }

    @Test func keepsOnlyTheLatestScansPerRoot() throws {
        let idx = try Index(url: nil)
        for i in 0..<(Index.keepScansPerRoot + 3) {
            try idx.save(result(root: "/r", dirs: [("/r", Int64(i))]), started: Date(), finished: Date())
        }
        try idx.save(result(root: "/other", dirs: [("/other", 1)]), started: Date(), finished: Date())
        #expect(idx.scans(root: "/r").count == Index.keepScansPerRoot)
        #expect(idx.scans(root: "/other").count == 1)
    }

    @Test func diffFindsTheMostSpecificGrowingFolder() throws {
        let idx = try Index(url: nil)
        let old = try idx.save(result(root: "/r", dirs: [("/r", 1000 * Int64(MB)), ("/r/cache", 100 * Int64(MB)),
                                                         ("/r/cache/blob", 50 * Int64(MB)), ("/r/docs", 900 * Int64(MB))]),
                               started: Date(), finished: Date())
        let new = try idx.save(result(root: "/r", dirs: [("/r", 1800 * Int64(MB)), ("/r/cache", 900 * Int64(MB)),
                                                         ("/r/cache/blob", 850 * Int64(MB)), ("/r/docs", 900 * Int64(MB))]),
                               started: Date(), finished: Date())
        let changes = idx.changes(old: old, new: new)
        // blob explains cache, and cache explains the root, so only the deepest folder is reported.
        #expect(changes.map(\.path) == ["/r/cache/blob"])
        #expect(changes.first?.delta == 800 * Int64(MB))
    }

    @Test func diffReportsRemovedAndNewFolders() throws {
        let idx = try Index(url: nil)
        let old = try idx.save(result(root: "/r", dirs: [("/r", 600 * Int64(MB)), ("/r/gone", 500 * Int64(MB)), ("/r/stay", 100 * Int64(MB))]),
                               started: Date(), finished: Date())
        let new = try idx.save(result(root: "/r", dirs: [("/r", 400 * Int64(MB)), ("/r/fresh", 300 * Int64(MB)), ("/r/stay", 100 * Int64(MB))]),
                               started: Date(), finished: Date())
        let byPath = Dictionary(uniqueKeysWithValues: idx.changes(old: old, new: new).map { ($0.path, $0.delta) })
        #expect(byPath["/r/gone"] == -500 * Int64(MB))
        #expect(byPath["/r/fresh"] == 300 * Int64(MB))
        #expect(byPath["/r/stay"] == nil)
    }

    @Test func persistsOnDisk() throws {
        let t = TempHome()
        let url = t.root.appendingPathComponent("idx/index.sqlite")
        do {
            let idx = try Index(url: url)
            try idx.save(result(root: "/r", dirs: [("/r", 5)]), started: Date(), finished: Date())
        }
        let again = try Index(url: url)
        #expect(again.scans().count == 1)
    }
}
