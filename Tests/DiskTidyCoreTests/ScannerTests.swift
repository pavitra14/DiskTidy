import Foundation
import Testing
@testable import DiskTidyCore

@Suite struct ScannerTests {
    func thresholds() -> Thresholds {
        var th = Thresholds()
        th.minSuggestionBytes = Int64(MB)
        th.appMinBytes = Int64(MB)
        th.projectMinBytes = Int64(MB)
        th.orphanMinBytes = Int64(MB)
        th.largeDownloadBytes = 3 * Int64(MB)
        return th
    }

    func scanner(_ t: TempHome, rules: [Rule] = []) -> CleanupScanner {
        CleanupScanner(env: t.env, rules: rules, thresholds: thresholds())
    }

    func rule(_ id: String, paths: [String], min: Int64? = nil, risk: Risk = .safe) -> Rule {
        Rule(id: id, title: id, detail: "d", category: .devtools, risk: risk, paths: paths, command: "echo \(id)", minBytes: min)
    }

    // MARK: Rules

    @Test func ruleSizesItsPathsAndHonoursTheFloor() {
        let t = TempHome()
        t.write("cache-a/x.bin", bytes: 4 * MB)
        t.write("cache-b/y.bin", bytes: 4 * MB)
        t.write("small/z.bin", bytes: 10_000)
        let s = scanner(t, rules: [rule("a", paths: ["~/cache-a", "~/cache-b"]), rule("small", paths: ["~/small"])])
        let out = s.ruleSuggestions()
        #expect(out.map(\.id) == ["a"])
        #expect(out[0].bytes >= 8 * Int64(MB))
    }

    @Test func nestedRulesAreNotDoubleCounted() {
        let t = TempHome()
        t.write("Library/Caches/Other/o.bin", bytes: 3 * MB)
        t.write("Library/Caches/Homebrew/h.bin", bytes: 5 * MB)
        let s = scanner(t, rules: [rule("caches", paths: ["~/Library/Caches"]),
                                   rule("brew", paths: ["~/Library/Caches/Homebrew"])])
        let byID = Dictionary(uniqueKeysWithValues: s.ruleSuggestions().map { ($0.id, $0.bytes) })
        #expect(byID["brew"]! >= 5 * Int64(MB))
        #expect(byID["caches"]! < 5 * Int64(MB), "caches must exclude Homebrew's 5 MB")
        #expect(byID["caches"]! >= 3 * Int64(MB))
    }

    @Test func globsExpandAndMissingPathsAreIgnored() {
        let t = TempHome()
        t.write("Library/pnpm-1/a.bin", bytes: 2 * MB)
        t.write("Library/pnpm-2/b.bin", bytes: 2 * MB)
        let s = scanner(t, rules: [rule("g", paths: ["~/Library/pnpm-*", "~/does/not/exist"])])
        #expect(s.ruleSuggestions().first?.bytes ?? 0 >= 4 * Int64(MB))
    }

    // MARK: Unused apps

    @Test func flagsOldAppsAndIgnoresRecentSystemAndSelf() {
        let t = TempHome()
        t.app("Stale", bundleID: "com.vendor.stale", bytes: 2 * MB, ageDays: 200)
        t.app("Fresh", bundleID: "com.vendor.fresh", bytes: 2 * MB, ageDays: 5)
        t.app("Safari", bundleID: "com.apple.Safari", bytes: 2 * MB, ageDays: 400)
        t.app("DiskTidy", bundleID: "dev.pavitra.DiskTidy", bytes: 2 * MB, ageDays: 400)
        let ids = scanner(t).unusedApps().map(\.id)
        #expect(ids == ["app-com.vendor.stale"])
    }

    @Test func appSuggestionIncludesLeftoversAndTrashesEverything() {
        let t = TempHome()
        t.app("Stale", bundleID: "com.vendor.stale", bytes: 2 * MB, ageDays: 200)
        t.write("Library/Application Support/Stale/data.bin", bytes: 2 * MB)
        t.write("Library/Caches/com.vendor.stale/c.bin", bytes: 1 * MB)
        let s = scanner(t).unusedApps()[0]
        #expect(s.items.count == 3)
        #expect(s.items[0].path.hasSuffix("Stale.app"))
        #expect(s.bytes >= 5 * Int64(MB))
        #expect(s.command.hasPrefix("osascript"))
        #expect(!s.command.contains("rm -rf"), "leftovers go to the Trash, not rm")
        #expect(s.risk == .review)
    }

    // MARK: Orphans

    @Test func orphansAreStrictlyMatched() {
        let t = TempHome()
        t.app("Alive", bundleID: "com.alive.app", bytes: 100)
        let lib = "Library/Caches/"
        t.write(lib + "com.gone.app/a.bin", bytes: 2 * MB)                 // orphan
        t.write(lib + "com.alive.app/b.bin", bytes: 2 * MB)                // installed
        t.write(lib + "com.alive.app.helper/c.bin", bytes: 2 * MB)         // helper of an installed app
        t.write(lib + "com.alive.other/d.bin", bytes: 2 * MB)              // same vendor as an installed app
        t.write(lib + "com.apple.something/e.bin", bytes: 2 * MB)          // Apple
        t.write(lib + "Google/f.bin", bytes: 2 * MB)                       // not bundle-id shaped
        t.write("Library/Preferences/com.gone.app.plist", bytes: 100_000)  // orphan preference file
        let s = scanner(t).orphanedLeftovers()
        let names = Set((s?.items ?? []).map { ($0.path as NSString).lastPathComponent })
        #expect(names == ["com.gone.app", "com.gone.app.plist"])
        #expect(s?.risk == .review)
        #expect(s?.command.contains("rm -rf") == false)
    }

    // MARK: Downloads

    @Test func downloadsSplitInstallersOldAndLarge() {
        let t = TempHome()
        t.write("Downloads/old.dmg", bytes: 2 * MB, ageDays: 30)
        t.write("Downloads/new.dmg", bytes: 2 * MB, ageDays: 1)
        t.write("Downloads/ancient.zip", bytes: 2 * MB, ageDays: 100)
        t.write("Downloads/recent-big.iso", bytes: 4 * MB, ageDays: 2)
        t.write("Downloads/recent-small.txt", bytes: 100, ageDays: 2)
        let out = Dictionary(uniqueKeysWithValues: scanner(t).downloads().map { ($0.id, $0) })
        #expect(out["dl-installers"]?.items.map { ($0.path as NSString).lastPathComponent } == ["old.dmg"])
        #expect(out["dl-old"]?.items.map { ($0.path as NSString).lastPathComponent } == ["ancient.zip"])
        #expect(out.keys.contains { $0.hasPrefix("dl-big-") && $0.hasSuffix("recent-big.iso") })
        #expect(out["dl-installers"]?.risk == .safe)
    }

    // MARK: Projects

    @Test func staleProjectsAreFoundFreshOnesAndUnmarkedFoldersAreNot() {
        let t = TempHome()
        func project(_ name: String, ageDays: Double, buildDir: String = "node_modules", manifest: String = "package.json") {
            let dir = t.mkdir("code/\(name)")
            t.write("\(buildDir)/blob", bytes: 3 * MB, in: dir)
            t.write(manifest, bytes: 2, in: dir)
            for u in [dir.appendingPathComponent(buildDir + "/blob"), dir.appendingPathComponent(buildDir),
                      dir.appendingPathComponent(manifest), dir] { t.age(u, days: ageDays) }
        }
        project("old", ageDays: 200)
        project("fresh", ageDays: 3)
        project("rust-old", ageDays: 200, buildDir: "target", manifest: "Cargo.toml")
        project("notarust", ageDays: 200, buildDir: "target", manifest: "readme.txt")   // 'target' without Cargo.toml
        let ids = Set(scanner(t).staleProjects().map { ($0.id as NSString).lastPathComponent })
        let titles = Set(scanner(t).staleProjects().map(\.title))
        #expect(ids == ["node_modules", "target"])
        #expect(titles == ["node_modules in old", "Rust target in rust-old"])
    }

    @Test func gitActivityKeepsAProjectFresh() {
        let t = TempHome()
        let dir = t.mkdir("code/active")
        t.write("node_modules/blob", bytes: 3 * MB, in: dir)
        t.write("package.json", bytes: 2, in: dir)
        t.write(".git/index", bytes: 10, in: dir)
        for u in [dir.appendingPathComponent("node_modules/blob"), dir.appendingPathComponent("node_modules"),
                  dir.appendingPathComponent("package.json"), dir] { t.age(u, days: 300) }
        t.age(dir.appendingPathComponent(".git/index"), days: 2)   // a recent commit/checkout
        t.age(dir, days: 300)
        #expect(scanner(t).staleProjects().isEmpty)
    }

    @Test func projectSuggestionsAreRegenerableAndQuoted() {
        let t = TempHome()
        let dir = t.mkdir("code/it's old")
        t.write("node_modules/blob", bytes: 3 * MB, in: dir)
        t.write("package.json", bytes: 2, in: dir)
        for u in [dir.appendingPathComponent("node_modules/blob"), dir.appendingPathComponent("node_modules"),
                  dir.appendingPathComponent("package.json"), dir] { t.age(u, days: 200) }
        let s = scanner(t).staleProjects()[0]
        #expect(s.risk == .safe)
        #expect(s.command.hasPrefix("rm -rf '"))
        #expect(s.command.contains("'\\''"), "single quote in the path must be escaped")
    }

    // MARK: Whole scan

    @Test func fullScanIsRankedBestFirst() {
        let t = TempHome()
        t.write("small/a.bin", bytes: 2 * MB)
        t.write("big/b.bin", bytes: 9 * MB)
        let report = scanner(t, rules: [rule("small", paths: ["~/small"]), rule("big", paths: ["~/big"])]).scan()
        #expect(report.suggestions.map(\.id).prefix(2) == ["big", "small"])
    }
}
