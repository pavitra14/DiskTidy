import SwiftUI
import DiskTidyCore

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "Settings")
                scanning
                startup
                autoClean
                access
                files
                about
            }
            .padding(24)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
    }

    // MARK: Sections

    private var scanning: some View {
        group("Scanning", symbol: "clock.arrow.2.circlepath") {
            stepperRow("Scan every", value: $model.settings.scanIntervalDays, range: 1...30, unit: "days")
            toggleRow("Notify me when there's a lot to clear", isOn: $model.settings.notifications)
            Divider()
            stepperRow("Suggest apps not opened for", value: $model.settings.appUnusedDays, range: 14...730, unit: "days", step: 15)
            stepperRow("Suggest project folders idle for", value: $model.settings.projectStaleDays, range: 14...365, unit: "days", step: 15)
            stepperRow("Suggest Downloads untouched for", value: $model.settings.downloadOldDays, range: 14...365, unit: "days", step: 15)
        }
    }

    private var startup: some View {
        group("Startup", symbol: "power") {
            toggleRow("Open DiskTidy at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Text("It stays in the menu bar and checks once the scan interval has passed.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var autoClean: some View {
        group("Auto-clean", symbol: "wand.and.stars") {
            toggleRow("Clean automatically after each scheduled scan", isOn: $model.settings.autoClean.enabled)
            Text("Off by default. Only the built-in, safe cleanups you tick below ever run: they clear caches that rebuild themselves. Nothing else is touched, and every run is logged.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                ForEach(model.autoCleanEligible) { rule in
                    Toggle(isOn: Binding(get: { model.settings.autoClean.ruleIDs.contains(rule.id) },
                                         set: { on in
                        if on { model.settings.autoClean.ruleIDs.insert(rule.id) } else { model.settings.autoClean.ruleIDs.remove(rule.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(rule.title).font(.callout)
                            Text(rule.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(!model.settings.autoClean.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !model.lastAutoClean.isEmpty {
                Divider()
                ForEach(model.lastAutoClean) { r in
                    HStack {
                        Text(r.title).font(.caption)
                        Spacer()
                        Text(resultText(r)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }

    private var access: some View {
        group("Access", symbol: "lock.shield") {
            HStack(spacing: 10) {
                Image(systemName: model.fullDiskAccess ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(model.fullDiskAccess ? Theme.color(for: .safe) : Theme.color(for: .review))
                Text(model.fullDiskAccess ? "Full Disk Access is on" : "Full Disk Access is off").font(.callout.weight(.medium))
                Spacer()
                Button("Open Settings") { if let u = URL(string: FullDiskAccess.settingsURL) { NSWorkspace.shared.open(u) } }.buttonStyle(.soft)
            }
            Text("With it off, folders macOS protects are skipped and reported, never counted as empty. If you rebuild DiskTidy yourself, macOS may ask you to grant it again.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var files: some View {
        group("Rules and logs", symbol: "doc.text") {
            HStack {
                Text("\(model.rules.count) rules loaded (\(model.rules.filter { !$0.builtIn }.count) yours)").font(.callout)
                Spacer()
                Button("Open your rules folder") { openFolder(model.env.userRulesDir) }.buttonStyle(.soft)
                Button("Open logs") { openFolder(model.env.logDir) }.buttonStyle(.soft)
            }
            ForEach(model.ruleProblems, id: \.self) { p in
                Label(p, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.color(for: .review))
            }
            Text("Drop a .json file in your rules folder to add cleanup suggestions. Your rules can only suggest: they can never run commands or auto-clean.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var about: some View {
        group("About", symbol: "info.circle") {
            HStack {
                Text("DiskTidy \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")").font(.callout)
                Text("· MIT licensed · everything stays on this Mac").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Link("GitHub", destination: URL(string: "https://github.com/pavitra14/DiskTidy")!)
            }
        }
    }

    // MARK: Pieces

    private func group<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: symbol).font(.headline)
                content()
            }
        }
    }

    private func stepperRow(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, unit: String, step: Int = 1) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Text("\(value.wrappedValue) \(unit)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            Stepper("", value: value, in: range, step: step).labelsHidden()
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }

    private func resultText(_ r: AutoCleanResult) -> String {
        switch r.status {
        case .done: "freed \(formatBytes(r.freed))"
        case .wouldRun: "would free \(formatBytes(r.freed))"
        case .skipped(let why): "skipped: \(why)"
        case .failed(let why): "failed: \(why)"
        }
    }

    private func openFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
}
