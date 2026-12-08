import SwiftUI

struct UsageAnalyticsView: View {
    var ledger: UsageLedger = .shared
    var gatewayURL: URL = GatewayUsageReport.databaseURL
    @State private var days = 7
    @State private var source: UsageAnalyticsSource?
    @State private var generation = 0
    @State private var report: UsageAnalyticsReport?
    @State private var loading = false
    @State private var failure: String?
    @State private var rankingLimit = 4
    @State private var byProvider = false
    @State private var loadedSource: UsageAnalyticsSource?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Selection: Equatable {
        let days: Int
        let source: UsageAnalyticsSource?
        let generation: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                Label("用量趋势", systemImage: "chart.xyaxis.line")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                Spacer()
                Picker("来源", selection: $source) {
                    Text("全部 Agent").tag(Optional<UsageAnalyticsSource>.none)
                    ForEach(UsageAnalyticsSource.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.labelsHidden().fixedSize().accessibilityIdentifier("studio.usage.source")
                Picker("时间范围", selection: $days) {
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 104)
                Button { generation += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(loading).symbolEffect(.bounce, options:.nonRepeating, value:reduceMotion ? 0 : generation).help("重新读取本机计量记录").accessibilityLabel("刷新用量").accessibilityIdentifier("studio.usage.refresh")
            }
            if let report, report.days == days, loadedSource == source {
                summary(report)
                UsageTrend(report: report)
                if let failure { Text(failure).font(.caption).foregroundStyle(LumaTheme.warm) }
                if !report.models.isEmpty { ranking(report) }
                disclosure(report)
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
            } else {
                ProgressView("正在读取本地计量…").controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
            GatewayUsageSummaryView(days: days, revision: generation, databaseURL: gatewayURL)
        }
        .padding(19)
        .lumaGlassSurface(tint: LumaTheme.lavender, radius: 18)
        .task(id: Selection(days: days, source: source, generation: generation), priority: .utility) {
            loading = true
            failure = nil
            rankingLimit = 4
            do {
                let fresh = try await ledger.report(days: days, source: source)
                try Task.checkCancellation()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { report = fresh; loadedSource = source }
                loading = false
            } catch is CancellationError {
                // The replacement task owns the loading indicator.
            } catch {
                guard !Task.isCancelled else { return }
                failure = "暂时无法刷新用量。可以再试一次。"
                loading = false
            }
        }
    }

    private func summary(_ report: UsageAnalyticsReport) -> some View {
        let totals = report.totals
        return HStack(spacing: 8) {
            metric("已记录 Token", measured(totals.total, totals), "sum", LumaTheme.lavender)
            metric("输入（含缓存）", measured(totals.uncachedInput + totals.cacheRead + totals.cacheWrite, totals),
                   "arrow.down.left", LumaTheme.mint)
            metric("输出", measured(totals.output, totals), "arrow.up.right", LumaTheme.warm)
            metric("已记录费用", totals.recordedUSD.map { $0.formatted(.currency(code: "USD").precision(.fractionLength(2...5))) } ?? "—",
                   "dollarsign", LumaTheme.secondary)
        }
    }

    private func metric(_ name: String, _ value: String, _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(name, systemImage: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(color)
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .contentTransition(reduceMotion ? .identity : .numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10)
        .background(color.opacity(0.085), in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11).strokeBorder(color.opacity(0.15), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }

    private func ranking(_ report: UsageAnalyticsReport) -> some View {
        let rows = byProvider ? report.providers.map {
            UsageModelBucket(source: $0.source, provider: $0.provider, model: $0.provider, amounts: $0.amounts)
        } : report.models
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("用量排行").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("排行维度", selection: $byProvider) {
                    Text("模型").tag(false)
                    Text("来源 / 提供商").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
            }
            ForEach(rows.prefix(rankingLimit)) { row in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.model).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Text(byProvider || row.source.title == row.provider ? row.source.title : "\(row.source.title) · \(row.provider)")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    GeometryReader { geometry in
                        let fraction = Double(row.amounts.total) / Double(max(1, report.totals.total))
                        ZStack(alignment: .leading) {
                            Capsule().fill(LumaTheme.line)
                            Capsule().fill(LumaTheme.lavender.gradient)
                                .frame(width: geometry.size.width * min(1, max(0, fraction)))
                        }
                    }.frame(maxWidth: 126).frame(height: 4).accessibilityHidden(true)
                    Text("\(row.amounts.total.formatted(.number.locale(Locale(identifier:"zh_CN"))))").font(.callout.monospacedDigit())
                    Text("tokens").font(.caption).foregroundStyle(.secondary)
                }.accessibilityElement(children: .combine)
            }
            if rows.count > 4 {
                HStack {
                    if rankingLimit < rows.count { Button("显示更多 · 共 \(rows.count) 项") { rankingLimit += 24 } }
                    if rankingLimit > 4 { Button("收起") { rankingLimit = 4 } }
                }.buttonStyle(.link)
            }
        }
    }

    private func disclosure(_ report: UsageAnalyticsReport) -> some View {
        let unavailable = report.coverage.filter(\.unavailable).map { $0.source.title }
        let limited = report.coverage.filter(\.limited).map { $0.source.title }
        let unknown = report.coverage.reduce(0) { $0 + $1.unverifiedEvents }
        return VStack(alignment: .leading, spacing: 3) {
            Text("本地自然日 · \(report.totals.events) 条计量 · \(report.totals.costedEvents) 条带有来源记录的美元费用。")
            if !limited.isEmpty { Text("已达到读取上限，\(limited.joined(separator: "、")) 仅展示部分记录。") }
            if !unavailable.isEmpty { Text("未发现或无法完整读取本地来源：\(unavailable.joined(separator: "、"))。") }
            if unknown > 0 { Text("扫描样本中另有 \(unknown) 条计量缺少可核实的标识或增量。") }
            let activityOnly = report.daily.flatMap(\.sources).reduce(0) { $0 + $1.activityOnlyEvents }
            if activityOnly > 0 { Text("另有 \(activityOnly) 条活动记录未提供逐次 Token。") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func measured(_ value: Int64, _ totals: UsageAmounts) -> String {
        totals.events > 0 ? value.formatted(.number.notation(.compactName)) : "—"
    }
}
