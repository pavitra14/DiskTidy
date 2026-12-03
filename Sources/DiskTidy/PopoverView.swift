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
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 56)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.suggestions.prefix(3)) { s in PopoverRow(model: model, s: s) }
                }
            }
            HStack(spacing: 8) {
                Button { openMain(.cleanup) } label: { Label("Open DiskTidy", systemImage: "macwindow") }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                Button { if model.isScanning { model.cancelScan() } else { Task { await model.scan() } } } label: {
                    Text(model.isScanning ? (model.isCancelling ? "Cancelling…" : "Cancel") : "Scan now")
                }
                .buttonStyle(.bordered).disabled(model.isCancelling)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
            }
            Text("Last scan \(relativeDate(model.lastScan)).")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .tint(Theme.control)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if model.totalReclaimable > 0 {
                    Text(formatBytes(model.totalReclaimable)).fontWeight(.semibold)
                        + Text(" can be cleared safely").fontWeight(.regular).foregroundColor(.secondary)
                } else {
                    Text("\(formatBytes(model.disk.free)) free").fontWeight(.semibold)
                }
            }
            .font(.system(size: 22))
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
            StorageBar(total: model.disk.total, used: model.disk.used, clearable: model.clearableSegments,
                       highlighted: model.barHighlight, height: 8)
        }
    }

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
            Image(systemName: s.category.symbol).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                RiskLabel(risk: s.risk)
            }
            Spacer(minLength: 6)
            if hovering {
                Button { model.copyToPasteboard(s.command); copied = true } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").accessibilityLabel(copied ? "Copied" : "Copy command for \(s.title)") }
                    .help("Copy command")
                Button { model.runInTerminal(s.command) } label: { Image(systemName: "terminal").accessibilityLabel("Run \(s.title) in Terminal") }.help("Run in Terminal")
            } else {
                Text(s.bytes > 0 ? (s.estimated ? "≤ " : "") + formatBytes(s.bytes) : "Size unknown")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 7).padding(.horizontal, 4)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .bottom) { Divider().opacity(hovering ? 0 : 1) }
        .onHover { inside in
            hovering = inside
            if inside { model.hoveredSuggestionID = s.id } else { copied = false; if model.hoveredSuggestionID == s.id { model.hoveredSuggestionID = nil } }
        }
    }
}
