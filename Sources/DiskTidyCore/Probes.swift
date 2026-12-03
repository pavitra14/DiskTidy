import Foundation

/// Built-in, named measurements for tools whose real reclaimable size differs from their folder
/// size. Rules can reference these by name; JSON can never supply a command to run.
public enum Probes {
    public static let names: Set<String> = [
        "docker-reclaimable", "brew-cleanup",
        "docker-images", "docker-containers", "docker-volumes", "docker-build-cache", "docker-disk-slack",
    ]

    /// Returns reclaimable bytes, or nil if the tool is missing or not running.
    public static func run(_ name: String, env: Env, cancel: CancelToken? = nil) -> Int64? {
        switch name {
        case "docker-reclaimable": return dockerReclaimable(env: env, cancel: cancel)
        case "brew-cleanup": return brewCleanup(env: env, cancel: cancel)
        case "docker-images": return dockerUsage(env: env, cancel: cancel)?["Images"]?.reclaimable
        case "docker-containers": return dockerUsage(env: env, cancel: cancel)?["Containers"]?.reclaimable
        case "docker-volumes": return dockerUsage(env: env, cancel: cancel)?["Local Volumes"]?.reclaimable
        case "docker-build-cache": return dockerUsage(env: env, cancel: cancel)?["Build Cache"]?.reclaimable
        case "docker-disk-slack": return dockerDiskSlack(env: env, cancel: cancel)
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

    /// One row of `docker system df`.
    struct DockerUsage: Equatable { var size: Int64; var reclaimable: Int64 }

    /// Parses `docker system df --format '{{json .}}'`: one JSON object per line, keyed here by its Type
    /// ("Images", "Containers", "Local Volumes", "Build Cache"). Unparseable lines are skipped.
    static func parseDockerUsage(_ stdout: String) -> [String: DockerUsage] {
        var out: [String: DockerUsage] = [:]
        for line in stdout.split(separator: "\n") {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let type = obj["Type"] as? String,
                  let size = (obj["Size"] as? String).flatMap({ parseSize($0) }),
                  let reclaimable = (obj["Reclaimable"] as? String).flatMap({ parseSize($0) }) else { continue }
            out[type] = DockerUsage(size: size, reclaimable: reclaimable)
        }
        return out
    }

    private final class DockerCache: @unchecked Sendable {
        private let lock = NSLock()
        private var stamp = Date.distantPast
        private var value: [String: DockerUsage]?
        func get(maxAge: TimeInterval) -> [String: DockerUsage]? {
            lock.lock(); defer { lock.unlock() }
            return Date().timeIntervalSince(stamp) < maxAge ? value : nil
        }
        func set(_ v: [String: DockerUsage]?) { lock.lock(); value = v; stamp = Date(); lock.unlock() }
    }
    private static let dockerCache = DockerCache()

    /// `docker system df` takes a second or two and several rules read it, so a scan shares one result.
    static func dockerUsage(env: Env, cancel: CancelToken? = nil) -> [String: DockerUsage]? {
        if let cached = dockerCache.get(maxAge: 10) { return cached }
        guard let r = Shell.run(["docker", "system", "df", "--format", "{{json .}}"], home: env.home, cancel: cancel),
              r.status == 0 else { dockerCache.set(nil); return nil }
        let parsed = parseDockerUsage(r.stdout)
        let result = parsed.isEmpty ? nil : parsed
        dockerCache.set(result)
        return result
    }

    /// Docker Desktop keeps everything in one sparse disk file that grows but doesn't shrink when you prune.
    /// The gap between what that file occupies and what Docker says it's using is space only a compaction gives back.
    static func dockerDiskSlack(env: Env, cancel: CancelToken? = nil) -> Int64? {
        guard FullDiskAccess.isGranted(), let usage = dockerUsage(env: env, cancel: cancel) else { return nil }
        let raw = env.home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw").path
        var st = stat()
        guard lstat(raw, &st) == 0 else { return nil }
        let allocated = Int64(st.st_blocks) * 512
        let used = usage.values.reduce(0) { $0 + $1.size }
        return max(0, allocated - used)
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
