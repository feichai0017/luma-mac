import AppKit
import Charts
import SwiftUI

struct CallActivityView: View {
    @State private var result: CallActivityReport?
    @State private var filter = "全部"
    @State private var refresh = 0
    @State private var busy = false
    @State private var error = ""
    @State private var unused = false
    @State private var client = "Codex"
    @State private var project: URL?
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label("工具调用 · 最近 7 天",systemImage:"hammer").font(.title3.bold())
                Spacer()
                Button("纳入项目配置") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false
                    if panel.runModal() == .OK { project = panel.url; refresh += 1 }
                }.disabled(busy)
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
                DisclosureGroup("按客户端核对 MCP 与 Skills", isExpanded: $unused) {
                    VStack(alignment: .leading, spacing: 7) {
                        Picker("客户端", selection: $client) {
                            ForEach(result.clientCoverage) { coverage in Text(coverage.client).tag(coverage.client) }
                        }.pickerStyle(.segmented)
                        if let coverage = result.clientCoverage.first(where: { $0.client == client }) {
                            Text("最近七天 · \(coverage.logs) 份日志 · \(coverage.sqliteRows) 行数据库记录 · \(coverage.events) 次可识别调用")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let project { Text("纳入此项目的登记项 · " + project.path).font(.caption).textSelection(.enabled) }
                        let entries = result.installed.filter { $0.source == client }
                        if entries.isEmpty { Text("在已检查的配置目录中未发现登记项。").font(.caption) }
                        ForEach(entries) { entry in
                            HStack {
                                Text(entry.kind).font(.caption).foregroundStyle(.secondary).frame(width: 45, alignment: .leading)
                                Text(entry.name).font(.caption.monospaced()).textSelection(.enabled)
                                Spacer()
                                Text(entry.observed.map { $0 == 0 ? "样本中未见调用" : "\($0) 次" } ?? "覆盖不足 · 未知")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("调用记录来自本机采样。无调用事件、名称归属冲突，或 Codex 技能没有显式调用时显示未知。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 6)
                }
            } else {
                Text(busy ? "正在本机统计工具调用…" : error.isEmpty ? "按来源查看工具、MCP 和 Skill 调用次数，以及本周的调用趋势。" : error)
                    .foregroundStyle(LumaTheme.secondary)
            }
        }.padding(18).background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:16))
        .task(id:refresh) {
            guard refresh > 0 else { return }; busy = true; error = ""
            let directory = project
            let worker = Task.detached(priority:.utility) { try CallActivity.report(project:directory) }
            do {
                let report = try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation(); result = report
            } catch { if !Task.isCancelled { self.error = "读取未完成，可重新统计。" } }
            if !Task.isCancelled { busy = false }
        }
    }
}
