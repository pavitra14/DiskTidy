import Foundation

/// A structured, shell-free action used by opt-in auto-clean. Built-in rules only.
public struct AutoCleanAction: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case deleteContents, run }
    public var kind: Kind
    /// For `deleteContents`: folders whose contents are removed (the folders themselves stay).
    public var paths: [String]?
    /// For `run`: the program and arguments, executed directly with no shell.
    public var argv: [String]?
}

/// A known disk hog and the command that clears it. Loaded from `rules.json`.
public struct Rule: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var category: Category
    public var risk: Risk
    /// `~` and `*` allowed. Sizes are summed.
    public var paths: [String]
    /// What the user copies or runs. Display only: it is never executed by the scanner.
    public var command: String
    public var minBytes: Int64?
    /// Name of a built-in measurement that replaces path sizing when the tool is installed.
    public var probe: String?
    /// True when the path size is an upper bound of what the command frees.
    public var estimated: Bool?
    public var autoClean: AutoCleanAction?
    /// Built-in only. The rule has no folder of its own to measure: it shows only when `probe` returns a size.
    public var probeOnly: Bool?
    /// Executable names that mean this tool is in use right now (`Xcode`). The suggestion says so, and
    /// auto-clean skips the rule while one is running.
    public var inUseBy: [String]?
    /// What it costs to get back once cleared: `fast`, `minutes` or `slow`.
    public var rebuild: Rebuild?
    /// Set by the loader, never read from JSON.
    public var builtIn: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, title, detail, category, risk, paths, command, minBytes, probe, estimated, autoClean, rebuild, probeOnly, inUseBy
    }
}

struct RuleFile: Codable { var version: Int; var rules: [Rule] }

public enum RuleLoader {
    public static let minimumBytes: Int64 = 100 * 1024 * 1024
    static let validID = try! NSRegularExpression(pattern: "^[a-z0-9]+(-[a-z0-9]+)*$")

    /// Finds the bundled `rules.json`: `$DISKTIDY_RULES`, the app's Resources folder, then
    /// a `Resources/rules.json` above the executable (for `swift run` and `.build` runs).
    public static func locateBuiltIn() -> URL? {
        let fm = FileManager.default
        if let p = ProcessInfo.processInfo.environment["DISKTIDY_RULES"], fm.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        if let r = Bundle.main.resourceURL?.appendingPathComponent("rules.json"), fm.fileExists(atPath: r.path) {
            return r
        }
        var dir = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<8 {
            for rel in ["Resources/rules.json", "../Resources/rules.json"] {
                let c = dir.appendingPathComponent(rel).standardizedFileURL
                if fm.fileExists(atPath: c.path) { return c }
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    public static func load(url: URL, builtIn: Bool) throws -> [Rule] {
        let file = try JSONDecoder().decode(RuleFile.self, from: Data(contentsOf: url))
        return file.rules.map { r in
            var r = r
            r.builtIn = builtIn
            // A dropped-in JSON file must never be able to cause deletion or execution.
            if !builtIn { r.autoClean = nil; r.probe = nil; r.probeOnly = nil }
            return r
        }
    }

    /// Built-in rules plus any `*.json` in the user rules folder. User rules with a clashing id are
    /// ignored. Returns human-readable problems instead of throwing, so one bad file never hides the rest.
    public static func loadAll(env: Env, builtInURL: URL?) -> (rules: [Rule], problems: [String]) {
        var rules: [Rule] = []
        var problems: [String] = []
        if let url = builtInURL {
            do { rules = try load(url: url, builtIn: true) } catch { problems.append("rules.json: \(error)") }
        } else {
            problems.append("rules.json not found")
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: env.userRulesDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path } ?? []
        var seen = Set(rules.map(\.id))
        for f in files {
            do {
                for r in try load(url: f, builtIn: false) {
                    if seen.insert(r.id).inserted { rules.append(r) }
                    else { problems.append("\(f.lastPathComponent): duplicate id '\(r.id)' ignored") }
                }
            } catch { problems.append("\(f.lastPathComponent): \(error)") }
        }
        return (rules, problems)
    }

    /// Static checks for contributors (`disktidy-cli rules lint`) and the test suite.
    public static func lint(_ rules: [Rule]) -> [String] {
        var errors: [String] = []
        var ids = Set<String>()
        var pathOwner: [String: String] = [:]
        for r in rules {
            func err(_ m: String) { errors.append("\(r.id): \(m)") }
            if !ids.insert(r.id).inserted { err("duplicate id") }
            let range = NSRange(r.id.startIndex..., in: r.id)
            if validID.firstMatch(in: r.id, range: range) == nil { err("id must be lowercase-kebab-case") }
            if r.title.isEmpty { err("empty title") }
            if r.detail.isEmpty { err("empty detail") }
            if r.command.isEmpty { err("empty command") }
            let probeOnly = r.probeOnly ?? false
            if probeOnly && r.probe == nil { err("probeOnly needs a probe") }
            if r.paths.isEmpty && !probeOnly { err("no paths") }
            for p in r.paths {
                if !(p.hasPrefix("~/") || p.hasPrefix("/")) { err("path '\(p)' must start with ~/ or /") }
                if p.contains("..") { err("path '\(p)' contains ..") }
                if p == "~/" || p == "/" || p == "~" { err("path '\(p)' is too broad") }
                // Sizes are summed per rule, so the same folder in two rules would be counted twice.
                if !probeOnly, let other = pathOwner[p], other != r.id { err("path '\(p)' is also in rule '\(other)'") }
                if !probeOnly { pathOwner[p] = r.id }
            }
            if let probe = r.probe, !Probes.names.contains(probe) { err("unknown probe '\(probe)'") }
            if let a = r.autoClean {
                if r.risk != .safe { err("autoClean requires risk safe") }
                switch a.kind {
                case .deleteContents:
                    if (a.paths ?? []).isEmpty { err("autoClean deleteContents needs paths") }
                    for p in a.paths ?? [] where !r.paths.contains(p) { err("autoClean path '\(p)' not in rule paths") }
                case .run:
                    if (a.argv ?? []).isEmpty { err("autoClean run needs argv") }
                }
            }
        }
        return errors
    }
}
