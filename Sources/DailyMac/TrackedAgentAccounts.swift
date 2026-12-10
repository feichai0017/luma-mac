import SwiftUI

#if !LUMA_STORE
struct TrackedAgentAccounts: View {
    @ObservedObject private var monitor = AgentDiscoveryMonitor.shared
    @ObservedObject private var book = AccountBook.shared
    @State private var expanded = false
    @State private var client = UsageAnalyticsSource.codex
    @State private var days = 7
    @State private var revision = 0
    @State private var sample: Sample?
    @State private var error: String?
    @State private var confirmClear = false

    private struct AccountRow: Identifiable {
        let id: String
        let title: String
        let amounts: UsageAmounts
        let partial: Bool
    }

    private struct Sample {
        var totals: UsageAmounts
        var partial: Bool
        var accounts: [AccountRow] = []
        var presence: [String] = []
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack { clientPicker; Spacer(); periodPicker }
                        VStack(alignment: .leading) { clientPicker; periodPicker }
                    }
                    if let discoveryClient = AgentDiscoveryClient(rawValue: client.rawValue) {
                        Text(monitor.connectionDetail(for: discoveryClient)).foregroundStyle(LumaTheme.secondary)
                            .accessibilityIdentifier("accounts.usage.connection")
                    }
                    if let error { Text(error).foregroundStyle(LumaTheme.warm) }
                    if let sample {
                        ForEach(sample.presence, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        HStack {
                            Text("客户端用量").fontWeight(.medium)
                            Spacer()
                            Text(amount(sample.totals, partial: sample.partial)).monospacedDigit()
                        }
                        if !sample.accounts.isEmpty {
                            Divider()
                            ForEach(sample.accounts) { row in
                                HStack {
                                    Text(row.title).lineLimit(2)
                                    Spacer()
                                    Text(amount(row.amounts, partial: row.partial)).monospacedDigit()
                                }
                            }
                        }
                        if client == .antigravity && (monitor.preferences.selected.contains(.antigravity) || !sample.accounts.isEmpty) {
                            DisclosureGroup("额度与记录") {
                                if monitor.preferences.selected.contains(.antigravity) {
                                    antigravityQuota(installed: monitor.observation(for: .antigravity)?.installed == true)
                                }
                                if !sample.accounts.isEmpty {
                                    Button("清除账号观测…", role: .destructive) { confirmClear = true }
                                }
                            }
                        }
                    } else if error == nil { ProgressView().controlSize(.small) }
                }
                .font(.callout).padding(.top, 8)
                .task(id: "\(client.rawValue)-\(days)-\(revision)") {
                    sample = nil
                    error = nil
                    repeat {
                        await reload()
                        do { try await Task.sleep(for: .seconds(45)) } catch { return }
                        while !NSApp.isActive {
                            do { try await Task.sleep(for: .seconds(10)) } catch { return }
                        }
                    } while !Task.isCancelled
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
            }
        } label: {
            Text("本机 Agent 账号与用量").accessibilityIdentifier("accounts.usage.identities")
        }
        .alert("清除本机的 Antigravity 账号观测？", isPresented: $confirmClear) {
            Button("清除", role: .destructive) {
                do {
                    try AntigravityStatusEvidence.clear()
                    Task { await UsageLedger.shared.invalidateOwnership(); revision += 1 }
                } catch { self.error = "清除未完成，请稍后重试。" }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("已接入的客户端会继续记录新观测。") }
    }

    private var clientPicker: some View {
        Picker("客户端", selection: $client) {
            ForEach(UsageAnalyticsSource.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.menu).fixedSize().accessibilityIdentifier("accounts.usage.client")
    }

    private var periodPicker: some View {
        Picker("统计时段", selection: $days) { Text("7 天").tag(7); Text("30 天").tag(30) }
            .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            .accessibilityIdentifier("accounts.usage.period")
    }

    private func amount(_ value: UsageAmounts, partial: Bool) -> String {
        if value.events == 0 { return partial ? "已读部分暂无计量" : "暂无已核对计量" }
        return (partial ? "≥ " : "") + value.total.formatted() + " Token"
    }

    @MainActor private func reload() async {
        let source = client, period = days
        do {
            let report = try await UsageLedger.shared.report(days: period, source: source, detailLimit: 0)
            let coverage = report.coverage.first
            var result = Sample(totals: report.totals, partial: coverage?.limited == true ||
                coverage?.unavailable == true || (coverage?.unverifiedEvents ?? 0) > 0)
            switch source {
            case .harness, .antigravity:
                let rows = source == .harness ? try await UsageLedger.shared.observedHarness(days: period)
                                              : try await UsageLedger.shared.observedAntigravity(days: period)
                result.accounts = rows.map { .init(id: $0.id, title: $0.identity.title, amounts: $0.amounts, partial: $0.partial) }
                result.presence = await Self.observedPresence(for: source)
            default:
                let names = Dictionary(uniqueKeysWithValues: book.state.profiles.map { ($0.id, $0.name) })
                result.accounts = report.profiles.compactMap { row in
                    guard let name = names[row.id], row.available else { return nil }
                    return .init(id: row.id.uuidString, title: name, amounts: row.amounts, partial: row.partial)
                }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            }
            try Task.checkCancellation()
            sample = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            sample = nil
            self.error = "暂时无法读取本机用量。"
        }
    }

    private static func observedPresence(for source: UsageAnalyticsSource) async -> [String] {
        await Task.detached(priority: .utility) {
            if source == .antigravity {
                guard let account = try? AntigravityStatusEvidence.current() else { return [] }
                return ["最近观测 · " + ([account.title, account.plan, lumaTime(account.observedAt)].compactMap { $0 }.joined(separator: " · "))]
            }
            return HarnessStatusEvidence.Host.allCases.compactMap { host in
                guard let presence = try? HarnessStatusEvidence.presence(host) else { return nil }
                return (host == .desktop ? "桌面版" : "Web") + " · " + (presence.identity?.title ?? "等待登录") + " · " + lumaTime(presence.observedAt)
            }
        }.value
    }

    @ViewBuilder private func antigravityQuota(installed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("允许已登录的 agy 在后台读取模型额度", isOn: Binding(
                get: { monitor.antigravityQuotaEnabled }, set: { monitor.setAntigravityQuotaEnabled($0) }
            )).toggleStyle(.switch).controlSize(.small).font(.caption)
                .accessibilityIdentifier("accounts.antigravity.quota.optIn")
            if monitor.antigravityQuotaEnabled {
                HStack {
                    Text("当前客户端额度").font(.callout.weight(.medium))
                    Spacer()
                    if monitor.antigravityQuotaLoading { ProgressView().controlSize(.small) }
                    Button("刷新额度") { monitor.refreshAntigravityQuota() }
                        .disabled(!installed || !monitor.preferences.enabled || monitor.antigravityQuotaLoading)
                        .help("近 20 秒内的刷新复用同一次查询")
                        .accessibilityIdentifier("accounts.antigravity.quota.refresh")
                }
                if let sample = monitor.antigravityQuota {
                    ForEach(sample.buckets) { row in
                        HStack(spacing: 6) {
                            Text(row.group + " · " + row.name)
                            Spacer()
                            Text("剩余 " + row.remainingFraction.formatted(.percent.precision(.fractionLength(0...1))))
                                .fontWeight(.medium)
                            if let reset = row.reset { Text(reset.formatted(date: .abbreviated, time: .shortened) + " 重置") }
                        }.font(.caption.monospacedDigit())
                    }
                    if sample.skipped > 0 { Text("另有 \(sample.skipped) 个额度项目缺少可识别的读数。").font(.caption) }
                } else if let error = monitor.antigravityQuotaError {
                    Text(error).font(.caption).foregroundStyle(LumaTheme.secondary)
                } else if !monitor.antigravityQuotaLoading {
                    Text(!installed ? "等待发现本机 agy。" : (monitor.preferences.enabled ? "等待首次查询。" : "后台跟踪已暂停。"))
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if let checked = monitor.antigravityQuotaChecked {
                    Text("上次查询 " + checked.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(LumaTheme.secondary)
                }
            }
        }.padding(.vertical, 4)
    }
}
#endif
