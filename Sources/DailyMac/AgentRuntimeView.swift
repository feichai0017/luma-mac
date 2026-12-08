import AppKit
import SwiftUI

struct AgentRuntimeView: View {
    @State private var visible = false
    @State private var processes: AgentProcessSample?
    @State private var timings: [AgentTimingSample] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Agent 运行监视器", systemImage: "waveform.path.ecg").font(.title3.bold()).accessibilityIdentifier("runtime.title")
                Spacer()
                if let date = processes?.sampledAt {
                    Text("采样于 \(date.formatted(date: .omitted, time: .standard))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let sample = processes {
                HStack(spacing: 20) {
                    metric("Agent 常驻内存", lumaBytes(sample.attributedResidentBytes), tint: LumaTheme.mint)
                    metric("已归属进程", String(sample.attributedProcesses), tint: LumaTheme.lavender)
                    Spacer()
                }
                if sample.agents.isEmpty {
                    Text(sample.limited ? "进程列表读取受限。" : "这次采样没有发现可归属的 Agent 进程。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(sample.agents) { row in
                        HStack {
                            Text(row.name).frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(row.processCount) 个进程").foregroundStyle(.secondary)
                            Text(lumaBytes(row.residentBytes)).monospacedDigit().frame(width: 94, alignment: .trailing)
                        }.font(.callout)
                        GeometryReader { proxy in
                            Capsule().fill(LumaTheme.mint.opacity(0.12)).overlay(alignment: .leading) {
                                Capsule().fill(LumaTheme.mint.gradient)
                                    .frame(width: proxy.size.width * CGFloat(row.residentBytes) / CGFloat(max(1, sample.attributedResidentBytes)))
                            }
                        }.frame(height: 4).accessibilityHidden(true)
                    }
                }
                Text("共享运行时 \(sample.sharedRuntimeProcesses) · 其他进程 \(sample.otherProcesses) · 无法读取 \(sample.unreadableProcesses)" + (sample.limited ? " · 采样受限" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Text("按应用包与可执行文件归属，每 10 秒更新。常驻内存（RSS）相加时可能包含共享内存页。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView("读取本机进程…").controlSize(.small)
            }
            Divider()
            Label("最近 24 小时的响应表现", systemImage: "stopwatch").font(.headline)
            if timings.isEmpty {
                ProgressView("读取本地计时记录…").controlSize(.small)
            } else {
                ForEach(timings) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.source).font(.callout.weight(.semibold))
                            Spacer()
                            if let last = row.latestCompletion {
                                Text(lumaTime(last)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let elapsed = row.medianElapsedMilliseconds {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 14) { timingMetrics(row, elapsed) }
                                VStack(alignment: .leading, spacing: 4) { timingMetrics(row, elapsed) }
                            }
                        } else {
                            Text(row.unavailable ? "本机尚无可读计时来源。" : "采样范围内未找到带有效耗时的完成记录。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if row.limited || (row.unavailable && row.completedSamples > 0) {
                            Text("部分记录超出读取范围或暂不可读").font(.caption2).foregroundStyle(LumaTheme.warm)
                        }
                    }
                }
                Text("耗时与首个 Token 等待取中位数。OpenCode 速率按输出 Token 总量除以对应消息的总耗时计算，包含等待时间。计时每分钟更新。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
        .background(AgentRuntimeVisibility(visible: $visible))
        .task(id: visible, priority: .utility) {
            guard visible else { return }
            while !Task.isCancelled {
                let fresh = await sample { AgentRuntime.processes() }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { processes = fresh }
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .task(id: visible, priority: .utility) {
            guard visible else { return }
            while !Task.isCancelled {
                let fresh = await sample {
                    AgentRuntimeTiming.read(home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment)
                }
                guard !Task.isCancelled else { return }
                timings = fresh
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func sample<T: Sendable>(_ read: @escaping @Sendable () -> T) async -> T {
        let worker = Task.detached(priority: .utility, operation: read)
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private func metric(_ label: String, _ value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func timingMetrics(_ row: AgentTimingSample, _ elapsed: Double) -> some View {
        Text("完成 \(duration(elapsed)) · \(row.completedSamples) 次")
        if row.id == "codex" {
            Text(row.medianFirstTokenMilliseconds.map { "首个 Token \(duration($0)) · \(row.firstTokenSamples) 次" } ?? "首个 Token 暂无计时")
        }
        if row.id == "opencode" {
            Text(row.outputTokensPerElapsedSecond.map { "\($0.formatted(.number.precision(.fractionLength(1)))) 输出 Token/s · \(row.rateSamples) 条" } ?? "输出速率暂无计量")
        }
    }

    private func duration(_ ms: Double) -> String {
        ms >= 1000 ? "\((ms / 1000).formatted(.number.precision(.fractionLength(1)))) s" : "\(Int(ms.rounded())) ms"
    }
}

// AppKit keeps the main window's SwiftUI tree around when the menu bar app hides it.
// Occlusion tracking suspends both samplers while the host window is hidden or minimized.
private struct AgentRuntimeVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    final class Probe: NSView {
        var report: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(changed),
                                                       name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            changed()
        }
        @objc private func changed() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                report?(window?.occlusionState.contains(.visible) == true)
            }
        }
        deinit { NotificationCenter.default.removeObserver(self) }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = { visible = $0 }
        return probe
    }
    func updateNSView(_ nsView: Probe, context: Context) {}
}
