import Foundation

enum Risk: String {
    case safe = "Safe"          // regenerated automatically
    case review = "Review"      // fine, but check first
    case careful = "Careful"    // may delete data you want
}

struct Suggestion: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let command: String
    let bytes: Int64
    let risk: Risk
    /// Change in size since the previous scan, if we saw this item before.
    var growth: Int64? = nil

    /// Local "smart" ranking, no network involved. Big + safe + growing floats to the top.
    var score: Double {
        let weight: Double
        switch risk { case .safe: weight = 1.0; case .review: weight = 0.5; case .careful: weight = 0.2 }
        let growing = (growth ?? 0) > 50 * 1024 * 1024 ? 1.3 : 1.0
        return Double(bytes) * weight * growing
    }
}

struct HistoryPoint: Codable, Hashable, Identifiable {
    var date: Date
    var free: Int64
    var total: Int64
    var id: Date { date }
}

struct FolderUsage: Identifiable, Hashable {
    let path: String
    let bytes: Int64
    var id: String { path }
}

/// A known disk-hog location and the command that clears it.
struct Rule {
    let id: String
    let title: String
    let detail: String
    /// Paths relative to the home directory (sizes are summed).
    let paths: [String]
    let command: String
    let risk: Risk
}

enum Rules {
    /// Anything smaller than this is not worth suggesting.
    static let minimumBytes: Int64 = 100 * 1024 * 1024

    static let all: [Rule] = [
        Rule(id: "caches", title: "User caches",
             detail: "App caches in ~/Library/Caches, not counting Homebrew, pip etc. listed separately. Apps rebuild them as needed.",
             paths: ["Library/Caches"],
             command: "rm -rf ~/Library/Caches/*", risk: .safe),
        Rule(id: "logs", title: "User logs",
             detail: "Old log files in ~/Library/Logs.",
             paths: ["Library/Logs"],
             command: "rm -rf ~/Library/Logs/*", risk: .safe),
        Rule(id: "trash", title: "Trash",
             detail: "Files you already deleted but haven't emptied.",
             paths: [".Trash"],
             command: "osascript -e 'tell application \"Finder\" to empty trash'", risk: .review),
        Rule(id: "xcode-derived", title: "Xcode DerivedData",
             detail: "Build products and indexes. Xcode regenerates them.",
             paths: ["Library/Developer/Xcode/DerivedData"],
             command: "rm -rf ~/Library/Developer/Xcode/DerivedData/*", risk: .safe),
        Rule(id: "xcode-devsupport", title: "Xcode iOS DeviceSupport",
             detail: "Debug symbols for devices you've plugged in. Re-created on next connect.",
             paths: ["Library/Developer/Xcode/iOS DeviceSupport"],
             command: "rm -rf ~/Library/Developer/Xcode/iOS\\ DeviceSupport/*", risk: .safe),
        Rule(id: "simulators", title: "Unavailable iOS simulators",
             detail: "Simulator runtimes left over from old Xcode versions.",
             paths: ["Library/Developer/CoreSimulator"],
             command: "xcrun simctl delete unavailable", risk: .safe),
        Rule(id: "homebrew", title: "Homebrew downloads and old versions",
             detail: "Cached bottles and outdated formula versions.",
             paths: ["Library/Caches/Homebrew"],
             command: "brew cleanup --prune=all", risk: .safe),
        Rule(id: "npm", title: "npm cache",
             detail: "Downloaded packages in ~/.npm.",
             paths: [".npm/_cacache"],
             command: "npm cache clean --force", risk: .safe),
        Rule(id: "yarn", title: "Yarn cache",
             detail: "Downloaded packages.",
             paths: ["Library/Caches/Yarn", ".yarn/berry/cache"],
             command: "yarn cache clean", risk: .safe),
        Rule(id: "pnpm", title: "pnpm store (unreferenced packages)",
             detail: "Prunes packages no project uses anymore.",
             paths: ["Library/pnpm/store"],
             command: "pnpm store prune", risk: .safe),
        Rule(id: "pip", title: "pip cache",
             detail: "Downloaded wheels and source archives.",
             paths: ["Library/Caches/pip"],
             command: "pip cache purge", risk: .safe),
        Rule(id: "gradle", title: "Gradle caches",
             detail: "Downloaded dependencies. Re-downloaded on the next build.",
             paths: [".gradle/caches"],
             command: "rm -rf ~/.gradle/caches", risk: .safe),
        Rule(id: "cocoapods", title: "CocoaPods cache",
             detail: "Downloaded pod sources.",
             paths: ["Library/Caches/CocoaPods"],
             command: "pod cache clean --all", risk: .safe),
        Rule(id: "cargo", title: "Cargo registry cache",
             detail: "Downloaded crate archives and sources.",
             paths: [".cargo/registry/cache", ".cargo/registry/src"],
             command: "rm -rf ~/.cargo/registry/cache ~/.cargo/registry/src", risk: .safe),
        Rule(id: "docker", title: "Docker images, containers and volumes",
             detail: "Removes ALL unused images and volumes. Volumes may hold database data.",
             paths: ["Library/Containers/com.docker.docker/Data"],
             command: "docker system prune -a --volumes", risk: .careful),
        Rule(id: "ios-backups", title: "iPhone/iPad backups",
             detail: "Old device backups. Open the folder and delete ones you no longer need.",
             paths: ["Library/Application Support/MobileSync/Backup"],
             command: "open ~/Library/Application\\ Support/MobileSync/Backup", risk: .careful),
    ]
}
