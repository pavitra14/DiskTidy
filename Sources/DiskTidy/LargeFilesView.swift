import SwiftUI
import Charts
import DiskTidyCore

struct LargeFilesView: View {
    @Bindable var model: AppModel
    @State private var minMB = 100
    @State private var olderDays = 0
    @State private var kind: FileKind?
    @State private var query = ""
    @FocusState private var filterFocused: Bool

    private var files: [LargeFile] {
        LargeFiles.filter(model.largeFiles, minBytes: Int64(minMB) << 20, olderThanDays: olderDays, kind: kind, query: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Large files", subtitle: "The biggest files from your last scan, by allocated size")
                filters
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
            Divider().opacity(0.5)
                .background(Button("Filter") { filterFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true))

            if model.explorerScan == nil {
                EmptyState(symbol: "doc.badge.ellipsis", title: "No scan yet",
                           message: "Large files come from the Explorer scan of your home folder.",
                           actionTitle: "Scan home folder", action: { Task { await model.startExplore(.home) } })
            } else if files.isEmpty {
                EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "No files match",
                           message: "Try a lower size, or clear the other filters.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(files.prefix(300)) { f in LargeFileRow(model: model, file: f) }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                }
            }
        }
    }

    private var filters: some View {
        HStack(spacing: 10) {
            Picker("Size", selection: $minMB) {
                Text("≥ 50 MB").tag(50); Text("≥ 100 MB").tag(100); Text("≥ 500 MB").tag(500); Text("≥ 1 GB").tag(1024)
            }.labelsHidden().fixedSize()
            Picker("Age", selection: $olderDays) {
                Text("Any age").tag(0); Text("Older than 30 days").tag(30); Text("Older than 90 days").tag(90); Text("Older than a year").tag(365)
            }.labelsHidden().fixedSize()
            Picker("Type", selection: $kind) {
                Text("All types").tag(FileKind?.none)
                ForEach(FileKind.allCases) { Text($0.label).tag(FileKind?.some($0)) }
            }.labelsHidden().fixedSize()
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter", text: $query).textFieldStyle(.plain).frame(width: 140).focused($filterFocused)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.quaternary.opacity(0.4), in: Capsule())
        }
    }
}

struct LargeFileRow: View {
    let model: AppModel
    let file: LargeFile
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: file.kind.symbol).foregroundStyle(Theme.color(for: file.kind)).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(shortPath((file.path as NSString).deletingLastPathComponent))
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 12)
            Text(file.modified.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
            Text(formatBytes(file.bytes)).font(.callout.weight(.semibold)).monospacedDigit().frame(width: 84, alignment: .trailing)
            HStack(spacing: 4) {
                Button { model.reveal(file.path) } label: { Image(systemName: "magnifyingglass") }.help("Reveal in Finder").accessibilityLabel("Reveal \(file.name) in Finder")
                Button { Task { await model.moveToTrash([file.path]) } } label: { Image(systemName: "trash") }.help("Move to Trash").accessibilityLabel("Move \(file.name) to the Trash")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .opacity(hovering ? 1 : 0.35)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Reveal in Finder") { model.reveal(file.path) }
            Button("Copy path") { model.copyToPasteboard(file.path) }
            Button("Move to Trash") { Task { await model.moveToTrash([file.path]) } }
        }
    }
}

// MARK: - Duplicates

struct DuplicatesView: View {
    @Bindable var model: AppModel

    private var reclaimable: Int64 { model.dupeGroups.reduce(0) { $0 + $1.reclaimable } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "Duplicates", subtitle: "Find identical files. Keep one, move the rest to the Trash.")
                setupCard
                if model.isFindingDupes {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(model.dupeStatus).foregroundStyle(.secondary)
                        Button("Cancel") { model.cancelDuplicates() }.buttonStyle(.bordered).keyboardShortcut(".", modifiers: .command)
                    }
                } else if model.dupeSearched && model.dupeGroups.isEmpty {
                    EmptyState(symbol: "checkmark.seal", title: "No duplicates found", message: "Files over 1 MB in those folders are all unique.")
                        .frame(minHeight: 200)
                } else if !model.dupeGroups.isEmpty {
                    summary
                    ForEach(model.dupeGroups) { g in DuplicateGroupCard(model: model, group: g) }
                }
            }
            .padding(24)
            .frame(maxWidth: 860).frame(maxWidth: .infinity)
        }
    }

    private var setupCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                if model.dupeRoots.isEmpty {
                    Text("Choose where to look. DiskTidy only reads the folders you pick.").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.dupeRoots, id: \.self) { Label(shortPath($0.path), systemImage: "folder").font(.callout) }
                    }
                }
                HStack(spacing: 8) {
                    Button("Choose folders…") { model.chooseDuplicateFolders() }.buttonStyle(.bordered)
                    Button("Find duplicates") { Task { await model.findDuplicates() } }
                        .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(model.dupeRoots.isEmpty || model.isFindingDupes)
                }
            }
        }
    }

    private var summary: some View {
        HStack {
            Text("\(model.dupeGroups.count) group\(model.dupeGroups.count == 1 ? "" : "s")").font(.headline)
            Text("up to \(formatBytes(reclaimable)) to reclaim").foregroundStyle(.secondary)
            Spacer()
        }
    }
}

struct DuplicateGroupCard: View {
    @Bindable var model: AppModel
    let group: DuplicateGroup

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(formatBytes(group.size)) × \(group.files.count)").font(.headline).monospacedDigit()
                    Text("up to \(formatBytes(group.reclaimable))").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Keep selected, Trash the rest") { Task { await model.trashDuplicates(group) } }.buttonStyle(.borderedProminent).tint(Theme.accent)
                    Menu {
                        Button("Replace the others with clones…") { Task { await model.replaceWithClones(group) } }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("More ways to clean up these copies") }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                ForEach(group.files) { f in fileRow(f) }
            }
        }
    }

    private func fileRow(_ f: DuplicateFile) -> some View {
        let keep = model.keepPath(for: group) == f.path
        return Button { model.dupeKeep[group.id] = f.path } label: {
            HStack(spacing: 10) {
                Image(systemName: keep ? "largecircle.fill.circle" : "circle").foregroundStyle(keep ? Theme.teal : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text((f.path as NSString).lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text(shortPath((f.path as NSString).deletingLastPathComponent)).font(.caption).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.head)
                }
                Spacer()
                Text(Date(timeIntervalSince1970: f.mtime).formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                if keep { Text("Keep").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent) }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Changes

struct ChangesView: View {
    @Bindable var model: AppModel

    private var grew: [FolderChange] { model.changes.filter { $0.delta > 0 } }
    private var shrank: [FolderChange] { model.changes.filter { $0.delta < 0 } }
    private var maxDelta: Double { Double(model.changes.map { abs($0.delta) }.max() ?? 1) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "Changes", subtitle: subtitle)
                if model.history.count >= 2 { FreeSpaceChart(model: model) }
                if model.changeRange == nil {
                    EmptyState(symbol: "chart.line.uptrend.xyaxis", title: "Needs two scans",
                               message: "DiskTidy compares your home folder between scans to show what grew. The first scan is the baseline: scan again later (or let the weekly scan do it).",
                               actionTitle: "Scan now", action: { Task { await model.scan() } })
                        .frame(minHeight: 260)
                } else if model.changes.isEmpty {
                    EmptyState(symbol: "equal.circle", title: "Nothing changed much", message: "No folder grew or shrank by 10 MB or more.")
                        .frame(minHeight: 200)
                } else {
                    if !grew.isEmpty { group(title: "Grew", symbol: "arrow.up.right", color: Theme.color(for: .review), items: grew) }
                    if !shrank.isEmpty { group(title: "Shrank", symbol: "arrow.down.right", color: Theme.color(for: .safe), items: shrank) }
                }
            }
            .padding(24)
            .frame(maxWidth: 860).frame(maxWidth: .infinity)
        }
    }

    private var subtitle: String {
        guard let r = model.changeRange else { return "What grew between scans" }
        return "Since \(r.old.finished.formatted(date: .abbreviated, time: .shortened)). Folders skipped in either scan are left out."
    }

    private func group(title: String, symbol: String, color: Color, items: [FolderChange]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: symbol).font(.headline).foregroundStyle(color)
                ForEach(items) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(shortPath(c.path)).font(.callout).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Text((c.delta >= 0 ? "+" : "−") + formatBytes(abs(c.delta))).font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(color)
                            Button { model.reveal(c.path) } label: { Image(systemName: "magnifyingglass.circle").accessibilityLabel("Reveal in Finder") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Reveal in Finder")
                        }
                        SizeBar(fraction: Double(abs(c.delta)) / maxDelta, color: color, height: 4)
                    }
                }
            }
        }
    }
}

// MARK: - System Data

struct SystemDataView: View {
    @Bindable var model: AppModel

    private let palette = Theme.chartPalette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "System Data", subtitle: "What usually fills the catch-all bucket in macOS storage settings")
                if let r = model.systemData {
                    overview(r)
                    items(r)
                    notes(r)
                } else if model.isAnalyzingSystem {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Measuring…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    EmptyState(symbol: "internaldrive", title: "See what's in System Data",
                               message: "Measures caches, logs, temp files, swap, simulators and more.",
                               actionTitle: "Analyze", action: { Task { await model.analyzeSystemData() } })
                        .frame(minHeight: 260)
                }
            }
            .padding(24)
            .frame(maxWidth: 860).frame(maxWidth: .infinity)
        }
        .task { if model.systemData == nil && !model.isPreview { await model.analyzeSystemData() } }
    }

    private func overview(_ r: SystemDataReport) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(formatBytes(r.measuredBytes)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                    Text("measured of \(formatBytes(r.disk.used)) used").foregroundStyle(.secondary)
                    Spacer()
                }
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(r.items.compactMap { i in i.bytes.map { (i, $0) } }.enumerated()), id: \.offset) { n, pair in
                            Rectangle().fill(palette[n % palette.count])
                                .frame(width: max(3, geo.size.width * Double(pair.1) / Double(max(r.measuredBytes, 1))))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 12)
            }
        }
    }

    private func items(_ r: SystemDataReport) -> some View {
        Card {
            VStack(spacing: 12) {
                ForEach(Array(r.items.enumerated()), id: \.element.id) { n, item in
                    HStack(spacing: 12) {
                        Circle().fill(palette[n % palette.count]).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.label).font(.callout.weight(.medium))
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let b = item.bytes { Text(formatBytes(b)).font(.callout).monospacedDigit() }
                        else { Text("Needs Full Disk Access").font(.caption.weight(.semibold)).foregroundStyle(Theme.color(for: .review)) }
                    }
                }
            }
        }
    }

    private func notes(_ r: SystemDataReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if r.disk.purgeable > 0 {
                note(symbol: "wand.and.stars", title: "\(formatBytes(r.disk.purgeable)) is purgeable",
                     text: "macOS counts this as free: it removes it on its own when space is needed, so there's nothing to do.")
            }
            if r.snapshotCount > 0 {
                note(symbol: "clock.arrow.circlepath", title: "\(r.snapshotCount) Time Machine local snapshot\(r.snapshotCount == 1 ? "" : "s")",
                     text: "Their size can't be measured. macOS frees them automatically when space runs low.")
            }
            note(symbol: "info.circle", title: "What this can't see",
                 text: "Parts of System Data are protected or unmeasurable: the Spotlight index, system updates and other users' data. The numbers above are lower bounds.")
        }
    }

    private func note(symbol: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}


// MARK: - Free space over time

/// Free space at each scan, with real axes. It lives on Changes, where the question is "what happened".
struct FreeSpaceChart: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Free space").font(.headline)
            let values = model.history.map { Double($0.free) / 1e9 }
            let lo = (values.min() ?? 0).rounded(.down) - 4
            let hi = (values.max() ?? 1).rounded(.up) + 4
            Chart(model.history) { p in
                AreaMark(x: .value("Date", p.date), yStart: .value("Floor", lo), yEnd: .value("Free", Double(p.free) / 1e9))
                    .foregroundStyle(Theme.teal.opacity(0.12))
                LineMark(x: .value("Date", p.date), y: .value("Free", Double(p.free) / 1e9))
                    .foregroundStyle(Theme.teal).interpolationMethod(.monotone)
                PointMark(x: .value("Date", p.date), y: .value("Free", Double(p.free) / 1e9))
                    .foregroundStyle(Theme.teal).symbolSize(26)
            }
            .chartYScale(domain: lo...hi)
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine()
                    AxisValueLabel { if let gb = v.as(Double.self) { Text("\(Int(gb)) GB") } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 150)
            if let t = model.trendText { Text(t + ".").font(.callout).foregroundStyle(.secondary) }
            if let g = model.fastestGrower, let growth = g.growth {
                Text("Fastest growing: \(g.title), up \(formatBytes(growth)).").font(.callout).foregroundStyle(Theme.color(for: .review))
            }
        }
    }
}
