import Foundation

/// The numbers `git count-objects -v` reports. Sizes there are KiB.
public struct GitObjectCounts: Equatable, Sendable {
    public var looseCount = 0
    public var looseKB: Int64 = 0
    public var packs = 0
    public var packKB: Int64 = 0
    public var garbageKB: Int64 = 0

    /// Loose objects and leftovers that `git gc` packs or drops. An upper bound on what it frees:
    /// packing compresses the loose objects rather than removing them.
    public var compactableBytes: Int64 { (looseKB + garbageKB) * 1024 }
}

extension CleanupScanner {
    static func parseCountObjects(_ text: String) -> GitObjectCounts {
        var c = GitObjectCounts()
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let n = Int64(parts[1]) else { continue }
            switch parts[0] {
            case "count": c.looseCount = Int(n)
            case "size": c.looseKB = n
            case "packs": c.packs = Int(n)
            case "size-pack": c.packKB = n
            case "size-garbage": c.garbageKB = n
            default: break
            }
        }
        return c
    }

    /// Git is only used when it's really there. macOS ships a /usr/bin/git stub that pops up an
    /// "install developer tools" window when they're missing, which a background scan must never trigger.
    static func gitAvailable(home: URL) -> Bool {
        guard let path = Shell.which("git", home: home) else { return false }
        if path == "/usr/bin/git" {
            return Shell.run(["/usr/bin/xcode-select", "-p"], home: home, timeout: 5)?.status == 0
        }
        return true
    }

    private func git(_ repo: String, _ args: [String]) -> Shell.Result? {
        // Local commands only: nothing here talks to a remote.
        Shell.run(["git", "-C", repo] + args, home: env.home, timeout: 30, cancel: cancel)
    }

    /// Ignored entries that are just regenerable output don't make a repository "not clean".
    static let regenerableNames: Set<String> = Set(ArtifactKinds.byDir.keys).union(
        ["dist", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".DS_Store", "coverage"])

    /// `git status --porcelain --ignored` shows only ignored regenerable output (no edits, no untracked files,
    /// no ignored files like .env that a fresh clone wouldn't have).
    static func isCleanOtherThanBuildOutput(_ porcelain: String) -> Bool {
        for line in porcelain.split(separator: "\n") {
            guard line.hasPrefix("!! ") else { return false }
            let name = line.dropFirst(3).split(separator: "/").last.map(String.init) ?? ""
            if !regenerableNames.contains(name) { return false }
        }
        return true
    }

    /// Repositories that could be compacted, and idle repositories whose every commit also exists on a remote
    /// ref, so a fresh clone would bring everything back. Remote refs are as of the last fetch: the second list is
    /// marked Careful for that reason.
    func gitSuggestions(projects: [DevProject]) -> [Suggestion] {
        guard Self.gitAvailable(home: env.home) else { return [] }
        let repos = projects.filter { $0.isRepo && isDirectory($0.path + "/.git") }

        // 1. Worth compacting.
        let big = repos.filter { $0.gitBytes >= thresholds.gitMinBytes }.sorted { $0.gitBytes > $1.gitBytes }.prefix(60)
        let counted: [(DevProject, GitObjectCounts)?] = parallelMap(Array(big)) { (p: DevProject) -> (DevProject, GitObjectCounts)? in
            guard let r = self.git(p.path, ["count-objects", "-v"]), r.status == 0 else { return nil }
            return (p, Self.parseCountObjects(r.stdout))
        }
        var out: [Suggestion] = []
        let compactable = counted.compactMap { $0 }.filter { $0.1.compactableBytes >= thresholds.gitGcMinBytes }
        if !compactable.isEmpty {
            let total = compactable.reduce(Int64(0)) { $0 + $1.1.compactableBytes }
            let names = compactable.prefix(4).map { $0.0.name }.joined(separator: ", ")
            out.append(Suggestion(
                id: "git-gc", title: "Git repositories worth compacting (\(compactable.count))",
                detail: "Loose objects and leftovers that git gc packs together, in \(names)\(compactable.count > 4 ? " and more" : ""). The size is an upper bound: packing shrinks them rather than removing them. Safe, but it can take a minute on big repositories.",
                command: compactable.map { "git -C \(Shell.quote($0.0.path)) gc" }.joined(separator: "; "),
                bytes: total, risk: .safe, category: .projects, estimated: true, rebuild: .fast))
        }

        // 2. Idle, fully pushed repositories.
        let cutoff = env.now().addingTimeInterval(-Double(thresholds.projectStaleDays) * 86_400)
        let idle = repos.filter { ($0.lastActivity ?? .distantFuture) < cutoff }.sorted { $0.totalBytes > $1.totalBytes }.prefix(40)
        let eligible: [DevProject?] = parallelMap(Array(idle)) { (p: DevProject) -> DevProject? in
            guard self.safeToReclone(p.path) else { return nil }
            return p
        }
        let items = eligible.compactMap { $0 }
            .map { SuggestionItem(path: $0.path, bytes: $0.gitBytes + $0.sourceBytes) }
            .filter { $0.bytes >= thresholds.projectMinBytes }
            .sorted { $0.bytes > $1.bytes }
        if !items.isEmpty {
            out.append(Suggestion(
                id: "git-reclone", title: "Idle repositories you could clone again (\(items.count))",
                detail: "Nothing uncommitted, no stashes, and every local commit also exists on a remote branch as of your last fetch. DiskTidy doesn't fetch, so confirm with git fetch first. Its build output is counted above, so this is the source and history. Moves the folders to the Trash.",
                command: "rm -rf " + items.map { Shell.quote($0.path) }.joined(separator: " "),
                bytes: items.reduce(0) { $0 + $1.bytes }, risk: .careful, category: .projects, items: items, rebuild: .minutes))
        }
        return out
    }

    private func isDirectory(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    /// True only if every check passes. Any command that fails or can't run counts as "not safe".
    func safeToReclone(_ repo: String) -> Bool {
        guard let remotes = git(repo, ["remote"]), remotes.status == 0,
              !remotes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let stash = git(repo, ["stash", "list"]), stash.status == 0, stash.stdout.isEmpty,
              let status = git(repo, ["status", "--porcelain", "--ignored"]), status.status == 0,
              Self.isCleanOtherThanBuildOutput(status.stdout),
              // Commits reachable from any local branch or HEAD that no remote ref contains.
              let unpushed = git(repo, ["rev-list", "-n", "1", "--branches", "HEAD", "--not", "--remotes"]), unpushed.status == 0
        else { return false }
        return unpushed.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
