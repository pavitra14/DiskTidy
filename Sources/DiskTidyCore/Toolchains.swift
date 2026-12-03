import Foundation

/// Version-string helpers shared by the toolchain scanners. Pure, so they're tested without a disk.
enum ToolVersions {
    /// Words that mean "whatever is newest" rather than a version number.
    static let newestAliases: Set<String> = ["node", "stable", "latest", "current", "default", "lts", "lts/*", "system", "global"]

    static func normalize(_ v: String) -> String {
        var s = v.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if s.hasPrefix("v"), s.dropFirst().first?.isNumber == true { s.removeFirst() }
        return s
    }

    /// Numeric-aware comparison: 3.10.1 > 3.9.7. Returns -1, 0 or 1.
    static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ s: String) -> [Int] {
            normalize(s).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    static func newest(_ versions: [String]) -> String? {
        versions.max { compare($0, $1) < 0 }
    }

    /// True when `token` (a default or a project pin: "20", "3.11", "1.75.0", "stable") names `version`.
    static func matches(_ token: String, version: String) -> Bool {
        let t = normalize(token), v = normalize(version)
        guard !t.isEmpty else { return false }
        return v == t || v.hasPrefix(t + ".") || v.hasPrefix(t + "-")
    }

    /// Versions that must stay: everything named by a default or a pin, plus the newest if any of those is an
    /// alias like "node" or "lts/*". When nothing is named at all, the newest stays: we can't tell what's in use.
    static func kept(versions: [String], tokens: Set<String>) -> Set<String> {
        var keep = Set<String>()
        var aliasUsed = false
        for token in tokens {
            let t = normalize(token).lowercased()
            if newestAliases.contains(t) || t.hasPrefix("lts/") { aliasUsed = true }
            for v in versions where matches(token, version: v) { keep.insert(v) }
        }
        if (aliasUsed || keep.isEmpty), let n = newest(versions) { keep.insert(n) }
        return keep
    }
}

/// One tool installed under a version manager.
struct ToolInstall {
    var tool: String
    /// version name → folder
    var versions: [(name: String, path: String)]
    /// Default/global version tokens from the manager's own settings.
    var defaults: Set<String>
}

struct SimRuntime: Equatable {
    var id: String
    var platform: String
    var version: String
    var bytes: Int64
    var deletable: Bool
}

extension CleanupScanner {
    // MARK: Entry point

    func toolchainSuggestions(projects: [DevProject], xcodeSelectPath: String? = nil) -> [Suggestion] {
        var out = versionManagerSuggestions(projects: projects)
        if cancel?.isCancelled == true { return out }
        if let s = oldXcodeVersions(selectPath: xcodeSelectPath ?? Self.currentXcodeSelectPath(home: env.home, cancel: cancel)) { out.append(s) }
        if let s = oldSimulatorRuntimes() { out.append(s) }
        return out
    }

    // MARK: Version managers

    private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    private func subdirs(_ path: String) -> [(name: String, path: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().compactMap { n in
            var isDir: ObjCBool = false
            let p = path + "/" + n
            return FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue ? (n, p) : nil
        }
    }

    private func firstTokens(_ text: String?) -> Set<String> {
        Set((text ?? "").split(whereSeparator: \.isNewline).compactMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) })
    }

    /// Everything the managers know is installed, keyed by manager id.
    func installedToolchains() -> [(manager: String, name: String, installs: [ToolInstall])] {
        let h = env.home.path
        var out: [(String, String, [ToolInstall])] = []

        // nvm: the default alias may point at another alias (lts/iron → v20.x).
        let nvmNode = subdirs(h + "/.nvm/versions/node")
        if !nvmNode.isEmpty {
            var token = read(h + "/.nvm/alias/default")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            for _ in 0..<3 where token.hasPrefix("lts/") {
                guard let next = read(h + "/.nvm/alias/" + token)?.trimmingCharacters(in: .whitespacesAndNewlines), !next.isEmpty else { break }
                token = next
            }
            out.append(("nvm", "nvm", [ToolInstall(tool: "node", versions: nvmNode, defaults: token.isEmpty ? [] : [token])]))
        }
        // fnm keeps node under node-versions/<v>/installation; its default alias is a symlink to a version.
        for base in [h + "/.local/share/fnm", h + "/Library/Application Support/fnm"] {
            let versions = subdirs(base + "/node-versions")
            guard !versions.isEmpty else { continue }
            var defaults = Set<String>()
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: base + "/aliases/default") {
                defaults.insert(dest.split(separator: "/").first(where: { $0.hasPrefix("v") }).map(String.init) ?? dest)
            }
            out.append(("fnm", "fnm", [ToolInstall(tool: "node", versions: versions, defaults: defaults)]))
            break
        }
        let volta = subdirs(h + "/.volta/tools/image/node")
        if !volta.isEmpty {
            var d = Set<String>()
            if let data = FileManager.default.contents(atPath: h + "/.volta/tools/user/platform.json"),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let node = (obj["node"] as? [String: Any])?["runtime"] as? String { d.insert(node) }
            out.append(("volta", "Volta", [ToolInstall(tool: "node", versions: volta, defaults: d)]))
        }
        let pyenv = subdirs(h + "/.pyenv/versions")
        if !pyenv.isEmpty {
            out.append(("pyenv", "pyenv", [ToolInstall(tool: "python", versions: pyenv, defaults: firstTokens(read(h + "/.pyenv/version")))]))
        }
        let rbenv = subdirs(h + "/.rbenv/versions")
        if !rbenv.isEmpty {
            out.append(("rbenv", "rbenv", [ToolInstall(tool: "ruby", versions: rbenv, defaults: firstTokens(read(h + "/.rbenv/version")))]))
        }
        // asdf and mise: several tools each, current versions listed in ~/.tool-versions or the mise config.
        let asdfTools = subdirs(h + "/.asdf/installs")
        if !asdfTools.isEmpty {
            let current = read(h + "/.tool-versions") ?? ""
            let installs = asdfTools.map { t in
                ToolInstall(tool: t.name, versions: subdirs(t.path), defaults: Self.toolVersionsTokens(current, tool: t.name))
            }
            out.append(("asdf", "asdf", installs))
        }
        let miseTools = subdirs(h + "/.local/share/mise/installs")
        if !miseTools.isEmpty {
            let config = [h + "/.config/mise/config.toml", h + "/.mise.toml", h + "/.tool-versions"].compactMap(read).joined(separator: "\n")
            let installs = miseTools.map { t in
                ToolInstall(tool: t.name, versions: subdirs(t.path), defaults: Self.quotedOrBareTokens(config, tool: t.name))
            }
            out.append(("mise", "mise", installs))
        }
        let sdkTools = subdirs(h + "/.sdkman/candidates")
        if !sdkTools.isEmpty {
            let installs = sdkTools.map { t -> ToolInstall in
                var d = Set<String>()
                if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: t.path + "/current") {
                    d.insert((dest as NSString).lastPathComponent)
                }
                return ToolInstall(tool: t.name, versions: subdirs(t.path).filter { $0.name != "current" }, defaults: d)
            }
            out.append(("sdkman", "SDKMAN", installs))
        }
        // rustup: toolchain folders are named like stable-aarch64-apple-darwin; settings name the default and overrides.
        let rust = subdirs(h + "/.rustup/toolchains")
        if !rust.isEmpty {
            let settings = read(h + "/.rustup/settings.toml") ?? ""
            var d = Set<String>()
            for line in settings.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                // `default_toolchain = "stable-…"` and the `"/path/to/project" = "toolchain"` override table.
                if parts[0] == "default_toolchain" || parts[0].hasPrefix("\"/") { d.insert(ToolVersions.normalize(parts[1])) }
            }
            out.append(("rustup", "rustup", [ToolInstall(tool: "rust", versions: rust, defaults: d)]))
        }
        return out
    }

    static func toolVersionsTokens(_ text: String, tool: String) -> Set<String> {
        var out = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if words.first == tool { out.formUnion(words.dropFirst().filter { !$0.hasPrefix("#") }) }
        }
        return out
    }

    /// mise config: `node = "20"`, `python = ["3.11", "3.12"]`, or tool-versions lines.
    static func quotedOrBareTokens(_ text: String, tool: String) -> Set<String> {
        var out = toolVersionsTokens(text, tool: tool)
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) == tool else { continue }
            for piece in parts[1].split(whereSeparator: { "[], ".contains($0) }) { out.insert(String(piece)) }
        }
        return out
    }

    /// Versions named by version files inside the projects: .nvmrc, .python-version, rust-toolchain and friends.
    func projectPins(_ projects: [DevProject]) -> Set<String> {
        var pins = Set<String>()
        let singleLine = [".nvmrc", ".node-version", ".python-version", ".ruby-version", ".java-version", "rust-toolchain"]
        for p in projects {
            for f in singleLine { pins.formUnion(firstTokens(read(p.path + "/" + f))) }
            if let tv = read(p.path + "/.tool-versions") {
                for line in tv.split(whereSeparator: \.isNewline) {
                    pins.formUnion(line.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().map(String.init).filter { !$0.hasPrefix("#") })
                }
            }
            if let rt = read(p.path + "/rust-toolchain.toml") {
                for line in rt.split(whereSeparator: \.isNewline) where line.contains("channel") {
                    if let v = line.split(separator: "=", maxSplits: 1).last { pins.insert(ToolVersions.normalize(String(v))) }
                }
            }
            if let sk = read(p.path + "/.sdkmanrc") {
                for line in sk.split(whereSeparator: \.isNewline) {
                    if let v = line.split(separator: "=", maxSplits: 1).last, line.contains("=") { pins.insert(ToolVersions.normalize(String(v))) }
                }
            }
            for f in ["mise.toml", ".mise.toml"] {
                if let m = read(p.path + "/" + f) {
                    for line in m.split(whereSeparator: \.isNewline) where line.contains("=") && !line.hasPrefix("[") {
                        if let v = line.split(separator: "=", maxSplits: 1).last {
                            for piece in v.split(whereSeparator: { "[], ".contains($0) }) { pins.insert(ToolVersions.normalize(String(piece))) }
                        }
                    }
                }
            }
        }
        return pins
    }

    func versionManagerSuggestions(projects: [DevProject]) -> [Suggestion] {
        let pins = projectPins(projects)
        var out: [Suggestion] = []
        for (managerID, name, installs) in installedToolchains() {
            var items: [SuggestionItem] = []
            var keptNames: [String] = []
            for install in installs where install.versions.count > 1 {
                let names = install.versions.map(\.name)
                let keep = ToolVersions.kept(versions: names, tokens: install.defaults.union(pins))
                for v in install.versions {
                    if keep.contains(v.name) { keptNames.append("\(install.tool) \(v.name)"); continue }
                    items.append(SuggestionItem(path: v.path, bytes: walker.size(of: v.path)))
                }
            }
            let total = items.reduce(Int64(0)) { $0 + $1.bytes }
            guard total >= thresholds.minSuggestionBytes else { continue }
            items.sort { $0.bytes > $1.bytes }
            let keepNote = keptNames.isEmpty ? "" : " Kept: your default and any version a project pins."
            out.append(Suggestion(
                id: "toolchain-" + managerID, title: "Old versions in \(name) (\(items.count))",
                detail: "Installed versions that aren't your default and that no project under your code folders pins.\(keepNote) Moves them to the Trash; reinstall one with \(name) if you need it back.",
                command: "rm -rf " + items.map { Shell.quote($0.path) }.joined(separator: " "),
                bytes: total, risk: .review, category: .devtools, items: items, rebuild: .minutes))
        }
        return out
    }

    // MARK: Xcode

    static func currentXcodeSelectPath(home: URL, cancel: CancelToken? = nil) -> String? {
        guard let r = Shell.run(["/usr/bin/xcode-select", "-p"], home: home, timeout: 5, cancel: cancel), r.status == 0 else { return nil }
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? nil : p
    }

    /// Xcode apps other than the one `xcode-select` points at. With no way to tell, the newest stays.
    func oldXcodeVersions(selectPath: String?) -> Suggestion? {
        var apps: [(url: URL, version: String)] = []
        for dir in env.applicationDirs {
            for app in appBundles(in: dir) where app.deletingPathExtension().lastPathComponent.hasPrefix("Xcode") {
                let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
                apps.append((app, (plist?["CFBundleShortVersionString"] as? String) ?? "0"))
            }
        }
        guard apps.count > 1 else { return nil }
        let selected = selectPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        var active = apps.first { app in
            let p = app.url.resolvingSymlinksInPath().path
            return selected.map { $0 == p || $0.hasPrefix(p + "/") } ?? false
        }
        if active == nil { active = apps.max { ToolVersions.compare($0.version, $1.version) < 0 } }
        let old = apps.filter { $0.url != active?.url }
        let items = old.map { SuggestionItem(path: $0.url.path, bytes: walker.size(of: $0.url.path)) }.sorted { $0.bytes > $1.bytes }
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        guard total >= thresholds.minSuggestionBytes else { return nil }
        let keep = active.map { $0.url.deletingPathExtension().lastPathComponent } ?? "the newest"
        return Suggestion(
            id: "xcode-versions", title: "Other Xcode versions (\(items.count))",
            detail: "Xcode apps besides \(keep), which is the one your command line tools use. Each is 10 GB or more. Moves them to the Trash; asks for a password if the app is root-owned.",
            command: Shell.finderTrashCommand(items.map(\.path)), bytes: total, risk: .review, category: .devtools,
            items: items, rebuild: .slow)
    }

    // MARK: Simulator runtimes

    /// Parses `xcrun simctl runtime list -j`: an object keyed by runtime id.
    static func parseSimRuntimes(_ json: String) -> [SimRuntime] {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return [] }
        var out: [SimRuntime] = []
        for (key, value) in obj {
            guard let d = value as? [String: Any], let version = d["version"] as? String else { continue }
            let platform = (d["platformIdentifier"] as? String) ?? (d["runtimeIdentifier"] as? String) ?? "unknown"
            let size = (d["sizeBytes"] as? NSNumber)?.int64Value ?? 0
            out.append(SimRuntime(id: (d["identifier"] as? String) ?? key, platform: platform, version: version,
                                  bytes: size, deletable: (d["deletable"] as? Bool) ?? false))
        }
        return out.sorted { ($0.platform, $0.version) < ($1.platform, $1.version) }
    }

    /// Every deletable runtime except the newest of each platform.
    static func oldRuntimes(_ runtimes: [SimRuntime]) -> [SimRuntime] {
        var newest: [String: String] = [:]
        for r in runtimes {
            if let cur = newest[r.platform], ToolVersions.compare(cur, r.version) >= 0 { continue }
            newest[r.platform] = r.version
        }
        return runtimes.filter { $0.deletable && ToolVersions.compare(newest[$0.platform] ?? "0", $0.version) > 0 }
    }

    func oldSimulatorRuntimes() -> Suggestion? {
        guard let r = Shell.run(["xcrun", "simctl", "runtime", "list", "-j"], home: env.home, timeout: 20, cancel: cancel),
              r.status == 0 else { return nil }
        let old = Self.oldRuntimes(Self.parseSimRuntimes(r.stdout))
        let total = old.reduce(Int64(0)) { $0 + $1.bytes }
        guard !old.isEmpty, total >= thresholds.minSuggestionBytes else { return nil }
        let names = old.map { "\($0.platform.split(separator: ".").last.map(String.init) ?? $0.platform) \($0.version)" }
        return Suggestion(
            id: "simulator-runtimes", title: "Old simulator runtimes (\(old.count))",
            detail: "Simulator runtimes older than the newest of their platform: \(names.joined(separator: ", ")). Download one again from Xcode's Components settings if a project needs it.",
            command: old.map { "xcrun simctl runtime delete \($0.id)" }.joined(separator: "; "),
            bytes: total, risk: .review, category: .devtools, rebuild: .slow)
    }
}
