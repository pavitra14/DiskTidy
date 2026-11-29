import Foundation
import CoreServices

public struct Thresholds: Sendable {
    /// Anything smaller than this is not worth suggesting.
    public var minSuggestionBytes: Int64 = RuleLoader.minimumBytes
    public var appUnusedDays = 90
    public var appMinBytes: Int64 = 50 << 20
    public var downloadOldDays = 60
    public var installerDays = 7
    public var largeDownloadBytes: Int64 = 500 << 20
    public var projectStaleDays = 60
    public var projectMinBytes: Int64 = 50 << 20
    public var orphanMinBytes: Int64 = 20 << 20
    /// Folders (relative to home) searched for stale dependency/build folders.
    /// Documents and Desktop are left out: walking them triggers macOS privacy prompts.
    public var projectRoots = ["code", "Developer", "Projects", "dev", "src", "work", "repos", "Sites"]
    /// Our own bundle id, never suggested for removal.
    public var selfBundleID = "dev.pavitra.DiskTidy"

    public init() {}

    /// Defaults, overridable with DISKTIDY_APP_DAYS / DISKTIDY_PROJECT_DAYS.
    public static func fromEnvironment() -> Thresholds {
        var t = Thresholds()
        let e = ProcessInfo.processInfo.environment
        if let d = e["DISKTIDY_APP_DAYS"].flatMap(Int.init) { t.appUnusedDays = d }
        if let d = e["DISKTIDY_PROJECT_DAYS"].flatMap(Int.init) { t.projectStaleDays = d }
        return t
    }
}

/// Runs `body` for every index in parallel and returns results in order.
func parallelMap<T: Sendable, U: Sendable>(_ items: [T], _ body: @Sendable (T) -> U) -> [U] {
    var results = [U?](repeating: nil, count: items.count)
    let lock = NSLock()
    results.withUnsafeMutableBufferPointer { buf in
        let base = buf.baseAddress!
        DispatchQueue.concurrentPerform(iterations: items.count) { i in
            let r = body(items[i])
            lock.lock(); base[i] = r; lock.unlock()
        }
    }
    return results.map { $0! }
}

/// Produces the ranked cleanup suggestions. Everything is read-only: it measures and proposes,
/// it never deletes.
public struct CleanupScanner: Sendable {
    public var env: Env
    public var rules: [Rule]
    public var thresholds: Thresholds
    public var walker: TreeScanner
    /// Without Full Disk Access, protected folders (other apps' containers, Mail…) are not read at all:
    /// doing so from a background scan would pop a privacy prompt. They're reported as skipped.
    public var fullDiskAccess: Bool
    public var cancel: CancelToken?

    public init(env: Env, rules: [Rule], thresholds: Thresholds = Thresholds(), walker: TreeScanner = FTSWalker(),
                fullDiskAccess: Bool = FullDiskAccess.isGranted()) {
        self.env = env; self.rules = rules; self.thresholds = thresholds; self.walker = walker
        self.fullDiskAccess = fullDiskAccess
    }

    public func scan() -> ScanReport {
        let start = Date()
        var skipped: [SkippedPath] = []
        func stopped() -> Bool { cancel?.isCancelled == true }
        func cancelledReport() -> ScanReport {
            ScanReport(suggestions: [], skipped: [], duration: Date().timeIntervalSince(start), cancelled: true)
        }
        var out = ruleSuggestions(skipped: &skipped)
        if stopped() { return cancelledReport() }
        out += unusedApps()
        if stopped() { return cancelledReport() }
        if let o = orphanedLeftovers() { out.append(o) }
        if stopped() { return cancelledReport() }
        out += downloads()
        if stopped() { return cancelledReport() }
        out += staleProjects()
        if stopped() { return cancelledReport() }
        out += timeMachineSnapshots()
        if stopped() { return cancelledReport() }
        out.sort { $0.score > $1.score }
        return ScanReport(suggestions: out, skipped: skipped, duration: Date().timeIntervalSince(start))
    }

    // MARK: Rules

    func ruleSuggestions() -> [Suggestion] {
        var ignored: [SkippedPath] = []
        return ruleSuggestions(skipped: &ignored)
    }

    func ruleSuggestions(skipped: inout [SkippedPath]) -> [Suggestion] {
        let protectedRoots = WalkOptions.protectedFolders(env: env)
        func isProtected(_ p: String) -> Bool { protectedRoots.contains { p == $0 || p.hasPrefix($0 + "/") } }
        // Expand each rule's paths once.
        var expanded: [String: [String]] = [:]
        for rule in rules {
            var all: [String] = []
            for p in rule.paths { all.append(contentsOf: env.expand(p)) }
            expanded[rule.id] = all
        }
        var pathSet = Set<String>()
        for list in expanded.values { pathSet.formUnion(list) }
        // Don't walk protected folders without Full Disk Access; remember them so the UI can say so.
        var blocked = Set<String>()
        if !fullDiskAccess {
            for p in pathSet where isProtected(p) && FileManager.default.fileExists(atPath: p) { blocked.insert(p) }
            pathSet.subtract(blocked)
            for p in blocked.sorted() { skipped.append(SkippedPath(path: p, reason: "needs Full Disk Access")) }
        }
        let allPaths: [String] = Array(pathSet)

        // Size every distinct path once, in parallel.
        let walker = self.walker
        let sizeList: [Int64] = parallelMap(allPaths) { (p: String) -> Int64 in walker.size(of: p) }
        var sizes: [String: Int64] = [:]
        for (i, p) in allPaths.enumerated() { sizes[p] = sizeList[i] }

        // Run any tool probes in parallel too.
        let env = self.env
        let token = self.cancel
        let probeList: [Int64?] = parallelMap(rules) { (r: Rule) -> Int64? in
            guard let name = r.probe else { return nil }
            return Probes.run(name, env: env, cancel: token)
        }
        var probeByID: [String: Int64] = [:]
        for (i, r) in rules.enumerated() { if let v = probeList[i] { probeByID[r.id] = v } }

        var out: [Suggestion] = []
        for rule in rules {
            let mine: [String] = expanded[rule.id] ?? []
            var bytes: Int64 = 0
            for p in mine { bytes += sizes[p] ?? 0 }
            var estimated = rule.estimated ?? false
            if let probed = probeByID[rule.id] {
                bytes = probed
                estimated = false
            } else {
                // Don't double count: ~/Library/Caches contains Homebrew, pip and others with their own rules.
                for other in allPaths where !mine.contains(other) {
                    if mine.contains(where: { (parent: String) -> Bool in other.hasPrefix(parent + "/") }) {
                        bytes -= sizes[other] ?? 0
                    }
                }
                if rule.probe != nil { estimated = true }
            }
            // A rule whose folder we weren't allowed to read has no size to report.
            if probeByID[rule.id] == nil, !mine.isEmpty, mine.allSatisfy({ blocked.contains($0) }) { continue }
            let floor: Int64 = rule.minBytes ?? thresholds.minSuggestionBytes
            if bytes < floor { continue }
            out.append(Suggestion(id: rule.id, title: rule.title, detail: rule.detail, command: rule.command,
                                  bytes: bytes, risk: rule.risk, category: rule.category,
                                  estimated: estimated, autoCleanable: rule.builtIn && rule.autoClean != nil))
        }
        return out
    }

    // MARK: Installed apps

    /// Bundle ids of every app in the application folders (one level of subfolders included).
    public func installedBundleIDs() -> Set<String> {
        var ids = Set<String>()
        for dir in env.applicationDirs {
            for app in appBundles(in: dir) { if let id = bundleID(of: app) { ids.insert(id) } }
        }
        return ids
    }

    func appBundles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var apps: [URL] = []
        for u in items {
            if u.pathExtension == "app" { apps.append(u) }
            else if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, !u.lastPathComponent.hasPrefix(".") {
                // Utilities, Setapp, vendor folders…
                apps += ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" }
            }
        }
        return apps
    }

    func bundleID(of app: URL) -> String? {
        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return plist?["CFBundleIdentifier"] as? String
    }

    // MARK: Unused apps

    /// Apps nobody has opened for a while, with the data they keep in ~/Library. Everything goes to
    /// the Trash (the app and its data), so it can be put back.
    func unusedApps() -> [Suggestion] {
        let cutoff = env.now().addingTimeInterval(-Double(thresholds.appUnusedDays) * 86_400)
        var out: [Suggestion] = []
        for dir in env.applicationDirs {
            for app in appBundles(in: dir) {
                guard let bid = bundleID(of: app), !bid.hasPrefix("com.apple."), bid != thresholds.selfBundleID else { continue }
                let (lastUsed, added) = spotlightDates(app)
                let created = try? app.resourceValues(forKeys: [.creationDateKey]).creationDate
                guard let reference = lastUsed ?? added ?? created, reference < cutoff else { continue }

                let appBytes = walker.size(of: app.path)
                guard appBytes >= thresholds.appMinBytes else { continue }

                let name = app.deletingPathExtension().lastPathComponent
                let left = leftovers(appName: name, bundleID: bid)
                let leftItems = left.map { SuggestionItem(path: $0, bytes: walker.size(of: $0)) }
                let leftBytes = leftItems.reduce(Int64(0)) { $0 + $1.bytes }

                let days = Int(env.now().timeIntervalSince(reference) / 86_400)
                let when = lastUsed != nil ? "Last opened \(days) days ago." : "Never opened; installed \(days) days ago."
                var detail = "\(when) The app moves to the Trash."
                if leftBytes > 0 { detail += " Its \(formatBytes(leftBytes)) of data in ~/Library moves there too." }

                let items = [SuggestionItem(path: app.path, bytes: appBytes)] + leftItems
                out.append(Suggestion(id: "app-" + bid, title: name, detail: detail,
                                      command: Shell.finderTrashCommand(items.map(\.path)),
                                      bytes: appBytes + leftBytes, risk: .review, category: .apps, items: items))
            }
        }
        return out
    }

    private func spotlightDates(_ url: URL) -> (lastUsed: Date?, added: Date?) {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return (nil, nil) }
        return (MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date,
                MDItemCopyAttribute(item, kMDItemDateAdded) as? Date)
    }

    /// Per-app data that survives deleting the .app itself.
    func leftovers(appName: String, bundleID: String) -> [String] {
        let lib = env.home.appendingPathComponent("Library")
        let candidates = [
            "Application Support/\(appName)", "Application Support/\(bundleID)", "Caches/\(bundleID)",
            "Preferences/\(bundleID).plist", "Saved Application State/\(bundleID).savedState",
            "Logs/\(appName)", "HTTPStorages/\(bundleID)", "WebKit/\(bundleID)", "Cookies/\(bundleID).binarycookies",
        ]
        return candidates.map { lib.appendingPathComponent($0).path }.filter { FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: Orphaned leftovers

    static let bundleIDPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9_-]+){2,}$")

    /// Data left by apps that are no longer installed. Matching is deliberately strict: only
    /// bundle-id-shaped names, never Apple's, never anything that shares a vendor with an installed
    /// app (helpers and updaters often use their own ids).
    func orphanedLeftovers() -> Suggestion? {
        let installed = installedBundleIDs()
        let vendors = Set(installed.map { vendor(of: $0) })
        let lib = env.home.appendingPathComponent("Library")
        let suffixes = [".plist", ".savedState", ".binarycookies"]
        var found: [SuggestionItem] = []

        for sub in ["Application Support", "Caches", "Saved Application State", "HTTPStorages", "WebKit", "Cookies", "Preferences"] {
            let dir = lib.appendingPathComponent(sub)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                var base = name
                for s in suffixes where base.hasSuffix(s) { base = String(base.dropLast(s.count)) }
                if !looksLikeOrphan(base, installed: installed, vendors: vendors) { continue }
                let path = dir.appendingPathComponent(name).path
                let bytes = walker.size(of: path)
                if bytes >= 64 << 10 { found.append(SuggestionItem(path: path, bytes: bytes)) }
            }
        }
        let total = found.reduce(Int64(0)) { $0 + $1.bytes }
        guard total >= thresholds.orphanMinBytes else { return nil }
        found.sort { $0.bytes > $1.bytes }
        return Suggestion(
            id: "orphans", title: "Leftovers from removed apps (\(found.count))",
            detail: "Data in ~/Library for apps that are no longer installed. Moves them to the Trash. Names are matched strictly, but check the list.",
            command: Shell.finderTrashCommand(found.map(\.path)), bytes: total, risk: .review,
            category: .apps, items: found)
    }

    /// True if `base` is shaped like a bundle id, isn't Apple's, and has no installed counterpart.
    func looksLikeOrphan(_ base: String, installed: Set<String>, vendors: Set<String>) -> Bool {
        let range = NSRange(base.startIndex..., in: base)
        if Self.bundleIDPattern.firstMatch(in: base, range: range) == nil { return false }
        if base.lowercased().hasPrefix("com.apple.") { return false }
        if installed.contains(base) || env.isRegistered(base) { return false }
        if vendors.contains(vendor(of: base)) { return false }
        for id in installed {
            if base.hasPrefix(id + ".") || id.hasPrefix(base + ".") { return false }
        }
        return true
    }

    private func vendor(of bundleID: String) -> String {
        bundleID.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
    }

    // MARK: Downloads

    func downloads() -> [Suggestion] {
        let fm = FileManager.default
        let dir = env.home.appendingPathComponent("Downloads")
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        let now = env.now()
        var installers: [URL] = [], old: [URL] = []
        for url in urls {
            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            let age = now.timeIntervalSince(modified) / 86_400
            let ext = url.pathExtension.lowercased()
            if ext == "dmg" || ext == "pkg" { if age > Double(thresholds.installerDays) { installers.append(url) } }
            else if age > Double(thresholds.downloadOldDays) { old.append(url) }
        }

        func suggestion(id: String, title: String, detail: String, urls: [URL], risk: Risk, minBytes: Int64) -> Suggestion? {
            let items = urls.map { SuggestionItem(path: $0.path, bytes: walker.size(of: $0.path)) }.sorted { $0.bytes > $1.bytes }
            let total = items.reduce(Int64(0)) { $0 + $1.bytes }
            guard total >= minBytes else { return nil }
            return Suggestion(id: id, title: title, detail: detail, command: Shell.finderTrashCommand(items.map(\.path)),
                              bytes: total, risk: risk, category: .downloads, items: items)
        }

        var out: [Suggestion] = []
        if let s = suggestion(id: "dl-installers", title: "Old installers in Downloads (\(installers.count))",
                              detail: ".dmg and .pkg files older than \(thresholds.installerDays) days. Already installed, so rarely needed. Moves them to the Trash.",
                              urls: installers, risk: .safe, minBytes: thresholds.minSuggestionBytes) { out.append(s) }
        if let s = suggestion(id: "dl-old", title: "Untouched Downloads (\(old.count) items)",
                              detail: "Files and folders not modified in \(thresholds.downloadOldDays)+ days, excluding installers. Moves them to the Trash.",
                              urls: old, risk: .review, minBytes: thresholds.minSuggestionBytes) { out.append(s) }

        // Individual large files, so they're easy to spot even if they are recent.
        for url in urls {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let bytes = walker.size(of: url.path)
            guard bytes >= thresholds.largeDownloadBytes, !installers.contains(url), !old.contains(url) else { continue }
            out.append(Suggestion(id: "dl-big-" + url.path, title: url.lastPathComponent,
                                  detail: "Large file in Downloads. Reveals it in Finder so you can decide.",
                                  command: "open -R " + Shell.quote(url.path), bytes: bytes, risk: .review, category: .downloads))
        }
        return out
    }

    // MARK: Stale projects

    private let rebuildHint: [String: String] = [
        "node_modules": "Reinstall with npm, yarn or pnpm install.",
        "Python venv": "Recreate with python -m venv and pip install.",
        "Rust target": "Rebuilt by cargo build.",
        "Swift .build": "Rebuilt by swift build.",
        ".next build": "Rebuilt by next build or next dev.",
    ]

    func staleProjects(limit: Int = 12) -> [Suggestion] {
        let fm = FileManager.default
        let cutoff = env.now().addingTimeInterval(-Double(thresholds.projectStaleDays) * 86_400)
        let skipNames: Set<String> = [".git", "Library", ".Trash", "Pods", ".cache", ".npm", ".cargo", ".gradle"]
        var hits: [(url: URL, kind: String)] = []

        for r in thresholds.projectRoots {
            let root = env.home.appendingPathComponent(r)
            guard fm.fileExists(atPath: root.path),
                  let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants])
            else { continue }
            for case let url as URL in en {
                if en.level > 6 { en.skipDescendants(); continue }
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let name = url.lastPathComponent
                let parent = url.deletingLastPathComponent()
                func sibling(_ f: String) -> Bool { fm.fileExists(atPath: parent.appendingPathComponent(f).path) }

                var kind: String?
                switch name {
                case "node_modules": kind = "node_modules"
                case ".venv", "venv": if fm.fileExists(atPath: url.appendingPathComponent("pyvenv.cfg").path) { kind = "Python venv" }
                case "target": if sibling("Cargo.toml") { kind = "Rust target" }
                case ".build": if sibling("Package.swift") { kind = "Swift .build" }
                case ".next": if sibling("package.json") { kind = ".next build" }
                default: break
                }
                if let kind { hits.append((url, kind)); en.skipDescendants(); continue }
                if skipNames.contains(name) { en.skipDescendants() }
            }
        }

        var out: [Suggestion] = []
        for (url, kind) in hits {
            let project = url.deletingLastPathComponent()
            guard let active = lastActivity(of: project), active < cutoff else { continue }
            let bytes = walker.size(of: url.path)
            guard bytes >= thresholds.projectMinBytes else { continue }
            let idle = Int(env.now().timeIntervalSince(active) / 86_400)
            out.append(Suggestion(
                id: "proj-" + url.path, title: "\(kind) in \(project.lastPathComponent)",
                detail: "Project untouched for \(idle) days (\(env.abbreviate(project.path))). \(rebuildHint[kind] ?? "")",
                command: "rm -rf " + Shell.quote(url.path), bytes: bytes,
                risk: kind == "Python venv" ? .review : .safe, category: .projects,
                items: [SuggestionItem(path: url.path, bytes: bytes)]))
        }
        return out.sorted { $0.bytes > $1.bytes }.prefix(limit).map { $0 }
    }

    /// Most recent sign of life: git index, manifests, lockfiles, or the folder itself.
    private func lastActivity(of project: URL) -> Date? {
        let markers = [".git/index", ".git/HEAD", "package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml",
                       "bun.lockb", "Cargo.toml", "Cargo.lock", "Package.swift", "Package.resolved", "pyproject.toml",
                       "requirements.txt", "uv.lock", "Pipfile"]
        func mtime(_ u: URL) -> Date? { try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        var best = mtime(project)
        for m in markers {
            if let d = mtime(project.appendingPathComponent(m)), d > (best ?? .distantPast) { best = d }
        }
        return best
    }

    // MARK: Time Machine

    /// Local snapshots can't be sized cheaply, so we only report how many exist.
    func timeMachineSnapshots() -> [Suggestion] {
        guard let r = Shell.run(["/usr/bin/tmutil", "listlocalsnapshots", "/"], home: env.home, cancel: cancel) else { return [] }
        let names = r.stdout.split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }
        guard !names.isEmpty else { return [] }
        return [Suggestion(
            id: "tm-snapshots", title: "Time Machine local snapshots (\(names.count))",
            detail: "Size unknown. macOS frees these on its own when space runs low, so only delete them if you need space right now. Asks for your password.",
            command: "for d in $(tmutil listlocalsnapshots / | sed -n 's/^com\\.apple\\.TimeMachine\\.\\([0-9-]*\\)\\..*/\\1/p'); do sudo tmutil deletelocalsnapshots \"$d\"; done",
            bytes: 0, risk: .review, category: .backups, estimated: true)]
    }
}
