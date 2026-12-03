import SwiftUI
import DiskTidyCore

struct CleanupView: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                CleanupHeader(model: model)
                if !model.fullDiskAccess { AccessNote() }
                SuggestionLists(model: model)
                CleanupFooter(model: model)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .onChange(of: model.focusedSuggestionID) { _, id in
            if model.keyboardNavigating, let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) } }
        }
        }
    }
}

// MARK: - Header: one sentence, one bar

struct CleanupHeader: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                headline
                Text(subline).font(.callout).foregroundStyle(.secondary)
            }
            StorageBar(total: model.disk.total, used: model.disk.used, clearable: model.clearableSegments,
                       highlighted: model.barHighlight, height: 12)
            legend
            actions.padding(.top, 2)
        }
    }

    /// One sentence, not a metric card: the number carries the weight, the rest of the sentence is quiet.
    private var headline: some View {
        Group {
            if model.totalReclaimable > 0 {
                Text(formatBytes(model.totalReclaimable)).fontWeight(.semibold)
                    + Text(" can be cleared safely").fontWeight(.regular).foregroundColor(.secondary)
            } else {
                Text(model.lastScan == nil ? "Scan to see what you can clear" : "Nothing worth clearing right now").fontWeight(.semibold)
            }
        }
        .font(.system(size: 34))
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(.easeOut(duration: 0.5), value: model.totalReclaimable)
    }

    private var subline: String {
        let more = model.totalFound - model.totalReclaimable
        var parts: [String] = []
        if more > 0 { parts.append("\(formatBytes(more)) more is worth a look.") }
        if let t = model.trendText { parts.append(t + ".") }
        return parts.isEmpty ? "Last scan \(relativeDate(model.lastScan))." : parts.joined(separator: " ")
    }

    private var legend: some View {
        HStack(spacing: 18) {
            key(.primary.opacity(0.30), "In use", model.disk.used - model.totalReclaimable)
            key(Theme.teal, "Can be cleared", model.totalReclaimable)
            key(.primary.opacity(0.12), "Free", model.disk.free)
        }
        .font(.caption)
    }

    private func key(_ color: Color, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(title).foregroundStyle(.secondary)
            Text(formatBytes(max(bytes, 0))).monospacedDigit()
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button { Task { await model.scan() } } label: {
                if model.isScanning { ProgressView().controlSize(.small).padding(.trailing, 2) }
                Text(model.isScanning ? "Scanning…" : "Scan now")
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
            .disabled(model.isScanning)
            if model.isScanning {
                Button(model.isCancelling ? "Cancelling…" : "Cancel") { model.cancelScan() }
                    .buttonStyle(.bordered)
                    .disabled(model.isCancelling)
                    .keyboardShortcut(".", modifiers: .command)
            }
            if !model.safeSuggestions.filter({ $0.items.isEmpty }).isEmpty {
                Button("Run all safe…") { model.runAllSafe() }.buttonStyle(.bordered)
                Button("Copy commands") { model.copyAllSafe() }.buttonStyle(.bordered)
            }
        }
        .controlSize(.regular)
    }
}

struct AccessNote: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.secondary)
            Text("Mail, Messages and other apps' data need Full Disk Access. Until you allow it they're skipped, never counted as empty.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("Open Settings") {
                if let url = URL(string: FullDiskAccess.settingsURL) { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
    }
}

// MARK: - The list: grouped, not tagged

struct SuggestionLists: View {
    @Bindable var model: AppModel
    @State private var showRiskHelp = false
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.visibleSuggestions.isEmpty {
                empty
            } else {
                toolbar
                if model.categoryFilter != nil {
                    group("Results", model.visibleSuggestions)
                } else {
                    if !model.startHere.isEmpty { group("Start here", model.startHere) }
                    if !model.moreToReview.isEmpty { group("More to review", model.moreToReview) }
                }
            }
        }
        // Arrow keys move through the rows, return or space opens one, left and right close and open, escape lets go.
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return, .space, .escape]) { press in
            handleKey(press.key)
        }
        .onChange(of: model.focusedSuggestionID) { listFocused = true }
    }

    private func handleKey(_ key: KeyEquivalent) -> KeyPress.Result {
        guard !model.navigableSuggestionIDs.isEmpty else { return .ignored }
        model.hoveredSuggestionID = nil
        model.keyboardNavigating = true
        switch key {
        case .downArrow: model.moveFocus(1)
        case .upArrow: model.moveFocus(-1)
        case .rightArrow: if let id = model.focusedSuggestionID { model.setExpanded(id, true) }
        case .leftArrow: if let id = model.focusedSuggestionID { model.setExpanded(id, false) }
        case .return, .space: if let id = model.focusedSuggestionID { model.toggleExpanded(id) }
        case .escape: model.focusedSuggestionID = nil; model.keyboardNavigating = false
        default: return .ignored
        }
        return .handled
    }

    private var empty: some View {
        EmptyState(symbol: model.isScanning ? "magnifyingglass" : "checkmark.seal",
                   title: model.isScanning ? "Scanning" : (model.lastScan == nil ? "Nothing scanned yet" : "Nothing to clean here"),
                   message: model.isScanning ? model.scanStatus : "Run a scan and DiskTidy ranks what you can safely clear.",
                   actionTitle: model.isScanning || model.lastScan != nil ? nil : "Scan now",
                   action: { Task { await model.scan() } })
            .frame(minHeight: 220)
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            Spacer()
            Button { showRiskHelp.toggle() } label: { Label("What do these labels mean?", systemImage: "questionmark.circle") }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
                .popover(isPresented: $showRiskHelp, arrowEdge: .bottom) { RiskHelp() }
            Menu {
                Button("All categories") { model.categoryFilter = nil }
                Divider()
                ForEach(model.categoryTotals, id: \.category) { t in
                    Button("\(t.category.label) (\(formatBytes(t.bytes)))") { model.categoryFilter = t.category }
                }
            } label: {
                Label(model.categoryFilter?.label ?? "All categories", systemImage: "line.3.horizontal.decrease")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private func group(_ title: String, _ items: [Suggestion]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(formatBytes(items.reduce(0) { $0 + $1.bytes })).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.bottom, 8)
            Divider()
            ForEach(items) { s in SuggestionRow(model: model, s: s) }
        }
    }
}

struct RiskHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Risk.allCases, id: \.self) { r in
                VStack(alignment: .leading, spacing: 2) {
                    RiskLabel(risk: r)
                    Text(r.meaning).font(.callout)
                }
            }
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
    }
}

struct CleanupFooter: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.hiddenCount > 0 {
                Button("\(model.hiddenCount) hidden. Show again") { model.resetHidden() }.buttonStyle(.link)
            }
            if !model.scanSkipped.isEmpty {
                Text("\(model.scanSkipped.count) folder\(model.scanSkipped.count == 1 ? " wasn't" : "s weren't") scanned (no access).")
            }
            Text("Last scan \(relativeDate(model.lastScan)). Next scan \(model.nextScan.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "when you open the app").")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Row

struct SuggestionRow: View {
    let model: AppModel
    let s: Suggestion
    @State private var copied = false
    @State private var selection: Set<String> = []
    @State private var hovering = false

    private var expanded: Bool { model.expandedSuggestionIDs.contains(s.id) }
    private var focused: Bool { model.keyboardNavigating && model.focusedSuggestionID == s.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded { details }
            Divider()
        }
        .background(expanded || focused ? Color.primary.opacity(0.045) : (hovering ? Color.primary.opacity(0.025) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Theme.control.opacity(0.75), lineWidth: 1.5).opacity(focused ? 1 : 0))
        .id(s.id)
        .onHover { inside in
            hovering = inside
            if inside { model.keyboardNavigating = false; model.hoveredSuggestionID = s.id } else if model.hoveredSuggestionID == s.id { model.hoveredSuggestionID = nil }
        }
        .onAppear { if selection.isEmpty { selection = Set(s.items.map(\.path)) } }
        .animation(.easeOut(duration: 0.2), value: expanded)
    }

    private var header: some View {
        Button { model.keyboardNavigating = false; model.focusedSuggestionID = s.id; model.toggleExpanded(s.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: s.category.symbol).foregroundStyle(.secondary).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(s.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        RiskLabel(risk: s.risk)
                    }
                    Text(s.detail).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 2).multilineTextAlignment(.leading)
                    if let note = metaNote {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    if let g = s.growth, g > 50 << 20 {
                        Text("Grew \(formatBytes(g)) since the last scan.").font(.caption).foregroundStyle(Theme.color(for: .review))
                    }
                }
                Spacer(minLength: 12)
                Text(s.bytes > 0 ? (s.estimated ? "≤ " : "") + formatBytes(s.bytes) : "Size unknown")
                    .font(.body.weight(.semibold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .padding(.vertical, 11)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "Back in minutes. Xcode is open right now." Shown only when there is something to say.
    private var metaNote: String? {
        var parts: [String] = []
        if let r = s.rebuild { parts.append(r.label) }
        if let busy = s.busyWith { parts.append("\(busy) is running now, so close it first") }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !s.items.isEmpty { ItemChecklist(model: model, items: s.items, selection: $selection) }
            Text(s.command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            if s.autoCleanable {
                Text("This one can run by itself after each scheduled scan. Turn that on in Settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            actions
        }
        .padding(.leading, 38)
        .padding(.trailing, 4)
        .padding(.bottom, 14)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if !s.items.isEmpty {
                let chosen = s.items.filter { selection.contains($0.path) }
                Button("Move \(chosen.count) to Trash (\(formatBytes(chosen.reduce(0) { $0 + $1.bytes })))") {
                    Task { await model.moveToTrash(chosen.map(\.path)) }
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(chosen.isEmpty)
            }
            Button(copied ? "Copied" : "Copy command") {
                model.copyToPasteboard(s.command)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            .buttonStyle(.bordered)
            Button("Run in Terminal") { model.runInTerminal(s.command) }.buttonStyle(.bordered)
            Spacer()
            Menu {
                Button("Snooze for 30 days") { model.snooze(s) }
                Button("Never suggest this") { model.neverSuggest(s) }
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Snooze or hide \(s.title)") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .controlSize(.regular)
    }
}

struct ItemChecklist: View {
    let model: AppModel
    let items: [SuggestionItem]
    @Binding var selection: Set<String>

    var body: some View {
        // Every item is listed (and selectable): nothing is trashed that the user couldn't see.
        ScrollView { list }
            .frame(height: min(CGFloat(items.count) * 44, 220))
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
                    Button { model.reveal(item.path) } label: { Image(systemName: "magnifyingglass").accessibilityLabel("Reveal \((item.path as NSString).lastPathComponent) in Finder") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Reveal in Finder")
                }
                .padding(.vertical, 5)
            }
        }
    }
}
