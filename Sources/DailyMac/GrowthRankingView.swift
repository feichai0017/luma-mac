import AppKit
import SwiftUI

@MainActor
final class GrowthMonitor: ObservableObject {
    static let shared = GrowthMonitor()
    @Published private(set) var history: GrowthHistory
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    private let store: GrowthStore
    private var clock: Task<Void, Never>?

    init(history: GrowthHistory = GrowthHistory(), store: GrowthStore = .local) {
        self.history = history
        self.store = store
    }

    func start() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                self?.run()
                do { try await Task.sleep(for: .seconds(1800)) } catch { return }
            }
        }
    }

    func refresh() { run(force: true) }
    func addProject(_ url: URL) { run(force: true) { try $0.addProject(url) } }
    func disableProject(_ scope: GrowthScope) { run { $0.remove(scope) } }
    func setAgents(_ enabled: Bool) { run(force: enabled) { $0.setAgents(enabled) } }

    private func run(force: Bool = false, edit: ((inout GrowthHistory) throws -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        message = ""
        let store = store
        Task {
            let worker = Task.detached(priority: .utility) { () throws -> GrowthHistory in
                let state: GrowthHistory
                if let edit { state = try store.update(edit) } else { state = try store.read() }
                let now = Date()
                guard !state.scopes.isEmpty,
                      force || state.lastCheck.map({ !Calendar.current.isDate($0, inSameDayAs: now) }) != false else { return state }
                var captures = [(GrowthScope, GrowthSample)]()
                for scope in state.scopes {
                    try Task.checkCancellation()
                    let sample = try GrowthScanner.sample(scope, home: FileManager.default.homeDirectoryForCurrentUser, now: now)
                    captures.append((scope, sample))
                }
                return try store.update { $0.apply(captures, at: now) }
            }
            do { history = try await worker.value }
            catch {
                message = error.localizedDescription
                // An edit may have committed before the read-only walk was interrupted.
                if let state = try? await Task.detached(priority: .utility, operation: { try store.read() }).value { history = state }
            }
            busy = false
        }
    }
}

struct GrowthMenuSummary: View {
    @ObservedObject private var monitor = GrowthMonitor.shared
    let open: () -> Void
    var body: some View {
        let top = monitor.history.ranked(days: 7).first
        Button(action: open) {
            HStack {
                Label("空间增长", systemImage: "chart.line.uptrend.xyaxis")
                Spacer()
                if let top, let delta = top.delta, delta > 0 {
                    Text(top.track.scope.title + "  +" + lumaBytes(delta))
                        .foregroundStyle(LumaTheme.warm).lineLimit(1).monospacedDigit()
                } else {
                    Text(monitor.busy ? "采样中" : "查看排行").foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }
}

struct GrowthRankingView: View {
    @ObservedObject var monitor: GrowthMonitor = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var days = 7
    @State private var selected: String?
    @State private var pendingRemoval: GrowthScope?
    @State private var stopAgents = false
    @State private var type = 0

    var body: some View {
        let ranking = monitor.history.ranked(days: days)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("空间增长排行", systemImage: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 25, weight: .semibold))
                        Text(monitor.history.lastCheck.map { "最近采样  " + lumaTime($0) } ?? "观察项目或 Agent，记录实际磁盘占用的变化。")
                            .font(.callout).foregroundStyle(LumaTheme.secondary)
                    }
                    Spacer()
                    if monitor.busy { ProgressView().controlSize(.small) }
                }
                HStack {
                    Picker("对比区间", selection: $days) {
                        Text("近 7 天").tag(7)
                        Text("近 30 天").tag(30)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 165)
                    Spacer()
                    Button("添加项目", systemImage: "folder.badge.plus") { pickProject() }.accessibilityIdentifier("growth.addProject")
                    Button("立即采样", systemImage: "arrow.clockwise") { monitor.refresh() }
                        .disabled(monitor.history.scopes.isEmpty)
                }.disabled(monitor.busy)
            }
            .padding(20)
            .background(LinearGradient(colors: [LumaTheme.warm.opacity(0.14), LumaTheme.panel, LumaTheme.mint.opacity(0.07)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(LumaTheme.line))

            Toggle("每日观察 Agent 数据目录", isOn: Binding(get: { monitor.history.agentsEnabled }, set: {
                if $0 { monitor.setAgents(true) } else { stopAgents = true }
            })).toggleStyle(.switch).disabled(monitor.busy)
            Text("栖光运行时每天自动采样。首次记录建立基线。项目和 Agent 各自按硬链接去重，范围可能重合；统计跳过符号链接、其他卷和未下载的云文件。")
                .font(.caption).foregroundStyle(LumaTheme.secondary)
            if !monitor.message.isEmpty { Text(monitor.message).font(.caption).foregroundStyle(LumaTheme.warm) }
            if ranking.isEmpty && !monitor.busy {
                ContentUnavailableView(monitor.history.agentsEnabled ? "尚未找到 Agent 数据目录" : "尚未观察项目",
                                       systemImage: "chart.bar.xaxis",
                                       description: Text("添加项目文件夹即可建立第一次空间记录。"))
            } else {
                ForEach(ranking) { entry in
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                selected = selected == entry.id ? nil : entry.id
                                type = 0
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: entry.track.scope.kind == .project ? "folder.fill" : "terminal.fill")
                                    .foregroundStyle(entry.track.scope.kind == .project ? LumaTheme.warm : LumaTheme.lavender)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.track.scope.title).font(.headline)
                                    Text(subtitle(entry)).font(.caption).foregroundStyle(LumaTheme.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                if entry.track.samples.count >= 2, let baseline = entry.previous {
                                    GrowthSparkline(values: entry.track.samples.filter { $0.time >= baseline.time }.map(\.bytes))
                                        .frame(width: 72, height: 24).accessibilityHidden(true)
                                }
                                Text(deltaText(entry)).font(.system(.title3, design: .rounded).weight(.semibold))
                                    .monospacedDigit().foregroundStyle((entry.delta ?? 0) > 0 ? LumaTheme.warm : LumaTheme.mint)
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                                Image(systemName: "chevron.down").font(.caption.bold()).rotationEffect(.degrees(selected == entry.id ? 180 : 0))
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if selected == entry.id {
                            Divider()
                            details(entry)
                        }
                    }.padding(15).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .alert("移除项目观察记录？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { scope in
            Button("取消", role: .cancel) { pendingRemoval = nil }
            Button("移除记录", role: .destructive) {
                monitor.disableProject(scope)
                pendingRemoval = nil
            }
        } message: { _ in Text("移除这个项目的本地增长历史，项目文件保留。") }
        .alert("停止观察 Agent？", isPresented: $stopAgents) {
            Button("取消", role: .cancel) {}
            Button("移除记录", role: .destructive) { monitor.setAgents(false) }
        } message: { Text("关闭每日 Agent 采样并移除已有的 Agent 空间历史。") }
    }

    private func deltaText(_ row: GrowthHistory.Ranked) -> String {
        guard row.current?.complete == true else { return "采样不完整" }
        guard let delta = row.delta else { return "等待对比" }
        return (delta > 0 ? "+" : delta < 0 ? "−" : "") + lumaBytes(abs(delta))
    }
    private func subtitle(_ row: GrowthHistory.Ranked) -> String {
        guard let now = row.current else { return "" }
        let observed = lumaTime(now.time) + " · " + (now.complete ? "" : "≥ ") + lumaBytes(now.bytes)
        if let earlier = row.previous { return lumaTime(earlier.time) + " → " + observed }
        return observed
    }

    @ViewBuilder private func details(_ row: GrowthHistory.Ranked) -> some View {
        let scope = row.track.scope
        if scope.kind == .project {
            HStack {
                Text(scope.key).font(.caption.monospaced()).foregroundStyle(LumaTheme.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("停止观察") { pendingRemoval = scope }.disabled(monitor.busy)
            }
        }
        if let current = row.current {
            if !current.complete {
                Text("本次扫描达到时间、目录数量或权限上限。下次完整扫描后再计算增长。")
                    .font(.caption).foregroundStyle(LumaTheme.warm)
            }
            Picker("查看明细", selection: $type) {
                Text(scope.kind == .project ? "顶层项目" : "数据目录").tag(0)
                Text("文件").tag(1)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 180)
            let files = type == 1
            let previous = row.previous
            let rows = GrowthHistory.details(current: files ? current.files : current.groups,
                                              previous: files ? previous?.files ?? [] : previous?.groups ?? [],
                                              truncated: previous == nil || (files ? previous?.omittedFiles == true : previous?.omittedGroups == true))
            ForEach(rows.prefix(10)) { detail in
                HStack(spacing: 12) {
                    Text(detail.file.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let delta = detail.delta { Text((delta > 0 ? "+" : delta < 0 ? "−" : "") + lumaBytes(abs(delta))).foregroundStyle(LumaTheme.warm) }
                    Text(lumaBytes(detail.file.bytes)).foregroundStyle(LumaTheme.secondary)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([scope.root(home: FileManager.default.homeDirectoryForCurrentUser)
                            .appendingPathComponent(detail.file.path)])
                    } label: { Image(systemName: "arrow.up.forward.square") }
                    .buttonStyle(.borderless).help("在 Finder 中显示")
                }.font(.caption).monospacedDigit()
            }
            if !rows.isEmpty {
                Text("按已核实的增长排序，显示最多 10 项。缺少上期明细时只展示当前占用。")
                    .font(.caption2).foregroundStyle(LumaTheme.secondary)
            }
        }
    }

    private func pickProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "观察此项目"
        if panel.runModal() == .OK, let folder = panel.url { monitor.addProject(folder) }
    }
}


private struct GrowthSparkline: View {
    let values: [Int64]
    var body: some View {
        Canvas { context, size in
            guard values.count >= 2, let minimum = values.min(), let maximum = values.max() else { return }
            let extent = max(1.0, Double(maximum - minimum))
            let points = values.enumerated().map { index, value in
                CGPoint(x: 2 + (size.width - 4) * Double(index) / Double(values.count - 1),
                        y: maximum == minimum ? size.height / 2 : 3 + (size.height - 6) * (1 - Double(value - minimum) / extent))
            }
            var line = Path()
            line.addLines(points)
            var fill = line
            let end = points[points.count - 1]
            fill.addLine(to: CGPoint(x: end.x, y: size.height))
            fill.addLine(to: CGPoint(x: points[0].x, y: size.height))
            fill.closeSubpath()
            let color = values.last! > values.first! ? LumaTheme.warm : LumaTheme.mint
            context.fill(fill, with: .linearGradient(Gradient(colors: [color.opacity(0.3), .clear]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2, y: end.y - 2, width: 4, height: 4)), with: .color(color))
        }
    }
}
