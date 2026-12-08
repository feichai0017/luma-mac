import AppKit
import CoreServices
import SwiftUI

@MainActor final class SessionHistoryController: ObservableObject {
    static let shared = SessionHistoryController()
    private let store:SessionHistoryStore
    private let defaults:UserDefaults
    private let home:URL
    private let environment:[String:String]
    private let enabledKey = "sessionHistory.enabled.v1"
    private let pendingKey = "sessionHistory.pendingRemoval.v1"
    @Published private(set) var enabled:Bool
    @Published private(set) var removing = false
    @Published private(set) var busy = false
    @Published private(set) var progress:HistoryProgress?
    @Published private(set) var error = ""
    @Published private(set) var revision = 0
    private var visible = 0
    private var work:Task<Void,Never>?
    private var generation = 0
    private var events:FSEventStreamRef?
    private var profileIDs = Set<HistoryFiles.Profile>()
    private var dirty = true

    init(store:SessionHistoryStore = .local, defaults:UserDefaults = .standard,
         home:URL = FileManager.default.homeDirectoryForCurrentUser, environment:[String:String] = ProcessInfo.processInfo.environment) {
        self.store = store; self.defaults = defaults; self.home = home; self.environment = environment
        enabled = defaults.bool(forKey:"sessionHistory.enabled.v1")
    }
    func attach() { visible += 1; finishPendingRemoval(); if !removing { start() } }
    func detach() {
        visible = max(0,visible-1)
        if visible == 0 { stopWatching(); if !removing { work?.cancel(); generation += 1; busy = false } }
    }
    func finishPendingRemoval() {
        if defaults.bool(forKey:pendingKey), !removing { setEnabled(false) }
    }
    func setEnabled(_ value:Bool) {
        guard !removing else { return }
        if value {
            guard !defaults.bool(forKey:pendingKey) else { finishPendingRemoval(); return }
            enabled = true; defaults.set(true,forKey:enabledKey)
            start()
        } else {
            defaults.set(true,forKey:pendingKey)
            defaults.set(false,forKey:enabledKey)
            enabled = false; removing = true; progress = nil; revision += 1; error = ""
            stopWatching()
            generation += 1
            let previous = work
            previous?.cancel()
            work = Task {
                await previous?.value
                do {
                    let store = self.store
                    try await Task.detached(priority:.utility) { try store.purge() }.value
                    defaults.removeObject(forKey:pendingKey)
                } catch { self.error = "索引删除未完成。请重试删除。" }
                busy = false; removing = false
            }
        }
    }
    func refresh() { dirty = true; if !busy { start() } }
    private func start() {
        guard enabled, visible > 0, !removing else { return }
        watch()
        generation += 1
        let token = generation, previous = work
        previous?.cancel(); dirty = true
        work = Task {
            await previous?.value
            var last = Date.distantPast
            while !Task.isCancelled && generation == token {
                if dirty || Date().timeIntervalSince(last) >= 90 {
                    dirty = false; busy = true; error = ""
                    let store = self.store, home = self.home, env = self.environment, profiles = HistoryFiles.Profile.registered(defaults)
                    let job = Task.detached(priority:.utility) { try store.sync(home:home,environment:env,profiles:profiles) }
                    do {
                        let p = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                        guard !Task.isCancelled && generation == token else { return }
                        progress = p; revision += 1
                    } catch {
                        guard !Task.isCancelled && generation == token else { return }
                        self.error = error.localizedDescription
                    }
                    busy = false; last = Date()
                }
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
            }
        }
    }
    func profilesChanged() {
        guard enabled, visible > 0 else { return }
        let next = Set(HistoryFiles.Profile.registered(defaults))
        guard next != profileIDs else { return }
        stopWatching(); watch(); dirty = true
    }
    private func watch() {
        guard events == nil else { return }
        profileIDs = Set(HistoryFiles.Profile.registered(defaults))
        let loc = HistoryFiles.locations(home,environment,profiles:Array(profileIDs))
        let roots = loc.files.map(\.url.path) + loc.databases.map { $0.deletingLastPathComponent().path } + [HistoryFiles.profileParent(home).path]
        var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        guard let stream = FSEventStreamCreate(nil, { _,context,_,_,_,_ in
            guard let context else { return }
            let model = Unmanaged<SessionHistoryController>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in model.dirty = true }
        }, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.9, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(stream,DispatchQueue.main)
        if FSEventStreamStart(stream) { events = stream }
        else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
    private func stopWatching() {
        if let stream = events { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); events = nil }
    }
}

struct SessionHistoryView:View {
    @ObservedObject private var model = SessionHistoryController.shared
    @State private var query = ""
    @State private var project = ""
    @State private var source = ""
    @State private var field = ""
    @State private var sensitive = false
    @State private var page = 0
    @State private var hits = [HistoryMatch]()
    @State private var selected:HistoryMatch?
    @State private var error = ""
    @State private var searching = false
    struct Filter:Equatable { var query:String; var project:String; var source:String; var field:String; var sensitive:Bool }
    struct Request:Equatable { var filter:Filter; var revision:Int; var page:Int; var enabled:Bool }
    private var filter:Filter { .init(query:query,project:project,source:source,field:field,sensitive:sensitive) }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("全历史搜索",systemImage:"text.magnifyingglass").font(.title2.bold())
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Toggle("启用本机索引",isOn:Binding(get:{ model.enabled },set:{ model.setEnabled($0) }))
                    .toggleStyle(.switch).disabled(model.removing).accessibilityIdentifier("sessions.history.enable")
            }
            if !model.enabled {
                Text(model.removing ? "正在删除本机历史索引…" : "开启后，栖光会在本机缓存可读取的会话正文、工具参数和错误。关闭会删除索引及其副本。")
                    .foregroundStyle(LumaTheme.secondary)
                if !model.error.isEmpty { Button("重试删除") { model.finishPendingRemoval() } }
            } else {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(LumaTheme.mint)
                    TextField("搜索历史消息、工具调用、报错或会话信息",text:$query)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("history.search")
                    Button("刷新") { model.refresh() }.disabled(model.busy)
                }
                HStack {
                    Picker("来源", selection:$source) {
                        Text("全部来源").tag("")
                        ForEach(["Codex","Claude Code","OpenCode"],id:\.self) { Text($0) }
                    }.labelsHidden()
                    Picker("字段",selection:$field) {
                        Text("所有字段").tag("")
                        ForEach(SessionSearchScope.allCases,id:\.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                        Text(SessionHistoryStore.metadata).tag(SessionHistoryStore.metadata)
                    }.labelsHidden()
                    TextField("项目路径",text:$project).textFieldStyle(.roundedBorder)
                    Toggle("区分大小写",isOn:$sensitive).toggleStyle(.checkbox).fixedSize()
                }
                if let p = model.progress {
                    Text("已索引 \(p.documents) 份会话记录 · \(p.records) 个可搜索条目" +
                        (p.skipped > 0 ? " · 跳过 \(p.skipped) 条无效或超长记录" : "") +
                        (p.unreadable > 0 ? " · \(p.unreadable) 个来源不可读" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.busy { Text("正在建立本机索引，完成的会话可先搜索。").font(.caption).foregroundStyle(.secondary) }
                if !query.isEmpty {
                    if !error.isEmpty { Text(error).foregroundStyle(LumaTheme.warm) }
                    else if searching { ProgressView("正在搜索…").controlSize(.small) }
                    else if hits.isEmpty { Text("当前索引中没有匹配的记录。").foregroundStyle(.secondary) }
                    ForEach(hits.prefix(40)) { hit in
                        Button { selected = hit } label:{
                            VStack(alignment:.leading,spacing:5) {
                                HStack {
                                    Text(hit.doc.source + " · " + hit.field).font(.caption.bold()).foregroundStyle(LumaTheme.mint)
                                    if hit.doc.archived { Text("归档").font(.caption) }
                                    Spacer()
                                    Text(lumaTime(Date(timeIntervalSince1970:hit.doc.modified))).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(SessionNeedle(text:query,sensitive:sensitive).highlighted(hit.snippet)).lineLimit(3)
                                Text(hit.doc.project.isEmpty ? hit.doc.title : hit.doc.project).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
                                .background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
                        }.buttonStyle(.plain)
                    }
                    if !hits.isEmpty || page > 0 {
                        HStack {
                            Button("上一页") { page -= 1 }.disabled(page==0)
                            Text("第 \(page+1) 页").font(.caption)
                            Button("下一页") { page += 1 }.disabled(hits.count<=40)
                        }
                    }
                }
            }
            if !model.error.isEmpty { Text(model.error).font(.caption).foregroundStyle(LumaTheme.warm) }
        }
        .onAppear { model.attach() }.onDisappear { model.detach() }
        .onReceive(NotificationCenter.default.publisher(for:UserDefaults.didChangeNotification)) { _ in model.profilesChanged() }
        .onChange(of:filter) { _,_ in page = 0; hits = [] }
        .onChange(of:model.enabled) { _,on in if !on { query = ""; selected = nil; hits = [] } }
        .task(id:Request(filter:filter,revision:model.revision,page:page,enabled:model.enabled)) {
            let f = filter, skip = page*40
            guard model.enabled && !f.query.isEmpty else { hits = []; searching = false; return }
            searching = true; error = ""
            do {
                try await Task.sleep(for:.milliseconds(160))
                let job = Task.detached(priority:.userInitiated) {
                    try SessionHistoryStore.local.search(.init(text:f.query,sensitive:f.sensitive),source:f.source,
                                                         project:f.project,field:f.field,offset:skip)
                }
                let result = try await withTaskCancellationHandler { try await job.value } onCancel:{ job.cancel() }
                if !Task.isCancelled { hits = result; searching = false }
            } catch { if !Task.isCancelled { hits = []; searching = false; self.error = error.localizedDescription } }
        }
        .sheet(item:$selected) { hit in HistoryOriginalView(hit:hit,needle:.init(text:query,sensitive:sensitive)) }
    }
}

private struct HistoryOriginalView:View {
    let hit:HistoryMatch
    let needle:SessionNeedle
    @State private var text:String?
    @State private var start:String.Index?
    @State private var error = ""
    @AppStorage("luma.sessionResumeTerminal.v1") private var preferredTerminal = SessionTerminalChoice.terminal.rawValue
    @State private var terminals = [SessionTerminalChoice]()
    @State private var confirmResume = false
    @State private var launching = false
    @State private var launchMessage = ""
    private var terminal: SessionTerminalChoice {
        terminals.first { $0.rawValue == preferredTerminal } ?? .terminal
    }
    private let fragment = 4096
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(hit.doc.source + " · 命中原文").font(.title2.bold()); Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
            Text(hit.doc.title).font(.headline).lineLimit(2)
            Text(hit.doc.project).font(.caption).foregroundStyle(.secondary)
            if let text, let start {
                let end = text.index(start,offsetBy:fragment,limitedBy:text.endIndex) ?? text.endIndex
                HStack {
                    Button("上一段") { self.start = text.index(start,offsetBy:-fragment,limitedBy:text.startIndex) ?? text.startIndex }
                        .disabled(start == text.startIndex)
                    Button("下一段") { self.start = end }.disabled(end == text.endIndex)
                    Spacer()
                    Button("定位匹配词") { self.start = matchStart(text) }
                }.font(.caption)
                ScrollView { Text(needle.highlighted(String(text[start..<end]))).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
            }
            else if !error.isEmpty { Text(error) } else { ProgressView() }
            Spacer()
            if text != nil {
                HStack {
                    Picker("终端",selection: Binding(get: { terminal }, set: { preferredTerminal = $0.rawValue })) {
                        ForEach(terminals,id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                    Spacer()
                    Button(launching ? "正在核对原始档案…" : "在终端恢复") { confirmResume = true }
                        .buttonStyle(LumaButton(primary:true)).disabled(launching || terminals.isEmpty)
                        .accessibilityIdentifier("sessions.history.resume")
                }
                if !launchMessage.isEmpty { Text(launchMessage).font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(22).frame(width:650,height:470)
        .onAppear { terminals = SessionTerminalChoice.installed }
        .alert("从原始档案恢复此会话？", isPresented: $confirmResume) {
            Button("取消",role:.cancel) {}
            Button("在终端恢复") {
                let chosen = terminal, hit = self.hit
                launching = true
                Task {
                    defer { launching = false }
                    do {
                        try await chosen.launch { try SessionHistoryStore.local.resumeScript(hit) }
                        launchMessage = "已交给 " + chosen.rawValue + "。"
                    } catch { launchMessage = error.localizedDescription }
                }
            }
        } message: { Text("将核对命中原文，再使用保存这份记录的客户端档案。如果同一会话仍在另一处运行，请先结束那边的回复。") }
        .task {
            let job = Task.detached(priority:.userInitiated) { try SessionHistoryStore.local.original(hit) }
            do {
                let raw = try await withTaskCancellationHandler { try await job.value } onCancel:{ job.cancel() }
                try Task.checkCancellation()
                guard needle.range(in:raw) != nil else { throw HistoryError.changed }
                text = raw; start = matchStart(raw)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func matchStart(_ text:String) -> String.Index {
        guard let range = needle.range(in:text) else { return text.startIndex }
        return text.index(range.lowerBound,offsetBy:-180,limitedBy:text.startIndex) ?? text.startIndex
    }
}
