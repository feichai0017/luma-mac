import SwiftUI

#if !LUMA_STORE
struct TrackedAgentAccounts: View {
    @ObservedObject private var monitor = AgentDiscoveryMonitor.shared
    @State private var expanded = false

    var body: some View {
        if monitor.preferences.hasConfigured {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(AgentDiscoveryClient.allCases.filter { monitor.preferences.selected.contains($0) }) { client in
                        let observation = monitor.observation(for: client)
                        HStack(alignment: .firstTextBaseline) {
                            Text(client.title).font(.callout.weight(.medium))
                            Spacer()
                            Text(label(client, observation)).font(.callout)
                            if let date = observation?.loginObservedAt ?? observation?.observedAt {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                            }
                        }
                        if client == .antigravity {
                            antigravityQuota(installed: observation?.installed == true)
                        }
                    }
                }.padding(.top, 6)
            } label: {
                Label(monitor.preferences.enabled ? "后台跟踪 · \(monitor.preferences.selected.count) 款 Agent" : "后台跟踪已暂停",
                      systemImage: "antenna.radiowaves.left.and.right")
            }.accessibilityIdentifier("accounts.tracking")
        }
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

    private func label(_ client: AgentDiscoveryClient, _ observation: AgentConnectionStatus.Observation?) -> String {
        guard let observation else { return "等待本机检查" }
        if !observation.installed { return "未发现安装" }
        if monitor.preferences.enabled, observation.login == .confirmed, let current = monitor.accountStatus[client] {
            return current
        }
        return observation.login?.label ?? (client.accountProvider == nil ? "已安装" : "等待核对登录")
    }
}

struct AccountUsageSummary: View {
    let profile: UUID
    let name: String
    @State private var reviewing = false
    @State private var revision = 0
    let source: UsageAnalyticsSource
    @State private var expanded = false
    @State private var days = 7
    @State private var sample: UsageProfileTotals?
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        DisclosureGroup("本档案用量", isExpanded: $expanded) {
            if expanded {
                HStack {
                    Picker("统计时段", selection: $days) {
                        Text("近 7 天").tag(7)
                        Text("近 30 天").tag(30)
                    }.pickerStyle(.segmented).frame(maxWidth: 180)
                    Spacer()
                    if source == .harness || source == .antigravity {
                        Button("核对用量归属") { reviewing = true }.accessibilityIdentifier("accounts.usage.review")
                    }
                }
                Group {
                    if !loaded { ProgressView().controlSize(.small) }
                    else if failed { Text("本次读取失败，请重新展开。") }
                    else if let sample, sample.available {
                        VStack(alignment: .leading, spacing: 4) {
                            if sample.amounts.events > 0 {
                                Text("\(sample.amounts.total.formatted()) Token")
                                    .font(.headline.monospacedDigit())
                            } else { Text(sample.partial ? "已检查部分未见计量" : "已读档案中未见计量") }
                            if let cost = sample.amounts.recordedUSD {
                                Text("已记录费用 " + cost.formatted(.currency(code: "USD").precision(.fractionLength(2...5))))
                            }
                            if sample.partial { Text("仅包含已读部分。") }
                        }
                    } else if sample != nil { Text("此档案暂无可读的本地计量记录。") }
                    else { Text("现有日志无法区分这个账号。可在「用量分析」查看客户端合计。") }
                }.font(.callout).padding(.vertical, 5)
            }
        }
        .sheet(isPresented: $reviewing, onDismiss: { revision += 1 }) {
            UsageOwnershipView(source: source, profile: profile, name: name, days: days)
        }
        .task(id: "\(expanded)-\(days)-\(revision)") {
            guard expanded else { return }
            loaded = false
            failed = false
            do {
                let report = try await UsageLedger.shared.report(days: days, source: source)
                guard !Task.isCancelled else { return }
                sample = report.profiles.first { $0.id == profile && $0.source == source }
            } catch { if Task.isCancelled { return }; failed = true }
            loaded = true
        }
    }
}
#endif
