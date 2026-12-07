import SwiftUI

/// Menu extras consume snapshots only. Opening the menu never starts a scan or a provider request.
struct AccountMenuSummaryView: View {
    @AppStorage("accountBook.v1") private var bookData: Data?
    @AppStorage(AccountLocalQuota.cacheKey) private var quotaData: Data?
    @ObservedObject private var gateway = LocalGatewayModel.shared

    @State private var routeIssue: String?

    private var active: AccountProfile? {
        guard let bookData, let state = try? JSONDecoder().decode(AccountBookState.self, from: bookData) else { return nil }
        return state.profiles.first(where: { $0.id == state.activeID }) ?? state.profiles.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let active {
                HStack {
                    Label(active.name, systemImage: active.warning == nil ? "person.crop.circle" : "bell.badge.fill")
                        .foregroundStyle(active.warning == nil ? LumaTheme.text : LumaTheme.warm)
                    Spacer()
                    Text(active.provider.title).foregroundStyle(LumaTheme.secondary)
                }
                let balances = active.metricList.filter { $0.kind == .balance || $0.kind == .percentage }
                let metrics = balances.isEmpty ? Array(active.metricList.prefix(1)) : balances
                if metrics.isEmpty {
                    Text("尚无额度记录").foregroundStyle(LumaTheme.secondary)
                } else {
                    ForEach(Array(metrics.enumerated()), id: \.offset) { _, metric in
                        HStack {
                            Text(metric.title).foregroundStyle(LumaTheme.secondary)
                            Spacer()
                            Text(metric.display).monospacedDigit()
                        }
                    }
                }
                if let warning = active.warning { Text(warning).foregroundStyle(LumaTheme.warm) }
                if let observed = active.source == .manual ? active.manualObserved : active.snapshot?.updated {
                    Text("记录于 " + lumaTime(observed)).foregroundStyle(LumaTheme.secondary)
                }
            }
            if let quotaData, let quota = try? JSONDecoder().decode(AccountLocalQuota.self, from: quotaData) {
                Text("本机 Codex · " + lumaTime(quota.observed)).foregroundStyle(LumaTheme.secondary)
                ForEach(Array(quota.windows.enumerated()), id: \.offset) { _, period in
                    HStack {
                        Text(period.title)
                        Spacer()
                        Text(period.used.formatted(.number.precision(.fractionLength(0...2))) + "% 已用").monospacedDigit()
                    }
                }
            }
            if !gateway.state.plans.isEmpty {
                Menu("切换账号池方案") {
                    ForEach(gateway.state.plans) { plan in
                        Button {
                            do { try gateway.select(plan); routeIssue = nil }
                            catch { routeIssue = error.localizedDescription }
                        } label: {
                            if gateway.state.active == plan.id { Label(plan.name, systemImage:"checkmark") }
                            else { Text(plan.name) }
                        }
                    }
                }.disabled(gateway.starting)
                if let routeIssue { Text(routeIssue).foregroundStyle(LumaTheme.warm) }
            }
            HStack {
                Label("模型网关", systemImage: "network")
                Spacer()
                Text(gateway.port != nil ? (gateway.activePlanName ?? "本机") + " · 本机运行中" : (gateway.starting ? "正在启动" : "已停止"))
                    .foregroundStyle(gateway.port == nil ? LumaTheme.secondary : LumaTheme.mint)
            }
        }.font(.caption)
    }
}
