import Charts
import SwiftUI

struct UsageTrend: View {
    let report: UsageAnalyticsReport
    @State private var pinned: Date?
    @State private var hovered: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let parts: [(name: String, color: Color, field: KeyPath<UsageAmounts, Int64>)] = [
        ("普通输入", Color(red: 0.65, green: 0.52, blue: 0.96), \.uncachedInput),
        ("缓存读取", LumaTheme.mint, \.cacheRead),
        ("缓存写入", Color(red: 0.53, green: 0.67, blue: 0.98), \.cacheWrite),
        ("输出", LumaTheme.warm, \.output)
    ]

    private var day: UsageDailyBucket? {
        guard let date = hovered ?? pinned else { return nil }
        return report.daily.first { $0.date == date }
    }

    var body: some View {
        if report.totals.events == 0 {
            ContentUnavailableView("所选时段没有可核实的计量", systemImage: "chart.bar.xaxis")
                .frame(height: 120)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let day {
                        Text(day.date, format: .dateTime.month().day().locale(Locale(identifier: "zh_CN")))
                        Text(day.amounts.events > 0 ? "\(day.amounts.total.formatted()) Token" : "缺少逐次计量").foregroundStyle(LumaTheme.lavender)
                            .accessibilityIdentifier("usage.trend.total")
                    } else {
                        Text("每日用量")
                    }
                    Spacer()
                    if pinned != nil {
                        Button("显示整段") { pinned = nil; hovered = nil }.buttonStyle(.link)
                            .accessibilityIdentifier("usage.trend.reset")
                    }
                    dateButton(-1, symbol: "chevron.left", label: "前一天")
                    dateButton(1, symbol: "chevron.right", label: "后一天")
                }
                .font(.caption.weight(.semibold)).monospacedDigit().frame(minHeight: 18)
                chart
                HStack(spacing: 14) {
                    ForEach(Self.parts, id: \.name) { part in
                        HStack(spacing: 5) {
                            Circle().fill(part.color).frame(width: 7, height: 7)
                            Text(part.name)
                            if let day, day.amounts.events > 0 {
                                Text(day.amounts[keyPath: part.field], format: .number.notation(.compactName))
                                    .foregroundStyle(LumaTheme.text).monospacedDigit()
                                    .accessibilityLabel(String(day.amounts[keyPath: part.field]))
                            }
                        }
                    }
                }.font(.caption).foregroundStyle(LumaTheme.secondary)
            }
        }
    }

    private var chart: some View {
        Chart(report.daily) { bucket in
            if day?.id == bucket.id {
                RuleMark(x: .value("所选日期", bucket.date, unit: .day))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .foregroundStyle(LumaTheme.lavender.opacity(0.6))
                    .accessibilityHidden(true)
            }
            ForEach(Self.parts, id: \.name) { part in
                BarMark(x: .value("日期", bucket.date, unit: .day),
                        y: .value("Token", bucket.amounts[keyPath: part.field]), width: .ratio(0.64))
                    .foregroundStyle(part.color.gradient)
                    .opacity(day == nil || day?.id == bucket.id ? 1 : 0.48)
                    .accessibilityLabel("\(bucket.date.formatted(date: .abbreviated, time: .omitted)) \(part.name)")
                    .accessibilityValue(bucket.amounts.events > 0 ? String(bucket.amounts[keyPath: part.field]) : "缺少逐次计量")
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: report.days == 7 ? 1 : 5)) {
                AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "zh_CN")))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 4])).foregroundStyle(LumaTheme.secondary.opacity(0.28))
                if let n = value.as(Int64.self) { AxisValueLabel(n.formatted(.number.notation(.compactName))) }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .frame(width: plot.width, height: plot.height)
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let next = date(at: location.x, in: proxy)
                                if hovered != next { hovered = next }
                            case .ended: hovered = nil
                            }
                        }
                        .onTapGesture(coordinateSpace: .local) { point in
                            if let date = date(at: point.x, in: proxy) { pinned = date }
                        }
                        .position(x: plot.midX, y: plot.midY)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: 126)
        .focusable()
        .onKeyPress(.leftArrow) { moveDay(-1); return .handled }
        .onKeyPress(.rightArrow) { moveDay(1); return .handled }
        .onKeyPress(.escape) { pinned = nil; hovered = nil; return .handled }
        .accessibilityAdjustableAction { direction in moveDay(direction == .increment ? 1 : -1) }
        .accessibilityHint("使用左右方向键逐日查看，也可以点击锁定日期。")
        .help("移到柱上查看，点按保留日期。可用左右方向键切换。")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: day?.id)
    }

    private func dateButton(_ offset: Int, symbol: String, label: String) -> some View {
        Button { moveDay(offset) } label: {
            Image(systemName: symbol).frame(width: 19, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(pinned != nil && pinned == (offset < 0 ? report.daily.first?.date : report.daily.last?.date))
        .accessibilityLabel(label).help(label)
        .accessibilityIdentifier(offset < 0 ? "usage.trend.previous" : "usage.trend.next")
    }

    private func date(at x: CGFloat, in proxy: ChartProxy) -> Date? {
        guard let date: Date = proxy.value(atX: x) else { return nil }
        return report.daily.first { Calendar.current.isDate($0.date, inSameDayAs: date) }?.date
    }

    private func moveDay(_ offset: Int) {
        guard !report.daily.isEmpty else { return }
        let index = day.flatMap { selected in report.daily.firstIndex { $0.id == selected.id } }
        let next = index.map { min(report.daily.count - 1, max(0, $0 + offset)) }
            ?? (offset < 0 ? report.daily.count - 1 : 0)
        hovered = nil
        pinned = report.daily[next].date
    }
}
