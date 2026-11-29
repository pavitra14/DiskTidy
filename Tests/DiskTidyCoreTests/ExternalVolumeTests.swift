import Foundation
import Testing
@testable import DiskTidyCore

/// Integration test against a real second volume. It only runs when `DISKTIDY_TEST_VOLUME` names a mounted,
/// disposable volume, for example a disk image:
///
///     hdiutil create -size 64m -fs APFS -volname DTExternal -attach /tmp/dt.sparseimage
///     DISKTIDY_TEST_VOLUME=/Volumes/DTExternal ./scripts/test.sh
///
/// It really moves files to that volume's Trash and puts them back, so never point it at a drive you care about.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DISKTIDY_TEST_VOLUME"] != nil))
struct ExternalVolumeTests {
    var volume: String { ProcessInfo.processInfo.environment["DISKTIDY_TEST_VOLUME"]! }

    @Test func theVolumeIsListedAsAScanTarget() {
        let found = Volumes.mounted().first { $0.path == volume }
        #expect(found != nil, "mounted volumes: \(Volumes.mounted().map(\.path))")
        #expect(found?.isBoot == false)
    }

    @Test func aFolderOnItCanBeMeasuredAndListed() throws {
        let t = TempHome()
        let dir = URL(fileURLWithPath: volume).appendingPathComponent("dt-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(repeating: 1, count: 3 * MB).write(to: dir.appendingPathComponent("a.bin"))
        let idx = try Index(url: nil)
        let (r, id) = ExplorerScanner(env: t.env, fullDiskAccess: true).scan(.folder(dir.path), index: idx)
        #expect(r.totalBytes >= 3 * Int64(MB))
        let scan = try #require(id)
        let dev = try #require(FolderListing.device(forScanRoot: dir.path))
        let listing = FolderListing.list(path: dir.path, scan: scan, index: idx, onlyDevice: dev)
        #expect(listing.entries.contains { $0.name == "a.bin" })
    }

    @Test func trashAndUndoWorkOnThatVolumeAndTheRootStaysProtected() throws {
        let t = TempHome()
        let dir = URL(fileURLWithPath: volume).appendingPathComponent("dt-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("junk.bin")
        try Data(repeating: 2, count: 2 * MB).write(to: file)

        // Without the volume as an allowed root the gate refuses; with it, files inside are fine but the root never is.
        #expect(throws: SafetyPolicy.Violation.self) { try SafetyPolicy(env: t.env).check(file) }
        let root = URL(fileURLWithPath: volume).resolvingSymlinksInPath().path
        let policy = SafetyPolicy(env: t.env, allowedRoots: [root])
        _ = try policy.check(file)
        #expect(throws: SafetyPolicy.Violation.self) { try policy.check(URL(fileURLWithPath: volume)) }

        // The real Trash: the file leaves its place and lands somewhere that exists.
        let trasher = Trasher(env: t.env, policy: policy)
        let result = trasher.trash([file])
        #expect(result.failed.isEmpty, "\(result.failed)")
        let rec = try #require(result.done.first)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: rec.trashed))

        try trasher.undo(rec)
        #expect(FileManager.default.fileExists(atPath: file.path), "undo puts it back")
        #expect(try Data(contentsOf: file).count == 2 * MB)
    }
}
