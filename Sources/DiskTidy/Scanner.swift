import Foundation

struct DiskInfo {
    var total: Int64
    var free: Int64
    var used: Int64 { total - free }
}

enum Scanner {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func diskInfo() -> DiskInfo {
        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let v = try? url.resourceValues(forKeys: keys)
        return DiskInfo(total: Int64(v?.volumeTotalCapacity ?? 0),
                        free: v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    /// Size in bytes of one path using `du`, which is far faster than walking in Swift.
    static func size(of path: String) -> Int64 {
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return 0 }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard let first = text.split(whereSeparator: { $0 == "\t" || $0 == " " }).first,
              let kb = Int64(first) else { return 0 }
        return kb * 1024
    }

    static func scan() async -> [Suggestion] {
        // Size every distinct path once, in parallel.
        let allPaths = Set(Rules.all.flatMap { $0.paths })
        let sizes: [String: Int64] = await withTaskGroup(of: (String, Int64).self) { group in
            for p in allPaths {
                group.addTask { (p, size(of: home.appendingPathComponent(p).path)) }
            }
            var d: [String: Int64] = [:]
            for await (p, s) in group { d[p] = s }
            return d
        }
        var results = Rules.all.compactMap { rule -> Suggestion? in
            var bytes = rule.paths.map { sizes[$0] ?? 0 }.reduce(0, +)
            // Don't double count: ~/Library/Caches contains Homebrew, pip, etc., which have their own rules.
            let nested = allPaths.filter { p in rule.paths.contains { p.hasPrefix($0 + "/") } }
            bytes -= nested.map { sizes[$0] ?? 0 }.reduce(0, +)
            guard bytes >= Rules.minimumBytes else { return nil }
            return Suggestion(id: rule.id, title: rule.title, detail: rule.detail,
                              command: rule.command, bytes: bytes, risk: rule.risk)
        }
        results += await Task.detached {
            largeDownloads() + staleDownloads() + unusedApps() + staleProjects() + timeMachineSnapshots()
        }.value
        return results.sorted { $0.score > $1.score }
    }

    /// Individual files over 500 MB in ~/Downloads. We only reveal them in Finder, never delete.
    static func largeDownloads(limit: Int = 5) -> [Suggestion] {
        let dir = home.appendingPathComponent("Downloads")
        guard let en = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var big: [(URL, Int64)] = []
        for case let url as URL in en {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  v.isRegularFile == true, let s = v.fileSize, Int64(s) >= 500 * 1024 * 1024 else { continue }
            big.append((url, Int64(s)))
        }
        return big.sorted { $0.1 > $1.1 }.prefix(limit).map { url, bytes in
            let quoted = "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            return Suggestion(id: "dl-" + url.path, title: url.lastPathComponent,
                              detail: "Large file in Downloads. Reveals it in Finder so you can decide.",
                              command: "open -R \(quoted)", bytes: bytes, risk: .review)
        }
    }
}

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
