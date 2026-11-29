import Foundation
import Testing
@testable import DiskTidyCore

// Regression tests for the issues found in review: fake diff growth, hung subprocesses,
// background prompts, orphan false positives and gaps in the safety gate.

@Suite struct ShellTests {
    @Test func aHungToolIsKilledAtTheDeadline() {
        let start = Date()
        let r = Shell.run(["/bin/sleep", "5"], timeout: 1)
        #expect(r == nil)
        #expect(Date().timeIntervalSince(start) < 3.5, "must not wait for the tool")
    }

    @Test func normalToolsStillReturnOutput() {
        let r = Shell.run(["/bin/echo", "hello"], timeout: 5)
        #expect(r?.stdout == "hello\n")
        #expect(r?.status == 0)
    }

    @Test func missingToolsReturnNil() {
        #expect(Shell.run(["definitely-not-a-tool-xyz"]) == nil)
    }

    @Test func largeOutputDoesNotDeadlock() {
        let r = Shell.run(["/bin/sh", "-c", "head -c 3000000 /dev/zero | tr '\\0' 'a'"], timeout: 10)
        #expect((r?.stdout.count ?? 0) == 3_000_000)
    }
}

@Suite struct GateHardeningTests {
    func policy(_ t: TempHome, allowed: [String] = []) -> SafetyPolicy { SafetyPolicy(env: t.env, allowedRoots: allowed) }

    @Test func directChildrenOfLibraryAreProtected() {
        let t = TempHome()
        for name in ["Application Support", "Preferences", "Caches", "Containers", "Keychains", "Mail"] {
            #expect(throws: SafetyPolicy.Violation.self) { try policy(t).check(t.home.appendingPathComponent("Library/\(name)")) }
        }
    }

    @Test func itemsInsideLibraryFoldersStillAllowed() throws {
        let t = TempHome()
        _ = try policy(t).check(t.home.appendingPathComponent("Library/Application Support/SomeApp"))
        _ = try policy(t).check(t.home.appendingPathComponent("Library/Caches/com.vendor.app"))
        _ = try policy(t).check(t.home.appendingPathComponent("Library/Preferences/com.vendor.app.plist"))
    }

    @Test func applicationsUtilitiesIsProtected() {
        let t = TempHome()
        #expect(throws: SafetyPolicy.Violation.self) { try policy(t).check(URL(fileURLWithPath: "/Applications/Utilities")) }
    }

    @Test func appleAppsAreProtectedAnywhere() throws {
        let t = TempHome()
        let ext = t.mkdir("ext", in: t.root)
        let apple = t.app("Safari", bundleID: "com.apple.Safari", in: ext)
        let other = t.app("Thing", bundleID: "com.vendor.thing", in: ext)
        #expect(throws: SafetyPolicy.Violation.self) { try policy(t, allowed: [ext.path]).check(apple) }
        _ = try policy(t, allowed: [ext.path]).check(other)
    }
}

@Suite struct DiffComparabilityTests {
    func result(_ dirs: [(String, Int64)], skipped: [String] = []) -> WalkResult {
        WalkResult(root: "/r", dirs: dirs.map { DirRecord(path: $0.0, parent: FTSWalker.dirname($0.0), bytes: $0.1, files: 1) },
                   topFiles: [], totalBytes: dirs[0].1, fileCount: 1,
                   skipped: skipped.map { SkippedPath(path: $0, reason: "needs Full Disk Access") }, duration: 0)
    }

    @Test func grantingFullDiskAccessDoesNotLookLikeGrowth() throws {
        let idx = try Index(url: nil)
        // Scan 1: Mail was off limits. Scan 2: Full Disk Access granted, Mail is 5 GB.
        let gb = Int64(1 << 30)
        let a = try idx.save(result([("/r", 10 * gb), ("/r/Library", 1 * gb), ("/r/code", 9 * gb)], skipped: ["/r/Library/Mail"]),
                             started: Date(), finished: Date(), variant: .full, fullDiskAccess: false)
        let b = try idx.save(result([("/r", 15 * gb), ("/r/Library", 6 * gb), ("/r/Library/Mail", 5 * gb),
                                     ("/r/Library/Mail/V10", 5 * gb), ("/r/code", 9 * gb)]),
                             started: Date(), finished: Date(), variant: .full, fullDiskAccess: true)
        #expect(idx.changes(old: a, new: b).isEmpty, "\(idx.changes(old: a, new: b))")
    }

    @Test func realGrowthNextToASkippedFolderIsStillReported() throws {
        let idx = try Index(url: nil)
        let gb = Int64(1 << 30)
        let a = try idx.save(result([("/r", 10 * gb), ("/r/code", 9 * gb), ("/r/Library", 1 * gb)], skipped: ["/r/Library/Mail"]),
                             started: Date(), finished: Date())
        let b = try idx.save(result([("/r", 17 * gb), ("/r/code", 11 * gb), ("/r/Library", 6 * gb), ("/r/Library/Mail", 5 * gb)]),
                             started: Date(), finished: Date())
        #expect(idx.changes(old: a, new: b).map(\.path) == ["/r/code"])
    }

    @Test func onlyScansOfTheSameVariantArePaired() throws {
        let idx = try Index(url: nil)
        let r = result([("/r", 1)])
        try idx.save(r, started: Date(), finished: Date(), variant: .full)
        try idx.save(r, started: Date(), finished: Date(), variant: .background)
        #expect(idx.comparablePair(root: "/r") == nil, "a full and a background scan can't be compared")
        try idx.save(r, started: Date(), finished: Date(), variant: .background)
        let pair = try #require(idx.comparablePair(root: "/r"))
        #expect(pair.old.variant == .background && pair.new.variant == .background)
        #expect(pair.old.id < pair.new.id)
    }

    @Test func backgroundScansLeaveOutDesktopAndDocuments() throws {
        let t = TempHome()
        t.write("Documents/a.bin", bytes: 3 * MB)
        t.write("Desktop/b.bin", bytes: 3 * MB)
        t.write("code/c.bin", bytes: 1 * MB)
        let bg = ExplorerScanner(env: t.env, fullDiskAccess: true).scan(.home, variant: .background, index: nil).result
        #expect(bg.totalBytes < 3 * Int64(MB))
        #expect(bg.skipped.filter { $0.reason == "not part of the background scan" }.count == 2)
        let full = ExplorerScanner(env: t.env, fullDiskAccess: true).scan(.home, variant: .full, index: nil).result
        #expect(full.totalBytes >= 7 * Int64(MB))
    }
}

@Suite struct PrivacyTests {
    func scanner(_ t: TempHome, rules: [Rule], fda: Bool, registered: Set<String> = []) -> CleanupScanner {
        var env = t.env
        env.isRegistered = { registered.contains($0) }
        var th = Thresholds(); th.minSuggestionBytes = Int64(MB); th.orphanMinBytes = Int64(MB)
        return CleanupScanner(env: env, rules: rules, thresholds: th, fullDiskAccess: fda)
    }

    func rule(_ id: String, _ path: String) -> Rule {
        Rule(id: id, title: id, detail: "d", category: .devtools, risk: .safe, paths: [path], command: "c")
    }

    @Test func protectedRuleFoldersAreNotReadWithoutFullDiskAccess() {
        let t = TempHome()
        t.write("Library/Containers/com.docker.docker/Data/vm.img", bytes: 4 * MB)
        t.write("plain/a.bin", bytes: 4 * MB)
        let rules = [rule("docker", "~/Library/Containers/com.docker.docker/Data"), rule("plain", "~/plain")]
        var skipped: [SkippedPath] = []
        let blocked = scanner(t, rules: rules, fda: false).ruleSuggestions(skipped: &skipped)
        #expect(blocked.map(\.id) == ["plain"])
        #expect(skipped.contains { $0.path.hasSuffix("com.docker.docker/Data") && $0.reason == "needs Full Disk Access" })

        var none: [SkippedPath] = []
        let open = scanner(t, rules: rules, fda: true).ruleSuggestions(skipped: &none)
        #expect(Set(open.map(\.id)) == ["docker", "plain"])
        #expect(none.isEmpty)
    }

    @Test func systemDataFlagsProtectedFoldersInsteadOfWalkingThem() {
        let t = TempHome()
        t.write("Library/Mail/V10/m.emlx", bytes: 2 * MB)
        let tmp = t.mkdir("tmp", in: t.root)
        let blocked = SystemDataAnalyzer(env: t.env, tempRoot: tmp.path, fullDiskAccess: false).analyze()
        let mail = blocked.items.first { $0.id == "mail" }
        #expect(mail?.bytes == nil)
        #expect(mail?.needsAccess == true)
        let open = SystemDataAnalyzer(env: t.env, tempRoot: tmp.path, fullDiskAccess: true).analyze()
        #expect((open.items.first { $0.id == "mail" }?.bytes ?? 0) >= 2 * Int64(MB))
    }

    @Test func appsRegisteredWithLaunchServicesAreNotOrphans() {
        let t = TempHome()
        t.write("Library/Caches/com.elsewhere.tool/a.bin", bytes: 2 * MB)    // app installed outside /Applications
        t.write("Library/Caches/com.truly.gone/b.bin", bytes: 2 * MB)
        let s = scanner(t, rules: [], fda: true, registered: ["com.elsewhere.tool"]).orphanedLeftovers()
        #expect(s?.items.map { ($0.path as NSString).lastPathComponent } == ["com.truly.gone"])
    }
}


// MARK: - Second review

@Suite struct IndexRetentionTests {
    func tiny(_ root: String = "/r") -> WalkResult {
        WalkResult(root: root, dirs: [DirRecord(path: root, parent: "/", bytes: 1, files: 1)], topFiles: [], totalBytes: 1,
                   fileCount: 1, skipped: [], duration: 0)
    }

    @Test func backgroundSnapshotsNeverEvictTheFullExplorerScan() throws {
        let idx = try Index(url: nil)
        let full = try idx.save(tiny(), started: Date(), finished: Date(), variant: .full)
        for _ in 0..<(Index.keepScansPerRoot + 5) { try idx.save(tiny(), started: Date(), finished: Date(), variant: .background) }
        let all = idx.scans(root: "/r")
        #expect(all.contains { $0.id == full }, "the user's full scan must survive a stream of background scans")
        #expect(all.filter { $0.variant == .background }.count == Index.keepScansPerRoot)
        #expect(all.filter { $0.variant == .full }.count == 1)
    }

    @Test func baselineIsAboutAWeekOldNotTheLastClick() throws {
        let idx = try Index(url: nil)
        let now = Date()
        func save(daysAgo: Double) throws {
            try idx.save(tiny(), started: now, finished: now.addingTimeInterval(-daysAgo * 86_400), variant: .background)
        }
        try save(daysAgo: 10); try save(daysAgo: 3); try save(daysAgo: 0)
        let pair = try #require(idx.comparablePair(root: "/r"))
        #expect(abs(now.timeIntervalSince(pair.old.finished) / 86_400 - 10) < 0.01, "compares with last week, not 3 days ago")
    }

    @Test func fallsBackToTheOldestWhenNothingIsAWeekOld() throws {
        let idx = try Index(url: nil)
        let now = Date()
        func save(daysAgo: Double) throws {
            try idx.save(tiny(), started: now, finished: now.addingTimeInterval(-daysAgo * 86_400), variant: .background)
        }
        try save(daysAgo: 3); try save(daysAgo: 1); try save(daysAgo: 0)
        let pair = try #require(idx.comparablePair(root: "/r"))
        #expect(abs(now.timeIntervalSince(pair.old.finished) / 86_400 - 3) < 0.01)
        #expect(pair.new.id > pair.old.id)
    }
}

@Suite struct RunTimeoutTests {
    func rule(_ argv: [String]) -> Rule {
        var r = Rule(id: "slow", title: "slow", detail: "d", category: .devtools, risk: .safe, paths: ["~/Library/pnpm/store"],
                     command: "c", autoClean: AutoCleanAction(kind: .run, argv: argv))
        r.builtIn = true
        return r
    }

    @Test func shellReportsWhyThereWasNoResult() {
        if case .timedOut = Shell.runDetailed(["/bin/sleep", "5"], timeout: 1) {} else { Issue.record("expected timedOut") }
        if case .notFound = Shell.runDetailed(["definitely-not-a-tool-xyz"]) {} else { Issue.record("expected notFound") }
        if case .finished(let r) = Shell.runDetailed(["/usr/bin/true"]) { #expect(r.status == 0) } else { Issue.record("expected finished") }
    }

    @Test func autoCleanReportsATimeoutAsATimeoutNotALaunchFailure() {
        let t = TempHome()
        t.write("Library/pnpm/store/a.bin", bytes: 1000)
        var cleaner = AutoCleaner(env: t.env, rules: [rule(["/bin/sleep", "5"])])
        cleaner.runTimeout = 1
        let out = cleaner.run(config: AutoCleanConfig(enabled: true, ruleIDs: ["slow"]), dryRun: false)
        guard case .failed(let why) = out.first?.status else { Issue.record("expected failed, got \(String(describing: out.first?.status))"); return }
        #expect(why.contains("timed out"), "\(why)")
    }

    @Test func autoCleanDefaultDeadlineIsMinutesNotSeconds() {
        let t = TempHome()
        #expect(AutoCleaner(env: t.env, rules: []).runTimeout >= 120)
    }
}

@Suite struct WholeDiskListingTests {
    @Test func childrenOnOtherVolumesAreNotSizedLive() throws {
        let t = TempHome()
        // The walker always records a scan root's direct children, so test one level down:
        // mid/big is recorded (3 MB), mid/small is below the 1 MB threshold and is not.
        t.write("mid/big/b.bin", bytes: 3 * MB)
        t.write("mid/small/s.txt", bytes: 100)
        let idx = try Index(url: nil)
        let (_, id) = ExplorerScanner(env: t.env, fullDiskAccess: true).scan(.home, index: idx)
        let scan = try #require(id)
        let dev = try #require(FolderListing.device(forScanRoot: t.home.path))
        let mid = t.home.appendingPathComponent("mid").path

        let same = FolderListing.list(path: mid, scan: scan, index: idx, onlyDevice: dev).entries.map(\.name)
        #expect(same.contains("small") && same.contains("big"), "on the scanned volume, small folders are sized live")

        // Pretend everything lives on another volume (like /System when browsing "/").
        let other = FolderListing.list(path: mid, scan: scan, index: idx, onlyDevice: dev &+ 1).entries.map(\.name)
        #expect(other.contains("big"), "folders recorded in the scan are always shown")
        #expect(!other.contains("small"), "unindexed folders on another volume must not be walked")
    }

    @Test func wholeDiskScansTheDataVolumeDevice() {
        let d1 = FolderListing.device(forScanRoot: "/")
        var st = stat()
        lstat(ExplorerScanner.dataVolume, &st)
        #expect(d1 == st.st_dev)
    }
}
