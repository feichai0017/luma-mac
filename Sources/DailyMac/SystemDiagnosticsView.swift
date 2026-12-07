import AppKit
import SwiftUI

struct NetworkQualityResult {
    var download: Double?
    var upload: Double?
    var responsiveness: Double?

    init?(_ data: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? {
            guard let n = json[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue.isFinite, n.doubleValue > 0 else { return nil }
            return n.doubleValue
        }
        download = number("dl_throughput").map { $0 / 1_000_000 }
        upload = number("ul_throughput").map { $0 / 1_000_000 }
        responsiveness = number("responsiveness") ?? number("dl_responsiveness")
        if download == nil && upload == nil && responsiveness == nil { return nil }
    }
}

struct SystemDiagnosticsView: View {
    enum Kind {
        case network, updates, appStore
        var title: String {
            switch self { case .network: return "网络质量"; case .updates: return "macOS 软件更新"; case .appStore: return "已安装的 App Store 应用" }
        }
        var executable: String? {
            switch self {
            case .network: return "/usr/bin/networkQuality"
            case .updates: return "/usr/sbin/softwareupdate"
            case .appStore: return ["/opt/homebrew/bin/mas", "/usr/local/bin/mas"].first { FileManager.default.isExecutableFile(atPath: $0) }
            }
        }
    }
    let kind: Kind
    @State private var runner = ToolProcess()
    @State private var running = false
    @State private var quality: NetworkQualityResult?
    @State private var message = ""
    @State private var deadline: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(kind.title,
                      systemImage: kind == .network ? "network" : kind == .appStore ? "app.badge" : "gearshape.2").font(.headline)
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button(running ? "取消" : kind == .network ? "开始测速" : "检查可用更新") {
                    if running { runner.cancel() } else { check() }
                }
                if kind == .appStore, let url = URL(string: "macappstore://showUpdatesPage") { Link("打开更新页", destination: url) }
                if kind == .updates, let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
                    Link("系统设置", destination: url)
                }
            }
            if let quality {
                HStack(spacing: 16) {
                    metric("下载", quality.download, "Mbps")
                    metric("上传", quality.upload, "Mbps")
                    metric("响应能力", quality.responsiveness, "RPM")
                }.transition(reduceMotion ? .identity : .opacity)
            }
            Text(message.isEmpty ? (kind == .network ? "使用 Apple 的 networkQuality 测量当前网络，会产生上下行流量。" : kind == .appStore ? "可用本机 mas 查询商店更新，或直接打开 App Store 更新页。" : "从系统的软件更新目录读取可用项目。") : message)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }.padding(14).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 14))
        .onDisappear { deadline?.cancel(); runner.cancel() }
    }

    private func metric(_ label: String, _ value: Double?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value.map { $0.formatted(.number.precision(.fractionLength(0...1))) + " " + unit } ?? "—")
                .bold().monospacedDigit().foregroundStyle(LumaTheme.mint)
        }
    }

    private func check() {
        guard !running else { return }
        guard let executable = kind.executable else {
            message = "这台 Mac 未检测到 mas 命令。点“打开更新页”即可在 App Store 查看更新。"
            return
        }
        let network = kind == .network
        running = true; quality = nil; message = network ? "正在测量当前网络…" : "正在读取系统更新目录…"
        do {
            try runner.run(executable: URL(fileURLWithPath: executable),
                           arguments: network ? ["-c", "-M", "20"] : kind == .appStore ? ["outdated"] : ["--list"], prefixLimit: 128 * 1024) { result in
                deadline?.cancel(); running = false
                if result.cancelled { message = "检查已停止。"; return }
                guard result.code == 0, !result.truncated else { message = "系统检查未完成，可稍后重试。"; return }
                if network {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        quality = NetworkQualityResult(Data(result.output.utf8))
                    }
                    message = quality == nil ? "系统未返回可用指标。" : "测量完成 · " + lumaTime(.now)
                } else if kind == .appStore {
                    let list = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    message = list.isEmpty ? "mas 未报告可用的商店更新。" : list
                } else {
                    let lines = result.output.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    let titles = lines.filter { $0.hasPrefix("Title:") || $0.hasPrefix("* Label:") }
                    let detailed = titles.filter { $0.hasPrefix("Title:") }
                    if !titles.isEmpty { message = (detailed.isEmpty ? titles : detailed).joined(separator: "\n") }
                    else { message = lines.contains(where: { $0.contains("No new software available") }) ? "系统报告当前没有可用更新。" : "系统未返回可识别的更新清单，请在系统设置中核对。" }
                }
            }
            deadline = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(network ? 35 : 90)) } catch { return }
                runner.cancel()
            }
        } catch { running = false; message = error.localizedDescription }
    }
}
