import AppKit
import SwiftUI

struct SystemProtectionView: View {
    @ObservedObject private var defense = SystemProtection.shared
    @State private var confirmClear = false
    @State private var confirmDeactivate = false
    @State private var assessing = false
    @State private var assessment = ""
    @State private var runner = ToolProcess()

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            LaunchItemWatchView()
            Divider()
            Label("系统执行防护",systemImage:"shield.checkered").font(.headline)
            Text(defense.installation).font(.callout)
            if defense.embedded {
                if !defense.enabled { Text("启用时需从 /Applications 打开已签名的栖光，并依照 macOS 提示批准。").font(.caption).foregroundStyle(LumaTheme.secondary) }
                if !defense.service.isEmpty { Text(defense.service).font(.callout).foregroundStyle(defense.active ? LumaTheme.mint : LumaTheme.secondary) }
                if let c = defense.counters, defense.active {
                    Text("本次启动已应答 " + String(c.checked) + " 次执行授权，阻止 " + String(c.blocked) + " 次。当前用户有 " + String(c.rules) + " 条规则。").font(.caption)
                    if c.missed > 0 { Text("另有 " + String(c.missed) + " 次授权未获系统确认。").font(.caption) }
                }
                HStack {
                    if defense.enabled { Button("停用扩展") { confirmDeactivate = true } }
                    else { Button("请求启用扩展") { defense.requestChange(activate:true) } }
                    Button("刷新状态") { defense.refresh() }
                    if defense.active { Button("实测执行拦截") { defense.verifyEnforcement() }.disabled(defense.ruleBusy) }
                }.disabled(defense.operation)
                if defense.active || defense.monitoring {
                    Toggle("持续检查我启动的未签名和临时签名程序",isOn:Binding(get:{defense.monitoring},set:{defense.setMonitoring($0)}))
                    Text("首次执行后由当前用户的栖光调用 ClamAV。命中并核实后，阻止同一文件再次执行。").font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if !defense.monitorState.isEmpty {
                    Text(defense.monitorState + " 本次后台检查 " + String(defense.monitorChecked) + " 项，新增规则 " + String(defense.monitorBlocked) + " 条，队列溢出 " + String(defense.monitorDropped) + " 项。")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if defense.active {
                    HStack {
                        Button(defense.ruleBusy ? "正在处理…" : "扫描并阻止命中程序…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
                            panel.treatsFilePackagesAsDirectories = true
                            panel.message = "选择当前用户拥有的单个 Mach-O 可执行文件。ClamAV 命中后，扩展将核对 SHA-256 和文件身份，再阻止同一用户执行此文件。"
                            if panel.runModal() == .OK, let url = panel.url { defense.scanAndBlock(url) }
                        }
                        if (defense.counters?.rules ?? 0) > 0 { Button("清除我的规则") { confirmClear = true } }
                    }.disabled(defense.ruleBusy)
                    Text("规则保留到扩展进程退出。程序被替换或内容有变化后需要重新扫描。").font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if !defense.notice.isEmpty { Text(defense.notice).font(.caption).foregroundStyle(LumaTheme.secondary) }
            }
            HStack {
                Button(assessing ? "正在检查…" : "用 Gatekeeper 检查应用…") { assessApplication() }.disabled(assessing)
                if assessing { Button("取消") { runner.cancel() } }
            }
            if !assessment.isEmpty { Text(assessment).font(.caption).textSelection(.enabled) }
        }
        .task {
            defense.refresh()
            guard defense.embedded else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(5)) } catch { return }
                defense.refresh()
            }
        }
        .onDisappear { if assessing { runner.cancel() } }
        .confirmationDialog("停用系统执行防护？",isPresented:$confirmDeactivate) {
            Button("请求停用",role:.destructive) { defense.requestChange(activate:false) }
        }
        .confirmationDialog("清除当前用户的执行阻止规则？",isPresented:$confirmClear) {
            Button("清除规则",role:.destructive) { defense.clearRules() }
        }
    }

    private func assessApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let app = panel.url else { return }
        assessment = ""; assessing = true
        do {
            try runner.run(executable:URL(fileURLWithPath:"/usr/sbin/spctl"),arguments:["--assess","--type","execute","--verbose=2",app.path],prefixLimit:8192) { result in
                assessing = false
                let lines = result.output.split(separator:"\n").map(String.init)
                let detail = lines.first { $0.hasPrefix("source=") } ?? ""
                if result.cancelled { assessment = "评估已取消。" }
                else if result.code == 0 { assessment = "Gatekeeper 允许执行 " + app.lastPathComponent + "。" + detail }
                else if result.code == 3, lines.contains(where:{ $0.hasSuffix(": rejected") }) {
                    assessment = "Gatekeeper 拒绝执行 " + app.lastPathComponent + "。" + detail
                } else { assessment = "系统未完成对该应用的评估（退出码 " + String(result.code) + "）。" }
            }
        } catch { assessing = false; assessment = "无法启动系统策略评估。" }
    }
}
