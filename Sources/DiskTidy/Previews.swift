import AppKit
import SwiftUI
import DiskTidyCore

/// Sample data for previews and README screenshots. Nothing here touches the real disk.
@MainActor
enum Fixtures {
    static let GB: Int64 = 1_000_000_000
    static let MBs: Int64 = 1_000_000
    static let home = "/Users/demo"

    static func model() -> AppModel {
        let m = AppModel(env: Env(home: URL(fileURLWithPath: home)), preview: true)
        m.rules = (try? RuleLoader.load(url: RuleLoader.locateBuiltIn() ?? URL(fileURLWithPath: "/nonexistent"), builtIn: true)) ?? []
        m.disk = DiskInfo(total: 494 * GB, free: 312 * GB, purgeable: 18 * GB)
        m.lastScan = Date().addingTimeInterval(-3 * 3600)
        m.fullDiskAccess = true
        var points: [HistoryPoint] = []
        for i in 0..<8 {
            let weeksAgo: Double = Double(7 - i) * 7 * 86_400
            let freeGB: Int64 = 340 - Int64(i) * 4 + (i == 5 ? 6 : 0)
            let jitter: Int64 = Int64(i % 3) * 700 * MBs
            points.append(HistoryPoint(date: Date().addingTimeInterval(-weeksAgo), free: freeGB * GB + jitter, total: 494 * GB))
        }
        m.history = points
        m.allSuggestions = suggestions()
        m.projects = projects()
        // Show the keyboard focus ring, an open row, and the storage bar's linked highlight.
        // DISKTIDY_PREVIEW_MOUSE=1 renders the state after a click instead: no ring, nothing dimmed.
        m.keyboardNavigating = ProcessInfo.processInfo.environment["DISKTIDY_PREVIEW_MOUSE"] == nil
        m.focusedSuggestionID = "xcode-derived"
        m.expandedSuggestionIDs = ["xcode-derived"]
        m.explorerScan = ScanInfo(id: 1, root: home, started: Date(), finished: Date().addingTimeInterval(-2 * 86_400),
                                  totalBytes: 182 * GB, fileCount: 412_880, skippedCount: 0, variant: .full, fullDiskAccess: true)
        m.explorerPath = home
        m.explorerTotal = 182 * GB
        m.explorerEntries = homeEntries()
        m.largeFiles = largeFiles()
        m.changeRange = ChangeRange(old: ScanInfo(id: 1, root: home, started: Date(), finished: Date().addingTimeInterval(-7 * 86_400), totalBytes: 0,
                                                  fileCount: 0, skippedCount: 0, variant: .background, fullDiskAccess: true),
                                    new: ScanInfo(id: 2, root: home, started: Date(), finished: Date(), totalBytes: 0, fileCount: 0,
                                                  skippedCount: 0, variant: .background, fullDiskAccess: true))
        m.changes = changes()
        m.dupeRoots = [URL(fileURLWithPath: home + "/Downloads"), URL(fileURLWithPath: home + "/Movies")]
        m.dupeGroups = dupes()
        m.dupeKeep = Dictionary(uniqueKeysWithValues: m.dupeGroups.map { ($0.id, $0.files[0].path) })
        m.dupeSearched = true
        m.systemData = systemData(m.disk)
        return m
    }

    static func projects() -> [DevProject] {
        func a(_ project: String, _ dir: String, _ kind: String, _ mb: Int64, _ rebuild: Rebuild, _ hint: String, risk: Risk = .safe) -> ProjectArtifact {
            ProjectArtifact(path: "\(home)/code/\(project)/\(dir)", kind: kind, bytes: mb * MBs, rebuild: rebuild, risk: risk, hint: hint)
        }
        let day: Double = 86_400
        return [
            DevProject(path: home + "/code/storefront", name: "storefront", lastActivity: Date().addingTimeInterval(-118 * day), isRepo: true,
                       artifacts: [a("storefront", "node_modules", "node_modules", 1_100, .minutes, "Reinstall with npm, yarn or pnpm install."),
                                   a("storefront", ".next", ".next build cache", 240, .fast, "Rebuilt by your dev or build command.")],
                       totalBytes: 1_480 * MBs, gitBytes: 96 * MBs),
            DevProject(path: home + "/code/ledger-rs", name: "ledger-rs", lastActivity: Date().addingTimeInterval(-203 * day), isRepo: true,
                       artifacts: [a("ledger-rs", "target", "Rust target", 3_900, .slow, "Rebuilt by cargo build.")],
                       totalBytes: 4_050 * MBs, gitBytes: 38 * MBs),
            DevProject(path: home + "/code/ios-notes", name: "ios-notes", lastActivity: Date().addingTimeInterval(-9 * day), isRepo: true,
                       artifacts: [a("ios-notes", "Pods", "CocoaPods Pods", 410, .minutes, "Reinstall with pod install."),
                                   a("ios-notes", ".build", "Swift .build", 520, .minutes, "Rebuilt by swift build.")],
                       totalBytes: 1_020 * MBs, gitBytes: 61 * MBs),
            DevProject(path: home + "/code/dotfiles", name: "dotfiles", lastActivity: Date().addingTimeInterval(-2 * day), isRepo: true,
                       artifacts: [], totalBytes: 3 * MBs, gitBytes: 2 * MBs),
        ]
    }

    static func suggestions() -> [Suggestion] {
        func s(_ id: String, _ title: String, _ detail: String, _ cmd: String, _ gb: Double, _ risk: Risk, _ cat: DiskTidyCore.Category,
               growth: Int64? = nil, items: [SuggestionItem] = [], auto: Bool = false, est: Bool = false) -> Suggestion {
            Suggestion(id: id, title: title, detail: detail, command: cmd, bytes: Int64(gb * Double(GB)), risk: risk, category: cat,
                       items: items, growth: growth, estimated: est, autoCleanable: auto)
        }
        let leftovers = [("com.adobe.CCXProcess", 612), ("com.figma.Desktop", 388), ("org.videolan.vlc", 301), ("com.skype.skype", 244), ("com.tinyspeck.slackmacgap.old", 160), ("com.getdropbox.dropbox", 96)]
            .map { SuggestionItem(path: "\(home)/Library/Application Support/\($0.0)", bytes: Int64($0.1) * MBs) }
        let installers = [("Xcode_16.2.dmg", 1900), ("Docker.dmg", 540), ("zoomusInstaller.pkg", 190)]
            .map { SuggestionItem(path: "\(home)/Downloads/\($0.0)", bytes: Int64($0.1) * MBs) }
        let app = [SuggestionItem(path: "/Applications/Final Cut Trial.app", bytes: 1_420 * MBs),
                   SuggestionItem(path: "\(home)/Library/Application Support/Final Cut Trial", bytes: 180 * MBs)]
        return [
            s("ollama", "Ollama models", "Language models you've pulled. Models can be large and slow to download again. List them, then remove the ones you don't use.", "ollama list", 8.1, .careful, .ai),
            s("gradle", "Gradle caches", "Downloaded dependencies. Re-downloaded on the next build.", "rm -rf ~/.gradle/caches", 4.96, .safe, .devtools, growth: 640 * MBs),
            s("xcode-derived", "Xcode DerivedData", "Build products and indexes. Xcode regenerates them.", "rm -rf ~/Library/Developer/Xcode/DerivedData/*", 3.4, .safe, .devtools, auto: true),
            s("huggingface", "Hugging Face model cache", "Downloaded models and datasets. They are fetched again when a script needs them.", "huggingface-cli delete-cache", 3.2, .review, .ai),
            s("dl-installers", "Old installers in Downloads (3)", ".dmg and .pkg files older than 7 days. Already installed, so rarely needed. Moves them to the Trash.",
              Shell.finderTrashCommand(installers.map(\.path)), 2.63, .safe, .downloads, items: installers),
            s("orphans", "Leftovers from removed apps (6)", "Data in ~/Library for apps that are no longer installed. Moves them to the Trash. Names are matched strictly, but check the list.",
              Shell.finderTrashCommand(leftovers.map(\.path)), 1.8, .review, .apps, items: leftovers),
            s("app-com.apple.finalcuttrial", "Final Cut Trial", "Never opened; installed 212 days ago. The app moves to the Trash. Its 180 MB of data in ~/Library moves there too.",
              Shell.finderTrashCommand(app.map(\.path)), 1.6, .review, .apps, items: app),
            s("proj-/Users/demo/code/storefront/node_modules", "node_modules in storefront", "Project untouched for 118 days (~/code/storefront). Reinstall with npm, yarn or pnpm install.",
              "rm -rf '/Users/demo/code/storefront/node_modules'", 1.1, .safe, .projects, items: [SuggestionItem(path: "/Users/demo/code/storefront/node_modules", bytes: Int64(1.1 * Double(GB)))]),
            s("npm", "npm cache", "Downloaded packages in ~/.npm.", "npm cache clean --force", 0.43, .safe, .devtools, auto: true),
            s("tm-snapshots", "Time Machine local snapshots (3)", "Size unknown. macOS frees these on its own when space runs low, so only delete them if you need space right now. Asks for your password.", "tmutil …", 0, .review, .backups, est: true),
        ]
    }

    static func homeEntries() -> [FolderEntry] {
        func d(_ n: String, _ gb: Double) -> FolderEntry { FolderEntry(path: "\(home)/\(n)", name: n, bytes: Int64(gb * Double(GB)), isDirectory: true) }
        func f(_ n: String, _ gb: Double, _ k: FileKind) -> FolderEntry { FolderEntry(path: "\(home)/\(n)", name: n, bytes: Int64(gb * Double(GB)), isDirectory: false, kind: k) }
        return [d("code", 61.8), d("Library", 38.4), d("Movies", 22.1), d("Pictures", 14.6), d(".gradle", 4.96), d("Downloads", 9.3), d(".ollama", 8.1),
                d("Documents", 6.4), d(".android", 1.99), f("backup-2024.zip", 3.2, .archive), d(".cache", 2.4), f("demo-reel.mov", 1.7, .video),
                FolderEntry(path: home + "#other", name: "Other items", bytes: 6 * GB, isDirectory: false, isOther: true)]
            .sorted { $0.bytes > $1.bytes }
    }

    static func largeFiles() -> [LargeFile] {
        func l(_ p: String, _ gb: Double, _ days: Double) -> LargeFile {
            LargeFile(path: home + p, bytes: Int64(gb * Double(GB)), modified: Date().addingTimeInterval(-days * 86_400), kind: FileKind.classify(path: p))
        }
        return [l("/.android/avd/pixel.avd/userdata.qcow2", 1.94, 12), l("/Movies/demo-reel.mov", 1.7, 40), l("/Downloads/Xcode_16.2.dmg", 1.9, 60),
                l("/backup-2024.zip", 3.2, 400), l("/code/ml/datasets/train.parquet", 2.2, 90), l("/Movies/wedding-raw.mp4", 4.8, 700),
                l("/Pictures/export-2023.zip", 1.3, 520), l("/Documents/vm/ubuntu.qcow2", 6.1, 200)]
    }

    static func changes() -> [FolderChange] {
        func c(_ p: String, _ oldGB: Double, _ newGB: Double) -> FolderChange {
            FolderChange(path: home + p, oldBytes: Int64(oldGB * Double(GB)), newBytes: Int64(newGB * Double(GB)))
        }
        return [c("/.ollama/models", 2.1, 8.1), c("/code/ml/datasets", 4.0, 7.2), c("/.gradle/caches", 4.3, 4.96), c("/Library/Developer/Xcode/DerivedData", 1.2, 3.4),
                c("/Downloads", 14.0, 9.3), c("/Movies/exports", 6.5, 3.0)]
    }

    static func dupes() -> [DuplicateGroup] {
        func f(_ p: String, _ days: Double) -> DuplicateFile { DuplicateFile(path: home + p, mtime: Date().addingTimeInterval(-days * 86_400).timeIntervalSince1970) }
        return [DuplicateGroup(id: "a", size: 1_240 * MBs, files: [f("/Movies/wedding-final.mp4", 700), f("/Downloads/wedding-final.mp4", 90), f("/Desktop/wedding-final copy.mp4", 20)]),
                DuplicateGroup(id: "b", size: 380 * MBs, files: [f("/Downloads/dataset.zip", 120), f("/Documents/dataset.zip", 30)]),
                DuplicateGroup(id: "c", size: 96 * MBs, files: [f("/Pictures/IMG_2041.heic", 400), f("/Downloads/IMG_2041.heic", 10)])]
    }

    static func systemData(_ disk: DiskInfo) -> SystemDataReport {
        func i(_ id: String, _ label: String, _ detail: String, _ gb: Double?, access: Bool = false) -> SystemDataItem {
            SystemDataItem(id: id, label: label, detail: detail, bytes: gb.map { Int64($0 * Double(GB)) }, needsAccess: access)
        }
        return SystemDataReport(disk: disk, items: [
            i("xcode", "Xcode and simulators", "DerivedData, device support, archives and simulators.", 21.4),
            i("docker", "Docker", "Docker Desktop's disk image and data.", 12.8),
            i("user-caches", "Your caches", "App caches in ~/Library/Caches.", 6.1),
            i("temp", "Temporary files", "Per-user temp and cache folders under /var/folders.", 3.2),
            i("swap", "Virtual memory", "Swap files macOS uses when memory is full. Managed by the system.", 2.0),
            i("logs", "Logs", "User and system logs.", 0.9),
            i("mail", "Mail", "Messages and attachments stored by Mail.", nil, access: true),
        ], snapshotCount: 3)
    }
}

extension PreviewRenderer {
    /// `DiskTidy --check-window-policy`: opens the main window, then closes it, and checks the app switches to
    /// a regular app while the window is open and back to a menu bar item when it closes. Exit code 0 if both hold.
    static func checkWindowPolicy() -> Bool {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1100, height: 740),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(model: Fixtures.model()))
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let whileOpen = app.activationPolicy()
            window.close()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let afterClose = app.activationPolicy()
            print("while open: \(whileOpen == .regular ? "regular (Dock icon, menus)" : "NOT regular")")
            print("after close: \(afterClose == .accessory ? "accessory (menu bar only)" : "NOT accessory")")
            return whileOpen == .regular && afterClose == .accessory
        }
    }
}

/// A borderless window that can still be the key window, so offscreen renders show active controls.
final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Draws each screen to a PNG in an offscreen window. Needs no Screen Recording permission, and the
/// same images serve as README screenshots.
enum PreviewRenderer {
    static func run(outputFolder: String) {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let dir = URL(fileURLWithPath: outputFolder, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let only = ProcessInfo.processInfo.environment["DISKTIDY_PREVIEW_ONLY"]
            for dark in [false, true] {
                let suffix = dark ? "dark" : "light"
                let m = Fixtures.model()
                if only == nil || only == "popover" {
                    render(PopoverView(model: m), size: nil, dark: dark, to: dir.appendingPathComponent("popover-\(suffix).png"))
                }
                for section in AppSection.allCases where only == nil || only == section.rawValue {
                    let model = Fixtures.model()
                    model.section = section
                    if section == .treemap { model.explorerPath = Fixtures.home }
                    render(MainView(model: model), size: CGSize(width: 1100, height: 740), dark: dark,
                           to: dir.appendingPathComponent("\(section.rawValue)-\(suffix).png"))
                }
            }
        }
    }

    @MainActor
    static func render<V: View>(_ view: V, size: CGSize?, dark: Bool, to url: URL) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // cacheDisplay draws only the hosting view, not the window behind it, so paint the window
        // background ourselves or dark-mode text lands on transparent (white) pixels.
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.controlActiveState, .key))
        let initial = size ?? CGSize(width: 400, height: 600)
        let window = KeyableWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: initial),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)   // inactive windows draw prominent buttons grey; the real app's window is active

        var finalSize = initial
        if size == nil {
            hosting.layoutSubtreeIfNeeded()
            finalSize = hosting.fittingSize
            window.setContentSize(finalSize)
        }
        hosting.frame = NSRect(origin: .zero, size: finalSize)
        hosting.layoutSubtreeIfNeeded()
        // Give SwiftUI time to lay out, load images and finish its first animations.
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: url) }
        window.orderOut(nil)
    }
}
