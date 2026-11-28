import Foundation

extension Scanner {
    /// Single-quote a string for the shell.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runCapture(_ exe: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Stale project build folders

    /// Where to look for projects. Documents/Desktop are left out on purpose: scanning them
    /// triggers macOS privacy prompts for an unsigned app.
    static let projectRoots = ["code", "Developer", "Projects", "dev", "src", "work", "repos", "Sites"]

    private static let rebuildHint: [String: String] = [
        "node_modules": "Reinstall with npm/yarn/pnpm install.",
        "Python venv": "Recreate with python -m venv and pip install.",
        "Rust target": "Rebuilt by cargo build.",
        "Swift .build": "Rebuilt by swift build.",
        ".next build": "Rebuilt by next build/dev.",
    ]

    /// Dependency/build folders (node_modules, venvs, Rust target, SwiftPM .build, .next) in projects
    /// that haven't had any activity for a while. All of these can be regenerated.
    static func staleProjects(days: Int = Thresholds.projectStaleDays, limit: Int = 10) -> [Suggestion] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let skipNames: Set<String> = [".git", "Library", ".Trash", "Pods", ".cache", ".npm", ".cargo", ".gradle"]
        var hits: [(url: URL, kind: String)] = []

        for r in projectRoots {
            let root = home.appendingPathComponent(r)
            guard fm.fileExists(atPath: root.path),
                  let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in en {
                if en.level > 6 { en.skipDescendants(); continue }
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let name = url.lastPathComponent
                let parent = url.deletingLastPathComponent()
                func sibling(_ f: String) -> Bool { fm.fileExists(atPath: parent.appendingPathComponent(f).path) }

                var kind: String?
                switch name {
                case "node_modules": kind = "node_modules"
                case ".venv", "venv":
                    if fm.fileExists(atPath: url.appendingPathComponent("pyvenv.cfg").path) { kind = "Python venv" }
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
            let bytes = size(of: url.path)
            guard bytes >= Thresholds.projectMinBytes else { continue }
            let idle = Int(Date().timeIntervalSince(active) / 86_400)
            out.append(Suggestion(
                id: "proj-" + url.path,
                title: "\(kind) in \(project.lastPathComponent)",
                detail: "Project untouched for \(idle) days (\(project.path.replacingOccurrences(of: home.path, with: "~"))). \(rebuildHint[kind] ?? "")",
                command: "rm -rf " + shellQuote(url.path),
                bytes: bytes, risk: kind == "Python venv" ? .review : .safe))
        }
        return out.sorted { $0.bytes > $1.bytes }.prefix(limit).map { $0 }
    }

    /// Most recent sign of life in a project: git index, manifests, lockfiles, or the folder itself.
    private static func lastActivity(of project: URL) -> Date? {
        let markers = [".git/index", ".git/HEAD", "package.json", "package-lock.json", "yarn.lock",
                       "pnpm-lock.yaml", "bun.lockb", "Cargo.toml", "Cargo.lock", "Package.swift",
                       "Package.resolved", "pyproject.toml", "requirements.txt", "uv.lock", "Pipfile"]
        func mtime(_ u: URL) -> Date? {
            try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        var best = mtime(project)
        for m in markers {
            if let d = mtime(project.appendingPathComponent(m)), d > (best ?? .distantPast) { best = d }
        }
        return best
    }

    // MARK: Leftover app data

    /// Per-app data that survives deleting the .app itself.
    static func leftovers(appName: String, bundleID: String) -> [String] {
        let lib = home.appendingPathComponent("Library")
        let candidates = [
            "Application Support/\(appName)", "Application Support/\(bundleID)",
            "Caches/\(bundleID)", "Containers/\(bundleID)", "Preferences/\(bundleID).plist",
            "Saved Application State/\(bundleID).savedState", "Logs/\(appName)",
            "HTTPStorages/\(bundleID)", "WebKit/\(bundleID)", "Cookies/\(bundleID).binarycookies",
        ]
        return candidates
            .map { lib.appendingPathComponent($0).path }
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: Time Machine

    /// Local snapshots can't be sized cheaply, so we only report how many exist.
    static func timeMachineSnapshots() -> [Suggestion] {
        let names = runCapture("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
            .split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }
        guard !names.isEmpty else { return [] }
        return [Suggestion(
            id: "tm-snapshots",
            title: "Time Machine local snapshots (\(names.count))",
            detail: "Size unknown. macOS frees these on its own when space runs low, so only delete them if you need space right now. Asks for your password.",
            command: "for d in $(tmutil listlocalsnapshots / | sed -n 's/^com\\.apple\\.TimeMachine\\.\\([0-9-]*\\)\\..*/\\1/p'); do sudo tmutil deletelocalsnapshots \"$d\"; done",
            bytes: 0, risk: .review)]
    }

    // MARK: Biggest folders

    /// Sizes the children of ~, ~/Library and ~/Library/Application Support and returns the largest.
    /// Run on demand only: it touches Documents/Desktop and so may trigger macOS privacy prompts.
    static func biggestFolders(limit: Int = 14) async -> [FolderUsage] {
        let fm = FileManager.default
        let lib = home.appendingPathComponent("Library")
        let parents = [home, lib, lib.appendingPathComponent("Application Support")]
        // Parents we'd double count, and data-protected folders that would pop permission dialogs.
        let skip: Set<String> = ["Library", "Application Support", "Containers", "Group Containers", "Mail",
                                 "Messages", "Safari", "Mobile Documents", "CloudStorage", "Photos"]
        var paths: [String] = []
        for p in parents {
            for name in (try? fm.contentsOfDirectory(atPath: p.path)) ?? [] where !skip.contains(name) {
                paths.append(p.appendingPathComponent(name).path)
            }
        }
        let sized: [FolderUsage] = await withTaskGroup(of: FolderUsage.self) { group in
            for path in paths { group.addTask { FolderUsage(path: path, bytes: size(of: path)) } }
            var all: [FolderUsage] = []
            for await f in group { all.append(f) }
            return all
        }
        return sized.sorted { $0.bytes > $1.bytes }.prefix(limit).map { $0 }
    }
}
