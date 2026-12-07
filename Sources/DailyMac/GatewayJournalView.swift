import SwiftUI

struct GatewayJournalView: View {
    let identities: [GatewayIdentity]
    @State private var expanded = false
    @State private var records: [GatewayReceipt] = []
    @State private var visible = 12
    @State private var issue = ""
    @State private var refresh = 0
    private func money(_ amount: Double?) -> String {
        amount.map { "$" + $0.formatted(.number.precision(.fractionLength(2...8))) } ?? "—"
    }
    private func accountName(_ r: GatewayReceipt) -> String {
        if r.fromCPA == true { return r.cpaAccount.map { "CPA " + $0 } ?? "CPA 账号未返回" }
        guard let id = r.identity else { return "未知账号" }
        return identities.first { $0.id == id }?.name ?? "账号 " + String(id.uuidString.prefix(8))
    }
    private func models(_ r: GatewayReceipt) -> String {
        let forwarded = r.forwarded.map { " → 路由 " + $0 } ?? ""
        return "请求 " + r.requested + forwarded + " → 返回 " + (r.model ?? "—")
    }
    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:8) {
                Text("本机保存最近 2,000 次转发。输入含缓存；金额单位为美元。缺少上游计量的字段显示为 —。").font(.caption).foregroundStyle(.secondary)
                if records.isEmpty && issue.isEmpty { Text("暂无已转发的请求").font(.caption) }
                if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(.red) }
                ForEach(records.prefix(visible)) { r in
                    let account = accountName(r)
                    VStack(alignment:.leading,spacing:3) {
                        HStack {
                            Text(account).bold()
                            Text((r.provider?.rawValue ?? "CPA") + (r.node.map { " / " + $0 } ?? ""))
                            Spacer()
                            Text(r.started.formatted(date:.abbreviated,time:.standard))
                        }
                        Text((r.track?.rawValue ?? "CPA") + " · " + models(r) + " · HTTP \(r.status) · \(r.duration.formatted(.number.precision(.fractionLength(2)))) s")
                        if r.complete == false { Text("传输中断 · 已收到的用量可能不完整").foregroundStyle(.secondary) }
                        Text("输入 \(r.input.map(String.init) ?? "—")  输出 \(r.output.map(String.init) ?? "—")  缓存读取 \(r.cacheRead.map(String.init) ?? "—")  缓存写入 \(r.cacheWrite.map(String.init) ?? "—")")
                        Text("上游费用 " + money(r.reportedUSD) + "    " + (r.customTariff == nil ? "公开单价估算 " : "自定义单价估算 ") + money(r.estimatedUSD))
                        if let rate = r.customTariff {
                            Text("当时单价 / 百万 token · 输入 \(rate.input.formatted()) · 缓存读 \(rate.cached.formatted()) · 输出 \(rate.output.formatted())" + (rate.cacheWrite.map { " · 缓存写 " + $0.formatted() } ?? ""))
                                .foregroundStyle(.secondary)
                        }
                    }.font(.caption.monospacedDigit()).textSelection(.enabled)
                    Divider()
                }
                if records.count > visible { Button("显示更多") { visible += 24 } }
                Link("内置公开单价涵盖 GPT-4.1 系列和 GPT-5 mini。",destination:URL(string:"https://developers.openai.com/api/docs/pricing")!).font(.caption)
            }.padding(.vertical,6)
        } label: { Label("网关请求明细",systemImage:"list.bullet.rectangle") }
        .onReceive(NotificationCenter.default.publisher(for:GatewayJournal.changed).receive(on:RunLoop.main)) { _ in
            if expanded { refresh += 1 }
        }
        .task(id:expanded ? refresh : -1) {
            guard expanded else { return }
            do {
                try await Task.sleep(for:.milliseconds(150))
                let rows = try await GatewayJournal.shared.recent()
                try Task.checkCancellation()
                records = rows; issue = ""
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
}
