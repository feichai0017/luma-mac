import SwiftUI
import Combine

/// The CLI owns its status line. Linking a login to a quota profile is always an explicit action.
struct AntigravityTrackingView: View {
    @State private var state: AntigravityStatusLine.State?
    @State private var error: String?
    @State private var observation: AntigravityObservedAccount?
    @State private var accounts: [UsageObservedAccount] = []
    @State private var hasHistory = false
    @State private var expanded = false
    @State private var days = 7
    @State private var revision = 0
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Antigravity CLI 账号").font(.callout.weight(.medium))
                Spacer()
                if state == .installed {
                    Button("断开状态行") { configure(false) }
                } else if state == .available {
                    Button("接入状态行") { configure(true) }.accessibilityIdentifier("accounts.agy.connect")
                } else if state == .conflict {
                    Text("已有自定义状态行").foregroundStyle(.secondary)
                }
            }
            if state == .installed {
                if let observation {
                    HStack {
                        Text(observation.title).font(.body.weight(.medium))
                        if let plan = observation.plan { Text(plan) }
                        Spacer()
                        Text("最后观测 " + lumaTime(observation.observedAt)).foregroundStyle(.secondary)
                    }
                } else {
                    Text("下次在 agy 中打开会话后，栖光会显示最近观测到的账号。").foregroundStyle(.secondary)
                }
            } else if state == .available {
                Text("启用后，agy 底栏显示脱敏账号和上下文。栖光仅在本机记录账号与会话的关联，可随时断开。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if state == .installed || hasHistory {
                DisclosureGroup("按登录账号查看", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Picker("时间范围", selection: $days) {
                                Text("7 天").tag(7)
                                Text("30 天").tag(30)
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 130)
                            Button("刷新") { revision += 1 }
                            Spacer()
                            Button("清除观测…", role: .destructive) { confirmClear = true }
                        }
                        Text("只有同一会话中能核对身份的模型计量才归到该账号。临近切换、缺少证据的使用保留为未归属。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if accounts.isEmpty { Text("所选时段暂无可核对的记录。").foregroundStyle(.secondary) }
                        ForEach(accounts, id: \.identity.id) { row in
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
            }
            if let error { Text(error).foregroundStyle(LumaTheme.warm) }
        }
        .font(.caption)
        .task(id: "\(expanded)-\(days)-\(revision)") { await reload() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: AntigravityStatusLine.didObserve)
            .throttle(for: .seconds(5), scheduler: RunLoop.main, latest: true)) { _ in
            if state == .installed { revision += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
        .alert("清除本机的 Antigravity 账号观测？", isPresented: $confirmClear) {
            Button("清除", role: .destructive) {
                do {
                    try AntigravityStatusEvidence.clear()
                    accounts = []
                    observation = nil
                    revision += 1
                } catch { self.error = "清除未完成，请稍后重试。" }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("这会清除栖光记录的身份与会话证据。若状态行仍在运行，新事件将继续记录。") }
    }

    private func configure(_ enabled: Bool) {
        do {
            try AntigravityStatusLine().setEnabled(enabled)
            revision += 1
        } catch {
            state = try? AntigravityStatusLine().state()
            self.error = (error as? CatalogFailure)?.message ?? "无法完成更新，请核对此前的观测记录。"
        }
    }

    private func reload() async {
        do {
            state = try AntigravityStatusLine().state()
            let history = try AntigravityStatusEvidence.load(home: FileManager.default.homeDirectoryForCurrentUser)
            hasHistory = !history.accounts.isEmpty
            observation = history.current.flatMap { history.accounts[$0] }
            if expanded {
                let result = try await UsageLedger.shared.observedAntigravity(days: days)
                try Task.checkCancellation()
                accounts = result
            }
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? CatalogFailure)?.message ?? "无法读取状态行配置或本机观测。"
        }
    }
}
