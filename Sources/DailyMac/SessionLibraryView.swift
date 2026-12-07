import AppKit
import SwiftUI

struct SessionLibraryView: View {
    @State private var index: SessionIndex?
    @State private var query = ""
    @State private var filter = "全部"
    @State private var scanKey = 0
    @State private var loading = false
    @State private var selection: LocalSession?
    @State private var copiedID: String?
    @State private var sessionProvider = 0
    @State private var contentMatches: Set<String>?
    @State private var searchingBody = false
    @State private var searchNote = ""
    @State private var searchTask: Task<Void,Never>?
    private var matches: [LocalSession] {
        (index?.rows ?? []).filter {
            (filter == "全部" || $0.source.rawValue == filter) && (query.isEmpty || contentMatches?.contains($0.id) == true || [$0.uuid.uuidString, $0.project, $0.source.rawValue].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Picker("会话来源",selection:$sessionProvider) {
                Text("Codex 与 Claude Code").tag(0); Text("OpenCode").tag(1)
            }.pickerStyle(.segmented).labelsHidden()
            if sessionProvider == 1 { OpenCodeSessionsView() }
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
                    Button(searchingBody ? "取消正文搜索" : "搜索最近会话正文") {
                        if searchingBody { searchTask?.cancel(); searchingBody = false }
                        else { searchContent(index.rows) }
                    }.disabled(query.isEmpty)
                    Text(searchNote.isEmpty ? "在最近 40 个会话的文字预览内查找。" : searchNote)
                        .foregroundStyle(LumaTheme.secondary).font(.caption)
                }
                Text("当前匹配 \(matches.count) 个会话" + (index.limited ? " · 达到索引上限" : "") + (index.inaccessible ? " · 部分目录不可读" : ""))
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(matches) { row in
                        HStack(spacing:12) {
                            Image(systemName:row.archived ? "archivebox" : "text.bubble").foregroundStyle(LumaTheme.mint)
                            VStack(alignment:.leading,spacing:4) {
                                Text(row.source.rawValue + (row.archived ? " · 归档" : "")).font(.headline)
                                Text(row.project.isEmpty ? row.uuid.uuidString.lowercased() : row.project).lineLimit(1).truncationMode(.middle).font(.caption.monospaced()).foregroundStyle(LumaTheme.secondary)
                            }
                            Spacer()
                            Text(lumaTime(row.modified)).font(.caption).foregroundStyle(LumaTheme.secondary)
                            Button("预览") { selection = row }
                            Button(copiedID == row.id ? "已复制" : "复制恢复命令") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(row.command,forType:.string)
                                copiedID = row.id
                            }
                        }.padding(.vertical,9)
                        Divider()
                    }
                }
            }
            }
        }.onDisappear { searchTask?.cancel() }
        .onChange(of:query) { _,_ in resetSearch() }
        .onChange(of:filter) { _,_ in resetSearch() }
        .onChange(of:sessionProvider) { _,_ in resetSearch() }
        .padding(20).background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:18))
        .task(id:scanKey) {
            guard scanKey > 0 else { return }
            resetSearch(); loading = true
            let worker = Task.detached(priority:.utility) { SessionLibrary.scan() }
            let result = await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{worker.cancel()})
            if !Task.isCancelled { index = result; loading = false }
        }
        .sheet(item:$selection) { SessionTranscript(row:$0) }
    }
    private func resetSearch() {
        searchTask?.cancel(); searchingBody = false; contentMatches = nil; searchNote = ""
    }
    private func searchContent(_ rows: [LocalSession]) {
        let needle = query
        let candidates = Array(rows.filter { filter == "全部" || $0.source.rawValue == filter }.prefix(40))
        searchingBody = true; searchNote = "正在本机搜索…"
        searchTask = Task {
            let worker = Task.detached(priority:.utility) { () -> (Set<String>,Int) in
                var hits = Set<String>(), checked = 0
                for row in candidates {
                    if Task.isCancelled { break }
                    if let lines = try? SessionLibrary.preview(row) {
                        checked += 1
                        if lines.contains(where:{ $0.localizedCaseInsensitiveContains(needle) }) { hits.insert(row.id) }
                    }
                }
                return (hits,checked)
            }
            let result = await withTaskCancellationHandler(operation:{await worker.value},onCancel:{worker.cancel()})
            guard !Task.isCancelled else { return }
            contentMatches = result.0; searchingBody = false; searchNote = "已检查 " + String(result.1) + " 个可读会话，正文匹配 " + String(result.0.count) + " 个。"
        }
    }
}
private struct SessionTranscript: View {
    let row: LocalSession
    @Environment(\.dismiss) var dismiss
    @State private var messages: [String]?
    @State private var failed = false
    @State private var directory: URL?
    @State private var resumeStatus = ""
    @State private var launching = false
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(row.source.rawValue + " · 会话预览").font(.title2.bold()); Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
            Text("最近 1 MiB 中最多 24 条文字消息，每条显示前 1,600 个字符。").font(.caption).foregroundStyle(.secondary)
            if failed { Text("无法打开该会话，请重新读取目录。") }
            else if let messages {
                if messages.isEmpty { Text("最近记录中没有可显示的对话。") }
                ScrollView { VStack(alignment:.leading,spacing:12) { ForEach(messages.indices,id:\.self) { Text(messages[$0]).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading); Divider() } } }
            } else { ProgressView() }
            Spacer()
            Divider()
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text(directory?.path ?? "默认终端目录").font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    if !resumeStatus.isEmpty { Text(resumeStatus).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("在终端恢复") {
                    launching = true
                    Task {
                        let status = await SessionTerminal.launch(row:row,directory:directory)
                        resumeStatus = status ? "恢复命令已交给终端。" : "终端未接受命令，可返回列表复制恢复命令。"
                        launching = false
                    }
                }.buttonStyle(LumaButton(primary:true)).disabled(launching || messages == nil)
            }
        }.padding(24).frame(width:650,height:480)
        .task(id:row.id) {
            let worker = Task.detached(priority:.utility) { (try SessionLibrary.preview(row), try SessionLibrary.directory(row)) }
            do { (messages,directory) = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() }) }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}
