import SwiftUI
import DiskTidyCore

/// `Category` alone is ambiguous in an app target (Objective-C has one too).
typealias Category = DiskTidyCore.Category

/// One flat accent, semantic risk colours, no violet, no gradients in the interface (the gradient lives
/// in the app icon). Everything else is system materials and system controls, so it follows light and
/// dark and the platform's own look automatically.
enum Theme {
    /// Deep enough for white text on it (about 5.5:1). Used for filled controls via `.tint`.
    static let accent = Color(red: 0.059, green: 0.463, blue: 0.431)
    /// Tint for everything that isn't a filled button (menus, switches, checkboxes, links): a brighter teal
    /// on dark backgrounds and the deep one on light, so it stays readable in both.
    static let control = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.18, green: 0.83, blue: 0.75, alpha: 1)
            : NSColor(red: 0.059, green: 0.463, blue: 0.431, alpha: 1)
    })
    /// The lighter teal, for tints, bars and symbols.
    static let teal = Color(red: 0.078, green: 0.722, blue: 0.651)

    /// A colour that switches with the appearance. Text colours must clear 4.5:1 on the window background in
    /// both modes, so light and dark are chosen separately, not shared.
    static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }

    /// Risk and growth text. Measured contrast: light 5.0 to 6.6:1 (on white and on the grey window),
    /// dark 5.4 to 8.1:1. The earlier single set failed in both modes (2.7 to 3.4:1).
    static func color(for risk: Risk) -> Color {
        switch risk {
        case .safe: adaptive(light: (0.05, 0.42, 0.20), dark: (0.30, 0.80, 0.50))
        case .review: adaptive(light: (0.58, 0.33, 0.00), dark: (0.97, 0.70, 0.20))
        case .careful: adaptive(light: (0.74, 0.13, 0.13), dark: (0.98, 0.45, 0.45))
        }
    }

    static func color(for category: Category) -> Color {
        switch category {
        case .system: Color(red: 0.42, green: 0.48, blue: 0.58)
        case .devtools: Color(red: 0.24, green: 0.52, blue: 0.92)
        case .ai: Color(red: 0.88, green: 0.32, blue: 0.50)
        case .apps: Color(red: 0.93, green: 0.45, blue: 0.28)
        case .downloads: Color(red: 0.10, green: 0.66, blue: 0.80)
        case .projects: Color(red: 0.20, green: 0.68, blue: 0.40)
        case .backups: Color(red: 0.88, green: 0.58, blue: 0.14)
        case .other: Color.gray
        }
    }

    static func color(for kind: FileKind) -> Color {
        switch kind {
        case .video: Color(red: 0.90, green: 0.30, blue: 0.40)
        case .audio: Color(red: 0.88, green: 0.32, blue: 0.62)
        case .image: Color(red: 0.10, green: 0.66, blue: 0.80)
        case .archive: Color(red: 0.88, green: 0.58, blue: 0.14)
        case .diskImage: Color(red: 0.24, green: 0.52, blue: 0.92)
        case .document: Color(red: 0.20, green: 0.68, blue: 0.40)
        case .code: Color(red: 0.50, green: 0.56, blue: 0.66)
        case .other: Color.gray
        }
    }

    /// A restrained set for charts and the treemap. No violet.
    static let chartPalette: [Color] = [
        Color(red: 0.08, green: 0.62, blue: 0.56), Color(red: 0.24, green: 0.52, blue: 0.92), Color(red: 0.10, green: 0.66, blue: 0.80),
        Color(red: 0.20, green: 0.68, blue: 0.40), Color(red: 0.88, green: 0.58, blue: 0.14), Color(red: 0.45, green: 0.52, blue: 0.64),
    ]
}

extension Risk {
    /// What the label means, in the user's terms. Shown as a tooltip and in the "What do these mean?" popover.
    var meaning: String {
        switch self {
        case .safe: "Rebuilds by itself. Nothing you made is lost."
        case .review: "Probably fine, but look at what's in it first."
        case .careful: "Can delete something you want to keep."
        }
    }
}

// MARK: - Surfaces

/// A grouped container for settings and other sets of distinct things. Rows inside are separated by
/// hairlines, not by more boxes.
struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Plain coloured word for a risk level: no capsule, no icon.
struct RiskLabel: View {
    let risk: Risk

    var body: some View {
        Text(risk.label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.color(for: risk))
            .help(risk.meaning)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderedProminent).tint(Theme.accent).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}

// MARK: - Data display

/// The signature: one bar for the whole disk. What's in use, what you can clear (one segment per
/// suggestion, so hovering a row in the list lights its slice), and what's free.
struct StorageBar: View {
    struct Segment: Identifiable { let id: String; let bytes: Int64 }

    let total: Int64
    let used: Int64
    let clearable: [Segment]
    var highlighted: String?
    var height: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let totalD = Double(max(total, 1))
            let clearableBytes = clearable.reduce(Int64(0)) { $0 + $1.bytes }
            let inUse = max(used - clearableBytes, 0)
            // Dim the others only when the hovered row is itself one of the slices. Hovering a Review or
            // Careful row (not on the bar) must leave the bar alone.
            let focusing = highlighted.map { id in clearable.contains { $0.id == id } } ?? false
            HStack(spacing: 1.5) {
                Rectangle().fill(.primary.opacity(0.30)).frame(width: width * Double(inUse) / totalD)
                ForEach(clearable) { seg in
                    Rectangle()
                        .fill(Theme.teal.opacity(!focusing || highlighted == seg.id ? 1 : 0.35))
                        .frame(width: max(2, width * Double(seg.bytes) / totalD))
                }
                Rectangle().fill(.primary.opacity(0.07))
            }
            .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.18), value: highlighted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk usage")
        .accessibilityValue("\(formatBytes(used)) in use, \(formatBytes(clearable.reduce(0) { $0 + $1.bytes })) can be cleared, \(formatBytes(max(total - used, 0))) free")
    }
}

/// A horizontal bar showing `fraction` of its width.
struct SizeBar: View {
    let fraction: Double
    var color: Color = Theme.teal
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.07))
                Capsule().fill(color).frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

struct SectionTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title2.weight(.semibold))
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Toast

struct ToastView: View {
    let toast: Toast
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.color(for: .review) : Theme.color(for: .safe))
            Text(toast.message).font(.callout).lineLimit(2)
            if toast.canUndo { Button("Undo", action: undo).buttonStyle(.bordered).controlSize(.small) }
            Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError = false
    var undoRecords: [TrashRecord] = []
    var canUndo: Bool { !undoRecords.isEmpty }
}

// MARK: - The app's own icon

/// The real app icon (bundled in the app, or read from the repo when running from source), not a
/// symbol on a gradient pretending to be one.
struct AppIconImage: View {
    var size: CGFloat = 30

    var body: some View {
        if let image = Self.load() {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "internaldrive").font(.system(size: size * 0.6)).frame(width: size, height: size)
        }
    }

    private static func load() -> NSImage? {
        if Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil, let img = NSApp?.applicationIconImage, img.isValid {
            return img
        }
        // Running from source (previews, `swift run`): find Branding/icon.png above the executable.
        var dir = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<8 {
            let c = dir.appendingPathComponent("Branding/icon.png")
            if FileManager.default.fileExists(atPath: c.path) { return NSImage(contentsOf: c) }
            dir.deleteLastPathComponent()
        }
        return nil
    }
}

// MARK: - Formatting helpers

func relativeDate(_ date: Date?) -> String {
    guard let date else { return "never" }
    return date.formatted(.relative(presentation: .named))
}

func shortPath(_ path: String) -> String { Env.live.abbreviate(path) }
