import Foundation
import Testing
@testable import DiskTidyCore

@Suite struct CancellationTests {
    func bigTree(_ t: TempHome, files: Int = 3000) -> URL {
        let root = t.mkdir("big")
        for d in 0..<30 {
            for f in 0..<(files / 30) { t.write("d\(d)/f\(f).txt", bytes: 10, in: root) }
        }
        return root
    }

    @Test func tokenIsOneWay() {
        let token = CancelToken()
        #expect(!token.isCancelled)
        token.cancel()
        #expect(token.isCancelled)
        token.cancel()
        #expect(token.isCancelled)
    }

    @Test func aWalkThatIsAlreadyCancelledDoesNothing() {
        let t = TempHome()
        let root = bigTree(t)
        let token = CancelToken(); token.cancel()
        let r = FTSWalker(cancel: token).scan(root: root, options: WalkOptions(), progress: nil)
        #expect(r.cancelled)
        #expect(r.fileCount == 0 && r.dirs.isEmpty, "a cancelled walk reports nothing, not partial numbers")
    }

    @Test func cancellingMidWalkStopsEarlyOrFinishesButIsNeverHalfReportedAsComplete() {
        let t = TempHome()
        let root = bigTree(t, files: 6000)
        let token = CancelToken()
        let walker = FTSWalker(cancel: token)
        DispatchQueue.global().async { token.cancel() }
        let r = walker.scan(root: root, options: WalkOptions(), progress: nil)
        // Either the walk beat the cancel (complete) or it was cancelled (flagged). Never partial and unflagged.
        if r.cancelled { #expect(r.fileCount < 6000) } else { #expect(r.fileCount == 6000) }
    }

    @Test func aCancelledExplorerScanIsNeverSaved() throws {
        let t = TempHome()
        bigTree(t)
        let idx = try Index(url: nil)
        let token = CancelToken(); token.cancel()
        let (r, id) = ExplorerScanner(env: t.env, walker: FTSWalker(cancel: token), fullDiskAccess: true).scan(.home, index: idx)
        #expect(r.cancelled)
        #expect(id == nil)
        #expect(idx.scans().isEmpty, "nothing partial may reach the index")
    }

    @Test func aCancelledCleanupScanReturnsNothing() {
        let t = TempHome()
        t.write("cache/a.bin", bytes: 4 * MB)
        let rule = Rule(id: "c", title: "c", detail: "d", category: .system, risk: .safe, paths: ["~/cache"], command: "x", minBytes: 1)
        let token = CancelToken(); token.cancel()
        var scanner = CleanupScanner(env: t.env, rules: [rule], walker: FTSWalker(cancel: token), fullDiskAccess: true)
        scanner.cancel = token
        let report = scanner.scan()
        #expect(report.cancelled)
        #expect(report.suggestions.isEmpty)
    }

    @Test func anUncancelledScanIsUnaffected() {
        let t = TempHome()
        t.write("cache/a.bin", bytes: 4 * MB)
        let rule = Rule(id: "c", title: "c", detail: "d", category: .system, risk: .safe, paths: ["~/cache"], command: "x", minBytes: 1)
        let token = CancelToken()
        var scanner = CleanupScanner(env: t.env, rules: [rule], walker: FTSWalker(cancel: token), fullDiskAccess: true)
        scanner.cancel = token
        let report = scanner.scan()
        #expect(!report.cancelled)
        #expect(report.suggestions.map(\.id) == ["c"])
    }

    @Test func aCancelledDuplicateSearchReturnsNoGroups() {
        let t = TempHome()
        let data = Data(repeating: 9, count: 2 * MB)
        t.write("a.bin", contents: data); t.write("b.bin", contents: data)
        #expect(DuplicateFinder(minSize: Int64(MB)).find(roots: [t.home]).count == 1)
        let token = CancelToken(); token.cancel()
        #expect(DuplicateFinder(minSize: Int64(MB)).find(roots: [t.home], cancel: token).isEmpty)
    }
}

@Suite struct KeyboardNavigationTests {
    let ids = ["a", "b", "c"]

    @Test func downFromNothingStartsAtTheTopAndUpAtTheBottom() {
        #expect(ListNavigation.move(from: nil, in: ids, by: 1) == "a")
        #expect(ListNavigation.move(from: nil, in: ids, by: -1) == "c")
    }

    @Test func movesOneStepAndClampsAtTheEnds() {
        #expect(ListNavigation.move(from: "a", in: ids, by: 1) == "b")
        #expect(ListNavigation.move(from: "b", in: ids, by: 1) == "c")
        #expect(ListNavigation.move(from: "c", in: ids, by: 1) == "c")
        #expect(ListNavigation.move(from: "a", in: ids, by: -1) == "a")
    }

    @Test func aRowThatVanishedRestartsFromTheEdge() {
        #expect(ListNavigation.move(from: "gone", in: ids, by: 1) == "a")
        #expect(ListNavigation.move(from: "gone", in: ids, by: -1) == "c")
    }

    @Test func emptyListsHaveNowhereToGo() {
        #expect(ListNavigation.move(from: nil, in: [], by: 1) == nil)
        #expect(ListNavigation.move(from: "a", in: [], by: -1) == nil)
    }
}

@Suite struct StorageBarFocusTests {
    @Test func onlyRowsThatAreSlicesFocusTheBar() {
        let slices = ["gradle", "xcode"]
        #expect(BarFocus.isFocusing("gradle", among: slices))
        #expect(!BarFocus.isFocusing("ollama", among: slices), "hovering a Review/Careful row must not dim the bar")
        #expect(!BarFocus.isFocusing(nil, among: slices))
        #expect(!BarFocus.isFocusing("gradle", among: []), "a stale id after a trash must not dim anything")
    }
}

@Suite struct NotificationPolicyTests {
    let gb = Int64(1 << 30)

    @Test func staysQuietForSmallAmountsOnAHealthyDisk() {
        let d = NotificationPolicy.decide(enabled: true, totalFound: gb, free: 300 * gb, total: 500 * gb, hasSuggestions: true)
        #expect(!d.notify && !d.lowDisk)
    }

    @Test func speaksUpForALotToClearOrAFullDisk() {
        #expect(NotificationPolicy.decide(enabled: true, totalFound: 3 * gb, free: 300 * gb, total: 500 * gb, hasSuggestions: true).notify)
        let low = NotificationPolicy.decide(enabled: true, totalFound: gb, free: 40 * gb, total: 500 * gb, hasSuggestions: true)
        #expect(low.notify && low.lowDisk)
    }

    @Test func neverSpeaksWhenSwitchedOffOrThereIsNothing() {
        #expect(!NotificationPolicy.decide(enabled: false, totalFound: 9 * gb, free: 1, total: 500 * gb, hasSuggestions: true).notify)
        #expect(!NotificationPolicy.decide(enabled: true, totalFound: 0, free: 1, total: 500 * gb, hasSuggestions: false).notify)
    }
}

@Suite struct AppleScriptTests {
    /// Compiles the script without running it, so no permission prompt and no side effects.
    func compiles(_ source: String) -> Bool {
        var error: NSDictionary?
        return NSAppleScript(source: source)?.compileAndReturnError(&error) ?? false
    }

    static let nasty = [
        "echo hello",
        "rm -rf ~/Library/Caches/*",
        "osascript -e 'tell application \"Finder\" to empty trash'",
        "echo \"quoted\" && echo 'single' && echo back\\slash",
        "open ~/Library/Application\\ Support/MobileSync/Backup",
        "for d in $(tmutil listlocalsnapshots /); do sudo tmutil deletelocalsnapshots \"$d\"; done",
        "echo 日本語 émoji 🎉",
    ]

    @Test func terminalScriptCompilesForAwkwardCommands() {
        for c in Self.nasty { #expect(compiles(Shell.terminalScript(running: c)), "did not compile: \(c)") }
    }

    @Test func finderTrashScriptCompilesForAwkwardPaths() {
        let paths = ["/Users/me/it's a \"test\".txt", "/Users/me/back\\slash", "/Users/me/日本語 émoji 🎉/file", "/Applications/Some App.app"]
        for p in paths { #expect(compiles(Shell.finderTrashScript([p])), "did not compile: \(p)") }
        #expect(compiles(Shell.finderTrashScript(paths)), "the multi-item form must compile too")
    }

    @Test func theCopyableFinderCommandCarriesTheSameScript() {
        let cmd = Shell.finderTrashCommand(["/Users/me/a b.txt"])
        #expect(cmd.hasPrefix("osascript -e '"))
        #expect(cmd.contains("POSIX file"))
    }

    @Test func escapingStopsAQuoteFromBreakingOutOfTheLiteral() {
        let script = Shell.terminalScript(running: "x\" & (do shell script \"echo pwned\") & \"")
        #expect(compiles(script))
        #expect(script.contains("\\\"echo pwned\\\""), "the injected quotes must stay escaped inside one string literal")
    }
}


@Suite struct CancellableToolTests {
    @Test func cancelStopsASlowToolWithinAMoment() {
        let token = CancelToken()
        // A dedicated thread, not the shared GCD queue: tests run in parallel, and on a small CI runner other
        // suites can hold every global-queue thread, which would delay the cancel and make this measure the
        // scheduler instead of the cancellation.
        Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.3); token.cancel() }
        let start = Date()
        let outcome = Shell.runDetailed(["/bin/sleep", "10"], timeout: 20, cancel: token)
        if case .cancelled = outcome {} else { Issue.record("expected cancelled, got \(outcome)") }
        #expect(Date().timeIntervalSince(start) < 3, "Cancel must not wait for the tool (or its 20 s deadline)")
    }

    @Test func aToolThatFinishesBeforeTheCancelIsUnaffected() {
        let token = CancelToken()
        if case .finished(let r) = Shell.runDetailed(["/bin/echo", "ok"], cancel: token) { #expect(r.stdout == "ok\n") }
        else { Issue.record("expected finished") }
    }

    @Test func aTokenCancelledBeforehandStopsAtOnce() {
        let token = CancelToken(); token.cancel()
        let start = Date()
        if case .cancelled = Shell.runDetailed(["/bin/sleep", "10"], cancel: token) {} else { Issue.record("expected cancelled") }
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func probesStopWhenCancelled() {
        // A missing tool returns nil at once; the point is that passing a cancelled token never hangs or crashes.
        let t = TempHome()
        let token = CancelToken(); token.cancel()
        _ = Probes.run("docker-reclaimable", env: t.env, cancel: token)
        _ = Probes.run("brew-cleanup", env: t.env, cancel: token)
    }
}
