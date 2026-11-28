import AppKit
import SwiftUI

/// Menu bar icon. It's a template image, so macOS tints it for light/dark menu bars.
/// Falls back to an SF Symbol when running outside the app bundle (e.g. `swift run`).
struct MenuBarGlyph: View {
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        return img
    }()

    var body: some View {
        if let img = Self.image {
            Image(nsImage: img)
        } else {
            Image(systemName: "internaldrive")
        }
    }
}

@main
struct DiskTidyApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            ContentView(model: model)
        } label: {
            MenuBarGlyph()
        }
        .menuBarExtraStyle(.window)
    }

    init() {
        // `DiskTidy --scan` prints suggestions and exits, handy for checking without the UI.
        if CommandLine.arguments.contains("--scan") || CommandLine.arguments.contains("--folders") {
            let folders = CommandLine.arguments.contains("--folders")
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                if folders {
                    for f in await Scanner.biggestFolders() { print("\(formatBytes(f.bytes))\t\(f.path)") }
                } else {
                    for s in await Scanner.scan() {
                        print("\(formatBytes(s.bytes))\t[\(s.risk.rawValue)] score=\(Int(s.score / 1_000_000))\t\(s.title)\n\t\(s.detail)\n\t$ \(s.command)\n")
                    }
                }
                sem.signal()
            }
            sem.wait()
            exit(0)
        }
        // MenuBarExtra content is lazy, so start the scheduler from the app itself.
        let m = _model.wrappedValue
        DispatchQueue.main.async { m.start() }
    }
}
