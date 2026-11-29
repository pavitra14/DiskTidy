import SwiftUI
import DiskTidyCore

/// The compact menu bar view: how much can go, the top three suggestions, and a way into the full app.
struct PopoverView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.suggestions.isEmpty {
                Text(model.lastScan == nil ? "Run a scan to see what you can clear." : "Nothing worth clearing right now.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                VStack(spacing: 6) {
                    ForEach(model.suggestions.prefix(3)) { s in PopoverRow(model: model, s: s) }
                }
            }
            HStack(spacing: 8) {
                Button { openMain(.cleanup) } label: { Label("Open DiskTidy", systemImage: "macwindow") }.buttonStyle(.softProminent)
                Button { Task { await model.scan() } } label: {
                    if model.isScanning { ProgressView().controlSize(.small) } else { Text("Scan now") }
                }
                .buttonStyle(.soft).disabled(model.isScanning)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
            }
            Text("Last scan \(relativeDate(model.lastScan)) · next \(model.nextScan.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "on launch")")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 360)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                DiskRing(used: usedFraction, reclaimable: reclaimFraction, lineWidth: 8)
                Text("\(Int((usedFraction * 100).rounded()))%").font(.system(.caption, design: .rounded).weight(.semibold)).monospacedDigit()
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.totalReclaimable > 0 ? formatBytes(model.totalReclaimable) : "All tidy")
                    .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(model.totalReclaimable > 0 ? "can be cleared safely" : "\(formatBytes(model.disk.free)) free")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var usedFraction: Double { model.disk.total > 0 ? Double(model.disk.used) / Double(model.disk.total) : 0 }
    private var reclaimFraction: Double { model.disk.total > 0 ? Double(model.totalReclaimable) / Double(model.disk.total) : 0 }

    private func openMain(_ section: AppSection) {
        model.section = section
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct PopoverRow: View {
    let model: AppModel
    let s: Suggestion
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: s.category.symbol, color: Theme.color(for: s.category), size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(s.risk.label).font(.caption2).foregroundStyle(Theme.color(for: s.risk))
            }
            Spacer(minLength: 6)
            if hovering {
                Button { model.copyToPasteboard(s.command); copied = true } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .help("Copy command")
                Button { model.runInTerminal(s.command) } label: { Image(systemName: "terminal") }.help("Run in Terminal")
            } else {
                Text(s.bytes > 0 ? (s.estimated ? "≤ " : "") + formatBytes(s.bytes) : "n/a")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.07) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering = $0; if !$0 { copied = false } }
    }
}
