import Foundation
import DiskTidyCore

// disktidy-cli: the same engine as the app, for terminals, scripts and Shortcuts ("Run Shell Script").

let env = Env.live
var args = Array(CommandLine.arguments.dropFirst())
let wantsJSON = args.contains("--json")
args.removeAll { $0 == "--json" }

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

/// Call after a command has read its options: anything still starting with "-" is a typo, not a path.
func rejectStrayFlags() {
    if let stray = args.first(where: { $0.hasPrefix("-") }) {
        FileHandle.standardError.write(Data("Unknown option '\(stray)'. Run `disktidy-cli help`.\n".utf8))
        exit(2)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func emitJSON(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func loadRules() -> [Rule] {
    let (rules, problems) = RuleLoader.loadAll(env: env, builtInURL: RuleLoader.locateBuiltIn())
    for p in problems { FileHandle.standardError.write(Data(("warning: " + p + "\n").utf8)) }
    return rules
}

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
func indexOrNil() -> Index? { try? Index(url: Index.defaultURL(env: env)) }

let usage = """
disktidy-cli: disk usage and cleanup suggestions (local only)

  scan [--json]                        ranked cleanup suggestions
  explore [home|disk|<path>] [--top N] [--files N] [--background]
                                       measure a folder tree, save it, list the biggest folders and files
  large [--min MB] [--older DAYS] [--limit N]
                                       largest files from the latest saved scan
  diff [home|disk|<path>]              which folders grew or shrank between the last two saved scans
  dupes <folder>... [--min MB]         find duplicate files
  autoclean [--rules a,b] [--yes]      dry run by default; --yes actually runs the chosen built-in rules
  clean --rule a,b [--older-than 30d] [--yes]
                                       like autoclean, but can limit folder cleanups to entries older than N days
  clean --projects [--idle-days N] [--yes]
                                       move build output of idle projects (Safe ones only) to the Trash
  projects [--limit N]                 repositories and build output under your code folders, with sizes
  check --min-free 20GB [--path P]     exit 1 if free space is below the minimum (for scripts and CI)
  log [--limit N]                      what DiskTidy removed recently, and how to get it back
  system                               what usually fills "System Data"
  volumes                              mounted volumes
  rules list | rules lint [file]       list rules, or validate rules.json

All commands accept --json. Nothing is deleted except by `autoclean --yes` and `clean --yes`.
"""

guard let command = args.first else { print(usage); exit(0) }
args.removeFirst()

switch command {

case "scan":
    rejectStrayFlags()
    let report = CleanupScanner(env: env, rules: loadRules(), thresholds: .fromEnvironment()).scan()
    if wantsJSON {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(report.suggestions), as: UTF8.self))
    } else {
        for s in report.suggestions {
            let size = s.bytes > 0 ? (s.estimated ? "≤ " : "") + formatBytes(s.bytes) : "size n/a"
            print("\(pad(size, 12)) [\(s.risk.label)] \(s.title)\n    \(s.detail)\n    $ \(s.command)\n")
        }
        let safe = report.suggestions.filter { $0.risk == .safe }.reduce(Int64(0)) { $0 + $1.bytes }
        print("\(report.suggestions.count) suggestions, \(formatBytes(safe)) safe to clear (scanned in \(String(format: "%.1f", report.duration))s)")
    }

case "explore":
    let top = Int(option("--top") ?? "") ?? 15
    let nFiles = Int(option("--files") ?? "") ?? 0
    let target = args.first ?? "home"
    let scope: ExplorerScanner.Scope = target == "home" ? .home : target == "disk" ? .wholeDisk : .folder(URL(fileURLWithPath: target).standardizedFileURL.path)
    let variant: ScanVariant = flag("--background") ? .background : .full
    rejectStrayFlags()
    let explorer = ExplorerScanner(env: env)
    let (r, id) = explorer.scan(scope, variant: variant, index: indexOrNil())
    let kids = r.dirs.filter { $0.parent == r.root && $0.path != r.root }.sorted { $0.bytes > $1.bytes }.prefix(top)
    if wantsJSON {
        emitJSON(["root": r.root, "totalBytes": r.totalBytes, "files": r.fileCount, "seconds": r.duration,
                  "scanID": id as Any? ?? NSNull(), "skipped": r.skipped.map { ["path": $0.path, "reason": $0.reason] },
                  "folders": kids.map { ["path": $0.path, "bytes": $0.bytes, "files": $0.files] },
                  "largestFiles": r.topFiles.prefix(nFiles).map { ["path": $0.path, "bytes": $0.bytes] }])
    } else {
        print("\(r.root): \(formatBytes(r.totalBytes)) in \(r.fileCount) files, \(String(format: "%.1f", r.duration))s")
        for d in kids { print("  \(pad(formatBytes(d.bytes), 10)) \(env.abbreviate(d.path))") }
        if nFiles > 0 {
            print("\nLargest files:")
            for f in r.topFiles.prefix(nFiles) { print("  \(pad(formatBytes(f.bytes), 10)) \(env.abbreviate(f.path))") }
        }
        if !r.skipped.isEmpty {
            print("\n\(r.skipped.count) folders not scanned (no access). Grant Full Disk Access to include them:")
            for s in r.skipped.prefix(5) { print("  \(env.abbreviate(s.path)): \(s.reason)") }
        }
    }

case "large":
    let minMB = Int64(option("--min") ?? "") ?? 100
    let older = Int(option("--older") ?? "") ?? 0
    let limit = Int(option("--limit") ?? "") ?? 25
    rejectStrayFlags()
    guard let idx = indexOrNil(), let scan = idx.scans(root: env.home.path).first else { fail("No saved scan. Run: disktidy-cli explore home") }
    let files = LargeFiles.filter(LargeFiles.make(idx.topFiles(scan: scan.id)), minBytes: minMB << 20, olderThanDays: older).prefix(limit)
    if wantsJSON {
        emitJSON(files.map { ["path": $0.path, "bytes": $0.bytes, "kind": $0.kind.rawValue, "modified": $0.modified.timeIntervalSince1970] })
    } else {
        for f in files { print("\(pad(formatBytes(f.bytes), 10)) \(pad(f.kind.label, 12)) \(env.abbreviate(f.path))") }
    }

case "diff":
    rejectStrayFlags()
    let target = args.first ?? "home"
    let root = target == "home" ? env.home.path : target == "disk" ? "/" : URL(fileURLWithPath: target).standardizedFileURL.path
    guard let idx = indexOrNil() else { fail("Cannot open the index") }
    guard let pair = idx.comparablePair(root: root) else {
        fail("Need two saved scans of the same kind for \(root). Run explore twice (both with or both without --background).")
    }
    let changes = idx.changes(old: pair.old.id, new: pair.new.id)
    if wantsJSON {
        emitJSON(changes.map { ["path": $0.path, "old": $0.oldBytes, "new": $0.newBytes, "delta": $0.delta] })
    } else {
        print("Changes since \(pair.old.finished.formatted()):")
        for c in changes { print("  \(pad((c.delta >= 0 ? "+" : "−") + formatBytes(abs(c.delta)), 11)) \(env.abbreviate(c.path))") }
        if changes.isEmpty { print("  nothing changed by 10 MB or more") }
    }

case "dupes":
    let minMB = Int64(option("--min") ?? "") ?? 1
    rejectStrayFlags()
    guard !args.isEmpty else { fail("Usage: disktidy-cli dupes <folder>...") }
    let roots = args.map { URL(fileURLWithPath: $0).standardizedFileURL }
    let groups = DuplicateFinder(minSize: minMB << 20).find(roots: roots)
    if wantsJSON {
        emitJSON(groups.map { ["size": $0.size, "reclaimable": $0.reclaimable, "files": $0.files.map(\.path)] })
    } else {
        for g in groups {
            print("\(formatBytes(g.size)) × \(g.files.count)  (up to \(formatBytes(g.reclaimable)) to reclaim)")
            for f in g.files { print("    \(env.abbreviate(f.path))") }
        }
        print("\(groups.count) groups, up to \(formatBytes(groups.reduce(Int64(0)) { $0 + $1.reclaimable })) reclaimable")
    }

case "autoclean":
    let yes = flag("--yes")
    let ids = (option("--rules") ?? "").split(separator: ",").map(String.init)
    rejectStrayFlags()
    let rules = loadRules()
    let cleaner = AutoCleaner(env: env, rules: rules)
    let chosen = ids.isEmpty ? Set(cleaner.eligible().map(\.id)) : Set(ids)
    let unknown = chosen.subtracting(cleaner.eligible().map(\.id))
    if !unknown.isEmpty { fail("Not eligible for auto-clean: \(unknown.sorted().joined(separator: ", ")). Eligible: \(cleaner.eligible().map(\.id).joined(separator: ", "))") }
    let results = cleaner.run(config: AutoCleanConfig(enabled: yes, ruleIDs: chosen), dryRun: !yes)
    if wantsJSON {
        emitJSON(results.map { ["id": $0.id, "status": "\($0.status)", "bytes": $0.freed] })
    } else {
        print(yes ? "Cleaning:" : "Dry run (add --yes to run):")
        for r in results { print("  \(pad(r.id, 18)) \(pad("\(r.status)", 28)) \(formatBytes(r.freed))") }
    }

case "clean":
    let yes = flag("--yes")
    let projectsMode = flag("--projects")
    let ids = (option("--rule") ?? option("--rules") ?? "").split(separator: ",").map(String.init)
    let olderText = option("--older-than")
    let idleText = option("--idle-days")
    rejectStrayFlags()
    var olderDays: Int?
    if let olderText { guard let d = UnitSpec.days(olderText) else { fail("--older-than needs a number of days like 30 or 30d") }; olderDays = d }
    guard projectsMode || !ids.isEmpty else { fail("Usage: disktidy-cli clean --rule <id,...> [--older-than 30d] [--yes]\n       disktidy-cli clean --projects [--idle-days N] [--yes]") }
    var rows: [(id: String, status: String, bytes: Int64)] = []

    if !ids.isEmpty {
        var cleaner = AutoCleaner(env: env, rules: loadRules())
        cleaner.olderThanDays = olderDays
        let unknown = Set(ids).subtracting(cleaner.eligible().map(\.id))
        if !unknown.isEmpty { fail("Not eligible: \(unknown.sorted().joined(separator: ", ")). Eligible: \(cleaner.eligible().map(\.id).joined(separator: ", "))") }
        for r in cleaner.run(config: AutoCleanConfig(enabled: yes, ruleIDs: Set(ids)), dryRun: !yes) { rows.append((r.id, "\(r.status)", r.freed)) }
    }
    if projectsMode {
        var th = Thresholds.fromEnvironment()
        if let idleText { guard let d = UnitSpec.days(idleText) else { fail("--idle-days needs a number of days") }; th.projectStaleDays = d }
        let scanner = CleanupScanner(env: env, rules: [], thresholds: th)
        // Safe ones only: anything the project declared itself, or that needs a look, is left for the app.
        let safe = scanner.projectSuggestions(from: scanner.discoverProjects(), limit: 500).filter { $0.risk == .safe }
        if yes {
            let trasher = Trasher(env: env, policy: SafetyPolicy(env: env))
            var hints: [String: String] = [:]
            for s in safe { for i in s.items { if let h = i.hint { hints[i.path] = h } } }
            for s in safe {
                let (done, failed) = trasher.trash(s.items.map { URL(fileURLWithPath: $0.path) }, hints: hints)
                rows.append((s.title, failed.isEmpty ? "moved to Trash" : "\(failed.count) failed", done.reduce(Int64(0)) { $0 + $1.bytes }))
            }
        } else {
            for s in safe { rows.append((s.title, "would move to Trash", s.bytes)) }
        }
    }
    if wantsJSON {
        emitJSON(rows.map { ["id": $0.id, "status": $0.status, "bytes": $0.bytes] })
    } else {
        print(yes ? "Cleaning:" : "Dry run (add --yes to run):")
        for r in rows { print("  \(pad(r.id, 40)) \(pad(r.status, 22)) \(formatBytes(r.bytes))") }
        if rows.isEmpty { print("  nothing to do") }
    }

case "projects":
    let limit = Int(option("--limit") ?? "") ?? 25
    rejectStrayFlags()
    let scanner = CleanupScanner(env: env, rules: [], thresholds: .fromEnvironment())
    let projects = scanner.discoverProjects().prefix(limit)
    if wantsJSON {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        print(String(decoding: try! enc.encode(Array(projects)), as: UTF8.self))
    } else {
        for p in projects {
            let idle = p.lastActivity.map { "\(max(0, Int(env.now().timeIntervalSince($0) / 86_400)))d idle" } ?? "?"
            print("\(pad(formatBytes(p.totalBytes), 10)) \(pad(p.name, 28)) \(pad(idle, 10)) build \(formatBytes(p.artifactBytes)), .git \(formatBytes(p.gitBytes)), source \(formatBytes(p.sourceBytes))")
            for n in p.configNotes { print("           ! \(n)") }
        }
    }

case "check":
    let minText = option("--min-free")
    let path = option("--path") ?? "/"
    rejectStrayFlags()
    guard let minText else { fail("Usage: disktidy-cli check --min-free 20GB [--path /]") }
    guard let minBytes = UnitSpec.bytes(minText) else { FileHandle.standardError.write(Data("Can't read '\(minText)' as a size. Try 20GB or 500MB.\n".utf8)); exit(2) }
    let free = DiskInfo.current(path: path).free
    let ok = free >= minBytes
    if wantsJSON { emitJSON(["path": path, "free": free, "min": minBytes, "ok": ok]) }
    else { print("\(ok ? "OK" : "LOW"): \(formatBytes(free)) free on \(path), minimum \(formatBytes(minBytes))") }
    exit(ok ? 0 : 1)

case "log":
    let limit = Int(option("--limit") ?? "") ?? 20
    rejectStrayFlags()
    let file = env.logDir.appendingPathComponent("actions.log")
    let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").suffix(limit)
    let entries = lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    if wantsJSON { emitJSON(entries) } else {
        for e in entries {
            let size = (e["bytes"] as? NSNumber).map { formatBytes($0.int64Value) } ?? ""
            let restore = (e["restore"] as? String).map { "\n      get it back: \($0)" } ?? ""
            print("\(pad(e["time"] as? String ?? "", 21)) \(pad(e["action"] as? String ?? "", 14)) \(pad(size, 10)) \(e["path"] as? String ?? "")\(restore)")
        }
        if entries.isEmpty { print("Nothing logged yet.") }
    }

case "system":
    rejectStrayFlags()
    let r = SystemDataAnalyzer(env: env).analyze()
    if wantsJSON {
        emitJSON(["total": r.disk.total, "free": r.disk.free, "purgeable": r.disk.purgeable, "snapshots": r.snapshotCount,
                  "items": r.items.map { ["id": $0.id, "label": $0.label, "bytes": $0.bytes as Any? ?? NSNull(), "needsAccess": $0.needsAccess] }])
    } else {
        print("Disk: \(formatBytes(r.disk.used)) used of \(formatBytes(r.disk.total)); \(formatBytes(r.disk.purgeable)) purgeable (macOS frees it itself)")
        for i in r.items { print("  \(pad(i.bytes.map(formatBytes) ?? "no access", 10)) \(i.label)\(i.needsAccess ? "  (needs Full Disk Access)" : "")") }
        if r.snapshotCount > 0 { print("  \(r.snapshotCount) Time Machine local snapshots (size can't be measured)") }
    }

case "volumes":
    rejectStrayFlags()
    let vols = Volumes.mounted()
    if wantsJSON {
        emitJSON(vols.map { ["name": $0.name, "path": $0.path, "total": $0.total, "free": $0.free, "boot": $0.isBoot] })
    } else {
        for v in vols { print("\(pad(v.name, 24)) \(pad(formatBytes(v.free) + " free", 14)) of \(formatBytes(v.total))  \(v.path)") }
    }

case "rules":
    let sub = args.first ?? "list"
    if sub == "lint" {
        let url = args.count > 1 ? URL(fileURLWithPath: args[1]) : RuleLoader.locateBuiltIn()
        guard let url else { fail("rules.json not found") }
        do {
            let rules = try RuleLoader.load(url: url, builtIn: true)
            let errors = RuleLoader.lint(rules)
            if errors.isEmpty { print("OK: \(rules.count) rules") } else { errors.forEach { print($0) }; exit(1) }
        } catch { fail("Cannot read \(url.path): \(error)") }
    } else {
        for r in loadRules() { print("\(pad(r.id, 18)) \(pad(r.risk.rawValue, 8)) \(pad(r.category.rawValue, 10)) \(r.title)\(r.builtIn ? "" : "  (yours)")") }
    }

case "help", "--help", "-h":
    print(usage)

default:
    fail("Unknown command '\(command)'.\n\n\(usage)")
}
