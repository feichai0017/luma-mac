import AppKit
import SwiftUI

struct OverviewHero: View {
    @ObservedObject var engine: MacEngine
    let results: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let art: NSImage? = {
        let url = Bundle.main.url(forResource: "Art", withExtension: "png")
            ?? Bundle.module.url(forResource: "Art", withExtension: "png")
        return url.flatMap(NSImage.init(contentsOf:))
    }()

    private var status: String {
        if engine.isScanning { return "扫描中" }
        if engine.phase == "扫描已取消" { return "扫描已取消" }
        return engine.lastScan == nil ? "准备就绪" : "已完成检查"
    }

    private var title: String {
        if engine.isScanning { return "正在检查空间" }
        guard engine.lastScan != nil else { return "检查本机空间" }
        return engine.phase == "扫描已取消" ? "上次检查结果" : "空间检查完成"
    }

    private var detail: String {
        if engine.isScanning { return engine.phase }
        guard engine.lastScan != nil else { return "查看应用缓存、开发工具和 Agent 产物的占用。" }
        let total = engine.items.reduce(Int64(0)) { $0 + $1.bytes }
        let qualifier = engine.items.contains(where: \.partial) ? "至少 " : ""
        return "\(qualifier)\(lumaBytes(total)) 缓存占用，可查看各位置的明细。"
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
            let inset: CGFloat = size.width < 440 ? 20 : 25

            ZStack(alignment: .leading) {
                artwork(size)
                VStack(alignment: .leading, spacing: 0) {
                    statusLabel
                    Spacer(minLength: 8)
                    Text(title)
                        .font(.system(size: size.width < 500 ? 30 : 37, weight: .bold))
                        .tracking(-1.4).lineLimit(1).minimumScaleFactor(0.85)
                    Text(detail)
                        .font(.system(size: 13)).lineSpacing(3)
                        .foregroundStyle(Color.white.opacity(0.8))
                        .lineLimit(2)
                        .frame(maxWidth: size.width < 520 ? size.width * 0.40 : .infinity, alignment: .leading)
                        .frame(height: 38, alignment: .leading)
                        .padding(.top, 4)
                    Spacer(minLength: 8)
                    actions(width: size.width)
                }
                .frame(width: min(350, size.width * 0.52), alignment: .leading)
                .padding(.leading, inset).padding(.vertical, 23)
                .foregroundStyle(.white)
            }
            .frame(width: size.width, height: size.height, alignment: .leading)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.08), LumaTheme.lavender.opacity(0.33)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.85)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: engine.isScanning)
        }
    }

    private func artwork(_ size: CGSize) -> some View {
        let width = size.width
        let height = size.height
        let artWidth = min(width * 0.82, height * 1.73)
        let mid = Color(red: 0.135, green: 0.12, blue: 0.23)
        return ZStack(alignment: .trailing) {
            LinearGradient(colors: [Color(red: 0.19, green: 0.21, blue: 0.32), mid,
                                    Color(red: 0.065, green: 0.048, blue: 0.15)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .allowsHitTesting(false)
            if let art = Self.art {
                HeroPrism(image: art, size: CGSize(width: artWidth, height: height))
            }
            // Keep the illustration visible where text wraps in compact windows.
            LinearGradient(stops: [.init(color: mid.opacity(0.38), location: 0),
                                   .init(color: mid.opacity(0.66), location: 0.30),
                                   .init(color: mid.opacity(0.34), location: 0.48),
                                   .init(color: .clear, location: 0.67)],
                           startPoint: .leading, endPoint: .trailing)
                .allowsHitTesting(false)
            if !reduceTransparency {
                RadialGradient(colors: [Color(red: 0.55, green: 0.73, blue: 0.94).opacity(0.18), .clear],
                               center: .topLeading, startRadius: 0, endRadius: width * 0.64)
                    .allowsHitTesting(false)
            }
            if engine.isScanning && !reduceMotion {
                ScanSweep(progress: engine.progress)
                    .frame(width: artWidth, height: height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    private var statusLabel: some View {
        let tint = engine.isScanning || engine.lastScan == nil ? Color(red: 0.76, green: 0.87, blue: 1) : LumaTheme.mint
        return HStack(spacing: 7) {
            ZStack {
                Circle().stroke(tint.opacity(0.4), lineWidth: 1)
                Circle().fill(tint).padding(3)
            }.frame(width: 12, height: 12)
            Text(status).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(Color.white.opacity(0.93))
        .padding(.horizontal, 9).frame(height: 25)
        .background(reduceTransparency ? Color(red: 0.19, green: 0.21, blue: 0.29) : .white.opacity(0.07), in: Capsule())
        .overlay { Capsule().strokeBorder(tint.opacity(0.2), lineWidth: 0.7) }
    }

    @ViewBuilder private func actions(width: CGFloat) -> some View {
        if engine.isScanning {
            HStack(spacing: 10) {
                ProgressView(value: min(1, max(0, engine.progress))).progressViewStyle(.linear)
                    .tint(LumaTheme.lavender).frame(width: min(135, width * 0.17))
                    .accessibilityLabel("扫描进度")
                Text(engine.progress, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().font(.caption)
                Button("取消") { engine.cancelScan() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).underline()
            }.frame(height: 38)
        } else {
            HStack(spacing: 10) {
                Button {
                    if engine.lastScan == nil { engine.startScan() } else { results() }
                } label: {
                    Label(engine.lastScan == nil ? "开始扫描" : "查看明细",
                          systemImage: engine.lastScan == nil ? "viewfinder" : "list.bullet")
                }
                .buttonStyle(LumaButton(primary: true))
                .accessibilityIdentifier("overview.scan.action")
                if engine.lastScan != nil {
                    Button("重新扫描") { engine.startScan() }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                }
            }
        }
    }
}

private struct HeroPrism: View {
    let image: NSImage
    let size: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var pointer: CGPoint?

    var body: some View {
        let position = reduceMotion ? nil : pointer
        let x = position?.x ?? 0.5, y = position?.y ?? 0.5
        let activeWidth = size.width * 0.7
        ZStack {
            Image(nsImage: image)
                .resizable().aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .clipped()
                .scaleEffect(position == nil ? 1 : 1.035)
                .offset(x: (x - 0.5) * 8, y: (y - 0.5) * 6)
            if !reduceTransparency {
                RadialGradient(colors: [.white.opacity(0.16), LumaTheme.lavender.opacity(0.07), .clear],
                               center: UnitPoint(x: 0.30 + 0.70 * x, y: y),
                               startRadius: 0, endRadius: size.height * 0.53)
                    .opacity(position == nil ? 0 : 1)
            }
        }
        .frame(width: size.width, height: size.height)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white, location: 0.32)],
                             startPoint: .leading, endPoint: .trailing))
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: position)
        .overlay(alignment: .trailing) {
            if !reduceMotion {
                Color.clear.contentShape(Rectangle())
                    .frame(width: activeWidth, height: size.height)
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location):
                            // Quantize locally so small pointer movements do not redraw the dashboard.
                            let next = CGPoint(x: quantized(location.x, in: activeWidth),
                                               y: quantized(location.y, in: size.height))
                            if pointer != next { pointer = next }
                        case .ended:
                            pointer = nil
                        }
                    }
                    .onDisappear { pointer = nil }
            }
        }
    }

    private func quantized(_ value: CGFloat, in length: CGFloat) -> CGFloat {
        (min(1, max(0, value / max(length, 1))) * 12).rounded() / 12
    }
}

private struct ScanSweep: View {
    let progress: Double

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: LumaTheme.lavender.opacity(0.09), location: 0.46),
                .init(color: Color.cyan.opacity(0.22), location: 0.70),
                .init(color: .white.opacity(0.34), location: 0.72),
                .init(color: .clear, location: 0.76)
            ], startPoint: .leading, endPoint: .trailing)
            .frame(width: size.width * 0.34, height: size.height * 1.5)
            .rotationEffect(.degrees(16))
            .offset(x: size.width * (-0.14 + min(max(0, progress), 1)), y: -size.height * 0.25)
        }
        .animation(.easeInOut(duration: 0.28), value: progress)
    }
}

struct DiskPanel: View {
    let disk: DiskSnapshot
    @State private var showsAvailable = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let capacity = max(0, disk.totalBytes)
        let free = min(capacity, max(0, disk.availableBytes))
        let bytes = showsAvailable ? free : capacity - free
        let fraction = capacity > 0 ? Double(bytes) / Double(capacity) : 0
        let tint = showsAvailable ? Color(red: 0.60, green: 0.94, blue: 0.87) : LumaTheme.lavender
        let edge = showsAvailable ? Color(red: 0.48, green: 0.69, blue: 0.91) : Color(red: 0.57, green: 0.56, blue: 0.88)
        let card = RoundedRectangle(cornerRadius: 21, style: .continuous)

        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Label("本地磁盘", systemImage: "internaldrive").font(.system(size: 13, weight: .semibold))
                    .help("当前用户主目录所在磁盘")
                Spacer(minLength: 3)
                Text(capacity > 0 ? lumaBytes(capacity) : "—")
                    .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(LumaTheme.secondary)
            }.lineLimit(1)
            Spacer(minLength: 3)
            ZStack {
                CapacityDial(fraction: fraction, tint: tint, edge: edge)
                VStack(spacing: 2) {
                    Text(capacity > 0 ? fraction.formatted(.percent.precision(.fractionLength(0))) : "—")
                        .font(.system(size: 33, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text(showsAvailable ? "可用" : "已用")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(LumaTheme.secondary)
                }.offset(y: 3)
            }
            .frame(width: 132, height: 115)
            .accessibilityHidden(true)
            Text(capacity > 0 ? lumaBytes(bytes) : "容量未提供")
                .font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .accessibilityIdentifier("overview.disk.value")
                .accessibilityLabel((showsAvailable ? "可用空间" : "已用空间") + (capacity > 0 ? lumaBytes(bytes) : "未提供"))
            Spacer(minLength: 3)
            Picker("磁盘容量视图", selection: $showsAvailable) {
                Text("可用空间").tag(true)
                Text("已用空间").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .accessibilityIdentifier("overview.disk.mode")
        }
        .padding(16)
        .background {
            if reduceTransparency {
                card.fill(Color(red: 0.115, green: 0.13, blue: 0.18))
            } else {
                card.fill(.thinMaterial)
                card.fill(LinearGradient(colors: [edge.opacity(0.21), Color.indigo.opacity(0.08), Color.black.opacity(0.13)],
                                         startPoint: .topTrailing, endPoint: .bottomLeading))
            }
            card.strokeBorder(LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.07), tint.opacity(0.25)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: showsAvailable)
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: fraction)
    }
}

private struct CapacityDial: View {
    let fraction: Double
    let tint: Color
    let edge: Color

    // The lower opening leaves room for the absolute capacity below the scale.
    private let start = 142.0
    private let sweep = 256.0

    var body: some View {
        let startAngle = Angle.degrees(start)
        let endAngle = Angle.degrees(start + sweep * fraction)
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = size.width / 2 - 2
                for index in 0...32 {
                    let angle = (start + sweep * Double(index) / 32) * .pi / 180
                    let length: CGFloat = index.isMultiple(of: 4) ? 5 : 2.6
                    let dx = cos(angle), dy = sin(angle)
                    var mark = Path()
                    mark.move(to: CGPoint(x: center.x + dx * (radius - length), y: center.y + dy * (radius - length)))
                    mark.addLine(to: CGPoint(x: center.x + dx * radius, y: center.y + dy * radius))
                    context.stroke(mark, with: .color(.white.opacity(index.isMultiple(of: 4) ? 0.48 : 0.22)), lineWidth: 1)
                }
            }
            Circle().trim(from: 0, to: sweep / 360)
                .stroke(.white.opacity(0.12), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .padding(11).rotationEffect(startAngle)
            if fraction > 0 {
                Circle().trim(from: 0, to: sweep * fraction / 360)
                    .stroke(AngularGradient(colors: [edge, tint, tint], center: .center),
                            style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .padding(11).rotationEffect(startAngle)
                Circle().fill(.white).frame(width: 3, height: 3)
                    .offset(x: 55).rotationEffect(endAngle)
            }
        }
        .frame(width: 132, height: 132)
        .offset(y: 5)
    }
}
