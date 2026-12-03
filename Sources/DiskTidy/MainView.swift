import SwiftUI
import DiskTidyCore

struct MainView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
                .frame(width: 214)
                .background(.regularMaterial)
            Divider()
            ZStack(alignment: .bottom) {
                DetailView(model: model)
                if let toast = model.toast {
                    ToastView(toast: toast, undo: { let r = toast.undoRecords; Task { await model.undo(r) } }, dismiss: model.dismissToast)
                        .padding(.bottom, 22)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 940, minHeight: 620)
        .tint(Theme.control)
        .onChange(of: model.settings) { model.saveSettings() }
        .onAppear {
            // A menu bar app becomes a regular app while its window is open, so menus and ⌘ shortcuts work.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            model.refreshAccessState()
        }
        // onDisappear is not a reliable signal that a window closed (the Dock icon would stay for good),
        // so listen for the window's own close.
        .background(WindowCloseObserver { NSApp.setActivationPolicy(.accessory) })
    }
}

/// Calls `onClose` when the window hosting this view is closed.
struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView { ObserverView(onClose: onClose) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ObserverView: NSView {
        private let onClose: () -> Void
        private var token: NSObjectProtocol?

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token { NotificationCenter.default.removeObserver(token); self.token = nil }
            guard let window else { return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [onClose] _ in
                onClose()
            }
        }

        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
}

struct DetailView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            switch model.section {
            case .cleanup: CleanupView(model: model)
            case .projects: ProjectsView(model: model)
            case .explorer: ExplorerView(model: model)
            case .treemap: TreemapView(model: model)
            case .largeFiles: LargeFilesView(model: model)
            case .duplicates: DuplicatesView(model: model)
            case .changes: ChangesView(model: model)
            case .systemData: SystemDataView(model: model)
            case .settings: SettingsView(model: model)
            }
        }
        .id(model.section)
        .transition(.opacity)
    }
}

struct Sidebar: View {
    @Bindable var model: AppModel

    private let main: [AppSection] = [.cleanup, .projects, .explorer, .treemap, .largeFiles, .duplicates, .changes, .systemData]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                AppIconImage(size: 30)
                Text("DiskTidy").font(.title3.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 14)

            ForEach(main) { s in item(s) }
            Spacer()
            diskSummary
            item(.settings)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
    }

    private func item(_ s: AppSection) -> some View {
        let selected = model.section == s
        return Button { withAnimation(.snappy(duration: 0.2)) { model.section = s } } label: {
            HStack(spacing: 10) {
                Image(systemName: s.symbol).frame(width: 20).foregroundStyle(selected ? Theme.teal : Color.secondary)
                Text(s.title).font(.callout.weight(selected ? .semibold : .regular))
                Spacer()
                if let badge = badge(for: s) { Text(badge).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(selected ? Theme.teal.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func badge(for s: AppSection) -> String? {
        switch s {
        case .cleanup: model.totalFound > 0 ? formatBytes(model.totalFound) : nil
        case .projects: model.projectBuildBytes > 0 ? formatBytes(model.projectBuildBytes) : nil
        case .duplicates: model.dupeGroups.isEmpty ? nil : "\(model.dupeGroups.count)"
        case .changes: model.changes.isEmpty ? nil : "\(model.changes.count)"
        default: nil
        }
    }

    private var diskSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            SizeBar(fraction: model.disk.total > 0 ? Double(model.disk.used) / Double(model.disk.total) : 0, color: Theme.teal, height: 5)
            Text("\(formatBytes(model.disk.free)) free of \(formatBytes(model.disk.total))")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}
