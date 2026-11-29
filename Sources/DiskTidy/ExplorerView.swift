import SwiftUI
import DiskTidyCore

struct ExplorerView: View {
    @Bindable var model: AppModel
    @State private var selection: Set<String> = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ExplorerHeader(model: model)
            Divider().opacity(0.5)
            if model.isExploring {
                ScanProgressCard(model: model)
            } else if model.explorerScan == nil {
                EmptyState(symbol: "folder.badge.questionmark", title: "Measure your disk",
                           message: "Scan once to browse every folder by size, drill down, and move things to the Trash. Your home folder takes a few seconds.",
                           actionTitle: "Scan home folder", action: { Task { await model.startExplore(.home) } })
            } else {
                list
                if !selection.isEmpty { SelectionBar(model: model, selection: $selection) }
            }
        }
        .onChange(of: model.explorerPath) { selection = [] }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if !model.explorerSkipped.isEmpty { SkippedNote(model: model) }
                    if model.explorerStale { StaleNote(model: model) }
                    ForEach(model.explorerEntries) { e in
                        FolderRow(entry: e, total: model.explorerTotal, selected: selection.contains(e.path))
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { if e.isDirectory { model.openFolder(e.path) } }
                            .onTapGesture { toggle(e) }
                            .contextMenu { menu(for: e) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .focusable()
            .focused($focused)
            .onKeyPress(.return) {
                if let p = selection.first, let e = model.entry(forPath: p), e.isDirectory { model.openFolder(e.path); return .handled }
                return .ignored
            }
            .onKeyPress(.leftArrow) { model.goUp(); return model.canGoUp ? .handled : .ignored }
        }
    }

    private func toggle(_ e: FolderEntry) {
        guard !e.isOther else { return }
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(e.path) { selection.remove(e.path) } else { selection.insert(e.path) }
        } else {
            selection = [e.path]
        }
        focused = true
    }

    @ViewBuilder private func menu(for e: FolderEntry) -> some View {
        if !e.isOther {
            if e.isDirectory { Button("Open") { model.openFolder(e.path) } }
            Button("Reveal in Finder") { model.reveal(e.path) }
            Button("Copy path") { model.copyToPasteboard(e.path) }
            if e.isDirectory { Button("Scan this folder") { Task { await model.startExplore(.folder(e.path)) } } }
            Divider()
            Button("Move to Trash") { Task { await model.moveToTrash([e.path]) } }
        }
    }
}

// MARK: - Header

struct ExplorerHeader: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SectionTitle(title: "Explorer", subtitle: subtitle)
                Spacer()
                scopeMenu
            }
            if model.explorerScan != nil { FolderBreadcrumb(model: model) }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var subtitle: String {
        guard let scan = model.explorerScan else { return "Browse every folder by size" }
        var text = "\(formatBytes(scan.totalBytes)) in \(scan.fileCount.formatted()) files · scanned \(relativeDate(scan.finished))"
        // "Entire disk" walks the Data volume (where your files live); the sealed, read-only system volume isn't included.
        if scan.root == "/" { text += " · excludes the read-only system volume" }
        return text
    }

    private var scopeMenu: some View {
        Menu {
            Button("Home folder") { Task { await model.startExplore(.home) } }
            Button("Entire disk") { Task { await model.startExplore(.wholeDisk) } }
            let drives = model.volumes.filter { !$0.isBoot }
            if !drives.isEmpty {
                Divider()
                ForEach(drives) { v in Button("\(v.name) (\(formatBytes(v.total)))") { Task { await model.startExplore(.folder(v.path)) } } }
                Divider()
            }
            Button("Choose folder…") { Task { await model.chooseFolderAndExplore() } }
        } label: {
            Label(model.explorerScan == nil ? "Scan" : "Rescan", systemImage: "arrow.clockwise")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.isExploring)
    }
}

struct FolderBreadcrumb: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Button { model.goUp() } label: { Image(systemName: "chevron.left").font(.callout.weight(.semibold)) }
                .buttonStyle(.plain)
                .disabled(!model.canGoUp)
                .opacity(model.canGoUp ? 1 : 0.3)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .help("Up one folder (⌘↑)")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    let crumbs = model.breadcrumbs
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                        Button(c.name) { model.openFolder(c.path) }
                            .buttonStyle(.plain)
                            .font(.callout.weight(i == crumbs.count - 1 ? .semibold : .regular))
                            .foregroundStyle(i == crumbs.count - 1 ? Color.primary : Color.secondary)
                        if i < crumbs.count - 1 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    }
                }
            }
            Spacer(minLength: 8)
            Text(formatBytes(model.explorerTotal)).font(.callout.weight(.semibold)).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.35), in: Capsule())
    }
}

// MARK: - Rows

struct FolderRow: View {
    let entry: FolderEntry
    let total: Int64
    let selected: Bool
    @State private var hovering = false

    private var fraction: Double { total > 0 ? Double(entry.bytes) / Double(total) : 0 }
    private var tint: Color { entry.isOther ? .gray : (entry.isDirectory ? Theme.teal : Theme.color(for: entry.kind)) }

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: entry.isOther ? "ellipsis" : (entry.isDirectory ? "folder.fill" : entry.kind.symbol), color: tint, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.callout.weight(entry.isDirectory ? .medium : .regular)).lineLimit(1).truncationMode(.middle)
                SizeBar(fraction: fraction, color: tint, height: 4)
            }
            Text(percent).font(.caption).foregroundStyle(.tertiary).monospacedDigit().frame(width: 44, alignment: .trailing)
            Text(formatBytes(entry.bytes)).font(.callout).monospacedDigit().frame(width: 84, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .opacity(entry.isDirectory ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(selected ? Theme.teal.opacity(0.16) : (hovering ? Color.primary.opacity(0.05) : .clear),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering = $0 }
    }

    private var percent: String {
        fraction >= 0.1 ? "\(Int((fraction * 100).rounded()))%" : (fraction >= 0.01 ? String(format: "%.1f%%", fraction * 100) : "<1%")
    }
}

struct SelectionBar: View {
    @Bindable var model: AppModel
    @Binding var selection: Set<String>

    private var chosen: [FolderEntry] { model.explorerEntries.filter { selection.contains($0.path) } }

    var body: some View {
        HStack(spacing: 10) {
            Text("\(chosen.count) selected · \(formatBytes(chosen.reduce(0) { $0 + $1.bytes }))")
                .font(.callout.weight(.medium)).monospacedDigit()
            Spacer()
            if chosen.count == 1, let one = chosen.first {
                Button("Reveal") { model.reveal(one.path) }.buttonStyle(.soft)
            }
            Button("Move to Trash") {
                let paths = chosen.map(\.path)
                selection = []
                Task { await model.moveToTrash(paths) }
            }
            .buttonStyle(.softProminent)
            .keyboardShortcut(.delete, modifiers: .command)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct SkippedNote: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(Theme.color(for: .review))
            Text("\(model.explorerSkipped.count) folder\(model.explorerSkipped.count == 1 ? "" : "s") weren't scanned (no access). Their size isn't included.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if !model.fullDiskAccess {
                Button("Grant access") { if let u = URL(string: FullDiskAccess.settingsURL) { NSWorkspace.shared.open(u) } }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(10)
        .background(Theme.color(for: .review).opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 6)
    }
}

struct StaleNote: View {
    let model: AppModel

    var body: some View {
        HStack {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
            Text("Items were restored since the last scan, so sizes may be off.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Rescan") { Task { await model.startExplore(model.explorerScope) } }.buttonStyle(.link).font(.caption)
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 6)
    }
}

struct ScanProgressCard: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Measuring…").font(.headline)
            if let p = model.exploreProgress {
                Text("\(p.files.formatted()) files · \(formatBytes(p.bytes))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Text(shortPath(p.current)).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 420)
            } else {
                Text("Starting…").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Treemap

struct TreemapView: View {
    @Bindable var model: AppModel
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Treemap", subtitle: "Area is proportional to size. Click a folder to go inside.")
                if model.explorerScan != nil { FolderBreadcrumb(model: model) }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)

            if model.explorerScan == nil {
                EmptyState(symbol: "square.grid.3x3", title: "Nothing to draw yet",
                           message: "Measure your disk in the Explorer first. The treemap uses the same scan.",
                           actionTitle: "Scan home folder", action: { Task { await model.startExplore(.home) } })
            } else {
                GeometryReader { geo in
                    tiles(in: CGRect(origin: .zero, size: geo.size))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                infoBar
            }
        }
    }

    private func tiles(in rect: CGRect) -> some View {
        let laid = Treemap.layout(model.treemapItems, in: rect)
        return ZStack(alignment: .topLeading) {
            ForEach(laid) { tile in
                TreemapTileView(tile: tile, entry: model.entry(forPath: tile.id), hovered: hovered == tile.id)
                    .onHover { inside in hovered = inside ? tile.id : (hovered == tile.id ? nil : hovered) }
                    .onTapGesture { if let e = model.entry(forPath: tile.id), e.isDirectory { model.openFolder(e.path) } }
                    .contextMenu {
                        if let e = model.entry(forPath: tile.id) {
                            Button("Reveal in Finder") { model.reveal(e.path) }
                            Button("Move to Trash") { Task { await model.moveToTrash([e.path]) } }
                        }
                    }
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
    }

    private var infoBar: some View {
        let item = model.treemapItems.first { $0.id == hovered }
        return HStack {
            if let item {
                Text(item.label).font(.callout.weight(.semibold)).lineLimit(1)
                Text(formatBytes(Int64(item.value))).monospacedDigit().foregroundStyle(.secondary)
                Text("\(Int((item.value / Double(max(model.explorerTotal, 1)) * 100).rounded()))% of this folder").foregroundStyle(.tertiary)
            } else {
                Text("Hover a tile for details").foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 24).padding(.vertical, 10)
        .frame(height: 40)
    }
}

struct TreemapTileView: View {
    let tile: TreemapTile
    let entry: FolderEntry?
    let hovered: Bool

    private var color: Color {
        guard let e = entry else { return .gray }
        if e.isDirectory {
            let palette: [Color] = [Theme.teal, Theme.indigo, Color(red: 0.12, green: 0.66, blue: 0.82), Color(red: 0.55, green: 0.36, blue: 0.93),
                                    Color(red: 0.20, green: 0.74, blue: 0.43), Color(red: 0.36, green: 0.42, blue: 0.95)]
            // A stable hash: hashValue is randomised per launch, which would reshuffle colours every time.
            let stable = e.name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            return palette[stable % palette.count]
        }
        return Theme.color(for: e.kind)
    }

    var body: some View {
        let r = tile.rect.insetBy(dx: 1.5, dy: 1.5)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(hovered ? 1 : 0.85), color.opacity(hovered ? 0.8 : 0.6)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if r.width > 70 && r.height > 36 {
                VStack(alignment: .leading, spacing: 1) {
                    Text(tile.item.label).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(formatBytes(Int64(tile.item.value))).font(.caption2).monospacedDigit().opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(8)
            }
        }
        .frame(width: max(r.width, 0), height: max(r.height, 0))
        .offset(x: r.minX, y: r.minY)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}
