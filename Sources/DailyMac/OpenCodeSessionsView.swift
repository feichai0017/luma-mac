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
                let rows = result.rows.filter {
                    query.isEmpty || [$0.id, $0.title, $0.directory].contains { $0.localizedCaseInsensitiveContains(query) }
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
        .sheet(item: $selected) { OpenCodeSessionPreview(row: $0) }
    }
}

private struct OpenCodeSessionPreview: View {
    let row: OpenCodeSession
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [String]?
    @State private var failed = false
    @State private var resumeStatus = ""
    @State private var launching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(row.title).font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("从最近 96 个片段中显示最多 24 个文字片段，每段最多 1,600 字。").font(.caption).foregroundStyle(.secondary)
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
        .task(id: row.id) {
            let worker = Task.detached(priority: .utility) { try OpenCodeSessions.preview(id: row.id) }
            do { messages = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() } }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}
