import SwiftUI
import DiskTidyCore

/// Everything under the code folders, grouped by project: what a project costs, and which part of it a
/// build tool will bring back.
struct ProjectsView: View {
    @Bindable var model: AppModel
    @State private var idleOnly = false

    private var cutoff: Date { Date().addingTimeInterval(-Double(model.settings.projectStaleDays) * 86_400) }

    private func isIdle(_ p: DevProject) -> Bool { (p.lastActivity ?? .distantFuture) < cutoff }

    private var shown: [DevProject] {
        idleOnly ? model.projects.filter { isIdle($0) && !$0.artifacts.isEmpty } : model.projects
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Projects", subtitle: summary)
                Picker("Show", selection: $idleOnly) {
                    Text("All projects").tag(false)
                    Text("Idle \(model.settings.projectStaleDays)+ days").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
            Divider().opacity(0.5)
            content
        }
    }

    private var summary: String {
        guard !model.projects.isEmpty else { return "Repositories and build output under your code folders" }
        let build = model.projects.reduce(Int64(0)) { $0 + $1.artifactBytes }
        let git = model.projects.reduce(Int64(0)) { $0 + $1.gitBytes }
        return "\(model.projects.count) projects, \(formatBytes(build)) of build output you can regenerate, \(formatBytes(git)) of git history"
    }

    @ViewBuilder private var content: some View {
        if model.projects.isEmpty {
            EmptyState(symbol: "shippingbox", title: "No projects found",
                       message: "DiskTidy looks in ~/code, ~/Developer, ~/Projects, ~/dev, ~/src, ~/work, ~/repos and ~/Sites.",
                       actionTitle: "Scan now", action: { Task { await model.scan() } })
        } else if shown.isEmpty {
            EmptyState(symbol: "checkmark.circle", title: "Nothing idle",
                       message: "Every project with build output has been touched in the last \(model.settings.projectStaleDays) days.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { p in ProjectRow(model: model, project: p, idle: isIdle(p)) }
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
    }
}

struct ProjectRow: View {
    let model: AppModel
    let project: DevProject
    let idle: Bool
    @State private var expanded = false
    @State private var selection: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded { details }
            Divider()
        }
        .onAppear {
            // An idle project starts with its Safe build output ticked; an active one starts with nothing.
            if selection.isEmpty, idle { selection = Set(project.artifacts.filter { $0.risk == .safe }.map(\.path)) }
        }
        .animation(.easeOut(duration: 0.2), value: expanded)
    }

    private var idleText: String {
        guard let d = project.lastActivity else { return "Activity unknown" }
        let days = max(0, Int(Date().timeIntervalSince(d) / 86_400))
        return days == 0 ? "Active today" : "Untouched for \(days) day\(days == 1 ? "" : "s")"
    }

    private var header: some View {
        Button { expanded.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: project.isRepo ? "arrow.triangle.branch" : "folder").foregroundStyle(.secondary).frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(project.name).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text("\(shortPath(project.path)). \(idleText).").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    CompositionBar(source: project.sourceBytes, build: project.artifactBytes, git: project.gitBytes)
                        .frame(maxWidth: 360)
                    Text(legend).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Text(formatBytes(project.totalBytes)).font(.body.weight(.semibold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .padding(.vertical, 11).padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var legend: String {
        var parts = ["Source \(formatBytes(project.sourceBytes))"]
        if project.artifactBytes > 0 { parts.append("build output \(formatBytes(project.artifactBytes))") }
        if project.gitBytes > 0 { parts.append("git \(formatBytes(project.gitBytes))") }
        return parts.joined(separator: ", ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if project.artifacts.isEmpty {
                Text("No regenerable build output found in this project.").font(.callout).foregroundStyle(.secondary)
            } else {
                artifactList
            }
            ForEach(project.configNotes, id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(Theme.color(for: .review))
            }
            actions
        }
        .padding(.leading, 38).padding(.trailing, 4).padding(.bottom, 14)
    }

    private var artifactList: some View {
        VStack(spacing: 0) {
            ForEach(project.artifacts) { a in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(get: { selection.contains(a.path) },
                                             set: { on in if on { selection.insert(a.path) } else { selection.remove(a.path) } }))
                        .toggleStyle(.checkbox).labelsHidden()
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(a.kind).font(.callout)
                            if a.risk != .safe { RiskLabel(risk: a.risk) }
                        }
                        Text("\(a.rebuild.label). \(a.hint)").font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer()
                    Text(formatBytes(a.bytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Button { model.reveal(a.path) } label: { Image(systemName: "magnifyingglass").accessibilityLabel("Reveal \(a.kind) in Finder") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Reveal in Finder")
                }
                .padding(.vertical, 5)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            let chosen = project.artifacts.filter { selection.contains($0.path) }
            if !project.artifacts.isEmpty {
                Button("Move \(chosen.count) to Trash (\(formatBytes(chosen.reduce(0) { $0 + $1.bytes })))") {
                    Task { await model.moveToTrash(chosen.map(\.path)) }
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(chosen.isEmpty)
            }
            Button("Reveal project") { model.reveal(project.path) }.buttonStyle(.bordered)
            Spacer()
        }
        .controlSize(.regular)
    }
}

/// Source, build output and git history as one proportional bar.
struct CompositionBar: View {
    let source: Int64
    let build: Int64
    let git: Int64

    var body: some View {
        GeometryReader { geo in
            let total = max(1, Double(source + build + git))
            HStack(spacing: 1) {
                segment(source, total, geo.size.width, Theme.teal)
                segment(build, total, geo.size.width, Theme.color(for: .review))
                segment(git, total, geo.size.width, Color.gray.opacity(0.55))
            }
        }
        .frame(height: 5)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    @ViewBuilder private func segment(_ bytes: Int64, _ total: Double, _ width: CGFloat, _ color: Color) -> some View {
        if bytes > 0 { Rectangle().fill(color).frame(width: max(2, width * Double(bytes) / total)) }
    }
}
