import Charts
import SwiftUI

struct UsageAnalyticsView: View {
    var ledger: UsageLedger = .shared
    @State private var days = 7
    @State private var source: UsageAnalyticsSource?
    @State private var generation = 0
    @State private var report: UsageAnalyticsReport?
    @State private var loading = false
    @State private var failure: String?
    @State private var rankingLimit = 4
    @State private var byProvider = false
    @State private var selectedDate: Date?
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
                    Text("所有来源").tag(Optional<UsageAnalyticsSource>.none)
                    ForEach(UsageAnalyticsSource.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.labelsHidden().fixedSize()
                Picker("时间范围", selection: $days) {
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 104)
                Button { generation += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(loading).help("重新读取本机计量记录").accessibilityLabel("刷新用量")
            }
            if let report {
                summary(report)
                trend(report)
                if !report.models.isEmpty { ranking(report) }
                disclosure(report)
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
            } else {
                ProgressView("正在读取本地计量…").controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .padding(19)
        .background(RoundedRectangle(cornerRadius: 17, style: .continuous)
            .fill(LinearGradient(colors: [.purple.opacity(0.13), .white.opacity(0.035)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(.primary.opacity(0.10)))
        .task(id: Selection(days: days, source: source, generation: generation), priority: .utility) {
            loading = true
            report = nil
            failure = nil
            selectedDate = nil
            rankingLimit = 4
            do {
                let fresh = try await ledger.report(days: days, source: source)
                try Task.checkCancellation()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { report = fresh }
                loading = false
            } catch is CancellationError {
                // The replacement task owns the loading indicator.
            } catch {
                failure = "暂时无法读取用量记录。"
                loading = false
            }
        }
    }

    private func summary(_ report: UsageAnalyticsReport) -> some View {
        let a = report.totals
        return HStack(spacing: 20) {
            metric("总 Token", count(a.total))
            metric("输入（含缓存）", count(a.uncachedInput + a.cacheRead + a.cacheWrite))
            metric("输出", count(a.output))
            metric("已记录费用", a.recordedUSD.map { $0.formatted(.currency(code: "USD").precision(.fractionLength(2...5))) } ?? "—")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }

    private static let components: [(name: String, color: Color, field: KeyPath<UsageAmounts, Int64>)] = [
        ("普通输入", Color(red: 0.68, green: 0.52, blue: 1.0), \.uncachedInput),
        ("缓存读取", Color(red: 0.41, green: 0.78, blue: 0.84), \.cacheRead),
        ("缓存写入", Color(red: 0.53, green: 0.64, blue: 0.99), \.cacheWrite),
        ("输出", Color(red: 0.96, green: 0.73, blue: 0.52), \.output)
    ]

    private func trend(_ report: UsageAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if report.totals.events == 0 {
                ContentUnavailableView("所选时段没有可核实的计量", systemImage: "chart.bar.xaxis")
                    .frame(height: 112)
            } else {
                Chart(report.daily) { day in
                    ForEach(Self.components, id: \.name) { part in
                        BarMark(x: .value("日期", day.date, unit: .day),
                                y: .value("Token", day.amounts[keyPath: part.field]),
                                width: .ratio(0.72))
                            .foregroundStyle(part.color)
                            .accessibilityLabel("\(day.date.formatted(date: .abbreviated, time: .omitted)) \(part.name)")
                    }
                    if let selectedDate, Calendar.current.isDate(day.date, inSameDayAs: selectedDate) {
                        RuleMark(x: .value("日期", day.date, unit: .day)).foregroundStyle(.secondary)
                    }
                }
                .chartXSelection(value: $selectedDate)
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: report.days == 7 ? 1 : 5)) { AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits).locale(Locale(identifier:"zh_CN"))) } }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    if let n = value.as(Int64.self) { AxisValueLabel(count(n)) }
                } }
                .frame(height: 135)
                HStack(spacing: 12) {
                    ForEach(Self.components, id: \.name) { part in
                        HStack(spacing: 4) { Circle().fill(part.color).frame(width: 7, height: 7); Text(part.name) }
                    }
                    Spacer()
                    if let selectedDate, let day = report.daily.first(where: { Calendar.current.isDate($0.date, inSameDayAs: selectedDate) }) {
                        Text("\(day.date.formatted(.dateTime.month().day())) · \(day.amounts.total.formatted()) tokens")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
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
                    RoundedRectangle(cornerRadius: 2).fill(Self.components[0].color.opacity(0.8)).frame(width: 3, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.model).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Text(byProvider || row.source.title == row.provider ? row.source.title : "\(row.source.title) · \(row.provider)")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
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
            Text("OpenCode 费用取自消息账本。DeepSeek Harness 的会话累计量见产品用量。")
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func count(_ value: Int64) -> String { value.formatted(.number.notation(.compactName)) }
}
