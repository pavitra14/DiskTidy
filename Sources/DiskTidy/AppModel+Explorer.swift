import AppKit
import Foundation
import SwiftUI
import DiskTidyCore

// Explorer, treemap, large files, System Data.
extension AppModel {
    var explorerRoot: String { explorerScan?.root ?? "" }
    var canGoUp: Bool { explorerScan != nil && explorerPath != explorerRoot && !explorerPath.isEmpty }

    /// Root → current folder, for the breadcrumb.
    var breadcrumbs: [(name: String, path: String)] {
        guard let scan = explorerScan, explorerPath.hasPrefix(scan.root) else { return [] }
        var crumbs: [(String, String)] = [(scan.root == "/" ? "Macintosh HD" : (scan.root as NSString).lastPathComponent, scan.root)]
        var current = scan.root
        let rest = explorerPath.dropFirst(scan.root == "/" ? 1 : scan.root.count).split(separator: "/")
        for part in rest {
            current = (current == "/" ? "" : current) + "/" + part
            crumbs.append((String(part), current))
        }
        return crumbs
    }

    // MARK: Scanning

    func startExplore(_ scope: ExplorerScanner.Scope) async {
        guard !isExploring, let idx = index else { return }
        isExploring = true
        exploreProgress = nil
        let token = CancelToken()
        exploreToken = token
        refreshAccessState()
        let env = self.env, fda = fullDiskAccess
        let report: @Sendable (WalkProgress) -> Void = { [weak self] p in
            Task { @MainActor in self?.exploreProgress = p }
        }
        let (result, id) = await Task.detached {
            ExplorerScanner(env: env, walker: FTSWalker(cancel: token), fullDiskAccess: fda).scan(scope, variant: .full, index: idx, progress: report)
        }.value
        isExploring = false
        exploreProgress = nil
        exploreToken = nil
        if result.cancelled { showToast("Scan cancelled. Nothing was changed."); return }
        guard let id, let info = idx.scans(root: result.root).first(where: { $0.id == id }) else {
            showToast("The scan couldn't be saved.", isError: true); return
        }
        explorerScope = scope
        adopt(scan: info, skipped: result.skipped)
        showToast("Measured \(formatBytes(result.totalBytes)) in \(result.fileCount.formatted()) files.")
    }

    func cancelExplore() { exploreToken?.cancel() }

    func restoreLatestExplore() {
        guard let idx = index else { return }
        let all = idx.scans()
        guard let latest = all.first(where: { $0.variant == .full }) ?? all.first else { return }
        explorerScope = latest.root == "/" ? .wholeDisk : (latest.root == env.home.path ? .home : .folder(latest.root))
        adopt(scan: latest, skipped: idx.skipped(scan: latest.id))
    }

    func adopt(scan: ScanInfo, skipped: [SkippedPath]) {
        explorerScan = scan
        explorerSkipped = skipped
        explorerPath = scan.root
        explorerStale = false
        if let idx = index { largeFiles = LargeFiles.make(idx.topFiles(scan: scan.id)) }
        reloadEntries()
    }

    // MARK: Navigation

    func openFolder(_ path: String) {
        guard let scan = explorerScan, path == scan.root || path.hasPrefix(scan.root == "/" ? "/" : scan.root + "/") else { return }
        explorerPath = path
        reloadEntries()
    }

    func goUp() {
        guard canGoUp else { return }
        openFolder((explorerPath as NSString).deletingLastPathComponent)
    }

    func reloadEntries() {
        guard let idx = index, let scan = explorerScan, !explorerPath.isEmpty else {
            explorerEntries = []; explorerTotal = 0; return
        }
        entriesGeneration += 1
        let gen = entriesGeneration
        let path = explorerPath, scanID = scan.id
        let device = FolderListing.device(forScanRoot: scan.root)
        Task {
            let result = await Task.detached { FolderListing.list(path: path, scan: scanID, index: idx, onlyDevice: device) }.value
            guard gen == self.entriesGeneration else { return }   // a newer navigation superseded this one
            withAnimation(.snappy(duration: 0.25)) {
                self.explorerEntries = result.entries
                self.explorerTotal = result.total
            }
        }
    }

    // MARK: Treemap

    /// The current folder's entries as treemap items (big ones only, the rest folded into "smaller items").
    var treemapItems: [TreemapItem] {
        let total = Double(max(explorerTotal, 1))
        var items: [TreemapItem] = []
        var rest = 0.0
        for e in explorerEntries where e.bytes > 0 {
            if Double(e.bytes) / total >= 0.006 || items.count < 8 {
                items.append(TreemapItem(id: e.path, label: e.name, value: Double(e.bytes)))
            } else { rest += Double(e.bytes) }
        }
        if rest > 0 { items.append(TreemapItem(id: explorerPath + "#rest", label: "Smaller items", value: rest)) }
        return items
    }

    func entry(forPath path: String) -> FolderEntry? { explorerEntries.first { $0.path == path } }

    // MARK: System Data and volumes

    func analyzeSystemData() async {
        guard !isAnalyzingSystem else { return }
        isAnalyzingSystem = true
        refreshAccessState()
        let env = self.env, fda = fullDiskAccess
        systemData = await Task.detached { SystemDataAnalyzer(env: env, fullDiskAccess: fda).analyze() }.value
        isAnalyzingSystem = false
    }

    // MARK: Finder helpers

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func chooseFolderAndExplore() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder or drive to measure."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await startExplore(.folder(url.standardizedFileURL.path))
    }
}
