import Foundation

/// Built-in, named measurements for tools whose real reclaimable size differs from their folder
/// size. Rules can reference these by name; JSON can never supply a command to run.
public enum Probes {
    public static let names: Set<String> = ["docker-reclaimable", "brew-cleanup"]

    /// Returns reclaimable bytes, or nil if the tool is missing or not running.
    public static func run(_ name: String, env: Env, cancel: CancelToken? = nil) -> Int64? {
        switch name {
        case "docker-reclaimable": return dockerReclaimable(env: env, cancel: cancel)
        case "brew-cleanup": return brewCleanup(env: env, cancel: cancel)
        default: return nil
        }
    }

    // MARK: Docker

    static func dockerReclaimable(env: Env, cancel: CancelToken? = nil) -> Int64? {
        guard let r = Shell.run(["docker", "system", "df", "--format", "{{.Reclaimable}}"], home: env.home, cancel: cancel),
              r.status == 0 else { return nil }
        let total = r.stdout.split(separator: "\n").compactMap { parseSize(String($0)) }.reduce(0, +)
        return total
    }

    // MARK: Homebrew

    static func brewCleanup(env: Env, cancel: CancelToken? = nil) -> Int64? {
        guard let r = Shell.run(["brew", "cleanup", "--dry-run", "--prune=all"], home: env.home, cancel: cancel),
              r.status == 0 else { return nil }
        // "This operation would free approximately 1.2GB of disk space."
        for line in r.stdout.split(separator: "\n") where line.contains("would free approximately") {
            let words = line.split(separator: " ")
            if let i = words.firstIndex(of: "approximately"), i + 1 < words.count {
                return parseSize(String(words[i + 1]), binary: true)
            }
        }
        return 0
    }

    /// Parses "1.2GB", "512MB (45%)", "0B". Docker reports decimal units, Homebrew binary ones.
    public static func parseSize(_ s: String, binary: Bool = false) -> Int64? {
        let token = s.split(separator: " ").first.map(String.init) ?? s
        let units: [(String, Double)] = [("TB", 4), ("GB", 3), ("MB", 2), ("KB", 1), ("kB", 1), ("B", 0)]
        for (suffix, power) in units where token.hasSuffix(suffix) {
            guard let n = Double(token.dropLast(suffix.count)) else { return nil }
            return Int64(n * pow(binary ? 1024 : 1000, power))
        }
        return nil
    }
}
