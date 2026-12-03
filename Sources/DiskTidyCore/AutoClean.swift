import Foundation

public struct AutoCleanConfig: Codable, Equatable, Sendable {
    public var enabled = false
    public var ruleIDs: Set<String> = []
    public init(enabled: Bool = false, ruleIDs: Set<String> = []) { self.enabled = enabled; self.ruleIDs = ruleIDs }
}

public struct AutoCleanResult: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable { case done, wouldRun, skipped(String), failed(String) }
    public var id: String
    public var title: String
    public var status: Status
    public var freed: Int64
}

/// Opt-in weekly cleanup. It only ever runs **built-in** rules that are marked safe and carry a
/// structured action: `deleteContents` on named folders, or `run` with an argv array. There are no
/// shell strings, and rules from the user's rules.d folder can't take part. Every folder entry is
/// checked by the safety policy, symlinks are removed as links (never followed), and each action is logged.
public struct AutoCleaner: Sendable {
    public var env: Env
    public var rules: [Rule]
    public var policy: SafetyPolicy
    public var walker: TreeScanner
    /// Deadline for a `run` action, in seconds.
    public var runTimeout: TimeInterval = 300
    /// When set, `deleteContents` rules only remove entries not modified for this many days. Actions that
    /// run a tool (npm cache clean) can't be limited by age, so they are skipped.
    public var olderThanDays: Int?

    public init(env: Env, rules: [Rule], policy: SafetyPolicy? = nil, walker: TreeScanner = FTSWalker()) {
        self.env = env
        self.rules = rules
        self.policy = policy ?? SafetyPolicy(env: env)
        self.walker = walker
    }

    /// Rules that may be auto-cleaned at all.
    public func eligible() -> [Rule] {
        rules.filter { $0.builtIn && $0.risk == .safe && $0.autoClean != nil }
    }

    public func run(config: AutoCleanConfig, dryRun: Bool) -> [AutoCleanResult] {
        guard config.enabled || dryRun else { return [] }
        var results: [AutoCleanResult] = []
        for rule in eligible() where config.ruleIDs.contains(rule.id) {
            results.append(runOne(rule, dryRun: dryRun))
        }
        return results
    }

    private var ageCutoff: Date? { olderThanDays.map { env.now().addingTimeInterval(-Double($0) * 86_400) } }

    /// The entries of `folder` this run may remove: all of them, or only the old ones.
    private func removable(in folder: String) -> [URL] {
        let base = URL(fileURLWithPath: folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        guard let cutoff = ageCutoff else { return names.map { base.appendingPathComponent($0) } }
        return names.map { base.appendingPathComponent($0) }.filter { url in
            guard let m = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return m < cutoff
        }
    }

    func size(of rule: Rule) -> Int64 {
        rule.paths.flatMap(env.expand).map { walker.size(of: $0) }.reduce(0, +)
    }

    func runOne(_ rule: Rule, dryRun: Bool) -> AutoCleanResult {
        guard let action = rule.autoClean else { return AutoCleanResult(id: rule.id, title: rule.title, status: .skipped("no action"), freed: 0) }
        if let busy = rule.inUseBy?.first(where: env.isRunning) {
            return AutoCleanResult(id: rule.id, title: rule.title, status: .skipped("\(busy) is running"), freed: 0)
        }
        let before = size(of: rule)
        func result(_ s: AutoCleanResult.Status, freed: Int64 = 0) -> AutoCleanResult {
            AutoCleanResult(id: rule.id, title: rule.title, status: s, freed: freed)
        }

        switch action.kind {
        case .deleteContents:
            if dryRun {
                guard ageCutoff != nil else { return result(.wouldRun, freed: before) }
                let old = (action.paths ?? []).flatMap(env.expand).flatMap(removable(in:)).reduce(Int64(0)) { $0 + walker.size(of: $1.path) }
                return result(.wouldRun, freed: old)
            }
            var failures = 0
            for raw in action.paths ?? [] {
                for folder in env.expand(raw) {
                    guard (try? policy.check(URL(fileURLWithPath: folder))) != nil else { failures += 1; continue }
                    for child in removable(in: folder) {
                        do {
                            try policy.check(child)
                            try FileManager.default.removeItem(at: child)   // a symlink is removed, never followed
                        } catch { failures += 1 }
                    }
                }
            }
            let freed = max(0, before - size(of: rule))
            log(rule, action: "deleteContents", freed: freed, failures: failures)
            return failures > 0 && freed == 0 ? result(.failed("\(failures) item(s) refused or failed")) : result(.done, freed: freed)

        case .run:
            if olderThanDays != nil { return result(.skipped("can't be limited by age")) }
            guard let argv = action.argv, let tool = argv.first else { return result(.skipped("no command")) }
            guard Shell.which(tool, home: env.home) != nil else { return result(.skipped("\(tool) is not installed")) }
            if dryRun { return result(.wouldRun, freed: before) }
            // A real cleanup (brew cleanup, docker prune) can take minutes; probes get seconds, this gets five minutes.
            switch Shell.runDetailed(argv, home: env.home, timeout: runTimeout) {
            case .notFound: return result(.skipped("\(tool) is not installed"))
            case .launchFailed: return result(.failed("could not launch \(tool)"))
            case .cancelled: return result(.skipped("cancelled"))
            case .timedOut:
                log(rule, action: argv.joined(separator: " "), freed: 0, failures: 1)
                return result(.failed("timed out after \(Int(runTimeout / 60)) minutes"))
            case .finished(let r):
                let freed = max(0, before - size(of: rule))
                log(rule, action: argv.joined(separator: " "), freed: freed, failures: r.status == 0 ? 0 : 1)
                return r.status == 0 ? result(.done, freed: freed) : result(.failed("exit \(r.status)"), freed: freed)
            }
        }
    }

    private func log(_ rule: Rule, action: String, freed: Int64, failures: Int) {
        ActionLog.append(["action": "autoclean", "rule": rule.id, "did": action, "freed": freed, "failures": failures],
                         file: "autoclean.log", env: env)
    }
}
