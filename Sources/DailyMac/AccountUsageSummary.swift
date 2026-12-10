import SwiftUI

#if !LUMA_STORE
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
