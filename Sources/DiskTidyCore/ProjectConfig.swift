import Foundation

/// A project's own list of regenerable folders, from a `.disktidy.json` at its root:
///
///     { "version": 1, "artifacts": [ { "path": "dist", "label": "Bundler output", "hint": "npm run build", "rebuild": "minutes" } ] }
///
/// A cloned repository is untrusted input, so this file can only *describe* folders inside its own project.
/// It can't name absolute paths, `..`, anything that resolves outside the project through a symlink, or `.git`;
/// it can't carry commands, probes or auto-clean; and what it declares is always shown as "Review" with its
/// source, never "Safe". Moving anything to the Trash still goes through `SafetyPolicy`, like every other suggestion.
public enum ProjectConfig {
    public static let fileName = ".disktidy.json"
    static let maxBytes = 64 * 1024
    static let maxArtifacts = 20

    struct File: Decodable {
        var version: Int?
        var artifacts: [Entry]?
    }
    struct Entry: Decodable {
        var path: String
        var label: String?
        var hint: String?
        var rebuild: Rebuild?
    }

    /// A validated declaration. `path` is absolute and resolved inside the project.
    public struct Declared: Equatable, Sendable {
        public var path: String
        public var label: String
        public var hint: String
        public var rebuild: Rebuild
    }

    /// Declarations that passed validation, plus a note for each one that didn't.
    public static func load(projectRoot: String) -> (declared: [Declared], problems: [String]) {
        let file = projectRoot + "/" + fileName
        var st = stat()
        // lstat: a symlinked config could point anywhere.
        guard lstat(file, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return ([], []) }
        guard st.st_size <= maxBytes, let data = FileManager.default.contents(atPath: file) else {
            return ([], ["\(fileName): too large or unreadable"])
        }
        guard let parsed = try? JSONDecoder().decode(File.self, from: data) else {
            return ([], ["\(fileName): not valid JSON for this schema"])
        }
        var out: [Declared] = []
        var problems: [String] = []
        let root = URL(fileURLWithPath: projectRoot).resolvingSymlinksInPath().path
        for e in (parsed.artifacts ?? []).prefix(maxArtifacts) {
            switch resolve(e.path, root: root) {
            case .failure(let why): problems.append("\(fileName): '\(e.path)' \(why)")
            case .success(let abs):
                out.append(Declared(path: abs, label: clean(e.label) ?? (e.path as NSString).lastPathComponent,
                                    hint: clean(e.hint) ?? "Declared by the project's \(fileName).", rebuild: e.rebuild ?? .minutes))
            }
        }
        if (parsed.artifacts ?? []).count > maxArtifacts { problems.append("\(fileName): only the first \(maxArtifacts) entries are used") }
        return (out, problems)
    }

    enum Rejection: Error, CustomStringConvertible {
        case notRelative, parentTraversal, wildcard, git, isRoot, missing, symlink, escapes
        var description: String {
            switch self {
            case .notRelative: "must be a relative path"
            case .parentTraversal: "must not contain .."
            case .wildcard: "must not contain wildcards"
            case .git: "must not be inside .git"
            case .isRoot: "must be inside the project, not the project itself"
            case .missing: "doesn't exist"
            case .symlink: "is a symlink"
            case .escapes: "resolves outside the project"
            }
        }
    }

    /// Returns the absolute path if `raw` names an existing real folder or file strictly inside `root`.
    static func resolve(_ raw: String, root: String) -> Result<String, Rejection> {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("/") || trimmed.hasPrefix("~") { return .failure(.notRelative) }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.contains("..") { return .failure(.parentTraversal) }
        if trimmed.contains("*") || trimmed.contains("?") || trimmed.contains("[") { return .failure(.wildcard) }
        let meaningful = parts.filter { $0 != "." }
        guard !meaningful.isEmpty else { return .failure(.isRoot) }
        if meaningful.first == ".git" { return .failure(.git) }
        let candidate = root + "/" + meaningful.joined(separator: "/")
        var st = stat()
        guard lstat(candidate, &st) == 0 else { return .failure(.missing) }
        if (st.st_mode & S_IFMT) == S_IFLNK { return .failure(.symlink) }
        // A parent directory could itself be a symlink out of the project.
        let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
        guard resolved == candidate, resolved.hasPrefix(root + "/") else { return .failure(.escapes) }
        return .success(resolved)
    }

    private static func clean(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return String(s.prefix(200))
    }
}
