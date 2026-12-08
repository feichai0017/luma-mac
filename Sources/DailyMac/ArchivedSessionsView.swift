import SwiftUI

struct ArchivedSessionsView: View {
    @State private var report: ArchivedSessions.Report?
    @State private var selected = Set<URL>()
    @State private var page = 0
    @State private var busy = false
    @State private var confirm = false
    @State private var message = ""
    private let pageSize = 8

    private var service: ArchivedSessions {
        ArchivedSessions(roots: {
            HistoryFiles.locations(FileManager.default.homeDirectoryForCurrentUser, ProcessInfo.processInfo.environment,
                                   profiles: HistoryFiles.Profile.registered()).files
                .filter { $0.source == .codex && $0.archived }.map(\.url)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Codex 归档会话", systemImage: "archivebox").font(.headline)
                Spacer()
                AgentCleanupHistoryButton { scan() }
                Button(report == nil ? "检查归档" : "重新检查") { scan() }
                    .buttonStyle(LumaButton()).disabled(busy).accessibilityIdentifier("archives.scan")
            }
            Text("按文件修改时间和大小选择要移入废纸篓的归档。只核对会话头部的身份，归档正文留在原文件中。")
                .font(.caption).foregroundStyle(.secondary)
            if let report {
                if report.retained {
                    Label("已设置保留 Codex。归档同样受保护，可在维护台的保留设置中调整。", systemImage: "lock.shield")
                        .font(.callout).foregroundStyle(LumaTheme.warm)
                }
                if report.activity != .idle {
                    Label(report.activity == .running ? "请退出 Codex 桌面端和 CLI，再重新检查。" : "当前无法确认 Codex 已退出，请稍后重新检查。",
                          systemImage: "lock").font(.callout).foregroundStyle(LumaTheme.warm)
                }
                if report.items.isEmpty {
                    Text("未找到可核对身份的 Codex 归档。").font(.callout)
                } else {
                    ForEach(Array(report.items.dropFirst(page * pageSize).prefix(pageSize))) { item in
                        Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { on in
                            if on { selected.insert(item.id) } else { selected.remove(item.id) }
                        })) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.modified.formatted(date: .abbreviated, time: .shortened))
                                    Text(String(item.thread.uuidString.prefix(8)) + " · " + (item.root.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: item.stamp.allocated, countStyle: .file)).monospacedDigit()
                            }
                        }.toggleStyle(.checkbox).disabled(busy || report.activity != .idle || report.retained)
                    }
                    if report.items.count > pageSize {
                        HStack {
                            Button("上一页") { page -= 1 }.disabled(page == 0)
                            Text("第 \(page + 1) / \((report.items.count + pageSize - 1) / pageSize) 页")
                            Button("下一页") { page += 1 }.disabled((page + 1) * pageSize >= report.items.count)
                        }.font(.caption)
                    }
                    Button("将选中的 \(selected.count) 个归档移入废纸篓") { confirm = true }
                        .disabled(busy || selected.isEmpty || report.activity != .idle || report.retained)
                        .accessibilityIdentifier("archives.trash")
                }
                if report.partial { Text("部分归档未能在扫描范围内核对。").font(.caption).foregroundStyle(.secondary) }
            }
            if busy { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
        }.padding(14).lumaGlassSurface(tint: LumaTheme.mint)
        .alert("将所选归档移入废纸篓？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("移入废纸篓", role: .destructive) { recycle() }
        } message: {
            Text("所选归档的完整对话将从原目录移走；在清空废纸篓前可从「清理记录」放回。Codex 自己维护的会话索引可能仍保留条目。")
        }
    }

    private func scan() {
        guard !busy else { return }
        let source = service
        busy = true; selected = []; page = 0; message = ""
        Task { @MainActor in
            report = await Task.detached(priority: .utility) { source.scan() }.value
            busy = false
        }
    }

    private func recycle() {
        guard !busy, let report, report.activity == .idle else { return }
        let items = report.items.filter { selected.contains($0.id) }
        guard !items.isEmpty else { return }
        let source = service
        busy = true; selected = []
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                var moved = 0, reason = ""
                for item in items {
                    do { _ = try source.recycle(item); moved += 1 }
                    catch { reason = error.localizedDescription; break }
                }
                return (moved, reason, source.scan())
            }.value
            self.report = result.2; page = 0; busy = false
            message = "已移入废纸篓 \(result.0) 个。" + (result.1.isEmpty ? "" : "其余已保留。" + result.1)
        }
    }
}
