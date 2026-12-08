import SwiftUI

struct GatewayUsageSummaryView: View {
    let days: Int
    let revision: Int
    let databaseURL: URL
    @State private var expanded = false
    @State private var report: GatewayUsageReport?
    @State private var failed = false
    private struct Request: Equatable {
        let expanded: Bool
        let days, revision: Int
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let report, report.days == days {
                        if report.available {
                            ForEach(report.sources) { row in summary(row) }
                            if report.partial {
                                Text("仅统计本机已读取的请求记录，账本最多保留 \\(report.retentionLimit) 条。")
                                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                            }
                            Text("同一次请求可能同时出现在客户端、本机代理与 CPA 中。").font(.caption).foregroundStyle(LumaTheme.secondary)
                        } else {
                            Text("本机还没有网关请求账本。").font(.callout).foregroundStyle(LumaTheme.secondary)
                        }
                    } else if failed {
                        Text("暂时无法读取网关请求账本。").font(.callout).foregroundStyle(LumaTheme.secondary)
                    } else {
                        ProgressView("读取请求账本…").controlSize(.small)
                    }
                }.padding(.top, 8)
            }
        } label: { Label("网关账本 · 全部请求", systemImage: "arrow.left.arrow.right") }
        .accessibilityIdentifier("studio.gateway.disclosure")
        .task(id: Request(expanded: expanded, days: days, revision: revision), priority: .utility) {
            guard expanded else { return }
            failed = false
            let window = days, url = databaseURL
            do {
                let task = Task.detached(priority: .utility) { try GatewayUsageReport.read(days: window, databaseURL: url) }
                let reading = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
                try Task.checkCancellation()
                report = reading
            } catch {
                if !Task.isCancelled { failed = true; report = nil }
            }
        }
    }

    private func summary(_ row: GatewayUsageReport.Totals) -> some View {
        let title = row.source == .localProxy ? "本机代理" : "托管 CPA"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                Text("\\(row.requests) 次请求").monospacedDigit()
            }
            if row.requests > 0 {
                Text((row.tokens.map { $0.formatted() + " Token" } ?? "无 Token 读数") +
                     " · \\(row.meteredRequests)/\\(row.requests) 次有完整输入输出计量")
                Text("实录 " + money(row.reportedUSD) + " · 估价 " + money(row.estimatedUSD) + " · \\(row.unpricedRequests) 次缺价")
                    .help("实录取自上游返回的美元金额。有费率且缺少实录金额的请求计入估价。")
            }
        }
        .font(.caption).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("studio.gateway." + row.source.rawValue)
    }

    private func money(_ value: Double?) -> String {
        value?.formatted(.currency(code: "USD").precision(.fractionLength(2...8))) ?? "—"
    }
}
