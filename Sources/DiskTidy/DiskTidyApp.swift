import SwiftUI

@main
struct DiskTidyApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            ContentView(model: model)
        } label: {
            Image(systemName: "internaldrive")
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
