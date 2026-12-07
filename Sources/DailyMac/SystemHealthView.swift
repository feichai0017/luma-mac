import SwiftUI
import ApplicationServices

struct SystemHealthView: View {
    @ObservedObject private var monitor = MacHealthMonitor.shared
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Mac 健康",systemImage:"heart.text.square").font(.title2.bold())
            HStack {
                Button(monitor.checking ? "正在检查…" : "检查 Mac") { Task { await monitor.refresh() } }.buttonStyle(LumaButton(primary:true)).disabled(monitor.checking)
                if let date = monitor.date { Text(date, style:.time).font(.caption).foregroundStyle(.secondary) }
            }
            if monitor.date != nil {
                if monitor.issues.isEmpty { Label("此次检查未发现提醒项",systemImage:"checkmark.circle").foregroundStyle(LumaTheme.mint) }
                ForEach(monitor.issues) { issue in Label(issue.text,systemImage:issue.icon).foregroundStyle(LumaTheme.warm) }
                ForEach(monitor.detail, id:\.self) { item in Text(item).font(.callout).foregroundStyle(.secondary) }
            }
            SystemDiagnosticsView(kind: .network)
            Divider()
            Toggle("每五分钟在本机检查",isOn:Binding(get:{monitor.enabled},set:{monitor.setEnabled($0)}))
            Toggle("出现新的健康提醒时通知我",isOn:Binding(get:{ monitor.alerts },set:{ value in Task { await monitor.setAlerts(value) } })).disabled(!monitor.enabled)
            Text("检查电量和耗电速度、内存压力、温度、已挂载本地卷的剩余空间及应用响应。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("辅助功能设置…") {
                    if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
                }
                Button("打开活动监视器") { if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.ActivityMonitor") { NSWorkspace.shared.open(url) } }
            }
            if let message = monitor.message { Text(message).font(.caption) }
        }
    }
}
