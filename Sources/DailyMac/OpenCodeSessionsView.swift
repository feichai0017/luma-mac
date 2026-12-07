import AppKit
import SwiftUI

struct OpenCodeSessionsView: View {
    @ObservedObject private var pins = SessionPins.shared
    @State private var field = OpenCodeSessions.Field.conversation
    @State private var activityKey = 0
    @State private var phases: [String: String] = [:]
    @State private var checking = false
    @State private var phaseIDs: [String] = []
    @State private var generation = 0
    @State private var result: OpenCodeSessionIndex?
    @State private var status: String?
    @State private var busy = false
    @State private var query = ""
    @State private var selected: OpenCodeSession?
    @State private var copiedID: String?
    @State private var visibleCount = 12
    @State private var hits: [String: SessionHit] = [:]
    @State private var sensitive = false
    @State private var grouped = false
    @State private var projectFilter = "*"
    @State private var paths: [String: String] = [:]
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
                SessionProjectTools(projects: Array(Set(paths.values)).sorted(), filter: $projectFilter, group: $grouped)
                HStack {
                    Toggle("区分大小写", isOn: $sensitive).toggleStyle(.checkbox)
                    Picker("检索字段",selection:$field) { ForEach(OpenCodeSessions.Field.allCases,id:\.self) { Text($0.rawValue) } }.frame(maxWidth:170)
                    Button(searching ? "取消搜索" : "搜索会话记录") {
                        if searching { resetSearch() } else { searchBody(result.rows) }
                    }.disabled(query.isEmpty)
                    Text(searchNote).font(.caption).foregroundStyle(.secondary)
                }
                let rows = result.rows.filter {
                    let needle = SessionNeedle(text: query, sensitive: sensitive)
                    let inProject = projectFilter == "*" || paths[$0.id] == projectFilter
                    return inProject && (query.isEmpty || hits[SessionTarget.openCode($0).id] != nil ||
                        [$0.id, $0.title, $0.directory].contains { needle.range(in: $0) != nil })
                }.sorted { pins.ids.contains(SessionTarget.openCode($0).id) && !pins.ids.contains(SessionTarget.openCode($1).id) }
                HStack {
                    Button(checking ? "正在读取状态…" : "读取最近 50 个会话状态") { phaseIDs = Array(rows.prefix(50).map(\.id)); activityKey += 1 }.disabled(checking)
                    if !phases.isEmpty { Text("已核对 \(phases.count) 个会话的最近事件").font(.caption).foregroundStyle(.secondary) }
                }
                Text("\(rows.count) 个匹配会话" + (result.limited ? " · 最近 500 项" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(SessionGroup.group(Array(rows.prefix(visibleCount)), project: { paths[$0.id] ?? "" }, grouped: grouped)) { section in
                    if grouped { Text(SessionProjectTools.label(section.project)).font(.subheadline.weight(.semibold)) }
                    ForEach(section.rows) { row in
                    Divider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title + (row.archived ? " · 已归档" : "")).lineLimit(1).font(.headline)
                            Text(SessionProjectTools.label(row.directory)).lineLimit(1).truncationMode(.middle)
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let phase = phases[row.id] { Text(phase).font(.caption).foregroundStyle(.secondary) }
                        Text(row.modified.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        SessionPinButton(id: SessionTarget.openCode(row).id)
                        Button(hits[SessionTarget.openCode(row).id] == nil ? "预览" : "查看命中") { selected = row }
                        Button(copiedID == row.id ? "已复制" : "复制恢复命令") {
                            NSPasteboard.general.clearContents()
                            if NSPasteboard.general.setString(row.command, forType: .string) { copiedID = row.id }
                        }.help(row.command)
                    }
                    if let hit = hits[SessionTarget.openCode(row).id] {
                        Button { selected = row } label: { SessionSearchSnippet(hit: hit).font(.caption).lineLimit(2) }.buttonStyle(.plain)
                    }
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
            resetSearch(); projectFilter = "*"
            busy = true; phases = [:]; activityKey = 0; checking = false
            status = nil
            let worker = Task.detached(priority: .utility) {
                let index = try OpenCodeSessions.scan()
                var resolver = UsageProjectResolver(), map: [String: String] = [:]
                for row in index.rows {
                    try Task.checkCancellation()
                    map[row.id] = resolver.path(usageDirectory(row.directory)) ?? row.directory
                }
                return (index, map)
            }
            do {
                let (index, map) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                visibleCount = 12
                paths = map
                result = index
                busy = false
            } catch {
                guard !Task.isCancelled else { return }
                busy = false
                result = nil
                status = (error as? OpenCodeDatabase.ReadError) == .missing ? "未发现本地 OpenCode 会话数据库。" : "无法读取这个 OpenCode 数据库，请检查权限与数据库版本。"
            }
        }
        .task(id:activityKey) {
            guard activityKey > 0 else { return }
            let ids = phaseIDs
            checking = true
            let worker = Task.detached(priority: .utility) {
                var results: [String: String] = [:]
                for id in ids where !Task.isCancelled { results[id] = (try? OpenCodeSessions.activity(id:id)) ?? "未知" }
                return results
            }
            let values = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { phases = values; checking = false }
        }
        .onDisappear { resetSearch() }
        .onChange(of:field) { _,_ in resetSearch() }
        .onChange(of:query) { _,_ in resetSearch() }
        .onChange(of:sensitive) { _,_ in resetSearch() }
        .onChange(of:projectFilter) { _,_ in resetSearch(); visibleCount = 12 }
        .sheet(item: $selected) { row in OpenCodeSessionPreview(row: row, initialField: field, hit: hits[SessionTarget.openCode(row).id]) }
    }
    private func resetSearch() { search?.cancel(); searching = false; hits = [:]; searchNote = "" }
    private func searchBody(_ sessions:[OpenCodeSession]) {
        resetSearch(); searching = true
        let needle = SessionNeedle(text: query, sensitive: sensitive)
        let scope: SessionSearchScope = switch field { case .conversation: .conversation; case .arguments: .arguments; case .errors: .errors }
        let candidates = sessions.filter { projectFilter == "*" || paths[$0.id] == projectFilter }.map(SessionTarget.openCode)
        search = Task {
            let worker = Task.detached(priority: .utility) { try SessionFind.search(candidates, needle: needle, scope: scope) }
            let result = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let result else { return }
            hits = result.hits; searching = false
            searchNote = "匹配 \(hits.count) 个会话，略过 \(result.omitted) 项。"
        }
    }

}

struct OpenCodeSessionPreview: View {
    let row: OpenCodeSession
    let initialField: OpenCodeSessions.Field
    let hit: SessionHit?
    @State private var field: OpenCodeSessions.Field
    @State private var activity = "未知"
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [String]?
    @State private var failed = false
    @State private var timeline = false
    @State private var pageNumber = 0
    @State private var more = false

    init(row: OpenCodeSession, initialField: OpenCodeSessions.Field, hit: SessionHit? = nil) {
        self.row = row; self.initialField = initialField; self.hit = hit
        _field = State(initialValue: initialField)
        _timeline = State(initialValue: hit != nil || initialField != .conversation)
        _pageNumber = State(initialValue: hit?.page ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(row.title).font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Toggle("从头分页",isOn:$timeline).toggleStyle(.switch).disabled(field != .conversation)
                Picker("显示",selection:$field) { ForEach(OpenCodeSessions.Field.allCases,id:\.self) { Text($0.rawValue) } }.frame(maxWidth:180)
                Spacer()
                if timeline {
                    Button("上一页") { pageNumber -= 1 }.disabled(pageNumber == 0)
                    Text("第 \(pageNumber+1) 页")
                    Button("下一页") { pageNumber += 1 }.disabled(!more || messages == nil)
                }
            }
            Text("最近事件 · " + activity).font(.headline)
            Text(timeline ? "每页最多 16 条所选记录，单条 JSON 记录上限 1 MiB。" : "从最近 96 个片段中显示最多 24 个文字片段，每段最多 1,600 字。").font(.caption).foregroundStyle(.secondary)
            if let messages {
                if messages.isEmpty { Text("最近记录中没有可预览的文字。") }
                SessionPageText(messages: messages, hit: timeline && pageNumber == hit?.page && field == initialField ? hit : nil)
            } else if failed { Text("会话可能已移动，或本地账本无法读取。") }
            else { ProgressView() }
            Spacer()
            Divider()
            Text(SessionProjectTools.label(row.directory)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            SessionActionsView(target: .openCode(row), directory: nil, ready: messages != nil)
        }.padding(22).frame(width: 640, height: 440)
        .onAppear { field = initialField; timeline = field != .conversation }
        .onChange(of:field) { _,scope in pageNumber = 0; if scope != .conversation { timeline = true } }
        .task(id:row.id + field.rawValue + (timeline ? "-page-\(pageNumber)" : "-preview")) {
            let number = timeline ? pageNumber : nil, scope = field
            failed = false; messages = nil; more = false
            let worker = Task.detached(priority:.utility) { () throws -> OpenCodeSessions.TextPage in
                if let number { return try OpenCodeSessions.page(id:row.id,number:number,field:scope) }
                return .init(messages:try OpenCodeSessions.preview(id:row.id))
            }
            do {
                let page = try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                let phase = await Task.detached(priority:.utility) { (try? OpenCodeSessions.activity(id:row.id)) ?? "未知" }.value
                if !Task.isCancelled { messages = page.messages; more = page.more; activity = phase }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
