import AppKit
import SwiftUI

private struct DesktopMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .sidebar
        view.state = .followsWindowActiveState
        view.identifier = NSUserInterfaceItemIdentifier("luma.window.material")
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct WorkspaceBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                LumaTheme.base
            } else {
                DesktopMaterial()
            }
            LinearGradient(
                colors: [
                    Color(red: 0.105, green: 0.104, blue: 0.18).opacity(0.65),
                    Color(red: 0.068, green: 0.071, blue: 0.108).opacity(0.78)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            EllipticalGradient(
                colors: [Color(red: 0.36, green: 0.32, blue: 0.65).opacity(0.17), .clear],
                center: .topTrailing, endRadiusFraction: 0.74
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }
}

struct WorkspaceToolbarMaterial: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(LumaTheme.panel, in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.17), lineWidth: 0.8).allowsHitTesting(false) }
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                standardMaterial(content)
            }
            #else
            standardMaterial(content)
            #endif
        }
    }

    private func standardMaterial(_ content: Content) -> some View {
        content.background(.thinMaterial, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.8).allowsHitTesting(false) }
    }
}
