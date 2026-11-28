import SwiftUI
import AppKit
import Charts

struct ContentView: View {
    let model: AppModel
    @State private var tab = Tab.cleanup

    enum Tab: String, CaseIterable { case cleanup = "Cleanup", folders = "Biggest folders" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .cleanup: cleanupList
            case .folders: FoldersView(model: model)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 460)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Disk").font(.headline)
                Spacer()
                Text("\(formatBytes(model.disk.free)) free of \(formatBytes(model.disk.total))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ProgressView(value: Double(model.disk.used), total: Double(max(model.disk.total, 1)))

            if model.history.count >= 2 {
                Chart(model.history) { p in
                    LineMark(x: .value("Date", p.date), y: .value("Free GB", Double(p.free) / 1e9))
                    PointMark(x: .value("Date", p.date), y: .value("Free GB", Double(p.free) / 1e9))
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) { v in
                        AxisGridLine()
                        AxisValueLabel {
                            if let gb = v.as(Double.self) { Text("\(Int(gb)) GB") }
                        }
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: 50)
            }
            if let t = model.trendText {
                Text(t).font(.caption).foregroundStyle(.secondary)
            }
            if let g = model.fastestGrower, let growth = g.growth {
                Text("Fastest growing: \(g.title) (+\(formatBytes(growth)))")
                    .font(.caption).foregroundStyle(.orange)
            }
            if model.totalReclaimable > 0 {
                HStack {
                    Text("\(formatBytes(model.totalReclaimable)) can be cleared safely")
                        .font(.subheadline).foregroundStyle(.green)
                    Spacer()
                    Button("Copy all") { model.copyAllSafe() }
                    Button("Run all safe…") { model.runAllSafe() }
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: Cleanup tab

    @ViewBuilder private var cleanupList: some View {
        if model.isScanning && model.suggestions.isEmpty {
            HStack { ProgressView().controlSize(.small); Text("Scanning…") }
                .frame(maxWidth: .infinity, minHeight: 80)
        } else if model.suggestions.isEmpty {
            Text(model.lastScan == nil ? "Press Scan now to check your disk."
                                       : "Nothing worth cleaning right now.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(model.suggestions) {
                        SuggestionRow(s: $0, model: model, recommended: model.recommendedIDs.contains($0.id))
                    }
                }
            }
            .frame(height: 360)
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(model.isScanning ? "Scanning…" : "Scan now") {
                    Task { await model.scan() }
                }
                .disabled(model.isScanning)
                if model.hiddenCount > 0 {
                    Button("\(model.hiddenCount) hidden · show again") { model.resetHidden() }
                        .buttonStyle(.link).font(.caption)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Last scan: \(model.lastScan.map { $0.formatted(.relative(presentation: .named)) } ?? "never")")
                    Text("Next: \(model.nextScan.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "on launch")")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
    }
}

// MARK: - Suggestion row

struct SuggestionRow: View {
    let s: Suggestion
    let model: AppModel
    let recommended: Bool
    @State private var copied = false

    private var riskColor: Color {
        switch s.risk { case .safe: .green; case .review: .orange; case .careful: .red }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                badge(s.risk.rawValue, color: riskColor)
                if recommended { badge("Recommended", color: .blue) }
                Spacer()
                Text(s.bytes > 0 ? formatBytes(s.bytes) : "size n/a")
                    .monospacedDigit().foregroundStyle(.secondary)
                Menu {
                    Button("Snooze 30 days") { model.snooze(s) }
                    Button("Never suggest this") { model.neverSuggest(s) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Text(s.detail).font(.caption).foregroundStyle(.secondary)
            if let g = s.growth, g > 50 * 1024 * 1024 {
                Text("↑ grew \(formatBytes(g)) since last scan").font(.caption).foregroundStyle(.orange)
            }
            Text(s.command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
            HStack {
                Button(copied ? "Copied" : "Copy") {
                    model.copy(s.command)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                Button("Run in Terminal") { model.runInTerminal(s.command) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

// MARK: - Biggest folders tab

struct FoldersView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isAnalyzingFolders {
                HStack { ProgressView().controlSize(.small); Text("Measuring folders…") }
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if !model.foldersLoaded {
                VStack(spacing: 8) {
                    Text("Finds the largest folders in your home folder, Library and Application Support, including ones the cleanup list doesn't know about.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("macOS may ask for access to Documents or Desktop.")
                        .font(.caption2).foregroundStyle(.secondary)
                    Button("Analyze folders") { Task { await model.analyzeFolders() } }
                }
                .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.folders) { f in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(URL(fileURLWithPath: f.path).lastPathComponent).lineLimit(1)
                                    Text(shortPath(f.path)).font(.caption2).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.head)
                                }
                                Spacer()
                                Text(formatBytes(f.bytes)).monospacedDigit().foregroundStyle(.secondary)
                                Button("Reveal") { model.reveal(f.path) }.controlSize(.small)
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(height: 360)
                Button("Re-analyze") { Task { await model.analyzeFolders() } }.controlSize(.small)
            }
        }
    }

    private func shortPath(_ p: String) -> String {
        p.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
