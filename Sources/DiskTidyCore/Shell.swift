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

    public enum Outcome: Sendable {
        case notFound, launchFailed, timedOut, cancelled
        case finished(Result)
    }

    private final class Buffer: @unchecked Sendable {
        private var data = Data()
        private let lock = NSLock()
        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        func take() -> Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    /// Runs `argv[0]` (resolved through `searchPath`) and captures stdout.
    /// Returns nil if the tool is missing, fails to launch, or doesn't finish within `timeout`
    /// seconds (it is terminated, then killed). A hung Docker daemon must never hang a scan.
    public static func run(_ argv: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser,
                           timeout: TimeInterval = 20, cancel: CancelToken? = nil) -> Result? {
        if case .finished(let r) = runDetailed(argv, home: home, timeout: timeout, cancel: cancel) { return r }
        return nil
    }

    /// Like `run`, but says *why* there was no result.
    public static func runDetailed(_ argv: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                   timeout: TimeInterval = 20, cancel: CancelToken? = nil) -> Outcome {
        guard let first = argv.first, let exe = which(first, home: home) else { return .notFound }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = Array(argv.dropFirst())
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath(home: home).joined(separator: ":")
        // DiskTidy is local-only: keep the tools it calls from phoning home or updating themselves.
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ANALYTICS"] = "1"
        env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        env["NO_COLOR"] = "1"
        // git: never take index locks while only reading, never stop to ask for credentials.
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice

        let buffer = Buffer()
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { buffer.append(d) }
        }
        do { try p.run() } catch {
            out.fileHandleForReading.readabilityHandler = nil
            return .launchFailed
        }

        // Wait in short slices so a cancel (or the deadline) stops the tool within a moment.
        let deadline = Date().addingTimeInterval(timeout)
        var stopReason: Outcome?
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if cancel?.isCancelled == true { stopReason = .cancelled; break }
            if Date() >= deadline { stopReason = .timedOut; break }
        }
        if let stopReason {
            p.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL); _ = done.wait(timeout: .now() + 2) }
            out.fileHandleForReading.readabilityHandler = nil
            return stopReason
        }
        out.fileHandleForReading.readabilityHandler = nil
        if let rest = try? out.fileHandleForReading.readToEnd() { buffer.append(rest) }
        return .finished(Result(status: p.terminationStatus, stdout: String(decoding: buffer.take(), as: UTF8.self)))
    }

    /// Single-quote a string for a shell command line.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// An `osascript` one-liner that asks Finder to move paths to the Trash.
    public static func finderTrashCommand(_ paths: [String]) -> String {
        "osascript -e " + quote(finderTrashScript(paths))
    }
}
