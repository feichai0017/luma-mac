import SwiftUI
import AppKit

enum LumaTheme {
    static let base = Color(red: 0.082, green: 0.077, blue: 0.111)
    static let panel = Color(red: 0.125, green: 0.119, blue: 0.164)
    static let line = Color.white.opacity(0.087)
    static let text = Color(red: 0.96, green: 0.946, blue: 0.989)
    static let secondary = Color(red: 0.725, green: 0.704, blue: 0.782)
    static let lavender = Color(red: 0.796, green: 0.715, blue: 1.0)
    static let mint = Color(red: 0.567, green: 0.86, blue: 0.747)
    static let warm = Color(red: 0.96, green: 0.772, blue: 0.61)
}

func lumaBytes(_ bytes: Int64) -> String {
    let value = Double(max(0, bytes))
    if value >= 1_000_000_000_000 { return String(format: "%.2f TB", value / 1e12) }
    if value >= 1_000_000_000 { return String(format: "%.1f GB", value / 1e9) }
    if value >= 1_000_000 { return String(format: "%.1f MB", value / 1e6) }
    if value >= 1_000 { return String(format: "%.0f KB", value / 1e3) }
    return "\(bytes) B"
}

func lumaTime(_ date: Date) -> String { date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))) }

struct LumaButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        LumaButtonSurface(label: configuration.label, primary: primary, pressed: configuration.isPressed)
    }
    private struct LumaButtonSurface<Label: View>: View {
        let label: Label
        let primary: Bool
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            label.font(.system(size: 13, weight: .semibold))
                .foregroundStyle(primary ? Color(red: 0.14, green: 0.084, blue: 0.24) : LumaTheme.text)
                .padding(.horizontal, 18).frame(height: 38)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(primary ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.934, green: 0.872, blue: 1), LumaTheme.lavender], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Color.white.opacity(hovered ? 0.105 : 0.065)))
                }
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(primary ? 0.32 : 0.13), lineWidth: 0.7))
                .brightness(enabled && hovered ? 0.04 : 0)
                .opacity(enabled ? 1 : 0.44)
                .scaleEffect(reduceMotion || !enabled ? 1 : pressed ? 0.976 : hovered ? 1.018 : 1)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
        }
    }
}

struct LumaEmblem: View {
    var body: some View {
        Canvas { c, s in
            let unit = min(s.width, s.height)
            c.translateBy(x: s.width/2, y: s.height/2)
            c.rotate(by: .degrees(-14))
            var shape = Path()
            shape.move(to: .init(x: 0, y: -unit * 0.48))
            shape.addQuadCurve(to: .init(x: unit * 0.12, y: -unit * 0.1), control: .init(x: unit * 0.066, y: -unit * 0.19))
            shape.addQuadCurve(to: .init(x: unit * 0.45, y: 0), control: .init(x: unit * 0.24, y: -unit * 0.025))
            shape.addQuadCurve(to: .init(x: unit * 0.10, y: unit * 0.12), control: .init(x: unit * 0.18, y: unit * 0.05))
            shape.addQuadCurve(to: .init(x: 0, y: unit * 0.49), control: .init(x: unit * 0.04, y: unit * 0.24))
            shape.addQuadCurve(to: .init(x: -unit * 0.12, y: unit * 0.10), control: .init(x: -unit * 0.05, y: unit * 0.2))
            shape.addQuadCurve(to: .init(x: -unit * 0.45, y: 0), control: .init(x: -unit * 0.25, y: unit * 0.034))
            shape.addQuadCurve(to: .init(x: -unit * 0.1, y: -unit * 0.13), control: .init(x: -unit * 0.18, y: -unit * 0.044))
            shape.addQuadCurve(to: .init(x: 0, y: -unit * 0.48), control: .init(x: -unit * 0.031, y: -unit * 0.25))
            shape.closeSubpath()
            c.fill(shape, with: .linearGradient(.init(colors: [.white,LumaTheme.lavender, .purple]), startPoint: .init(x: -unit/3, y: -unit/3), endPoint: .init(x: unit/3, y: unit/2)))
        }.accessibilityHidden(true)
    }
}

struct WorkspaceRowStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        RowSurface(label: configuration.label, pressed: configuration.isPressed, reduceMotion: reduceMotion)
    }

    private struct RowSurface<Label: View>: View {
        let label: Label
        let pressed: Bool
        let reduceMotion: Bool
        @State private var hovered = false

        var body: some View {
            label
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(.white.opacity(pressed ? 0.075 : hovered ? 0.045 : 0))
                }
                .scaleEffect(!reduceMotion && pressed ? 0.985 : 1)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
        }
    }
}

extension View {
    func lumaGlassSurface(tint: Color = LumaTheme.lavender, radius: CGFloat = 14,
                          highlighted: Bool = false) -> some View {
        modifier(LumaGlassSurface(tint: tint, radius: radius, highlighted: highlighted))
    }
}

private struct LumaGlassSurface: ViewModifier {
    let tint: Color
    let radius: CGFloat
    let highlighted: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if reduceTransparency {
                    shape.fill(LumaTheme.panel)
                } else {
                    shape.fill(.thinMaterial)
                    shape.fill(LumaTheme.panel.opacity(0.54))
                }
                shape.fill(LinearGradient(colors: [.clear, tint.opacity(highlighted ? 0.21 : 0.13)],
                                          startPoint: .bottomLeading, endPoint: .topTrailing))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [
                    tint.opacity(contrast == .increased || highlighted ? 0.72 : 0.35),
                    .white.opacity(contrast == .increased ? 0.32 : 0.085), tint.opacity(0.22)
                ], startPoint: .topTrailing, endPoint: .bottomLeading), lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

struct LumaGlassPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? 0.045 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.983 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
