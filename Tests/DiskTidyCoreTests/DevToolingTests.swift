import Foundation
import Testing
@testable import DiskTidyCore

// Tests for the developer-focused features: richer rules, Docker probes, toolchains, git bloat,
// project config, the CLI helpers and the removal manifest.

@Suite struct DevRuleTests {
    func rule(_ id: String, paths: [String] = ["~/x"], probe: String? = nil, probeOnly: Bool? = nil) -> Rule {
        Rule(id: id, title: "t", detail: "d", category: .devtools, risk: .safe, paths: paths, command: "c",
             probe: probe, probeOnly: probeOnly)
    }

    func decode(_ json: String, builtIn: Bool) throws -> Rule {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try RuleLoader.load(url: url, builtIn: builtIn)[0]
    }

    @Test func lintCatchesTheSameFolderInTwoRules() {
        let errors = RuleLoader.lint([rule("a", paths: ["~/cache"]), rule("b", paths: ["~/cache"])])
        #expect(errors.contains { $0.contains("also in rule 'a'") })
        #expect(RuleLoader.lint([rule("a", paths: ["~/cache"]), rule("b", paths: ["~/cache/sub"])]).isEmpty)
    }

    @Test func probeOnlyRulesNeedAProbeButNoFolder() {
        #expect(RuleLoader.lint([rule("a", paths: [], probe: "docker-images", probeOnly: true)]).isEmpty)
        #expect(RuleLoader.lint([rule("a", paths: [], probeOnly: true)]).contains { $0.contains("needs a probe") })
        #expect(RuleLoader.lint([rule("a", paths: [])]).contains { $0.contains("no paths") })
    }

    @Test func userRulesCannotProbeButMayLabelRebuildCost() throws {
        let json = #"{"version":1,"rules":[{"id":"mine","title":"t","detail":"d","category":"other","risk":"safe","paths":["~/x"],"command":"c","probe":"docker-images","probeOnly":true,"rebuild":"slow"}]}"#
        let r = try decode(json, builtIn: false)
        #expect(r.probe == nil && r.probeOnly == nil)
        #expect(r.rebuild == .slow)
    }

    @Test func rulesWithoutTheNewFieldsStillDecode() throws {
        let json = #"{"version":1,"rules":[{"id":"old","title":"t","detail":"d","category":"other","risk":"safe","paths":["~/x"],"command":"c"}]}"#
        let r = try decode(json, builtIn: true)
        #expect(r.rebuild == nil && r.probeOnly == nil)
    }
}

@Suite struct DockerProbeTests {
    static let sample = """
    {"Active":"3","Reclaimable":"1.5GB (60%)","Size":"2.5GB","TotalCount":"8","Type":"Images"}
    {"Active":"1","Reclaimable":"12.5MB (100%)","Size":"12.5MB","TotalCount":"2","Type":"Containers"}
    {"Active":"2","Reclaimable":"300MB (30%)","Size":"1GB","TotalCount":"4","Type":"Local Volumes"}
    {"Active":"0","Reclaimable":"4.2GB","Size":"4.2GB","TotalCount":"40","Type":"Build Cache"}
    not json at all
    """

    @Test func parsesEachTypeFromSystemDf() {
        let u = Probes.parseDockerUsage(Self.sample)
        #expect(u.keys.sorted() == ["Build Cache", "Containers", "Images", "Local Volumes"])
        #expect(u["Images"] == Probes.DockerUsage(size: 2_500_000_000, reclaimable: 1_500_000_000))
        #expect(u["Local Volumes"]?.reclaimable == 300_000_000)
        #expect(u["Build Cache"]?.reclaimable == 4_200_000_000)
    }

    @Test func emptyOrBrokenOutputParsesToNothing() {
        #expect(Probes.parseDockerUsage("").isEmpty)
        #expect(Probes.parseDockerUsage("{\"Type\":\"Images\"}").isEmpty)
    }

    @Test func everyBuiltInProbeNameIsKnownToTheRunner() {
        // Unknown names return nil rather than crash; known names are listed for lint.
        for name in Probes.names { _ = name }
        #expect(Probes.names.isSuperset(of: ["docker-images", "docker-containers", "docker-volumes",
                                             "docker-build-cache", "docker-disk-slack"]))
    }
}

@Suite struct ToolchainTests {
    func scanner(_ t: TempHome) -> CleanupScanner {
        var th = Thresholds(); th.minSuggestionBytes = Int64(MB)
        return CleanupScanner(env: t.env, rules: [], thresholds: th)
    }

    @Test func versionComparisonIsNumeric() {
        #expect(ToolVersions.compare("3.10.1", "3.9.7") == 1)
        #expect(ToolVersions.compare("v20.11.0", "20.11.0") == 0)
        #expect(ToolVersions.newest(["v18.19.0", "v20.11.0", "v9.0.0"]) == "v20.11.0")
    }

    @Test func keptHonoursDefaultsPinsAndAliases() {
        let v = ["v18.19.0", "v20.10.0", "v20.11.0", "v22.1.0"]
        #expect(ToolVersions.kept(versions: v, tokens: ["20"]) == ["v20.10.0", "v20.11.0"])
        #expect(ToolVersions.kept(versions: v, tokens: ["v18.19.0", "lts/*"]) == ["v18.19.0", "v22.1.0"])
        #expect(ToolVersions.kept(versions: v, tokens: []) == ["v22.1.0"], "nothing named: only the newest is safe")
        #expect(ToolVersions.kept(versions: ["stable-aarch64-apple-darwin", "1.70.0-aarch64-apple-darwin"], tokens: ["stable"])
                == ["stable-aarch64-apple-darwin"])
    }

    @Test func nvmKeepsTheDefaultAndPinnedVersionsAndOffersTheRest() {
        let t = TempHome()
        for v in ["v16.20.0", "v18.19.0", "v20.11.0", "v22.1.0"] { t.write(".nvm/versions/node/\(v)/bin/node", bytes: 2 * MB) }
        t.write(".nvm/alias/default", contents: Data("v20.11.0\n".utf8))
        let proj = t.mkdir("code/legacy")
        t.write(".nvmrc", contents: Data("18\n".utf8), in: proj)
        let projects = [DevProject(path: proj.path, name: "legacy", lastActivity: nil, isRepo: false, artifacts: [], totalBytes: 0, gitBytes: 0)]
        let out = scanner(t).versionManagerSuggestions(projects: projects)
        #expect(out.count == 1 && out[0].id == "toolchain-nvm")
        let offered = Set(out[0].items.map { ($0.path as NSString).lastPathComponent })
        #expect(offered == ["v16.20.0", "v22.1.0"], "default (v20.11.0) and the .nvmrc pin (18) must stay")
        #expect(out[0].risk == .review)
    }

    @Test func nvmDefaultCanBeAnLtsAliasChain() {
        let t = TempHome()
        for v in ["v18.19.0", "v20.11.0"] { t.write(".nvm/versions/node/\(v)/bin/node", bytes: 2 * MB) }
        t.write(".nvm/alias/default", contents: Data("lts/hydrogen\n".utf8))
        t.write(".nvm/alias/lts/hydrogen", contents: Data("v18.19.0\n".utf8))
        let out = scanner(t).versionManagerSuggestions(projects: [])
        #expect(out.first?.items.map { ($0.path as NSString).lastPathComponent } == ["v20.11.0"])
    }

    @Test func aSingleInstalledVersionIsNeverOffered() {
        let t = TempHome()
        t.write(".pyenv/versions/3.12.1/bin/python", bytes: 3 * MB)
        #expect(scanner(t).versionManagerSuggestions(projects: []).isEmpty)
    }

    @Test func rustupKeepsDefaultAndPinnedToolchains() {
        let t = TempHome()
        for n in ["stable-aarch64-apple-darwin", "1.70.0-aarch64-apple-darwin", "nightly-2024-01-01-aarch64-apple-darwin"] {
            t.write(".rustup/toolchains/\(n)/bin/rustc", bytes: 2 * MB)
        }
        t.write(".rustup/settings.toml", contents: Data("default_toolchain = \"stable-aarch64-apple-darwin\"\n".utf8))
        let proj = t.mkdir("code/pinned")
        t.write("rust-toolchain.toml", contents: Data("[toolchain]\nchannel = \"1.70.0\"\n".utf8), in: proj)
        let projects = [DevProject(path: proj.path, name: "pinned", lastActivity: nil, isRepo: false, artifacts: [], totalBytes: 0, gitBytes: 0)]
        let out = scanner(t).versionManagerSuggestions(projects: projects)
        #expect(out.first?.items.map { ($0.path as NSString).lastPathComponent } == ["nightly-2024-01-01-aarch64-apple-darwin"])
    }

    @Test func asdfUsesToolVersionsPerTool() {
        let t = TempHome()
        for v in ["18.0.0", "20.0.0"] { t.write(".asdf/installs/nodejs/\(v)/bin/node", bytes: 2 * MB) }
        for v in ["3.1.0", "3.2.0"] { t.write(".asdf/installs/ruby/\(v)/bin/ruby", bytes: 2 * MB) }
        t.write(".tool-versions", contents: Data("nodejs 20.0.0\nruby 3.1.0\n".utf8))
        let items = scanner(t).versionManagerSuggestions(projects: []).first?.items.map { ($0.path as NSString).lastPathComponent }.sorted()
        #expect(items == ["18.0.0", "3.2.0"])
    }

    @Test func xcodeKeepsTheSelectedVersion() {
        let t = TempHome()
        t.app("Xcode", bundleID: "com.apple.dt.Xcode", bytes: 3 * MB)
        t.app("Xcode-beta", bundleID: "com.apple.dt.Xcode.beta", bytes: 3 * MB)
        let selected = t.apps.appendingPathComponent("Xcode-beta.app/Contents/Developer").path
        let s = scanner(t).oldXcodeVersions(selectPath: selected)
        #expect(s?.items.map { ($0.path as NSString).lastPathComponent } == ["Xcode.app"], "\(String(describing: s?.items)) sel=\(selected)")
        // Nothing selected: the newest version stays (ties keep one), never both.
        #expect(scanner(t).oldXcodeVersions(selectPath: nil)?.items.count == 1)
    }

    @Test func aLoneXcodeIsNotASuggestion() {
        let t = TempHome()
        t.app("Xcode", bundleID: "com.apple.dt.Xcode", bytes: 3 * MB)
        #expect(scanner(t).oldXcodeVersions(selectPath: nil) == nil)
    }

    static let runtimes = """
    {
      "AAA": {"identifier":"AAA","platformIdentifier":"com.apple.platform.iphonesimulator","version":"17.5","sizeBytes":7000000000,"deletable":true,"state":"Ready"},
      "BBB": {"identifier":"BBB","platformIdentifier":"com.apple.platform.iphonesimulator","version":"18.0","sizeBytes":8000000000,"deletable":true,"state":"Ready"},
      "CCC": {"identifier":"CCC","platformIdentifier":"com.apple.platform.watchsimulator","version":"11.0","sizeBytes":3000000000,"deletable":true,"state":"Ready"},
      "DDD": {"identifier":"DDD","platformIdentifier":"com.apple.platform.iphonesimulator","version":"16.4","sizeBytes":6000000000,"deletable":false,"state":"Ready"}
    }
    """

    @Test func simulatorRuntimesKeepTheNewestPerPlatformAndSkipUndeletableOnes() {
        let all = CleanupScanner.parseSimRuntimes(Self.runtimes)
        #expect(all.count == 4)
        let old = CleanupScanner.oldRuntimes(all)
        #expect(old.map(\.id) == ["AAA"], "18.0 and watchOS 11.0 are newest; 16.4 isn't deletable")
        #expect(CleanupScanner.parseSimRuntimes("garbage").isEmpty)
    }
}

@Suite struct GitBloatTests {
    func scanner(_ t: TempHome) -> CleanupScanner {
        var th = Thresholds()
        th.minSuggestionBytes = Int64(MB); th.projectMinBytes = Int64(MB)
        th.gitMinBytes = 1; th.gitGcMinBytes = 1
        return CleanupScanner(env: t.env, rules: [], thresholds: th)
    }

    @discardableResult
    func git(_ repo: URL, _ args: String...) -> Shell.Result? {
        Shell.run(["git", "-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args)
    }

    /// A repo with one commit. `pushed` fakes "this commit is on origin" without any network.
    func makeRepo(_ t: TempHome, _ name: String, pushed: Bool, dirty: Bool = false, ageDays: Double = 200) -> URL {
        let dir = t.mkdir("code/\(name)")
        git(dir, "init", "-q", "-b", "main")
        t.write("a.txt", bytes: 2 * MB, in: dir)
        git(dir, "add", "."); git(dir, "commit", "-q", "-m", "one")
        git(dir, "remote", "add", "origin", "/nonexistent/remote.git")
        if pushed { git(dir, "update-ref", "refs/remotes/origin/main", "HEAD") }
        if dirty { t.write("b.txt", bytes: 5, in: dir) }
        for sub in ((try? FileManager.default.subpathsOfDirectory(atPath: dir.path)) ?? []).reversed() { t.age(dir.appendingPathComponent(sub), days: ageDays) }
        t.age(dir, days: ageDays)
        return dir
    }

    var haveGit: Bool { CleanupScanner.gitAvailable(home: FileManager.default.homeDirectoryForCurrentUser) }

    @Test func parsesCountObjects() {
        let c = CleanupScanner.parseCountObjects("count: 120\nsize: 4096\nin-pack: 5\npacks: 2\nsize-pack: 100\nprune-packable: 0\ngarbage: 1\nsize-garbage: 8\n")
        #expect(c == GitObjectCounts(looseCount: 120, looseKB: 4096, packs: 2, packKB: 100, garbageKB: 8))
        #expect(c.compactableBytes == (4096 + 8) * 1024)
    }

    @Test func ignoredRegenerableOutputDoesNotCountAsDirty() {
        #expect(CleanupScanner.isCleanOtherThanBuildOutput("!! node_modules/\n!! target/\n"))
        #expect(CleanupScanner.isCleanOtherThanBuildOutput(""))
        #expect(!CleanupScanner.isCleanOtherThanBuildOutput("!! .env\n"), "an ignored .env wouldn't survive a re-clone")
        #expect(!CleanupScanner.isCleanOtherThanBuildOutput(" M file.swift\n"))
        #expect(!CleanupScanner.isCleanOtherThanBuildOutput("?? new.txt\n"))
    }

    @Test func recloneNeedsEverythingPushedAndCleanAndIdle() {
        guard haveGit else { return }
        let t = TempHome()
        let ok = makeRepo(t, "pushed", pushed: true)
        let unpushed = makeRepo(t, "unpushed", pushed: false)
        let dirty = makeRepo(t, "dirty", pushed: true, dirty: true)
        let stashed = makeRepo(t, "stashed", pushed: true)
        t.write("a.txt", bytes: 3, in: stashed)
        git(stashed, "stash")
        let s = scanner(t)
        #expect(s.safeToReclone(ok.path))
        #expect(!s.safeToReclone(unpushed.path))
        #expect(!s.safeToReclone(dirty.path))
        #expect(!s.safeToReclone(stashed.path))
    }

    @Test func recloneSuggestionIsCarefulAndListsOnlyEligibleIdleRepos() {
        guard haveGit else { return }
        let t = TempHome()
        _ = makeRepo(t, "pushed", pushed: true)
        _ = makeRepo(t, "unpushed", pushed: false)
        _ = makeRepo(t, "fresh", pushed: true, ageDays: 2)
        let s = scanner(t)
        let out = s.gitSuggestions(projects: s.discoverProjects()).filter { $0.id == "git-reclone" }
        #expect(out.count == 1)
        #expect(out[0].risk == .careful)
        #expect(out[0].items.map { ($0.path as NSString).lastPathComponent } == ["pushed"])
    }
}

@Suite struct ProjectConfigTests {
    func scanner(_ t: TempHome) -> CleanupScanner {
        var th = Thresholds(); th.minSuggestionBytes = Int64(MB); th.projectMinBytes = Int64(MB); th.gitMinBytes = Int64.max
        return CleanupScanner(env: t.env, rules: [], thresholds: th)
    }

    func project(_ t: TempHome, config: String) -> URL {
        let dir = t.mkdir("code/app")
        t.write(".git/index", bytes: 4, in: dir)
        t.write("dist/out.js", bytes: 3 * MB, in: dir)
        t.write("src/main.c", bytes: 10, in: dir)
        t.write(ProjectConfig.fileName, contents: Data(config.utf8), in: dir)
        for sub in ((try? FileManager.default.subpathsOfDirectory(atPath: dir.path)) ?? []).reversed() { t.age(dir.appendingPathComponent(sub), days: 300) }
        t.age(dir, days: 300)
        return dir
    }

    @Test func declaredFoldersAreOfferedAsReviewNeverSafe() {
        let t = TempHome()
        _ = project(t, config: #"{"version":1,"artifacts":[{"path":"dist","label":"Bundler output","hint":"npm run build","rebuild":"fast"}]}"#)
        let p = scanner(t).discoverProjects().first { $0.name == "app" }
        #expect(p?.artifacts.count == 1)
        #expect(p?.artifacts[0].risk == .review)
        #expect(p?.artifacts[0].kind == "Bundler output")
        let s = scanner(t).staleProjects()
        #expect(s.count == 1 && s[0].risk == .review)
    }

    @Test func hostileEntriesAreRejectedAndReported() throws {
        let t = TempHome()
        let dir = project(t, config: "{}")
        // A symlink inside the project that points outside it.
        let outside = t.mkdir("outside")
        t.write("precious.txt", bytes: 10, in: outside)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: outside)
        let bad = ["/etc", "~/Documents", "../outside", "dist/../../outside", ".git", ".git/objects", ".", "", "link", "link/precious.txt",
                   "src/*", "missing"]
        let entries = bad.map { #"{"path":"\#($0)"}"# }.joined(separator: ",")
        t.write(ProjectConfig.fileName, contents: Data(#"{"artifacts":[\#(entries)]}"#.utf8), in: dir)
        let (declared, problems) = ProjectConfig.load(projectRoot: dir.path)
        #expect(declared.isEmpty, "\(declared)")
        #expect(problems.count == bad.count)
    }

    @Test func aSymlinkedOrOversizedOrBrokenConfigIsIgnored() throws {
        let t = TempHome()
        let dir = project(t, config: "{}")
        try FileManager.default.removeItem(at: dir.appendingPathComponent(ProjectConfig.fileName))
        let elsewhere = t.write("elsewhere.json", contents: Data(#"{"artifacts":[{"path":"dist"}]}"#.utf8))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(ProjectConfig.fileName), withDestinationURL: elsewhere)
        #expect(ProjectConfig.load(projectRoot: dir.path).declared.isEmpty)

        try FileManager.default.removeItem(at: dir.appendingPathComponent(ProjectConfig.fileName))
        t.write(ProjectConfig.fileName, bytes: 100_000, in: dir)
        #expect(ProjectConfig.load(projectRoot: dir.path).problems.count == 1)
        t.write(ProjectConfig.fileName, contents: Data("not json".utf8), in: dir)
        #expect(ProjectConfig.load(projectRoot: dir.path).declared.isEmpty)
    }

    @Test func aDeclaredFolderAlreadyDetectedIsNotListedTwice() {
        let t = TempHome()
        let dir = project(t, config: #"{"artifacts":[{"path":"node_modules"},{"path":"dist"}]}"#)
        t.write("node_modules/x/blob", bytes: 3 * MB, in: dir)
        t.write("package.json", bytes: 2, in: dir)
        let p = scanner(t).discoverProjects().first { $0.name == "app" }
        #expect(Set(p?.artifacts.map { ($0.path as NSString).lastPathComponent } ?? []) == ["node_modules", "dist"])
    }
}

@Suite struct ActiveUseAndManifestTests {
    func running(_ names: Set<String>, _ t: TempHome) -> Env {
        var e = t.env
        e.isRunning = { names.contains($0) }
        return e
    }

    func rule(inUseBy: [String]) -> Rule {
        var r = Rule(id: "xcode-derived", title: "DerivedData", detail: "d", category: .devtools, risk: .safe,
                     paths: ["~/DerivedData"], command: "c", autoClean: AutoCleanAction(kind: .deleteContents, paths: ["~/DerivedData"]),
                     inUseBy: inUseBy)
        r.builtIn = true
        return r
    }

    @Test func aSuggestionSaysWhichRunningToolUsesIt() {
        let t = TempHome()
        t.write("DerivedData/a.bin", bytes: 3 * MB)
        var th = Thresholds(); th.minSuggestionBytes = Int64(MB)
        let busy = CleanupScanner(env: running(["Xcode"], t), rules: [rule(inUseBy: ["Xcode"])], thresholds: th).ruleSuggestions()
        #expect(busy.first?.busyWith == "Xcode")
        let idle = CleanupScanner(env: running([], t), rules: [rule(inUseBy: ["Xcode"])], thresholds: th).ruleSuggestions()
        #expect(idle.first?.busyWith == nil)
    }

    @Test func autoCleanSkipsARuleWhileItsToolIsRunning() {
        let t = TempHome()
        let file = t.write("DerivedData/a.bin", bytes: 3 * MB)
        let busy = AutoCleaner(env: running(["Xcode"], t), rules: [rule(inUseBy: ["Xcode"])])
        let r = busy.run(config: AutoCleanConfig(enabled: true, ruleIDs: ["xcode-derived"]), dryRun: false)
        #expect(r.first?.status == .skipped("Xcode is running"))
        #expect(FileManager.default.fileExists(atPath: file.path), "nothing may be deleted while Xcode runs")
        let quiet = AutoCleaner(env: running([], t), rules: [rule(inUseBy: ["Xcode"])])
        let r2 = quiet.run(config: AutoCleanConfig(enabled: true, ruleIDs: ["xcode-derived"]), dryRun: false)
        #expect(r2.first?.status == .done)
    }

    @Test func theRealProcessListSeesThisProcess() {
        #expect(RunningProcesses.snapshot().count > 5)
        #expect(!RunningProcesses.contains("definitely-not-a-process-\(UUID().uuidString)"))
    }

    @Test func trashLogRecordsHowToGetItBack() throws {
        let t = TempHome()
        let dir = t.mkdir("code/p")
        let nm = t.write("node_modules/x.bin", bytes: 10, in: dir)
        var trasher = Trasher(env: t.env, policy: SafetyPolicy(env: t.env))
        trasher.move = { url in
            let dest = t.root.appendingPathComponent("trash-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let target = nm.deletingLastPathComponent()
        let (done, failed) = trasher.trash([target], hints: [target.path: "node_modules: Reinstall with npm install."])
        #expect(done.count == 1 && failed.isEmpty)
        let log = try String(contentsOf: t.env.logDir.appendingPathComponent("actions.log"), encoding: .utf8)
        #expect(log.contains("Reinstall with npm install."))
        #expect(log.contains("\"bytes\""))
    }
}

@Suite struct CommandLineHelperTests {
    @Test func sizesParseLikeFinderShowsThem() {
        #expect(UnitSpec.bytes("20GB") == 20_000_000_000)
        #expect(UnitSpec.bytes("1.5 TB") == 1_500_000_000_000)
        #expect(UnitSpec.bytes("500m") == 500_000_000)
        #expect(UnitSpec.bytes("2GiB") == Int64(2) << 30)
        #expect(UnitSpec.bytes("1024") == 1024)
        #expect(UnitSpec.bytes("lots") == nil && UnitSpec.bytes("") == nil && UnitSpec.bytes("-5GB") == nil)
    }

    @Test func agesParseInDays() {
        #expect(UnitSpec.days("30d") == 30 && UnitSpec.days("30") == 30 && UnitSpec.days("2w") == 14 && UnitSpec.days("3m") == 90)
        #expect(UnitSpec.days("soon") == nil && UnitSpec.days("") == nil && UnitSpec.days("-1d") == nil)
    }

    func cleaner(_ t: TempHome, olderThan: Int?) -> AutoCleaner {
        let r = Rule(id: "derived", title: "d", detail: "d", category: .devtools, risk: .safe, paths: ["~/Derived"], command: "c",
                     autoClean: AutoCleanAction(kind: .deleteContents, paths: ["~/Derived"]), builtIn: true)
        var c = AutoCleaner(env: t.env, rules: [r])
        c.olderThanDays = olderThan
        return c
    }

    @Test func cleanWithAnAgeOnlyRemovesOldEntries() {
        let t = TempHome()
        let old = t.write("Derived/old/a.bin", bytes: 3 * MB)
        let recent = t.write("Derived/new/b.bin", bytes: 3 * MB)
        t.age(old.deletingLastPathComponent(), days: 90)
        t.age(recent.deletingLastPathComponent(), days: 2)
        let cfg = AutoCleanConfig(enabled: true, ruleIDs: ["derived"])

        let dry = cleaner(t, olderThan: 30).run(config: cfg, dryRun: true)
        #expect(dry.first?.status == .wouldRun)
        #expect((dry.first?.freed ?? 0) >= 3 * Int64(MB) && (dry.first?.freed ?? 0) < 5 * Int64(MB), "only the old half counts")
        #expect(FileManager.default.fileExists(atPath: old.path), "a dry run removes nothing")

        let real = cleaner(t, olderThan: 30).run(config: cfg, dryRun: false)
        #expect(real.first?.status == .done)
        #expect(!FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: recent.path), "recent entries must survive an age limit")
    }

    @Test func toolRunningActionsCantBeAgeLimited() {
        let t = TempHome()
        let r = Rule(id: "npm", title: "n", detail: "d", category: .devtools, risk: .safe, paths: ["~/x"], command: "c",
                     autoClean: AutoCleanAction(kind: .run, argv: ["echo", "hi"]), builtIn: true)
        var c = AutoCleaner(env: t.env, rules: [r])
        c.olderThanDays = 30
        let res = c.run(config: AutoCleanConfig(enabled: true, ruleIDs: ["npm"]), dryRun: false)
        #expect(res.first?.status == .skipped("can't be limited by age"))
    }
}
