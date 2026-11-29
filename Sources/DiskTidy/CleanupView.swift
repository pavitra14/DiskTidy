import SwiftUI
import Charts
import DiskTidyCore

struct CleanupView: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HeroCard(model: model)
                if !model.fullDiskAccess { AccessBanner() }
                CategoryChips(model: model)
                SuggestionList(model: model)
                CleanupFooter(model: model)
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Hero

struct HeroCard: View {
    @Bindable var model: AppModel

    private var usedFraction: Double { model.disk.total > 0 ? Double(model.disk.used) / Double(model.disk.total) : 0 }
    private var reclaimFraction: Double { model.disk.total > 0 ? Double(model.totalReclaimable) / Double(model.disk.total) : 0 }

    var body: some View {
        Card(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 22) {
                    ring
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.totalReclaimable > 0 ? formatBytes(model.totalReclaimable) : "All tidy")
                            .font(.system(size: 46, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(.spring(duration: 0.6), value: model.totalReclaimable)
                        Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        actions.padding(.top, 4)
                    }
                    Spacer(minLength: 0)
                }
                if model.history.count >= 2 { TrendStrip(model: model) }
            }
        }
    }

    private var subtitle: String {
        if model.totalReclaimable == 0 { return model.lastScan == nil ? "Run a scan to see what you can clear." : "Nothing worth clearing right now." }
        let more = model.totalFound - model.totalReclaimable
        return more > 0 ? "can be cleared safely · \(formatBytes(more)) more to review" : "can be cleared safely"
    }

    private var ring: some View {
        ZStack {
            DiskRing(used: usedFraction, reclaimable: reclaimFraction, lineWidth: 14)
            VStack(spacing: 0) {
                Text(formatBytes(model.disk.free)).font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
                Text("free").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 124, height: 124)
        .help("\(formatBytes(model.disk.used)) used of \(formatBytes(model.disk.total))")
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button { Task { await model.scan() } } label: {
                if model.isScanning { ProgressView().controlSize(.small).padding(.trailing, 2) }
                Text(model.isScanning ? "Scanning…" : "Scan now")
            }
            .buttonStyle(.softProminent)
            .disabled(model.isScanning)
            if !model.safeSuggestions.filter({ $0.items.isEmpty }).isEmpty {
                Button("Run all safe…") { model.runAllSafe() }.buttonStyle(.soft)
                Button("Copy commands") { model.copyAllSafe() }.buttonStyle(.soft)
            }
        }
    }
}

struct TrendStrip: View {
    let model: AppModel

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Chart(model.history) { p in
                AreaMark(x: .value("Date", p.date), y: .value("Free", Double(p.free) / 1e9))
                    .foregroundStyle(Theme.accentGradient.opacity(0.18))
                LineMark(x: .value("Date", p.date), y: .value("Free", Double(p.free) / 1e9))
                    .foregroundStyle(Theme.teal)
                    .interpolationMethod(.monotone)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 44)
            VStack(alignment: .leading, spacing: 3) {
                if let t = model.trendText { Text(t).font(.caption).foregroundStyle(.secondary) }
                if let g = model.fastestGrower, let growth = g.growth {
                    Text("Fastest growing: \(g.title) (+\(formatBytes(growth)))").font(.caption).foregroundStyle(Theme.color(for: .review))
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
        }
    }
}

// MARK: - Banners and filters

struct AccessBanner: View {
    var body: some View {
        Card(padding: 12) {
            HStack(spacing: 12) {
                IconTile(symbol: "lock.shield", color: Theme.color(for: .review), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Some folders aren't included").font(.callout.weight(.semibold))
                    Text("macOS keeps Mail, Messages, other apps' containers and more behind Full Disk Access. Without it those are skipped, never counted as empty.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Open Settings") {
                    if let url = URL(string: FullDiskAccess.settingsURL) { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.soft)
            }
        }
    }
}

struct CategoryChips: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "All", symbol: "square.stack", color: Theme.teal, count: model.suggestions.count,
                     bytes: model.totalFound, selected: model.categoryFilter == nil) { model.categoryFilter = nil }
                ForEach(model.categoryTotals, id: \.category) { t in
                    chip(title: t.category.label, symbol: t.category.symbol, color: Theme.color(for: t.category),
                         count: t.count, bytes: t.bytes, selected: model.categoryFilter == t.category) {
                        model.categoryFilter = model.categoryFilter == t.category ? nil : t.category
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(title: String, symbol: String, color: Color, count: Int, bytes: Int64, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(selected ? Color.white : color)
                Text(title).font(.callout.weight(.medium))
                Text(formatBytes(bytes)).font(.caption).monospacedDigit().opacity(0.7)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? AnyShapeStyle(color.gradient) : AnyShapeStyle(Color.primary.opacity(0.06)), in: Capsule())
        }
        .buttonStyle(.plain)
        .animation(.spring(duration: 0.25), value: selected)
    }
}

// MARK: - List

struct SuggestionList: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.visibleSuggestions.isEmpty {
            EmptyState(symbol: model.isScanning ? "magnifyingglass" : "checkmark.seal",
                       title: model.isScanning ? "Scanning…" : (model.lastScan == nil ? "Nothing scanned yet" : "Nothing to clean here"),
                       message: model.isScanning ? model.scanStatus : "Run a scan and DiskTidy will rank what you can safely clear.",
                       actionTitle: model.isScanning || model.lastScan != nil ? nil : "Scan now",
                       action: { Task { await model.scan() } })
                .frame(minHeight: 220)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(model.visibleSuggestions) { s in
                    SuggestionCard(model: model, s: s, recommended: model.recommendedIDs.contains(s.id))
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
        }
    }
}

struct CleanupFooter: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            if model.hiddenCount > 0 {
                Button("\(model.hiddenCount) hidden · show again") { model.resetHidden() }.buttonStyle(.link)
            }
            if !model.scanSkipped.isEmpty {
                Text("\(model.scanSkipped.count) folder\(model.scanSkipped.count == 1 ? "" : "s") not scanned (no access)")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("Last scan \(relativeDate(model.lastScan))").foregroundStyle(.secondary)
        }
        .font(.caption)
    }
}

// MARK: - Suggestion card

struct SuggestionCard: View {
    let model: AppModel
    let s: Suggestion
    let recommended: Bool
    @State private var expanded = false
    @State private var copied = false
    @State private var selection: Set<String> = []
    @State private var hovering = false

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                if expanded { details.transition(.opacity.combined(with: .move(edge: .top))) }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Theme.color(for: s.category).opacity(hovering || expanded ? 0.35 : 0)))
        .onHover { hovering = $0 }
        .animation(.spring(duration: 0.3), value: expanded)
        .onAppear { if selection.isEmpty { selection = Set(s.items.map(\.path)) } }
    }

    private var header: some View {
        Button { expanded.toggle() } label: {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: s.category.symbol, color: Theme.color(for: s.category))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(s.title).font(.headline).lineLimit(1).truncationMode(.middle)
                        Chip(text: s.risk.label, color: Theme.color(for: s.risk))
                        if recommended { Chip(text: "★ Recommended", color: Theme.teal, filled: true) }
                        if s.autoCleanable { Chip(text: "Auto-cleanable", color: .secondary) }
                    }
                    Text(s.detail).font(.callout).foregroundStyle(.secondary).lineLimit(expanded ? nil : 2).multilineTextAlignment(.leading)
                    if let g = s.growth, g > 50 << 20 {
                        Label("grew \(formatBytes(g)) since last scan", systemImage: "arrow.up.right")
                            .font(.caption).foregroundStyle(Theme.color(for: .review))
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(s.bytes > 0 ? (s.estimated ? "≤ " : "") + formatBytes(s.bytes) : "size n/a")
                        .font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            if !s.items.isEmpty { ItemChecklist(model: model, items: s.items, selection: $selection) }
            CommandBlock(command: s.command)
            actions
        }
        .padding([.horizontal, .bottom], 14)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if !s.items.isEmpty {
                let chosen = s.items.filter { selection.contains($0.path) }
                Button("Move \(chosen.count) to Trash · \(formatBytes(chosen.reduce(0) { $0 + $1.bytes }))") {
                    Task { await model.moveToTrash(chosen.map(\.path)) }
                }
                .buttonStyle(.softProminent)
                .disabled(chosen.isEmpty)
            }
            Button(copied ? "Copied ✓" : "Copy command") {
                model.copyToPasteboard(s.command)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            .buttonStyle(.soft)
            Button("Run in Terminal") { model.runInTerminal(s.command) }.buttonStyle(.soft)
            Spacer()
            Menu {
                Button("Snooze 30 days") { model.snooze(s) }
                Button("Never suggest this") { model.neverSuggest(s) }
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }
}

struct CommandBlock: View {
    let command: String

    var body: some View {
        Text(command)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct ItemChecklist: View {
    let model: AppModel
    let items: [SuggestionItem]
    @Binding var selection: Set<String>

    var body: some View {
        // Every item is listed (and selectable): nothing is trashed that the user couldn't see.
        ScrollView {
            list
        }
        .frame(height: min(CGFloat(items.count) * 46, 230))
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(get: { selection.contains(item.path) },
                                             set: { on in if on { selection.insert(item.path) } else { selection.remove(item.path) } }))
                        .toggleStyle(.checkbox).labelsHidden()
                    VStack(alignment: .leading, spacing: 1) {
                        Text((item.path as NSString).lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(shortPath((item.path as NSString).deletingLastPathComponent))
                            .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer()
                    Text(formatBytes(item.bytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Button { model.reveal(item.path) } label: { Image(systemName: "magnifyingglass.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Reveal in Finder")
                }
                .padding(.vertical, 5)
            }
        }
    }
}
