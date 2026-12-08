import SwiftUI

struct AgentUsageHeatmapView: View {
    let report: UsageHeatmapReport
    let calendar: Calendar
    let selected: Date
    let choose: (Date) -> Void

    private var dayFormat: Date.FormatStyle {
        var format = Date.FormatStyle.dateTime.month().day().locale(Locale(identifier: "zh_CN"))
        format.timeZone = calendar.timeZone
        return format
    }

    var body: some View {
        let head = (calendar.component(.weekday, from: report.since) - calendar.firstWeekday + 7) % 7
        let weekCount = (head + report.days.count + 6) / 7
        VStack(alignment: .leading, spacing: 9) {
            Text(report.since.formatted(dayFormat) + " – " + report.through.formatted(dayFormat))
            GeometryReader { area in
                let gap: CGFloat = 2
                let side = max(4, (area.size.width - 18 - CGFloat(weekCount - 1) * gap) / CGFloat(weekCount))
                let cellHeight = min(18, max(12, side))
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(0..<7, id: \.self) { weekday in
                        HStack(spacing: gap) {
                            Text(weekday.isMultiple(of: 2) ? ["日","一","二","三","四","五","六"][(calendar.firstWeekday - 1 + weekday) % 7] : "")
                                .font(.system(size: 9)).foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading).accessibilityHidden(true)
                            ForEach(0..<weekCount, id: \.self) { week in
                                let index = week * 7 + weekday - head
                                if report.days.indices.contains(index) {
                                    cell(report.days[index], index: index, width: side, height: cellHeight)
                                } else {
                                    Color.clear.frame(width: side, height: cellHeight).accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
                .frame(height: area.size.height, alignment: .center)
            }.frame(height: 136)
            HStack(spacing: 4) {
                Text("当天有记录的 Agent").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("少")
                ForEach(1...5, id: \.self) { n in
                    RoundedRectangle(cornerRadius: 2).fill(tint(n)).frame(width: 9, height: 9)
                }
                Text("多")
            }.font(.caption2).accessibilityElement(children: .ignore)
                .accessibilityLabel("颜色从浅到深表示当天有使用记录的 Agent 从 1 个到 5 个")
        }.font(.caption.monospacedDigit())
    }

    private func tint(_ count: Int) -> Color {
        count == 0 ? LumaTheme.secondary.opacity(0.16) : LumaTheme.mint.opacity(0.20 + 0.15 * Double(count))
    }

    private func cell(_ day: UsageHeatmapDay, index: Int, width: CGFloat, height: CGFloat) -> some View {
        let agents = day.sources.filter { $0.state == .metered || $0.state == .activityOnly }.map(\.source.title)
        let value = agents.isEmpty ? "没有已观察到的活动" : agents.joined(separator: "、")
        let chosen = calendar.isDate(selected, inSameDayAs: day.date)
        let label = day.date.formatted(dayFormat) + "，" + value
        return Button { choose(day.date) } label: {
            RoundedRectangle(cornerRadius: min(3, width / 4))
                .fill(tint(agents.count))
                .overlay { if chosen { RoundedRectangle(cornerRadius: 3).strokeBorder(LumaTheme.text, lineWidth: 1.5) } }
                .frame(width: width, height: height).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("calendar.heat.day." + String(index))
    }
}

struct AgentDayModelsView: View {
    let row: UsageDailySource
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(row.source.title + " · 当天模型", systemImage: "cpu")
                    .font(.subheadline.bold())
                Spacer()
                Button("收起", action: close).buttonStyle(.link).accessibilityIdentifier("calendar.models.close")
            }
            if !row.models.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                    GridRow {
                        Text("模型")
                        ForEach(["普通输入", "缓存读取", "缓存写入", "输出"], id: \.self) { Text($0).gridColumnAlignment(.trailing) }
                    }.font(.caption.weight(.semibold)).foregroundStyle(LumaTheme.secondary)
                    ForEach(row.models) { model in
                        GridRow {
                            Text(model.model).lineLimit(1).truncationMode(.middle)
                                .help(model.provider + " · " + model.model).frame(maxWidth: .infinity, alignment: .leading)
                            Text(model.amounts.uncachedInput, format: .number)
                            Text(model.amounts.cacheRead, format: .number)
                            Text(model.amounts.cacheWrite, format: .number)
                            Text(model.amounts.output, format: .number)
                        }
                        .font(.caption.monospacedDigit()).accessibilityElement(children: .ignore)
                        .accessibilityLabel(model.provider + "，" + model.model)
                        .accessibilityValue("普通输入 \(model.amounts.uncachedInput)，缓存读取 \(model.amounts.cacheRead)，缓存写入 \(model.amounts.cacheWrite)，输出 \(model.amounts.output)")
                        .accessibilityIdentifier("calendar.models.row")
                    }
                }
                if row.omittedModelRows > 0 { Text("另有 \(row.omittedModelRows) 个模型，当前按已计量 Token 显示前 \(row.models.count) 项。").font(.caption2) }
                if row.activityOnlyEvents > 0 { Text("当天另有缺少 Token 计量的活动。").font(.caption2) }
            } else {
                Text(row.state == .activityOnly ? "当天有活动记录，客户端未提供逐模型 Token 计量。" :
                     row.state == .noRecords ? "当天未发现此客户端的使用记录。" : "缺少可核实的逐模型 Token 计量。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
            }
        }.padding(.top, 2)
    }
}
