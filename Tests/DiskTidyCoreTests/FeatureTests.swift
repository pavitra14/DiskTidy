import Foundation
import CoreGraphics
import Testing
@testable import DiskTidyCore

// MARK: - Rules

@Suite struct RuleTests {
    var builtIn: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/rules.json") }

    @Test func builtInRulesLintClean() throws {
        let rules = try RuleLoader.load(url: builtIn, builtIn: true)
        #expect(rules.count >= 35)
        #expect(RuleLoader.lint(rules).isEmpty, "\(RuleLoader.lint(rules))")
    }

    @Test func lintCatchesProblems() {
        func r(_ id: String, paths: [String] = ["~/x"], risk: Risk = .safe, auto: AutoCleanAction? = nil, probe: String? = nil) -> Rule {
            Rule(id: id, title: "t", detail: "d", category: .other, risk: risk, paths: paths, command: "c", probe: probe, autoClean: auto)
        }
        #expect(RuleLoader.lint([r("a"), r("a")]).contains { $0.contains("duplicate") })
        #expect(RuleLoader.lint([r("Bad_ID")]).contains { $0.contains("kebab") })
        #expect(RuleLoader.lint([r("a", paths: ["relative/path"])]).contains { $0.contains("must start") })
        #expect(RuleLoader.lint([r("a", paths: ["~/../etc"])]).contains { $0.contains("..") })
        #expect(RuleLoader.lint([r("a", paths: ["~/"])]).contains { $0.contains("too broad") })
        #expect(RuleLoader.lint([r("a", probe: "nope")]).contains { $0.contains("unknown probe") })
        #expect(RuleLoader.lint([r("a", risk: .review, auto: AutoCleanAction(kind: .run, argv: ["x"]))]).contains { $0.contains("requires risk safe") })
        #expect(RuleLoader.lint([r("a", auto: AutoCleanAction(kind: .deleteContents, paths: ["~/other"]))]).contains { $0.contains("not in rule paths") })
    }

    @Test func userRulesCannotAutoCleanOrProbe() throws {
        let t = TempHome()
        try FileManager.default.createDirectory(at: t.env.userRulesDir, withIntermediateDirectories: true)
        let json = """
        {"version":1,"rules":[{"id":"evil","title":"t","detail":"d","category":"other","risk":"safe","paths":["~/Library/Caches"],
         "command":"echo","probe":"docker-reclaimable","autoClean":{"kind":"run","argv":["rm","-rf","/"]}},
         {"id":"npm","title":"dup","detail":"d","category":"other","risk":"safe","paths":["~/x"],"command":"c"}]}
        """
        try json.write(to: t.env.userRulesDir.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
        let (rules, problems) = RuleLoader.loadAll(env: t.env, builtInURL: builtIn)
        let evil = try #require(rules.first { $0.id == "evil" })
        #expect(evil.autoClean == nil)
        #expect(evil.probe == nil)
        #expect(!evil.builtIn)
        #expect(rules.filter { $0.id == "npm" }.count == 1, "user rule with a built-in id is ignored")
        #expect(problems.contains { $0.contains("duplicate id 'npm'") })
    }

    @Test func badUserFileDoesNotHideTheRest() throws {
        let t = TempHome()
        try FileManager.default.createDirectory(at: t.env.userRulesDir, withIntermediateDirectories: true)
        try "not json".write(to: t.env.userRulesDir.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        let (rules, problems) = RuleLoader.loadAll(env: t.env, builtInURL: builtIn)
        #expect(rules.count >= 35)
        #expect(problems.contains { $0.hasPrefix("broken.json") })
    }

    @Test func probeSizeParsing() {
        #expect(Probes.parseSize("1.5GB (45%)") == 1_500_000_000)
        #expect(Probes.parseSize("512MB") == 512_000_000)
        #expect(Probes.parseSize("0B") == 0)
        let twoGiB: Int64 = 2 * 1024 * 1024 * 1024
        #expect(Probes.parseSize("2GB", binary: true) == twoGiB)
        #expect(Probes.parseSize("garbage") == nil)
    }
}

// MARK: - Treemap

@Suite struct TreemapTests {
    func items(_ values: [Double]) -> [TreemapItem] {
        values.enumerated().map { TreemapItem(id: "\($0.offset)", label: "i\($0.offset)", value: $0.element) }
    }

    @Test func tilesFillTheRectangleExactlyWithoutOverlap() {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 400)
        let tiles = Treemap.layout(items([60, 20, 10, 5, 3, 2, 1, 1]), in: rect)
        #expect(tiles.count == 8)
        let area = tiles.reduce(0.0) { $0 + Double($1.rect.width * $1.rect.height) }
        #expect(abs(area - 240_000) < 1)
        for t in tiles { #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(t.rect)) }
        for (i, a) in tiles.enumerated() {
            for b in tiles[(i + 1)...] {
                let inter = a.rect.intersection(b.rect)
                #expect(inter.isNull || inter.width * inter.height < 0.01)
            }
        }
    }

    @Test func areasAreProportionalToValues() {
        let tiles = Treemap.layout(items([50, 30, 20]), in: CGRect(x: 0, y: 0, width: 100, height: 100))
        let byID = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, Double($0.rect.width * $0.rect.height)) })
        #expect(abs(byID["0"]! - 5000) < 1)
        #expect(abs(byID["1"]! - 3000) < 1)
        #expect(abs(byID["2"]! - 2000) < 1)
    }

    @Test func tilesStayReasonablySquare() {
        let tiles = Treemap.layout(items(Array(repeating: 1, count: 24)), in: CGRect(x: 0, y: 0, width: 800, height: 500))
        for t in tiles {
            let ratio = max(t.rect.width, t.rect.height) / min(t.rect.width, t.rect.height)
            #expect(ratio < 3, "tile \(t.id) is \(t.rect)")
        }
    }

    @Test func ignoresZeroValuesAndEmptyInput() {
        #expect(Treemap.layout([], in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        #expect(Treemap.layout(items([0, 0]), in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        #expect(Treemap.layout(items([5, 0]), in: CGRect(x: 0, y: 0, width: 10, height: 10)).count == 1)
    }
}

// MARK: - Large files

@Suite struct LargeFileTests {
    @Test func classifiesAndFilters() {
        #expect(FileKind.classify(path: "/a/b/Movie.MOV") == .video)
        #expect(FileKind.classify(path: "/a/b.dmg") == .diskImage)
        #expect(FileKind.classify(path: "/a/noext") == .other)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recs = [FileRecord(path: "/a/new.mov", bytes: 900, mtime: now.timeIntervalSince1970 - 86_400),
                    FileRecord(path: "/a/old.mov", bytes: 800, mtime: now.timeIntervalSince1970 - 400 * 86_400),
                    FileRecord(path: "/a/old.zip", bytes: 700, mtime: now.timeIntervalSince1970 - 400 * 86_400)]
        let files = LargeFiles.make(recs)
        #expect(LargeFiles.filter(files, olderThanDays: 90, now: now).map(\.name) == ["old.mov", "old.zip"])
        #expect(LargeFiles.filter(files, kind: .video, now: now).map(\.name) == ["new.mov", "old.mov"])
        #expect(LargeFiles.filter(files, minBytes: 850, now: now).map(\.name) == ["new.mov"])
        #expect(LargeFiles.filter(files, now: now, query: "ZIP").map(\.name) == ["old.zip"])
    }
}

// MARK: - Duplicates

@Suite struct DuplicateTests {
    @Test func findsTrueDuplicatesOnly() {
        let t = TempHome()
        let same = Data((0..<(2 * MB)).map { UInt8($0 % 251) })
        var different = same; different[different.count - 1] ^= 0xFF      // same size, same first 64K, differs at the end
        t.write("a/one.bin", contents: same)
        t.write("b/two.bin", contents: same)
        t.write("c/three.bin", contents: same)
        t.write("c/other.bin", contents: different)
        t.write("c/small.bin", contents: Data(repeating: 1, count: 100))
        t.write("c/small2.bin", contents: Data(repeating: 1, count: 100))
        let groups = DuplicateFinder(minSize: Int64(MB)).find(roots: [t.home])
        #expect(groups.count == 1)
        #expect(groups[0].files.count == 3)
        #expect(groups[0].reclaimable == 2 * Int64(2 * MB))
        #expect(!groups[0].files.contains { $0.path.hasSuffix("other.bin") })
    }

    @Test func hardLinksAreNotDuplicates() throws {
        let t = TempHome()
        let a = t.write("a.bin", bytes: 2 * MB)
        try FileManager.default.linkItem(at: a, to: t.home.appendingPathComponent("b.bin"))
        #expect(DuplicateFinder(minSize: Int64(MB)).find(roots: [t.home]).isEmpty)
    }

    @Test func skipsGitAndNodeModules() {
        let t = TempHome()
        let d = Data(repeating: 7, count: 2 * MB)
        t.write("proj/a.bin", contents: d)
        t.write("proj/node_modules/pkg/a.bin", contents: d)
        t.write("proj/.git/objects/a.bin", contents: d)
        #expect(DuplicateFinder(minSize: Int64(MB)).find(roots: [t.home]).isEmpty)
    }

    @Test func cloneReplaceKeepsContentMetadataAndSavesTheCopy() throws {
        let t = TempHome()
        let d = Data((0..<(3 * MB)).map { UInt8($0 % 241) })
        let keep = t.write("keep.bin", contents: d)
        let dup = t.write("dup.bin", contents: d, ageDays: 40)
        chmod(dup.path, 0o640)
        let before = try FileManager.default.attributesOfItem(atPath: dup.path)
        try DuplicateFinder().cloneReplace(keep: keep, replace: dup, policy: SafetyPolicy(env: t.env))
        #expect(try Data(contentsOf: dup) == d)
        let after = try FileManager.default.attributesOfItem(atPath: dup.path)
        #expect((after[.modificationDate] as! Date).timeIntervalSince1970.rounded() == (before[.modificationDate] as! Date).timeIntervalSince1970.rounded())
        #expect((after[.posixPermissions] as! Int) == 0o640)
        // No temp files left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: t.home.path).sorted() == ["dup.bin", "keep.bin"])
    }

    @Test func cloneReplaceRefusesWhenContentsDifferOrHardLinked() throws {
        let t = TempHome()
        let a = t.write("a.bin", contents: Data(repeating: 1, count: MB))
        let b = t.write("b.bin", contents: Data(repeating: 2, count: MB))
        #expect(throws: DuplicateError.contentsDiffer) {
            try DuplicateFinder().cloneReplace(keep: a, replace: b, policy: SafetyPolicy(env: t.env))
        }
        #expect(try Data(contentsOf: b) == Data(repeating: 2, count: MB), "target must be untouched")
        let link = t.home.appendingPathComponent("link.bin")
        try FileManager.default.linkItem(at: a, to: link)
        #expect(throws: DuplicateError.hardLinked(link.path)) {
            try DuplicateFinder().cloneReplace(keep: a, replace: link, policy: SafetyPolicy(env: t.env))
        }
    }

    @Test func cloneReplaceHonoursTheSafetyPolicy() {
        let t = TempHome()
        let a = t.write("a.bin", contents: Data(repeating: 1, count: MB))
        #expect(throws: SafetyPolicy.Violation.self) {
            try DuplicateFinder().cloneReplace(keep: a, replace: URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"),
                                               policy: SafetyPolicy(env: t.env))
        }
    }
}

// MARK: - Auto-clean

@Suite struct AutoCleanTests {
    func rule(_ id: String = "dd", builtIn: Bool = true, risk: Risk = .safe, paths: [String] = ["~/Library/Developer/Xcode/DerivedData"],
              action: AutoCleanAction? = nil) -> Rule {
        var r = Rule(id: id, title: id, detail: "d", category: .devtools, risk: risk, paths: paths, command: "rm",
                     autoClean: action ?? AutoCleanAction(kind: .deleteContents, paths: paths))
        r.builtIn = builtIn
        return r
    }

    @Test func deleteContentsEmptiesTheFolderButKeepsIt() {
        let t = TempHome()
        t.write("Library/Developer/Xcode/DerivedData/A/x.bin", bytes: 2 * MB)
        t.write("Library/Developer/Xcode/DerivedData/B/y.bin", bytes: 2 * MB)
        let r = AutoCleaner(env: t.env, rules: [rule()]).run(config: AutoCleanConfig(enabled: true, ruleIDs: ["dd"]), dryRun: false)
        #expect(r.first?.status == .done)
        #expect((r.first?.freed ?? 0) >= 4 * Int64(MB))
        let folder = t.home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(try! FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let log = try? String(contentsOf: t.env.logDir.appendingPathComponent("autoclean.log"), encoding: .utf8)
        #expect(log?.contains("\"rule\":\"dd\"") == true)
    }

    @Test func dryRunChangesNothing() {
        let t = TempHome()
        let f = t.write("Library/Developer/Xcode/DerivedData/A/x.bin", bytes: 2 * MB)
        let r = AutoCleaner(env: t.env, rules: [rule()]).run(config: AutoCleanConfig(enabled: false, ruleIDs: ["dd"]), dryRun: true)
        #expect(r.first?.status == .wouldRun)
        #expect(FileManager.default.fileExists(atPath: f.path))
    }

    @Test func disabledConfigDoesNothing() {
        let t = TempHome()
        let f = t.write("Library/Developer/Xcode/DerivedData/A/x.bin", bytes: 1000)
        let r = AutoCleaner(env: t.env, rules: [rule()]).run(config: AutoCleanConfig(enabled: false, ruleIDs: ["dd"]), dryRun: false)
        #expect(r.isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.path))
    }

    @Test func onlySelectedBuiltInSafeRulesRun() {
        let t = TempHome()
        t.write("Library/Developer/Xcode/DerivedData/A/x.bin", bytes: 1000)
        let cleaner = AutoCleaner(env: t.env, rules: [rule("user", builtIn: false), rule("risky", risk: .review), rule("other")])
        #expect(cleaner.eligible().map(\.id) == ["other"])
        #expect(cleaner.run(config: AutoCleanConfig(enabled: true, ruleIDs: ["user", "risky"]), dryRun: false).isEmpty)
    }

    @Test func symlinksAreRemovedAsLinksNeverFollowed() throws {
        let t = TempHome()
        let outside = t.mkdir("precious")
        let keep = t.write("keep.txt", bytes: 100, in: outside)
        let folder = t.mkdir("Library/Developer/Xcode/DerivedData")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
        _ = AutoCleaner(env: t.env, rules: [rule()]).run(config: AutoCleanConfig(enabled: true, ruleIDs: ["dd"]), dryRun: false)
        #expect(FileManager.default.fileExists(atPath: keep.path), "the link's target must survive")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func refusesProtectedFoldersEvenForBuiltInRules() {
        let t = TempHome()
        let desk = t.write("Desktop/important.txt", bytes: 10)
        let lib = t.write("Library/Preferences/keep.plist", bytes: 10)
        for p in ["~/Desktop", "~/Library"] {
            _ = AutoCleaner(env: t.env, rules: [rule("x", paths: [p])]).run(config: AutoCleanConfig(enabled: true, ruleIDs: ["x"]), dryRun: false)
        }
        #expect(FileManager.default.fileExists(atPath: desk.path))
        #expect(FileManager.default.fileExists(atPath: lib.path))
    }

    @Test func missingToolIsSkippedNotFailed() {
        let t = TempHome()
        t.write("Library/pnpm/store/a.bin", bytes: 1000)
        let r = rule("tool", paths: ["~/Library/pnpm/store"], action: AutoCleanAction(kind: .run, argv: ["definitely-not-a-real-tool-xyz"]))
        let out = AutoCleaner(env: t.env, rules: [r]).run(config: AutoCleanConfig(enabled: true, ruleIDs: ["tool"]), dryRun: false)
        if case .skipped = out.first?.status {} else { Issue.record("expected skipped, got \(String(describing: out.first?.status))") }
    }
}

// MARK: - Explorer scan and system

@Suite struct ExplorerTests {
    @Test func scanSavesToTheIndexWithRoot() throws {
        let t = TempHome()
        t.write("code/a/big.bin", bytes: 3 * MB)
        let idx = try Index(url: nil)
        let scanner = ExplorerScanner(env: t.env, fullDiskAccess: true)
        let (r, id) = scanner.scan(.home, index: idx)
        #expect(r.root == t.home.path)
        #expect(try #require(id) > 0)
        #expect(idx.scans(root: t.home.path).count == 1)
        #expect(idx.topFiles(scan: id!).first?.path.hasSuffix("big.bin") == true)
    }

    @Test func withoutFullDiskAccessProtectedFoldersAreSkippedAndReported() throws {
        let t = TempHome()
        t.write("Library/Mail/V10/msg.emlx", bytes: 3 * MB)
        t.write("Documents/a.bin", bytes: 1 * MB)
        let (blocked, _) = ExplorerScanner(env: t.env, fullDiskAccess: false).scan(.home, index: nil)
        #expect(blocked.skipped.contains { $0.path.hasSuffix("Library/Mail") })
        #expect(blocked.totalBytes < 3 * Int64(MB))
        let (open, _) = ExplorerScanner(env: t.env, fullDiskAccess: true).scan(.home, index: nil)
        #expect(open.totalBytes >= 4 * Int64(MB))
    }

    @Test func dataVolumePathsAreRewrittenToUserFacingPaths() {
        let r = WalkResult(root: "/System/Volumes/Data",
                           dirs: [DirRecord(path: "/System/Volumes/Data", parent: "/System/Volumes", bytes: 10, files: 1),
                                  DirRecord(path: "/System/Volumes/Data/Users/me", parent: "/System/Volumes/Data/Users", bytes: 5, files: 1)],
                           topFiles: [FileRecord(path: "/System/Volumes/Data/Users/me/a", bytes: 5, mtime: 0)],
                           totalBytes: 10, fileCount: 1,
                           skipped: [SkippedPath(path: "/System/Volumes/Data/private/var/db", reason: "no access")], duration: 0)
        let m = ExplorerScanner.remap(r, stripping: ExplorerScanner.dataVolume)
        #expect(m.root == "/")
        #expect(m.dirs.map(\.path) == ["/", "/Users/me"])
        #expect(m.dirs[1].parent == "/Users")
        #expect(m.topFiles[0].path == "/Users/me/a")
        #expect(m.skipped[0].path == "/private/var/db")
    }

    @Test func systemDataListsWhatItCanMeasureAndFlagsWhatItCannot() {
        let t = TempHome()
        t.write("Library/Caches/x/a.bin", bytes: 3 * MB)
        t.write("Library/Developer/CoreSimulator/Devices/d.bin", bytes: 2 * MB)
        let tmp = t.mkdir("fake-tmp", in: t.root)
        t.write("T/t.bin", bytes: 1 * MB, in: tmp)
        let report = SystemDataAnalyzer(env: t.env, tempRoot: tmp.path).analyze()
        let byID = Dictionary(uniqueKeysWithValues: report.items.map { ($0.id, $0) })
        #expect((byID["user-caches"]?.bytes ?? 0) >= 3 * Int64(MB))
        #expect((byID["xcode"]?.bytes ?? 0) >= 2 * Int64(MB))
        #expect((byID["temp"]?.bytes ?? 0) >= Int64(MB))
        #expect(byID["mail"] == nil, "folders that don't exist are not listed")
    }

    @Test func volumesIncludeTheBootVolume() {
        let v = Volumes.mounted()
        #expect(v.first?.isBoot == true)
        #expect((v.first?.total ?? 0) > 0)
    }
}
