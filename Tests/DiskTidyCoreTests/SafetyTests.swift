import Foundation
import Testing
@testable import DiskTidyCore

@Suite struct SafetyTests {
    func policy(_ t: TempHome, scanRoot: String? = nil, allowed: [String] = []) -> SafetyPolicy {
        SafetyPolicy(env: t.env, allowedRoots: allowed, scanRoot: scanRoot)
    }

    @Test func allowsOrdinaryFilesInHome() throws {
        let t = TempHome()
        let f = t.write("code/proj/node_modules/x.bin", bytes: 10)
        _ = try policy(t).check(f)
    }

    @Test func refusesTheHomeFolderAndItsTopLevelFolders() {
        let t = TempHome()
        for rel in ["", "Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Applications", ".Trash"] {
            let url = rel.isEmpty ? t.home : t.home.appendingPathComponent(rel)
            #expect(throws: SafetyPolicy.Violation.self) { try policy(t).check(url) }
        }
    }

    @Test func refusesSystemLocations() {
        let t = TempHome()
        for p in ["/", "/System", "/System/Library", "/usr/bin/ls", "/Library", "/private/etc/hosts", "/Users", "/Volumes",
                  "/Applications", "/bin/sh"] {
            #expect(throws: SafetyPolicy.Violation.self) { try policy(t).check(URL(fileURLWithPath: p)) }
        }
    }

    @Test func allowsAppsInApplicationsButNotTheFolder() throws {
        let t = TempHome()
        _ = try policy(t).check(URL(fileURLWithPath: "/Applications/Some App.app"))
        #expect(throws: SafetyPolicy.Violation.self) { try policy(t).check(URL(fileURLWithPath: "/Applications")) }
    }

    @Test func refusesParentTraversal() {
        let t = TempHome()
        let sneaky = URL(fileURLWithPath: t.home.path + "/code/../../../../etc/hosts")
        #expect(throws: SafetyPolicy.Violation.parentTraversal) { try policy(t).check(sneaky) }
    }

    @Test func refusesSymlinkThatEscapesTheHome() throws {
        let t = TempHome()
        // ~/link → /etc, so ~/link/hosts really lives in /etc.
        try FileManager.default.createSymbolicLink(at: t.home.appendingPathComponent("link"),
                                                   withDestinationURL: URL(fileURLWithPath: "/private/etc"))
        #expect(throws: SafetyPolicy.Violation.self) {
            try policy(t).check(t.home.appendingPathComponent("link/hosts"))
        }
    }

    @Test func trashingASymlinkTargetsTheLinkNotItsDestination() throws {
        let t = TempHome()
        let target = t.write("real/data.bin", bytes: 10)
        let link = t.home.appendingPathComponent("code-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let resolved = try policy(t).check(link)
        #expect(resolved.lastPathComponent == "code-link")
    }

    @Test func refusesCredentialsAndCloudFolders() {
        let t = TempHome()
        for rel in [".ssh/id_ed25519", ".gnupg/pubring.kbx", "Library/Keychains/login.keychain-db",
                    "Library/Mobile Documents/com~apple~CloudDocs/a.txt", "Library/CloudStorage/Dropbox/a.txt"] {
            #expect(throws: SafetyPolicy.Violation.self) { try policy(t).check(t.home.appendingPathComponent(rel)) }
        }
    }

    @Test func refusesTheScanRootAndPickedRootsThemselves() throws {
        let t = TempHome()
        let proj = t.mkdir("code/proj")
        #expect(throws: SafetyPolicy.Violation.self) { try policy(t, scanRoot: proj.path).check(proj) }
        let ext = t.mkdir("ext", in: t.root)
        #expect(throws: SafetyPolicy.Violation.self) { try policy(t, allowed: [ext.path]).check(ext) }
        let inside = t.write("a.bin", bytes: 1, in: ext)
        _ = try policy(t, allowed: [ext.path]).check(inside)
    }

    @Test func refusesPathsOutsideEveryAllowedRoot() {
        let t = TempHome()
        #expect(throws: SafetyPolicy.Violation.self) {
            try policy(t).check(URL(fileURLWithPath: "/private/var/db/some.db"))
        }
    }

    // MARK: Trasher

    func trasher(_ t: TempHome, scanRoot: String? = nil) -> (Trasher, URL) {
        let bin = t.mkdir("fake-trash", in: t.root)
        let tr = Trasher(env: t.env, policy: policy(t, scanRoot: scanRoot))
        tr.move = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        return (tr, bin)
    }

    @Test func trashMovesLogsAndUndoRestores() throws {
        let t = TempHome()
        let f = t.write("code/old/big.bin", bytes: 2 * MB)
        let (tr, bin) = trasher(t)
        let r = tr.trash([f])
        #expect(r.failed.isEmpty)
        #expect(r.done.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.path))
        #expect(FileManager.default.fileExists(atPath: r.done[0].trashed))
        #expect(r.done[0].bytes >= 2 * Int64(MB))
        #expect(r.done[0].trashed.hasPrefix(bin.path))

        try tr.undo(r.done[0])
        #expect(FileManager.default.fileExists(atPath: f.path))

        let log = try String(contentsOf: t.env.logDir.appendingPathComponent("actions.log"), encoding: .utf8)
        #expect(log.contains("\"action\":\"trash\""))
        #expect(log.contains("\"action\":\"undo\""))
    }

    @Test func undoNeverOverwrites() throws {
        let t = TempHome()
        let f = t.write("code/a.bin", bytes: 10)
        let (tr, _) = trasher(t)
        let rec = tr.trash([f]).done[0]
        t.write("code/a.bin", bytes: 5)   // user created a new file with the same name
        #expect(throws: (any Error).self) { try tr.undo(rec) }
        #expect(try Data(contentsOf: f).count == 5)
    }

    @Test func refusedPathsAreReportedAndNothingMoves() {
        let t = TempHome()
        let (tr, _) = trasher(t)
        let r = tr.trash([t.home.appendingPathComponent("Library"), URL(fileURLWithPath: "/System")])
        #expect(r.done.isEmpty)
        #expect(r.failed.count == 2)
        #expect(FileManager.default.fileExists(atPath: "/System"))
    }
}
