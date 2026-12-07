import AppKit
import SwiftUI

struct OpenCodeSessionsView: View {
    @State private var generation = 0
    @State private var result: OpenCodeSessionIndex?
    @State private var status: String?
    @State private var busy = false
    @State private var query = ""
    @State private var selected: OpenCodeSession?
    @State private var copiedID: String?
    @State private var visibleCount = 12
    @State private var bodyMatches: Set<String> = []
    @State private var search: Task<Void,Never>?
    @State private var searching = false
    @State private var searchNote = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("OpenCode 会话", systemImage: "text.bubble").font(.title3.bold())
                Spacer()
                Button(busy ? "正在读取…" : result == nil ? "读取会话目录" : "刷新目录") { generation += 1 }
                    .disabled(busy)
            }
            Text("按标题、项目路径或会话 ID 查找，选中后可预览文字对话和恢复会话。")
                .font(.callout).foregroundStyle(.secondary)
            if let result {
                TextField("搜索 OpenCode 会话", text: $query).textFieldStyle(.roundedBorder)
                HStack {
                    Button(searching ? "取消正文搜索" : "搜索已索引会话全文") {
                        if searching { resetSearch() } else { searchBody(result.rows) }
                    }.disabled(query.isEmpty)
                    Text(searchNote).font(.caption).foregroundStyle(.secondary)
                }
                let rows = result.rows.filter {
                    query.isEmpty || bodyMatches.contains($0.id) || [$0.id, $0.title, $0.directory].contains { $0.localizedCaseInsensitiveContains(query) }
                }
                Text("\(rows.count) 个匹配会话" + (result.limited ? " · 最近 500 项" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(rows.prefix(visibleCount)) { row in
                    Divider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title + (row.archived ? " · 已归档" : "")).lineLimit(1).font(.headline)
                            Text(row.directory).lineLimit(1).truncationMode(.middle)
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(row.modified.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        Button("预览") { selected = row }
                        Button(copiedID == row.id ? "已复制" : "复制恢复命令") {
                            NSPasteboard.general.clearContents()
                            if NSPasteboard.general.setString(row.command, forType: .string) { copiedID = row.id }
                        }.help(row.command)
                    }
                }
                if rows.count > visibleCount { Button("显示更多会话") { visibleCount += 20 }.buttonStyle(.link) }
            }
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        .task(id: generation) {
            guard generation > 0 else { return }
            busy = true
            status = nil
            let worker = Task.detached(priority: .utility) { try OpenCodeSessions.scan() }
            do {
                let index = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                visibleCount = 12
                result = index
                busy = false
            } catch {
                guard !Task.isCancelled else { return }
                busy = false
                result = nil
                status = (error as? OpenCodeDatabase.ReadError) == .missing ? "未发现本地 OpenCode 会话数据库。" : "无法读取这个 OpenCode 数据库，请检查权限与数据库版本。"
            }
        }
        .onDisappear { resetSearch() }
        .onChange(of:query) { _,_ in resetSearch() }
        .sheet(item: $selected) { OpenCodeSessionPreview(row: $0) }
    }
    private func resetSearch() { search?.cancel(); searching = false; bodyMatches = []; searchNote = "" }
    private func searchBody(_ sessions:[OpenCodeSession]) {
        resetSearch(); searching = true
        let needle = query
        search = Task {
            let worker = Task.detached(priority:.utility) { () -> (Set<String>,Int) in
                var ids = Set<String>(), failed = 0
                for session in sessions {
                    var index = 0
                    while !Task.isCancelled {
                        guard let page = try? OpenCodeSessions.page(id:session.id,number:index) else { failed += 1; break }
                        if page.messages.contains(where:{ $0.localizedCaseInsensitiveContains(needle) }) { ids.insert(session.id); break }
                        guard page.more else { break }
                        index += 1
                    }
                    if Task.isCancelled { break }
                }
                return (ids,failed)
            }
            let result = await withTaskCancellationHandler(operation:{await worker.value},onCancel:{worker.cancel()})
            guard !Task.isCancelled else { return }
            bodyMatches = result.0; searching = false
            searchNote = "匹配 \(bodyMatches.count) 个会话，\(result.1) 个未能读完。"
        }
    }

}

private struct OpenCodeSessionPreview: View {
    let row: OpenCodeSession
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [String]?
    @State private var failed = false
    @State private var resumeStatus = ""
    @State private var launching = false
    @State private var timeline = false
    @State private var pageNumber = 0
    @State private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(row.title).font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Toggle("从头分页阅读",isOn:$timeline).toggleStyle(.switch)
                Spacer()
                if timeline {
                    Button("上一页") { pageNumber -= 1 }.disabled(pageNumber == 0)
                    Text("第 \(pageNumber+1) 页")
                    Button("下一页") { pageNumber += 1 }.disabled(!more || messages == nil)
                }
            }
            Text(timeline ? "每页最多 16 个用户或助手文字片段，单条 JSON 记录上限 1 MiB。" : "从最近 96 个片段中显示最多 24 个文字片段，每段最多 1,600 字。").font(.caption).foregroundStyle(.secondary)
            if let messages {
                if messages.isEmpty { Text("最近记录中没有可预览的文字。") }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(messages.indices, id: \.self) { i in
                            Text(verbatim: messages[i]).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }
                }
            } else if failed { Text("会话可能已移动，或本地账本无法读取。") }
            else { ProgressView() }
            Spacer()
            Divider()
            HStack {
                Text(resumeStatus.isEmpty ? row.directory : resumeStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("在终端恢复") {
                    launching = true
                    Task {
                        resumeStatus = await SessionTerminal.launch(command:row.command) ? "已将恢复命令交给终端。" : "终端未接受命令，可返回列表复制。"
                        launching = false
                    }
                }.buttonStyle(LumaButton(primary:true)).disabled(launching || messages == nil)
            }
        }.padding(22).frame(width: 640, height: 440)
        .task(id:row.id + (timeline ? "-page-\(pageNumber)" : "-preview")) {
            let number = timeline ? pageNumber : nil
            failed = false; messages = nil; more = false
            let worker = Task.detached(priority:.utility) { () throws -> OpenCodeSessions.TextPage in
                if let number { return try OpenCodeSessions.page(id:row.id,number:number) }
                return .init(messages:try OpenCodeSessions.preview(id:row.id))
            }
            do {
                let page = try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                if !Task.isCancelled { messages = page.messages; more = page.more }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
