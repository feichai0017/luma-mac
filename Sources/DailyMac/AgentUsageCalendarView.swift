import SwiftUI

/// One colored mark per observed agent. The adjacent day detail doubles as the legend.
struct AgentUsageCalendarView: View {
    let ledger: UsageLedger
    let openTrends: () -> Void
    @Environment(\.calendar) private var systemCalendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: Date
    @State private var now = Date()
    @State private var report: UsageAnalyticsReport?
    @State private var showWeeks = false
    @State private var selectedSource: UsageAnalyticsSource?
    @State private var heatmap: UsageHeatmapReport?
    @State private var heatFailure = false
    @State private var failure = false
    @State private var generation = 0

    init(ledger: UsageLedger, initialDate: Date? = nil, openTrends: @escaping () -> Void) {
        self.ledger = ledger
        self.openTrends = openTrends
        _selected = State(initialValue: initialDate ?? Date())
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = systemCalendar.firstWeekday
        return calendar
    }

    private var month: Date { calendar.dateInterval(of: .month, for: selected)!.start }
    private var today: Date { calendar.startOfDay(for: now) }
    private var visibleReport: UsageAnalyticsReport? {
        guard let report, report.since == month, report.timeZone == calendar.timeZone.identifier else { return nil }
        return report
    }

    private struct Request: Equatable {
        let month, today: Date
        let zone: String
        let generation: Int
    }

    private struct HeatRequest: Equatable {
        let visible: Bool
        let today: Date
        let zone: String
        let generation: Int
    }

    private var visibleHeatmap: UsageHeatmapReport? {
        guard let heatmap, heatmap.timeZone == calendar.timeZone.identifier,
              calendar.isDate(heatmap.through, inSameDayAs: today) else { return nil }
        return heatmap
    }

    private var selectedDay: UsageDailyBucket? {
        visibleReport?.daily.first { calendar.isDate($0.date, inSameDayAs: selected) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Label("Agent 使用日历", systemImage: "calendar")
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                Spacer()
                HStack(spacing: 2) {
                    modeButton(weeks: false, title: "月历")
                    modeButton(weeks: true, title: "26 周")
                }.padding(2).background(.secondary.opacity(0.11), in: Capsule())
                Button(action: openTrends) { Label("近期用量", systemImage: "chart.xyaxis.line") }
                    .buttonStyle(.link).tint(LumaTheme.mint).accessibilityIdentifier("calendar.trends")
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 9) {
                    if showWeeks {
                        if let map = visibleHeatmap {
                            AgentUsageHeatmapView(report: map, calendar: calendar, selected: selected, choose: select)
                        } else if heatFailure {
                            Button("重新读取近 26 周") { generation += 1 }.buttonStyle(.link)
                        } else {
                            ProgressView("正在读取近 26 周…").controlSize(.small)
                        }
                    } else {
                        monthControls
                        grid
                    }
                }.frame(maxWidth: .infinity)
                Divider()
                dayDetail.frame(minWidth: 195, idealWidth: 223, maxWidth: 250, alignment: .topLeading)
            }
            if let selectedSource, let row = selectedDay?.sources.first(where: { $0.source == selectedSource }) {
                Divider()
                AgentDayModelsView(row: row) { self.selectedSource = nil }
            }
        }
        .padding(18)
        .lumaGlassSurface(tint: LumaTheme.mint, radius: 19)
        .task(id: Request(month: month, today: today, zone: calendar.timeZone.identifier, generation: generation), priority: .utility) {
            failure = false
            do {
                let fresh = try await ledger.month(containing: month, now: now, calendar: calendar)
                try Task.checkCancellation()
                report = fresh
            } catch {
                if !Task.isCancelled { failure = true; report = nil }
            }
        }
        .task(id: HeatRequest(visible: showWeeks, today: today, zone: calendar.timeZone.identifier, generation: generation), priority: .utility) {
            guard showWeeks else { return }
            if let heatmap = visibleHeatmap, !heatFailure, now.timeIntervalSince(heatmap.through) < 300 { return }
            heatFailure = false
            do {
                let fresh = try await ledger.heatmap(now: now, calendar: calendar)
                try Task.checkCancellation()
                heatmap = fresh
            } catch {
                if !Task.isCancelled { heatFailure = true; heatmap = nil }
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                if NSApp.isActive { updateClock() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in updateClock() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in updateClock() }
    }

    private func modeButton(weeks: Bool, title: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                if weeks, let first = calendar.date(byAdding: .day, value: -181, to: today), selected < first { selected = now }
                showWeeks = weeks
            }
        } label: {
            Text(title).font(.caption.weight(.medium)).padding(.vertical, 3).padding(.horizontal, 8)
                .foregroundStyle(showWeeks == weeks ? LumaTheme.text : LumaTheme.secondary)
                .background(showWeeks == weeks ? LumaTheme.mint.opacity(0.22) : .clear, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(showWeeks == weeks ? .isSelected : [])
            .accessibilityIdentifier(weeks ? "calendar.mode.heat" : "calendar.mode.month")
    }

    private func select(_ date: Date) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { selected = date }
    }

    private func updateClock() {
        let date = Date()
        if calendar.isDate(selected, inSameDayAs: now) { selected = date }
        let through = showWeeks ? visibleHeatmap?.through : visibleReport?.through
        if (showWeeks || calendar.isDate(selected, equalTo: date, toGranularity: .month)),
           let through, date.timeIntervalSince(through) >= 300 {
            generation += 1
        }
        now = date
    }

    private var monthControls: some View {
        HStack(spacing: 7) {
            Text(month, format: .dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN")))
                .font(.headline.monospacedDigit()).accessibilityIdentifier("calendar.month")
            Spacer()
            monthButton(previous: true)
            Button("今天") { selected = Date(); now = selected }
                .controlSize(.small).disabled(calendar.isDate(selected, inSameDayAs: now))
                .accessibilityIdentifier("calendar.today")
            monthButton(previous: false)
        }
    }

    private func monthButton(previous: Bool) -> some View {
        let label = previous ? "上个月" : "下个月"
        return Button {
            guard let start = calendar.date(byAdding: .month, value: previous ? -1 : 1, to: month) else { return }
            selected = calendar.isDate(start, equalTo: now, toGranularity: .month) ? now : start
        } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).help(label).accessibilityLabel(label)
        .accessibilityIdentifier(previous ? "calendar.previous" : "calendar.next")
        .disabled(!previous && calendar.isDate(month, equalTo: now, toGranularity: .month))
    }

    private static let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
    private var grid: some View {
        let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let days = calendar.range(of: .day, in: .month, for: month) ?? 1..<1
        let sourceDays = Dictionary(uniqueKeysWithValues: (visibleReport?.daily ?? []).map { ($0.date, $0) })
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 27), spacing: 3), count: 7), spacing: 3) {
            ForEach(0..<7, id: \.self) { index in
                Text(Self.weekdays[(calendar.firstWeekday - 1 + index) % 7]).font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 30).accessibilityHidden(true) }
            ForEach(days, id: \.self) { number in
                if let date = calendar.date(byAdding: .day, value: number - 1, to: month) {
                    dayButton(number, date: date, rows: sourceDays[date]?.sources ?? [])
                }
            }
        }
    }

    private func dayButton(_ number: Int, date: Date, rows: [UsageDailySource]) -> some View {
        let active = rows.filter { $0.state == .metered || $0.state == .activityOnly }
        let chosen = calendar.isDate(date, inSameDayAs: selected)
        let future = date > today
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { selected = date }
        } label: {
            VStack(spacing: 2) {
                Text(String(number)).font(.system(size: 12, weight: chosen || date == today ? .bold : .regular, design: .rounded))
                    .foregroundStyle(future ? LumaTheme.secondary : (chosen ? LumaTheme.mint : LumaTheme.text))
                HStack(spacing: 2) {
                    ForEach(active, id: \.source) { row in
                        Circle().fill(color(row.source)).frame(width: 4, height: 4)
                    }
                }.frame(height: 4)
            }
            .frame(maxWidth: .infinity).frame(height: 30)
            .background(chosen ? LumaTheme.mint.opacity(0.15) : active.isEmpty ? .clear : .white.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay { if chosen || date == today {
                RoundedRectangle(cornerRadius: 6).strokeBorder(LumaTheme.mint.opacity(chosen ? 0.62 : 0.28), lineWidth: 1)
            } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(future)
        .accessibilityLabel(date.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN"))))
        .accessibilityValue(active.isEmpty ? (future ? "尚未到来" : (visibleReport == nil ? "等待读取" : "没有已观察到的活动")) : active.map { $0.source.title }.joined(separator: "、"))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("calendar.day." + String(number))
    }

    @ViewBuilder private var dayDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(selected, format: .dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN")))
                .font(.headline).accessibilityIdentifier("calendar.detail.date")
            if let day = selectedDay {
                let activeCount = day.sources.filter { $0.state == .metered || $0.state == .activityOnly }.count
                Text(activeCount > 0 ? "\(activeCount) 个 Agent 有使用记录" : "当天未发现使用记录")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                ForEach(day.sources, id: \.source) { row in
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                            selectedSource = selectedSource == row.source ? nil : row.source
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(color(row.source)).frame(width: 7, height: 7)
                            Text(row.source.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 3)
                            Text(reading(row)).font(.caption.monospacedDigit()).lineLimit(1)
                                .foregroundStyle(row.tokens == nil ? LumaTheme.secondary : LumaTheme.text)
                            Image(systemName: selectedSource == row.source ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 1).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(detail(row) + " · 查看当天模型")
                    .accessibilityLabel(row.source.title + "，" + detail(row))
                    .accessibilityIdentifier("calendar.detail." + row.source.rawValue)
                }
                if let report = visibleReport, report.coverage.contains(where: { $0.limited || $0.unverifiedEvents > 0 }) {
                    Text("部分来源仅覆盖已读取的记录。").font(.caption2).foregroundStyle(.secondary)
                }
            } else if failure {
                Button("重新读取日历") { generation += 1 }.buttonStyle(.link)
            } else {
                ProgressView("正在读取活动…").controlSize(.small)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reading(_ row: UsageDailySource) -> String {
        let coverage = visibleReport?.coverage.first { $0.source == row.source }
        return row.dayLabel(isPartial: coverage.map { $0.limited || $0.unverifiedEvents > 0 } ?? false)
    }

    private func detail(_ row: UsageDailySource) -> String {
        if let tokens = row.tokens {
            let amount = tokens.formatted() + " 个已记录 Token"
            return row.activityOnlyEvents > 0 ? amount + "，另有未计量活动" : amount
        }
        return reading(row)
    }

    private func color(_ source: UsageAnalyticsSource) -> Color {
        switch source {
        case .codex: return LumaTheme.mint
        case .claude: return LumaTheme.warm
        case .opencode: return Color(red: 0.55, green: 0.75, blue: 1.0)
        case .antigravity: return LumaTheme.lavender
        case .harness: return Color(red: 0.96, green: 0.67, blue: 0.78)
        }
    }
}
