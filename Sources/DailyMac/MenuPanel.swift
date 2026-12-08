import Charts
import ServiceManagement
import SwiftUI

struct MenuPanel: View {
    @ObservedObject var engine: MacEngine
    @ObservedObject var telemetry: MenuTelemetry
    let openWindow: () -> Void
    let quit: () -> Void
    var openReview: (() -> Void)? = nil
    var openHealth: (() -> Void)? = nil
    @ObservedObject private var health = MacHealthMonitor.shared
    @State private var contentHeight: CGFloat = 570
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var agents: [LocalAgentUsage] {
        engine.agents.filter { $0.installed || $0.hasLocalData }
    }

    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                LumaEmblem().frame(width: 24, height: 26)
                Text("栖光").font(.system(size: 19, weight: .semibold))
                Spacer()
                if let openReview {
                    Button(action: openReview) { Image(systemName: "sparkle.magnifyingglass").frame(width: 25, height: 24) }
                        .buttonStyle(LumaGlassPressStyle()).help("打开维护建议")
                        .accessibilityLabel("打开维护建议").accessibilityIdentifier("menu.maintenanceReview")
                }
                if let openHealth {
                    Button(action: openHealth) {
                        Label(health.issues.isEmpty ? "Mac 健康" : "\(health.issues.count) 项提醒",
                              systemImage: "heart.text.square")
                            .font(.caption).padding(.horizontal, 8).frame(height: 24)
                            .lumaGlassSurface(tint: health.issues.isEmpty ? LumaTheme.mint : LumaTheme.warm, radius: 8)
                    }
                    .buttonStyle(LumaGlassPressStyle()).accessibilityIdentifier("menu.health")
                }
                if let battery = telemetry.battery {
                    Label("\(battery)%", systemImage: "battery.\(min(100, max(0, Int((Double(battery) / 25).rounded())) * 25))percent")
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(LumaTheme.secondary)
                        .accessibilityLabel("电池电量 \(battery)%")
                }
            }
            if let openReview { MaintenanceScheduleNotice(openReview: openReview) }
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("可用磁盘空间", systemImage: "internaldrive")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(LumaTheme.lavender)
                        Text(telemetry.disk.totalBytes > 0 ? lumaBytes(telemetry.disk.availableBytes) : "—")
                            .font(.system(size: 29, weight: .semibold, design: .rounded)).monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: telemetry.disk.availableBytes)
                        if telemetry.disk.totalBytes > 0 {
                            Text("共 " + lumaBytes(telemetry.disk.totalBytes))
                                .font(.caption.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    diskDial
                }
                Button {
                    openWindow()
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .lumaOpenTool, object: "folder-space") }
                } label: {
                    HStack(spacing: 4) {
                        Text("按文件类型查看目录占用")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LumaTheme.lavender).padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceRowStyle()).accessibilityIdentifier("menu.folderSpace")
                if !telemetry.volumes.isEmpty {
                    DisclosureGroup("其他本地卷（\(telemetry.volumes.count)）") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(telemetry.volumes) { volume in
                                    HStack {
                                        Text(volume.name).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(lumaBytes(volume.availableBytes) + " 可用").monospacedDigit()
                                    }
                                }
                            }
                        }.frame(height: min(86, CGFloat(telemetry.volumes.count) * 21))
                    }
                    .font(.caption).foregroundStyle(LumaTheme.secondary).tint(LumaTheme.lavender)
                }
            }
            .padding(13)
            .lumaGlassSurface(radius: 16)
            HStack(spacing: 10) {
                metric("CPU 使用率", value: telemetry.cpu.map { "\(Int(($0 * 100).rounded()))%" } ?? "—",
                       fraction: telemetry.cpu ?? 0, tint: LumaTheme.mint, series: \.cpu)
                metric("使用中内存", value: telemetry.memoryBytes.map(lumaBytes) ?? "—",
                       fraction: Double(telemetry.memoryBytes ?? 0) / Double(max(1, telemetry.physicalMemory)),
                       tint: LumaTheme.warm, series: \.memory)
                    .help("活跃内存、有线内存及压缩器占用的物理内存估算")
            }
            HStack(spacing: 8) {
                Label("网络", systemImage: "network").foregroundStyle(LumaTheme.text)
                Spacer()
                let rates = telemetry.networkRates
                Label(rates.map { lumaBytes($0.down) + "/s" } ?? "—", systemImage: "arrow.down")
                Label(rates.map { lumaBytes($0.up) + "/s" } ?? "—", systemImage: "arrow.up")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
            .padding(.horizontal, 3)
            .help("当前默认网络接口的接收和发送速率")

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Button {
                        openWindow()
                        DispatchQueue.main.async { NotificationCenter.default.post(name:.lumaOpenUsage,object:nil) }
                    } label: {
                        Label("Agent 用量", systemImage: "chart.xyaxis.line")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.vertical, 3)
                    }.buttonStyle(WorkspaceRowStyle()).help("打开 AI 工作区").accessibilityIdentifier("menu.usage")
                    Spacer()
                    Button("项目成本") { showPage(.projectCosts) }
                        .buttonStyle(WorkspaceRowStyle()).foregroundStyle(LumaTheme.warm).font(.caption)
                    Text(engine.isLoadingUsage ? "正在读取…" : "本机记录").font(.caption2)
                        .foregroundStyle(LumaTheme.secondary)
                }
                if agents.isEmpty {
                    Text("尚未检测到本机 Agent").font(.caption).foregroundStyle(LumaTheme.secondary)
                } else {
                    ForEach(agents) { agent in
                        HStack(spacing: 7) {
                            Circle().fill(agent.inputTokens == nil ? LumaTheme.secondary.opacity(0.5) : LumaTheme.mint)
                                .frame(width: 5, height: 5)
                            Text(agent.title).font(.caption)
                            Spacer()
                            Text(usageText(agent)).font(.caption.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
                        }
                        .help(agent.detail)
                    }
                }
            }
            .padding(12).lumaGlassSurface(tint: LumaTheme.mint)
            VStack(alignment: .leading, spacing: 8) {
                AgentDiscoveryMenuButton {
                    openWindow()
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .lumaOpenTool, object: "agent-setup") }
                }
                SessionRecentMenu { showPage(.sessions) }
                GrowthMenuSummary(open: { showPage(.growth) })
                Divider()
                AccountMenuSummaryView()
            }
            .padding(11).lumaGlassSurface(tint: LumaTheme.lavender, radius: 14)
            if engine.isScanning {
                ProgressView(value: engine.progress).progressViewStyle(.linear)
                    .accessibilityLabel(engine.phase)
            } else if engine.lastScan != nil {
                Text("扫描到 \(engine.items.count) 个位置 · \(engine.items.contains(where: \.partial) ? "至少 " : "")\(lumaBytes(engine.items.reduce(0) { $0 + $1.bytes }))")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
            }
            HStack {
                Button(action: { engine.isScanning ? engine.cancelScan() : engine.startScan() }) {
                    Label(engine.isScanning ? "取消扫描" : "扫描空间", systemImage: engine.isScanning ? "stop.fill" : "viewfinder")
                }.buttonStyle(LumaButton(primary: true)).accessibilityIdentifier("menu.scan")
                Spacer()
                Button("打开主窗口", action: openWindow)
                    .buttonStyle(LumaButton()).accessibilityIdentifier("menu.open")
            }

            Divider().overlay(LumaTheme.line)
            HStack {
                Button {
                    if telemetry.loginStatus == .requiresApproval {
                        telemetry.showLoginSettings()
                    } else {
                        telemetry.setLogin(enabled: telemetry.loginStatus != .enabled)
                    }
                } label: {
                    Label(loginLabel, systemImage: telemetry.loginStatus == .enabled ? "checkmark.square.fill" : "square")
                }
                .buttonStyle(.plain).disabled(telemetry.changingLogin)
                .help("通过 macOS 管理栖光的登录项")
                Spacer()
                Button("退出栖光", action: quit).buttonStyle(.plain)
            }.font(.caption).foregroundStyle(LumaTheme.secondary)
            if let error = telemetry.loginError {
                Text(error).font(.caption2).foregroundStyle(LumaTheme.warm).fixedSize(horizontal: false, vertical: true)
            }
        }
          .padding(17).frame(width: 346)
          .background(GeometryReader { geo in
              Color.clear.preference(key: PanelHeight.self, value: geo.size.height)
          })
        }
        .onPreferenceChange(PanelHeight.self) { if $0 > 0 { contentHeight = $0 } }
        .frame(width: 346, height: min(contentHeight, max(300, (NSScreen.main?.visibleFrame.height ?? 800) - 50)))
        .foregroundStyle(LumaTheme.text)
        .background {
            if reduceTransparency {
                LumaTheme.base
            } else {
                // AppKit supplies the composited backdrop for the status item's popover.
                LinearGradient(colors: [LumaTheme.panel.opacity(0.66), LumaTheme.base.opacity(0.76)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var diskDial: some View {
        let fraction = min(1, max(0, diskFree))
        let arc = CGFloat(0.72)
        let stroke = StrokeStyle(lineWidth: 4, lineCap: .round)
        return ZStack {
            Circle().trim(from: 0, to: arc).stroke(.white.opacity(0.13), style: stroke)
                .rotationEffect(.degrees(140))
            if fraction > 0 {
                Circle().trim(from: 0, to: arc * fraction)
                    .stroke(LinearGradient(colors: [LumaTheme.lavender, LumaTheme.mint],
                                           startPoint: .leading, endPoint: .bottomTrailing), style: stroke)
                    .rotationEffect(.degrees(140))
            }
            Text(telemetry.disk.totalBytes > 0 ? fraction.formatted(.percent.precision(.fractionLength(0))) : "—")
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
        .frame(width: 51, height: 51)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("可用磁盘比例")
        .accessibilityValue(telemetry.disk.totalBytes > 0 ? fraction.formatted(.percent) : "容量未提供")
    }

    private var diskFree: Double {
        guard telemetry.disk.totalBytes > 0 else { return 0 }
        return Double(telemetry.disk.availableBytes) / Double(telemetry.disk.totalBytes)
    }

    private func showPage(_ page: LumaPage) {
        openWindow()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .lumaOpenPage, object: page.rawValue) }
    }

    private var loginLabel: String {
        switch telemetry.loginStatus {
        case .requiresApproval: return "在系统设置允许登录项"
        default: return "登录时启动"
        }
    }

    private func usageText(_ agent: LocalAgentUsage) -> String {
        guard let input = agent.inputTokens, let output = agent.outputTokens else { return "暂无用量" }
        let total = input + output
        let number = total.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "zh_CN")))
        let scope = agent.id == "deepseek-harness" ? "会话累计" : agent.sampledEvents == 0 ? "最近单条" : "近 7 天样本"
        return scope + " · " + number + " token"
    }

    private func metric(_ title: String, value: String, fraction: Double, tint: Color,
                        series: KeyPath<MenuTelemetry.LoadSample, Double?>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption).foregroundStyle(LumaTheme.secondary)
            HStack(spacing: 6) {
                Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: value)
                Spacer(minLength: 0)
                if let latest = telemetry.loadSamples.last?.id, telemetry.loadSamples.count > 1 {
                    Chart(telemetry.loadSamples) { sample in
                        if let level = sample[keyPath: series] {
                            LineMark(x: .value("时间", sample.id), y: .value(title, level))
                                .foregroundStyle(tint)
                        }
                    }
                    .chartXScale(domain: (latest - 60)...latest).chartYScale(domain: 0...1)
                    .chartXAxis(.hidden).chartYAxis(.hidden)
                    .frame(width: 38, height: 17).accessibilityHidden(true)
                }
            }
            MeterFill(fraction: fraction, color: tint)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .lumaGlassSurface(tint: tint, radius: 12)
    }
}

private struct MeterFill: View {
    let fraction: Double
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { rect in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.09))
                Capsule().fill(LinearGradient(colors: [color.opacity(0.7), color],
                                              startPoint: .leading, endPoint: .trailing))
                    .frame(width: rect.size.width * min(1, max(0, fraction)))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
            }
        }.frame(height: 4)
    }
}

private struct PanelHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
