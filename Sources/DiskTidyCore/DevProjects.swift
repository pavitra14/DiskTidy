import Foundation

/// Build output or dependencies inside a project that a build tool will regenerate.
public struct ProjectArtifact: Hashable, Sendable, Identifiable, Codable {
    public var path: String
    public var kind: String
    public var bytes: Int64
    public var rebuild: Rebuild
    public var risk: Risk
    public var hint: String
    public var id: String { path }

    public init(path: String, kind: String, bytes: Int64, rebuild: Rebuild, risk: Risk, hint: String) {
        self.path = path; self.kind = kind; self.bytes = bytes; self.rebuild = rebuild; self.risk = risk; self.hint = hint
    }
}

/// A folder under one of the project roots: a git repository, or a folder that holds build artifacts.
public struct DevProject: Hashable, Sendable, Identifiable, Codable {
    public var path: String
    public var name: String
    public var lastActivity: Date?
    public var isRepo: Bool
    public var artifacts: [ProjectArtifact]
    /// The whole folder, artifacts and `.git` included.
    public var totalBytes: Int64
    public var gitBytes: Int64
    /// Problems found in the project's `.disktidy.json`, shown rather than silently ignored.
    public var configNotes: [String] = []
    public var id: String { path }

    public init(path: String, name: String, lastActivity: Date?, isRepo: Bool, artifacts: [ProjectArtifact],
                totalBytes: Int64, gitBytes: Int64, configNotes: [String] = []) {
        self.path = path; self.name = name; self.lastActivity = lastActivity; self.isRepo = isRepo
        self.artifacts = artifacts; self.totalBytes = totalBytes; self.gitBytes = gitBytes; self.configNotes = configNotes
    }

    public var artifactBytes: Int64 { artifacts.reduce(0) { $0 + $1.bytes } }
    /// What's left once regenerable output and history are taken out.
    public var sourceBytes: Int64 { max(0, totalBytes - artifactBytes - gitBytes) }
}

/// What counts as regenerable output. A generic folder name (`build`, `bin`, `vendor`) only counts when
/// its sibling files prove which tool produced it: those names are often committed source.
struct ArtifactKind: Sendable {
    var dirs: [String]
    var label: String
    var hint: String
    var rebuild: Rebuild
    var risk: Risk = .safe
    var requires: @Sendable (_ dir: URL, _ siblings: Siblings) -> Bool
}

struct Siblings: Sendable {
    let names: Set<String>
    func has(_ candidates: String...) -> Bool { candidates.contains { names.contains($0) } }
    func hasExtension(_ exts: String...) -> Bool { names.contains { exts.contains(($0 as NSString).pathExtension) } }
}

enum ArtifactKinds {
    static let webCaches = [".next", ".nuxt", ".turbo", ".parcel-cache", ".svelte-kit", ".angular", ".docusaurus"]

    static let all: [ArtifactKind] = {
        var k: [ArtifactKind] = [
            ArtifactKind(dirs: ["node_modules"], label: "node_modules", hint: "Reinstall with npm, yarn or pnpm install.",
                         rebuild: .minutes) { _, _ in true },
            ArtifactKind(dirs: [".venv", "venv"], label: "Python venv", hint: "Recreate with python -m venv and pip install.",
                         rebuild: .minutes, risk: .review) { dir, _ in
                FileManager.default.fileExists(atPath: dir.appendingPathComponent("pyvenv.cfg").path)
            },
            ArtifactKind(dirs: [".tox", ".nox"], label: "Python test environments", hint: "Recreated by tox or nox.",
                         rebuild: .minutes) { _, s in s.has("tox.ini", "noxfile.py", "pyproject.toml", "setup.cfg") },
            ArtifactKind(dirs: ["target"], label: "Rust target", hint: "Rebuilt by cargo build.",
                         rebuild: .slow) { _, s in s.has("Cargo.toml") },
            ArtifactKind(dirs: ["target"], label: "Maven target", hint: "Rebuilt by mvn package.",
                         rebuild: .minutes) { _, s in s.has("pom.xml") },
            ArtifactKind(dirs: [".build"], label: "Swift .build", hint: "Rebuilt by swift build.",
                         rebuild: .minutes) { _, s in s.has("Package.swift") },
            ArtifactKind(dirs: ["build"], label: "Gradle build", hint: "Rebuilt by gradle build.",
                         rebuild: .minutes) { _, s in s.has("build.gradle", "build.gradle.kts") },
            ArtifactKind(dirs: ["build"], label: "Flutter build", hint: "Rebuilt by flutter build.",
                         rebuild: .minutes) { _, s in s.has("pubspec.yaml") },
            ArtifactKind(dirs: ["build"], label: "CMake build", hint: "Rebuilt by cmake --build.",
                         rebuild: .minutes) { _, s in s.has("CMakeLists.txt") },
            ArtifactKind(dirs: [".gradle"], label: "Gradle project cache", hint: "Recreated by the next Gradle run.",
                         rebuild: .minutes) { _, s in s.has("build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts") },
            ArtifactKind(dirs: [".dart_tool"], label: "Dart tool cache", hint: "Recreated by flutter pub get.",
                         rebuild: .fast) { _, s in s.has("pubspec.yaml") },
            ArtifactKind(dirs: ["Pods"], label: "CocoaPods Pods", hint: "Reinstall with pod install.",
                         rebuild: .minutes) { _, s in s.has("Podfile") },
            ArtifactKind(dirs: [".terraform"], label: "Terraform providers", hint: "Reinstall with terraform init.",
                         rebuild: .minutes) { _, s in s.hasExtension("tf") },
            ArtifactKind(dirs: ["vendor"], label: "Composer vendor", hint: "Reinstall with composer install.",
                         rebuild: .minutes) { _, s in s.has("composer.json") && !s.has("go.mod") },
            ArtifactKind(dirs: ["_build", "deps"], label: "Elixir build", hint: "Rebuilt by mix deps.get and mix compile.",
                         rebuild: .minutes) { _, s in s.has("mix.exs") },
            ArtifactKind(dirs: ["obj"], label: ".NET obj", hint: "Rebuilt by dotnet build.",
                         rebuild: .minutes) { _, s in s.hasExtension("csproj", "fsproj", "vbproj", "sln") },
            ArtifactKind(dirs: ["bin"], label: ".NET bin", hint: "Rebuilt by dotnet build.",
                         rebuild: .minutes, risk: .review) { _, s in s.hasExtension("csproj", "fsproj", "vbproj") },
            ArtifactKind(dirs: [".zig-cache", "zig-cache"], label: "Zig cache", hint: "Rebuilt by zig build.",
                         rebuild: .minutes) { _, s in s.has("build.zig") },
        ]
        for d in webCaches {
            k.append(ArtifactKind(dirs: [d], label: "\(d) build cache", hint: "Rebuilt by your dev or build command.",
                                  rebuild: .fast) { _, s in s.has("package.json") })
        }
        return k
    }()

    static let byDir: [String: [ArtifactKind]] = {
        var m: [String: [ArtifactKind]] = [:]
        for kind in all { for d in kind.dirs { m[d, default: []].append(kind) } }
        return m
    }()
}

extension CleanupScanner {
    /// Folders never worth descending into while looking for projects. Artifact kinds are matched first,
    /// so a matching `Pods` or `.gradle` is still found.
    private static let skipNames: Set<String> = [".git", "Library", ".Trash", "Pods", ".cache", ".npm", ".cargo", ".gradle"]

    /// Finds git repositories and regenerable build output under the project roots, measures them, and
    /// groups the output by repository (or by its own folder when there is no repository).
    public func discoverProjects() -> [DevProject] {
        let fm = FileManager.default
        var hits: [(url: URL, kind: ArtifactKind)] = []
        var repos = Set<String>()
        var siblingCache: [String: Siblings] = [:]

        func siblings(of parent: URL) -> Siblings {
            if let s = siblingCache[parent.path] { return s }
            let s = Siblings(names: Set((try? fm.contentsOfDirectory(atPath: parent.path)) ?? []))
            siblingCache[parent.path] = s
            return s
        }

        for r in thresholds.projectRoots {
            if cancel?.isCancelled == true { return [] }
            let root = env.home.appendingPathComponent(r)
            guard fm.fileExists(atPath: root.path),
                  let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants])
            else { continue }
            for case let url as URL in en {
                if en.level > 6 { en.skipDescendants(); continue }
                let name = url.lastPathComponent
                if name == ".git" {
                    repos.insert(url.deletingLastPathComponent().path)
                    en.skipDescendants()
                    continue
                }
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let parent = url.deletingLastPathComponent()
                if let candidates = ArtifactKinds.byDir[name] {
                    let sib = siblings(of: parent)
                    if let kind = candidates.first(where: { $0.requires(url, sib) }) {
                        hits.append((url, kind))
                        en.skipDescendants()
                        continue
                    }
                }
                if Self.skipNames.contains(name) { en.skipDescendants() }
            }
        }
        if cancel?.isCancelled == true { return [] }

        // Group each artifact under its nearest enclosing repository, else its own parent folder.
        func projectRoot(for url: URL) -> String {
            var dir = url.deletingLastPathComponent()
            while dir.path.count > env.home.path.count {
                if repos.contains(dir.path) { return dir.path }
                dir.deleteLastPathComponent()
            }
            return url.deletingLastPathComponent().path
        }
        var grouped: [String: [(url: URL, kind: ArtifactKind)]] = [:]
        for h in hits { grouped[projectRoot(for: h.url), default: []].append(h) }
        for repo in repos where grouped[repo] == nil { grouped[repo] = [] }

        let walker = self.walker
        let roots = grouped.keys.sorted()
        let groupedFinal = grouped, reposFinal = repos
        let built: [DevProject] = parallelMap(roots) { (root: String) -> DevProject in
            let mine = groupedFinal[root] ?? []
            var artifacts = mine.map { h in
                ProjectArtifact(path: h.url.path, kind: h.kind.label, bytes: walker.size(of: h.url.path),
                                rebuild: h.kind.rebuild, risk: h.kind.risk, hint: h.kind.hint)
            }
            // Folders the project declares itself. Always "Review": the file came from the repository, not from us.
            let config = ProjectConfig.load(projectRoot: root)
            for d in config.declared {
                let overlaps = artifacts.contains { $0.path == d.path || $0.path.hasPrefix(d.path + "/") || d.path.hasPrefix($0.path + "/") }
                if overlaps { continue }
                artifacts.append(ProjectArtifact(path: d.path, kind: d.label, bytes: walker.size(of: d.path),
                                                 rebuild: d.rebuild, risk: .review, hint: d.hint + " (declared in .disktidy.json)"))
            }
            artifacts.sort { $0.bytes > $1.bytes }
            let isRepo = reposFinal.contains(root)
            let git = isRepo ? walker.size(of: root + "/.git") : 0
            let total = walker.size(of: root)
            return DevProject(path: root, name: (root as NSString).lastPathComponent, lastActivity: nil, isRepo: isRepo,
                              artifacts: artifacts, totalBytes: total, gitBytes: git, configNotes: config.problems)
        }
        return built.map { p -> DevProject in
            var p = p
            p.lastActivity = lastActivity(of: URL(fileURLWithPath: p.path), excluding: Set(p.artifacts.map(\.path)))
            return p
        }.sorted { ($0.artifactBytes, $0.totalBytes) > ($1.artifactBytes, $1.totalBytes) }
    }

    /// One suggestion per idle project, listing every artifact in it so they can be trashed together
    /// (and undone together).
    func staleProjects(limit: Int = 20) -> [Suggestion] {
        projectSuggestions(from: discoverProjects(), limit: limit)
    }

    public func projectSuggestions(from projects: [DevProject], limit: Int = 20) -> [Suggestion] {
        let cutoff = env.now().addingTimeInterval(-Double(thresholds.projectStaleDays) * 86_400)
        var out: [Suggestion] = []
        for p in projects {
            guard let active = p.lastActivity, active < cutoff else { continue }
            let worthwhile = p.artifacts.filter { $0.bytes >= thresholds.projectMinBytes }
            guard !worthwhile.isEmpty else { continue }
            let items = worthwhile.map { SuggestionItem(path: $0.path, bytes: $0.bytes, hint: "\($0.kind): \($0.hint)") }
            let idle = Int(env.now().timeIntervalSince(active) / 86_400)
            let kinds = Array(Set(worthwhile.map(\.kind))).sorted()
            let title = worthwhile.count == 1 ? "\(worthwhile[0].kind) in \(p.name)" : "Build output in \(p.name) (\(worthwhile.count))"
            let rest = worthwhile.count == 1 ? worthwhile[0].hint
                : "Contains \(kinds.joined(separator: ", ")). Your usual install and build commands bring it back."
            let risk: Risk = worthwhile.contains { $0.risk != .safe } ? .review : .safe
            let rebuild: Rebuild = worthwhile.contains { $0.rebuild == .slow } ? .slow
                : (worthwhile.contains { $0.rebuild == .minutes } ? .minutes : .fast)
            out.append(Suggestion(
                id: "proj-" + p.path, title: title,
                detail: "Project untouched for \(idle) days (\(env.abbreviate(p.path))). \(rest)",
                command: "rm -rf " + worthwhile.map { Shell.quote($0.path) }.joined(separator: " "),
                bytes: items.reduce(0) { $0 + $1.bytes }, risk: risk, category: .projects, items: items,
                rebuild: rebuild))
        }
        return out.sorted { $0.bytes > $1.bytes }.prefix(limit).map { $0 }
    }

    /// Most recent sign of life: git, manifests and lockfiles, anything edited at the top of the project or in its
    /// usual source folders, or the folder itself. Artifacts don't count: building touches them.
    func lastActivity(of project: URL, excluding artifacts: Set<String> = []) -> Date? {
        let markers = [".git/index", ".git/HEAD", ".git/logs/HEAD", "package.json", "package-lock.json", "yarn.lock",
                       "pnpm-lock.yaml", "bun.lockb", "Cargo.toml", "Cargo.lock", "Package.swift", "Package.resolved",
                       "pyproject.toml", "requirements.txt", "uv.lock", "Pipfile", "Podfile", "Podfile.lock",
                       "build.gradle", "build.gradle.kts", "settings.gradle", "pom.xml", "go.mod", "go.sum",
                       "pubspec.yaml", "pubspec.lock", "composer.json", "composer.lock", "mix.exs", "mix.lock",
                       "main.tf", "Gemfile", "Gemfile.lock", "CMakeLists.txt", "tox.ini"]
        func mtime(_ u: URL) -> Date? { try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let fm = FileManager.default
        var best = mtime(project)
        func consider(_ d: Date?) { if let d, d > (best ?? .distantPast) { best = d } }
        for m in markers { consider(mtime(project.appendingPathComponent(m))) }

        // Uncommitted edits show up on the files themselves, not in git: look at the top level and one
        // level into the usual source folders.
        let sourceDirs: Set<String> = ["src", "Sources", "app", "lib", "Tests", "tests", "test"]
        for name in (try? fm.contentsOfDirectory(atPath: project.path)) ?? [] where name != ".git" {
            let child = project.appendingPathComponent(name)
            if artifacts.contains(child.path) { continue }
            consider(mtime(child))
            if sourceDirs.contains(name) {
                for inner in (try? fm.contentsOfDirectory(atPath: child.path)) ?? [] {
                    consider(mtime(child.appendingPathComponent(inner)))
                }
            }
        }
        return best
    }
}
