import AppKit
import SwiftUI

struct SessionLibraryView: View {
    let openArchives: () -> Void
    @ObservedObject private var pins = SessionPins.shared
    @ObservedObject private var route = SessionRoute.shared
    @State private var recent: SessionTarget?
    @State private var index: SessionIndex?
    @State private var query = ""
    @State private var filter = "全部"
    @State private var scanKey = 0
    @State private var loading = false
    @State private var selection: LocalSession?
    @State private var copiedID: String?
    @State private var sessionProvider = 0
    @State private var hits: [String: SessionHit] = [:]
    @State private var sensitive = false
    @State private var paths: [String: String] = [:]
    @State private var projectFilter = "*"
    @State private var grouped = false
    @State private var projectRequest = 0
    @State private var readingProjects = false
    @State private var searchingBody = false
    @State private var searchNote = ""
    @State private var searchTask: Task<Void,Never>?
    @State private var scope = SessionSearchScope.conversation
    @State private var activityKey = 0
    @State private var phases: [String: String] = [:]
    @State private var checking = false
    private var matches: [LocalSession] {
        (index?.rows ?? []).filter {
            let path = paths[$0.id] ?? "?"
            let fields = [$0.uuid.uuidString, $0.project, $0.source.rawValue, paths[$0.id] ?? ""]
            let needle = SessionNeedle(text: query, sensitive: sensitive)
            return (filter == "全部" || $0.source.rawValue == filter) && (projectFilter == "*" || path == projectFilter)
                && (query.isEmpty || hits[$0.id] != nil || fields.contains { needle.range(in: $0) != nil })
        }.sorted { pins.ids.contains($0.id) && !pins.ids.contains($1.id) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:8) {
                ForEach(Array(["Codex 与 Claude Code","OpenCode","全历史搜索"].enumerated()),id:\.offset) { i,title in
                    Button(title) { sessionProvider = i }
                        .buttonStyle(LumaButton(primary:sessionProvider == i))
                        .accessibilityAddTraits(sessionProvider == i ? .isSelected : [])
                        .accessibilityIdentifier(["sessions.local.open","sessions.openCode.open","sessions.history.open"][i])
                }
                Spacer()
                Button("归档管理", action: openArchives)
                    .accessibilityIdentifier("sessions.archives")
            }
            if sessionProvider == 2 { SessionHistoryView() }
            else if sessionProvider == 1 { OpenCodeSessionsView() }
            else {
            HStack {
                Text("本机会话").font(.title2.bold())
                Spacer()
                Button(loading ? "正在读取…" : (index == nil ? "读取会话目录" : "刷新目录")) { scanKey += 1 }.buttonStyle(LumaButton(primary:true)).disabled(loading)
            }
            Text("读取 Codex 与 Claude Code 的目录索引。选择「预览」后，才读取该会话的最近对话。").foregroundStyle(LumaTheme.secondary)
            HStack {
                TextField("按项目目录或会话 ID 搜索",text:$query).textFieldStyle(.roundedBorder)
                Picker("来源",selection:$filter) { ForEach(["全部","Codex","Claude Code"],id:\.self) { Text($0) } }.labelsHidden().frame(width:145)
            }
            if let index {
                HStack {
                    Button(readingProjects ? "正在读取项目…" : "读取项目目录") { projectRequest += 1 }
                        .disabled(readingProjects).help("读取每份日志开头记录的工作目录")
                    SessionProjectTools(projects: Array(Set(index.rows.map { paths[$0.id] ?? "?" })).sorted(),
                                        filter: $projectFilter, group: $grouped)
                }
                HStack {
                    Picker("检索字段", selection: $scope) { ForEach(SessionSearchScope.allCases, id: \.self) { Text($0.rawValue) } }.frame(maxWidth: 170)
                    Toggle("区分大小写", isOn: $sensitive).toggleStyle(.checkbox)
                    Button(searchingBody ? "取消搜索" : "搜索会话记录") {
                        if searchingBody { searchTask?.cancel(); searchingBody = false }
                        else { searchContent(index.rows) }
                    }.disabled(query.isEmpty)
                    Text(searchNote.isEmpty ? "按所选字段逐页读取本机记录。" : searchNote)
                        .foregroundStyle(LumaTheme.secondary).font(.caption)
                }
                HStack {
                    Button(checking ? "正在读取状态…" : "读取最近 50 个会话状态") { activityKey += 1 }.disabled(checking)
                    if !phases.isEmpty { Text("已核对 \(phases.count) 个会话的最近事件").font(.caption).foregroundStyle(.secondary) }
                }
                Text("当前匹配 \(matches.count) 个会话" + (index.limited ? " · 达到索引上限" : "") + (index.inaccessible ? " · 部分目录不可读" : ""))
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(SessionGroup.group(matches, project: { paths[$0.id] ?? "?" }, grouped: grouped)) { section in
                        if grouped { Text(SessionProjectTools.label(section.project)).font(.subheadline.weight(.semibold)).padding(.vertical, 6) }
                        ForEach(section.rows) { row in
                        HStack(spacing:12) {
                            Image(systemName:row.archived ? "archivebox" : "text.bubble").foregroundStyle(LumaTheme.mint)
                            VStack(alignment:.leading,spacing:4) {
                                Text(row.source.rawValue + (row.archived ? " · 归档" : "")).font(.headline)
                                Text(paths[row.id].map(SessionProjectTools.label) ?? (row.project.isEmpty ? row.uuid.uuidString.lowercased() : row.project)).lineLimit(1).truncationMode(.middle).font(.caption.monospaced()).foregroundStyle(LumaTheme.secondary)
                            }
                            Spacer()
                            if let phase = phases[row.id] { Text(phase).font(.caption).foregroundStyle(LumaTheme.secondary) }
                            Text(lumaTime(row.modified)).font(.caption).foregroundStyle(LumaTheme.secondary)
                            SessionPinButton(id: row.id)
                            Button(hits[row.id] == nil ? "预览" : "查看命中") { selection = row }
                            Button(copiedID == row.id ? "已复制" : "复制恢复命令") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(row.command,forType:.string)
                                copiedID = row.id
                            }
                        }.padding(.vertical,9)
                        if let hit = hits[row.id] {
                            Button { selection = row } label: { SessionSearchSnippet(hit: hit).font(.caption).lineLimit(2) }
                                .buttonStyle(.plain).padding(.bottom, 6)
                        }
                        Divider()
                        }
                    }
                }
            }
            }
        }.onDisappear { searchTask?.cancel() }
        .onChange(of:query) { _,_ in resetSearch() }
        .onChange(of:scope) { _,_ in resetSearch() }
        .onChange(of:filter) { _,_ in resetSearch() }
        .onChange(of:sensitive) { _,_ in resetSearch() }
        .onChange(of:projectFilter) { _,_ in resetSearch() }
        .task(id: projectRequest) {
            guard projectRequest > 0, let index else { return }
            readingProjects = true
            let worker = Task.detached(priority: .utility) {
                var result: [String: String] = [:], resolver = UsageProjectResolver()
                for row in index.rows {
                    try Task.checkCancellation()
                    let recorded = try? SessionLibrary.recordedDirectory(row)
                    result[row.id] = resolver.path(recorded) ?? recorded ?? ""
                }
                return result
            }
            let result = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { paths = result ?? [:]; readingProjects = false }
        }
        .onChange(of:sessionProvider) { _,_ in resetSearch() }
        .padding(20).lumaGlassSurface(tint: LumaTheme.lavender, radius: 18)
        .task(id:scanKey) {
            guard scanKey > 0 else { return }
            resetSearch(); paths = [:]; projectFilter = "*"; projectRequest = 0; readingProjects = false; phases = [:]; activityKey = 0; checking = false; loading = true
            let worker = Task.detached(priority:.utility) { SessionLibrary.scan() }
            let result = await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{worker.cancel()})
            if !Task.isCancelled { index = result; loading = false }
        }
        .task(id:activityKey) {
            guard activityKey > 0 else { return }
            let rows = Array(matches.prefix(50))
            checking = true
            let worker = Task.detached(priority: .utility) {
                var results: [String: String] = [:]
                for row in rows where !Task.isCancelled { results[row.id] = (try? SessionLibrary.activity(row)) ?? "未知" }
                return results
            }
            let values = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { phases = values; checking = false }
        }
        .task(id: route.target?.id) {
            if let target = route.target {
                recent = target
                route.target = nil
            }
        }
        .sheet(item: $recent) { target in
            switch target {
            case .local(let row): SessionTranscript(row: row, initialScope: .conversation)
            case .openCode(let row): OpenCodeSessionPreview(row: row, initialField: .conversation)
            }
        }
        .sheet(item:$selection) { row in SessionTranscript(row:row, initialScope:scope, hit:hits[row.id]) }
    }
    private func resetSearch() {
        searchTask?.cancel(); searchingBody = false; hits = [:]; searchNote = ""
    }
    private func searchContent(_ rows: [LocalSession]) {
        let needle = SessionNeedle(text: query, sensitive: sensitive), field = scope
        let candidates = rows.filter {
            (filter == "全部" || $0.source.rawValue == filter) && (projectFilter == "*" || (paths[$0.id] ?? "?") == projectFilter)
        }.map(SessionTarget.local)
        searchingBody = true; searchNote = "正在本机搜索…"
        searchTask = Task {
            let worker = Task.detached(priority: .utility) { try SessionFind.search(candidates, needle: needle, scope: field) }
            let result = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let result else { return }
            hits = result.hits
            searchingBody = false
            searchNote = "已检查 \(result.checked) 个会话，匹配 \(result.hits.count) 个；略过 \(result.omitted) 项。"
        }
    }
}
private struct SessionTranscript: View {
    let row: LocalSession
    let initialScope: SessionSearchScope
    let hit: SessionHit?
    @State private var scope: SessionSearchScope
    @State private var activity = "未知"
    @Environment(\.dismiss) var dismiss
    @State private var messages: [String]?
    @State private var failed = false
    @State private var timeline = false
    @State private var cursors: [SessionLibrary.Cursor] = [.init()]
    @State private var current = 0
    @State private var next: SessionLibrary.Cursor?
    @State private var skipped = 0
    @State private var directory: URL?
    init(row: LocalSession, initialScope: SessionSearchScope, hit: SessionHit? = nil) {
        self.row = row; self.initialScope = initialScope; self.hit = hit
        _scope = State(initialValue: initialScope)
        _timeline = State(initialValue: hit != nil || initialScope != .conversation)
        _cursors = State(initialValue: hit?.localCursors ?? [.init()])
        _current = State(initialValue: hit?.page ?? 0)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(row.source.rawValue + " · 会话预览").font(.title2.bold()); Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
            HStack {
                Toggle("从头分页",isOn:$timeline).toggleStyle(.switch).disabled(scope != .conversation)
                Picker("显示",selection:$scope) { ForEach(SessionSearchScope.allCases,id:\.self) { Text($0.rawValue) } }.frame(maxWidth:180)
                Spacer()
                if timeline {
                    Button("上一页") { current -= 1 }.disabled(current == 0)
                    Text("第 \(current+1) 页").font(.caption)
                    Button("下一页") {
                        if let next {
                            cursors = Array(cursors.prefix(current+1)) + [next]; current += 1
                        }
                    }.disabled(next == nil || messages == nil)
                }
            }
            Text("最近事件 · " + activity).font(.headline)
            Text(timeline ? "记录按时间顺序显示。单条记录超过 1 MiB 时跳过，本页跳过 \(skipped) 条。" : "最近 1 MiB 中最多 24 条文字消息，每条显示前 1,600 个字符。").font(.caption).foregroundStyle(.secondary)
            if failed { Text("无法打开该会话，请重新读取目录。") }
            else if let messages {
                if messages.isEmpty { Text("这部分记录中没有匹配的记录。") }
                SessionPageText(messages: messages, hit: timeline && current == hit?.page && scope == initialScope ? hit : nil)
            } else { ProgressView() }
            Spacer()
            Divider()
            Text(directory?.path ?? "默认终端目录").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            SessionActionsView(target: .local(row), directory: directory, ready: messages != nil)
        }.padding(24).frame(width:650,height:480)
        .onChange(of:scope) { _,field in current = 0; cursors = [.init()]; if field != .conversation { timeline = true } }
        .task(id:row.id + scope.rawValue + (timeline ? "-page-\(current)" : "-preview")) {
            let from = timeline ? cursors[current] : nil, field = scope
            messages = nil; failed = false; next = nil
            let worker = Task.detached(priority:.utility) {
                let page = try from.map { try SessionLibrary.page(row,from:$0,scope:field) }
                let text = try page?.messages ?? SessionLibrary.preview(row)
                return (text,try SessionLibrary.directory(row),page?.next,page?.omitted ?? 0,try SessionLibrary.activity(row))
            }
            do {
                let output = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                if !Task.isCancelled { (messages,directory,next,skipped,activity) = output }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
