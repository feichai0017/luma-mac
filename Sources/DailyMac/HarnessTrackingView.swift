import SwiftUI
import Combine

struct HarnessTrackingView: View {
    @State private var desktop: HarnessStatusEvidence.Presence?
    @State private var web: HarnessStatusEvidence.Presence?
    @State private var accounts: [UsageObservedAccount] = []
    @State private var days = 7
    @State private var expanded = false
    @State private var setup = false
    @State private var revision = 0
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("DeepSeek Harness 账号").font(.callout.weight(.medium))
                Spacer()
                Button("设置与启动") { setup = true }
            }
            if desktop == nil && web == nil {
                Text("暂无活跃账号。可在「设置与启动」中连接桌面版，或开启 Harness Web 的账号识别。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let desktop { hostRow("桌面版", presence: desktop) }
            if let web { hostRow("Web", presence: web) }
            DisclosureGroup("按登录账号查看", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Picker("时间范围", selection: $days) {
                            Text("7 天").tag(7)
                            Text("30 天").tag(30)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 130)
                        Button("刷新") { revision += 1 }
                    }
                    Text("按 DeepSeek 账号路由的计量事件核对。其他服务商的用量可在档案里按会话确认。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if accounts.isEmpty { Text("所选时段暂无可核对的记录。").foregroundStyle(.secondary) }
                    ForEach(accounts) { row in
                        HStack {
                            Text(row.identity.title)
                            Spacer()
                            if row.amounts.events > 0 {
                                Text((row.partial ? "≥ " : "") + row.amounts.total.formatted() + " Token").monospacedDigit()
                            } else { Text("还没有已核对的计量").foregroundStyle(.secondary) }
                        }
                    }
                }.padding(.top, 6)
            }
            if let error { Text(error).foregroundStyle(LumaTheme.warm) }
        }.font(.caption)
        .sheet(isPresented: $setup, onDismiss: { revision += 1 }) {
            VStack(alignment: .trailing, spacing: 16) {
                HarnessSetupView()
                Button("完成") { setup = false }.keyboardShortcut(.defaultAction)
            }.padding(22).frame(width: 540)
        }
        .task(id: "\(expanded)-\(days)-\(revision)") {
            do {
                await refreshPresence()
                if expanded {
                    let rows = try await UsageLedger.shared.observedHarness(days: days)
                    try Task.checkCancellation()
                    accounts = rows
                }
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.error = "无法核对 Harness 的本机观测。"
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            if NSApp.isActive { Task { await refreshPresence() } }
        }
    }

    private func refreshPresence() async {
        let readings = await Task.detached(priority: .utility) {
            (try? HarnessStatusEvidence.presence(.desktop), try? HarnessStatusEvidence.presence(.web))
        }.value
        guard !Task.isCancelled else { return }
        (desktop, web) = readings
    }

    private func hostRow(_ host: String, presence: HarnessStatusEvidence.Presence) -> some View {
        HStack {
            Text(host).fontWeight(.medium)
            Text(presence.identity?.title ?? "已连接 · 未返回登录身份")
            Spacer()
            Text(lumaTime(presence.observedAt)).foregroundStyle(.secondary)
        }
    }
}
