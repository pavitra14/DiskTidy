import SwiftUI
import DiskTidyCore

/// `Category` alone is ambiguous in an app target (Objective-C has one too).
typealias Category = DiskTidyCore.Category

/// One accent (the teal→indigo of the app icon), semantic risk colours, and a handful of small
/// building blocks. Everything else is system materials, so it follows light/dark automatically.
enum Theme {
    static let teal = Color(red: 0.078, green: 0.722, blue: 0.651)
    static let indigo = Color(red: 0.263, green: 0.220, blue: 0.792)
    static let accentGradient = LinearGradient(colors: [teal, indigo], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func color(for risk: Risk) -> Color {
        switch risk {
        case .safe: Color(red: 0.20, green: 0.74, blue: 0.43)
        case .review: Color(red: 0.95, green: 0.62, blue: 0.07)
        case .careful: Color(red: 0.93, green: 0.27, blue: 0.27)
        }
    }

    static func color(for category: Category) -> Color {
        switch category {
        case .system: Color(red: 0.42, green: 0.48, blue: 0.62)
        case .devtools: Color(red: 0.36, green: 0.42, blue: 0.95)
        case .ai: Color(red: 0.68, green: 0.36, blue: 0.93)
        case .apps: Color(red: 0.95, green: 0.45, blue: 0.30)
        case .downloads: Color(red: 0.12, green: 0.66, blue: 0.82)
        case .projects: Color(red: 0.20, green: 0.74, blue: 0.43)
        case .backups: Color(red: 0.90, green: 0.55, blue: 0.15)
        case .other: Color.gray
        }
    }

    static func color(for kind: FileKind) -> Color {
        switch kind {
        case .video: Color(red: 0.93, green: 0.30, blue: 0.40)
        case .audio: Color(red: 0.68, green: 0.36, blue: 0.93)
        case .image: Color(red: 0.12, green: 0.66, blue: 0.82)
        case .archive: Color(red: 0.90, green: 0.55, blue: 0.15)
        case .diskImage: Color(red: 0.36, green: 0.42, blue: 0.95)
        case .document: Color(red: 0.20, green: 0.74, blue: 0.43)
        case .code: Color(red: 0.55, green: 0.60, blue: 0.70)
        case .other: Color.gray
        }
    }
}

// MARK: - Surfaces

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.07)))
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var filled = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(filled ? Color.white : color)
            .background(filled ? color : color.opacity(0.14), in: Capsule())
    }
}

struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

struct SoftButtonStyle: ButtonStyle {
    var prominent = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(background(configuration.isPressed), in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(prominent ? 0 : 0.08)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }

    private func background(_ pressed: Bool) -> AnyShapeStyle {
        if prominent { return AnyShapeStyle(Theme.accentGradient.opacity(pressed ? 0.8 : (hovering ? 0.95 : 1))) }
        return AnyShapeStyle(Color.primary.opacity(pressed ? 0.14 : (hovering ? 0.10 : 0.06)))
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { SoftButtonStyle() }
    static var softProminent: SoftButtonStyle { SoftButtonStyle(prominent: true) }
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
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.accentGradient)
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.softProminent).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}

// MARK: - Data display

/// Disk ring: used space, the part of it that's reclaimable (accent), and free space (track).
struct DiskRing: View {
    let used: Double
    let reclaimable: Double
    var lineWidth: CGFloat = 14

    private var usedFraction: Double { min(max(used, 0), 1) }
    private var reclaimFraction: Double { min(max(reclaimable, 0), usedFraction) }

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: usedFraction - reclaimFraction)
                .stroke(Color.primary.opacity(0.38), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                .rotationEffect(.degrees(-90))
            Circle()
                .trim(from: usedFraction - reclaimFraction, to: usedFraction)
                .stroke(Theme.accentGradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                .rotationEffect(.degrees(-90))
        }
        .animation(.spring(duration: 0.8), value: usedFraction)
        .animation(.spring(duration: 0.8), value: reclaimFraction)
    }
}

/// A horizontal bar showing `fraction` of its width.
struct SizeBar: View {
    let fraction: Double
    var color: Color = Theme.teal
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.07))
                Capsule().fill(color.gradient).frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

struct SizeLabel: View {
    let bytes: Int64
    var estimated = false
    var unknown = false

    var body: some View {
        Text(unknown ? "n/a" : (estimated ? "≤ " : "") + formatBytes(bytes))
            .monospacedDigit()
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
            if toast.canUndo {
                Button("Undo", action: undo).buttonStyle(.soft)
            }
            Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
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

// MARK: - Formatting helpers

func relativeDate(_ date: Date?) -> String {
    guard let date else { return "never" }
    return date.formatted(.relative(presentation: .named))
}

func shortPath(_ path: String) -> String { Env.live.abbreviate(path) }
