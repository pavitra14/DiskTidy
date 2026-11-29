import AppKit
import SwiftUI
import DiskTidyCore

/// Receives `disktidy://` URLs. A menu bar app has no window to ask, so this lives at the app level.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in for url in urls { AppModel.shared.handle(url: url) } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Menu bar icon. A template image, so macOS tints it for light and dark menu bars. It is also the one
/// view that always exists, so it is where "open the main window" requests are fulfilled.
struct MenuBarGlyph: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        return img
    }()

    var body: some View {
        Group {
            if let img = Self.image { Image(nsImage: img) } else { Image(systemName: "internaldrive") }
        }
        .onChange(of: model.openWindowToken) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
struct DiskTidyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    init() {
        // `DiskTidy --render-previews <folder>` draws every screen to PNG from sample data and exits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-previews"), i + 1 < args.count {
            PreviewRenderer.run(outputFolder: args[i + 1])
            exit(0)
        }
        if args.contains("--check-window-policy") { exit(PreviewRenderer.checkWindowPolicy() ? 0 : 1) }
        DispatchQueue.main.async { AppModel.shared.start() }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
        } label: {
            MenuBarGlyph(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("DiskTidy", id: "main") {
            MainView(model: model)
        }
        .defaultSize(width: 1100, height: 740)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Disk") {
                Button("Scan Now") { Task { await model.scan() } }.keyboardShortcut("r")
                Button("Measure Home Folder") { Task { await model.startExplore(.home) } }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
    }
}
