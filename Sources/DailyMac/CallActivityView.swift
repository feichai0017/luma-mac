import Charts
import SwiftUI

struct CallActivityView: View {
    @State private var result: CallActivityReport?
    @State private var filter = "全部"
    @State private var refresh = 0
    @State private var busy = false
    @State private var error = ""
    @State private var unused = false
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label("工具调用 · 最近 7 天",systemImage:"hammer").font(.title3.bold())
                Spacer()
                Button(busy ? "统计中…" : result == nil ? "从本机统计" : "刷新") { refresh += 1 }.disabled(busy)
            }
            if let result {
                Chart(result.daily,id:\.date) { day in
                    BarMark(x:.value("日期",day.date,unit:.day),y:.value("调用",day.calls))
                        .foregroundStyle(LumaTheme.mint.gradient).cornerRadius(3)
                }.frame(height:110).chartXAxis { AxisMarks(values:.stride(by:.day)) { AxisValueLabel(format:.dateTime.day()) } }
                Picker("调用类型",selection:$filter) { ForEach(["全部","MCP","Skill","工具"],id:\.self) { Text($0) } }
                    .pickerStyle(.segmented).frame(maxWidth:310)
                let rows = result.ranking.filter { filter == "全部" || $0.kind == filter }
                if rows.isEmpty { Text("本次读取范围内没有这类调用。").foregroundStyle(.secondary) }
                ForEach(Array(rows.prefix(24))) { row in
                    HStack {
                        Text(row.name).font(.body.monospaced()).lineLimit(1)
                        Spacer(); Text(row.source).foregroundStyle(.secondary); Text(String(row.calls)).monospacedDigit().frame(width:50,alignment:.trailing)
                    }
                    Divider()
                }
                Text("已读取 \(result.inspectedLogs) 份日志，另查可用的 OpenCode 账本。" + (result.limited ? " 部分来源达到上限或不可读。" : ""))
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                if !result.noObservedClaudeSkills.isEmpty {
                    DisclosureGroup("本次未观察到调用的 Claude Skills（\(result.noObservedClaudeSkills.count)）",isExpanded:$unused) {
                        Text(result.noObservedClaudeSkills.joined(separator:" · ")).font(.caption).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                    }
                }
            } else {
                Text(busy ? "正在本机统计工具调用…" : error.isEmpty ? "按来源查看工具、MCP 和 Skill 调用次数，以及本周的调用趋势。" : error)
                    .foregroundStyle(LumaTheme.secondary)
            }
        }.padding(18).background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:16))
        .task(id:refresh) {
            guard refresh > 0 else { return }; busy = true; error = ""
            let worker = Task.detached(priority:.utility) { try CallActivity.report() }
            do {
                let report = try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation(); result = report
            } catch { if !Task.isCancelled { self.error = "读取未完成，可重新统计。" } }
            if !Task.isCancelled { busy = false }
        }
    }
}
