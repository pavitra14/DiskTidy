import Foundation
@testable import DiskTidyCore

/// A throwaway home folder with a fake clock. Deleted when the value goes out of scope.
final class TempHome {
    let root: URL
    var env: Env
    var clock: Date

    init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("disktidy-tests-\(UUID().uuidString)", isDirectory: true)
        // Resolve symlinks (/var → /private/var) so paths compare equal to what the scanners return.
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        let home = root.appendingPathComponent("home")
        try! FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        clock = now
        let apps = root.appendingPathComponent("Applications")
        try! FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        var e = Env(home: home, applicationDirs: [apps], now: { now })
        e.now = { now }
        env = e
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var home: URL { env.home }
    var apps: URL { env.applicationDirs[0] }

    @discardableResult
    func write(_ rel: String, bytes: Int = 0, contents: Data? = nil, ageDays: Double? = nil, in base: URL? = nil) -> URL {
        let url = (base ?? home).appendingPathComponent(rel)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! (contents ?? Data(repeating: 0x41, count: bytes)).write(to: url)
        if let ageDays { age(url, days: ageDays) }
        return url
    }

    func mkdir(_ rel: String, ageDays: Double? = nil, in base: URL? = nil) -> URL {
        let url = (base ?? home).appendingPathComponent(rel, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let ageDays { age(url, days: ageDays) }
        return url
    }

    /// Sets a file's modification date to `days` before the fake "now".
    func age(_ url: URL, days: Double) {
        let d = env.now().addingTimeInterval(-days * 86_400)
        try! FileManager.default.setAttributes([.modificationDate: d, .creationDate: d], ofItemAtPath: url.path)
    }

    /// Creates `Name.app` with an Info.plist declaring `bundleID`, padded to `bytes`.
    @discardableResult
    func app(_ name: String, bundleID: String, bytes: Int = 0, ageDays: Double? = nil, in dir: URL? = nil) -> URL {
        let app = (dir ?? apps).appendingPathComponent("\(name).app", isDirectory: true)
        let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": name]
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try! FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        (plist as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
        if bytes > 0 { try! Data(repeating: 1, count: bytes).write(to: contents.appendingPathComponent("blob")) }
        if let ageDays { age(app, days: ageDays) }
        return app
    }
}

let MB = 1024 * 1024

func duKB(_ path: String) -> Int64 {
    let r = Shell.run(["/usr/bin/du", "-sk", path])!
    return Int64(r.stdout.split(whereSeparator: { $0 == "\t" || $0 == " " }).first!)!
}
