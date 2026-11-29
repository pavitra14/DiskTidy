import Foundation

/// Minimal, argv-based process runner. Nothing here ever goes through a shell, so there is no
/// quoting to get wrong. A GUI app has a tiny PATH, so we add the usual developer locations.
public enum Shell {
    public static func searchPath(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
         home.appendingPathComponent(".cargo/bin").path,
         home.appendingPathComponent(".bun/bin").path,
         home.appendingPathComponent("go/bin").path,
         home.appendingPathComponent(".local/bin").path]
    }

    public static func which(_ tool: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        if tool.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: tool) ? tool : nil }
        for dir in searchPath(home: home) {
            let p = dir + "/" + tool
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public struct Result: Sendable { public var status: Int32; public var stdout: String }

    /// Runs `argv[0]` (resolved through `searchPath`) and captures stdout. Returns nil if the tool
    /// is missing or fails to launch. Output is read concurrently so a chatty tool can't deadlock.
    public static func run(_ argv: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Result? {
        guard let first = argv.first, let exe = which(first, home: home) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = Array(argv.dropFirst())
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath(home: home).joined(separator: ":")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, stdout: String(decoding: data, as: UTF8.self))
    }

    /// Single-quote a string for a shell command line.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// An `osascript` one-liner that asks Finder to move paths to the Trash.
    public static func finderTrashCommand(_ paths: [String]) -> String {
        func esc(_ p: String) -> String {
            "POSIX file \"" + p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let list = paths.map(esc).joined(separator: ", ")
        let script = "tell application \"Finder\" to delete " + (paths.count == 1 ? list : "{\(list)}")
        return "osascript -e " + quote(script)
    }
}
