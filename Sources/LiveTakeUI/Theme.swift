import SwiftUI

/// Same palette as LiveFrame ECS.
public enum Theme {
    static let bg = Color(hex: 0x0B0D10)
    static let panel = Color(hex: 0x13161B)
    static let panel2 = Color(hex: 0x1A1E24)
    static let line = Color(hex: 0x262B33)
    static let ink = Color(hex: 0xF2F2EF)
    static let soft = Color(hex: 0xB9BCC2)
    static let muted = Color(hex: 0x7D828B)
    static let yellow = Color(hex: 0xFFD23F)
    static let red = Color(hex: 0xFB7185)
    static let green = Color(hex: 0x4ADE80)
    static let amber = Color(hex: 0xFBBF24)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Flat buttons drawn in SwiftUI (no AppKit controls), so the editor looks the same everywhere.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger, ghost }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let (fg, bg, stroke): (Color, Color, Color) = {
            switch kind {
            case .primary: return (Color.black, Theme.yellow, Theme.yellow)
            case .secondary: return (Theme.ink, Theme.panel2, Theme.line)
            case .danger: return (Theme.red, Theme.panel2, Theme.line)
            case .ghost: return (Theme.soft, Color.clear, Color.clear)
            }
        }()
        return configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(stroke, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

struct IconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: 32, height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel2))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(Rectangle())
    }
}

/// Thin slider drawn in SwiftUI.
struct ThinSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onEditingEnded: () -> Void = {}

    var body: some View {
        GeometryReader { g in
            let span = max(1e-9, range.upperBound - range.lowerBound)
            let pos = CGFloat((value - range.lowerBound) / span) * g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: 4)
                Capsule().fill(Theme.yellow).frame(width: max(0, pos), height: 4)
                Circle().fill(Theme.ink).frame(width: 14, height: 14).offset(x: pos - 7)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let f = min(1, max(0, Double(v.location.x / max(1, g.size.width))))
                    value = range.lowerBound + f * span
                }
                .onEnded { _ in onEditingEnded() })
        }
        .frame(height: 18)
    }
}

/// Segmented choice drawn in SwiftUI.
struct Segmented<T: Hashable>: View {
    let options: [(T, String)]
    let selected: T?
    let onPick: (T) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { item in
                let opt = item.element
                Button { onPick(opt.0) } label: {
                    Text(opt.1)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(selected == opt.0 ? Color.black : Theme.soft)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected == opt.0 ? Theme.yellow : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .bold))
            .tracking(1.2)
            .foregroundStyle(Theme.muted)
    }
}

func formatTime(_ t: Double, tenths: Bool = true) -> String {
    let t = max(0, t)
    let m = Int(t) / 60
    let s = t - Double(m * 60)
    return tenths ? String(format: "%02d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s))
}

// MARK: - Snapshot mode (CI screenshots: the offscreen renderer leaves ScrollViews empty)

private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    public var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

/// ScrollView in the app, plain stack in snapshots.
struct MaybeScroll<Content: View>: View {
    let axis: Axis.Set
    var showsIndicators = true
    @ViewBuilder let content: () -> Content
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        if snapshot {
            if axis == .horizontal {
                HStack(alignment: .top, spacing: 0) { content(); Spacer(minLength: 0) }
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
            } else {
                VStack(spacing: 0) { content(); Spacer(minLength: 0) }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
            }
        } else {
            ScrollView(axis, showsIndicators: showsIndicators) { content() }
        }
    }
}
