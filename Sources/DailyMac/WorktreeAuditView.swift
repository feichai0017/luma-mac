import AppKit
import SwiftUI

struct WorktreeAuditView: View {
    @State private var report: WorktreeAudit.Report?
    @State private var busy = false
    @State private var feedback = ""
    @State private var review: Review?
    private struct Review: Identifiable {
        let project: URL
        let tree: WorktreeAudit.Tree
        let cache: WorktreeAudit.Cache
        var id: String { tree.path + "/" + cache.relative }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Git 工作树", systemImage: "arrow.triangle.branch").font(.title3.weight(.semibold))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let report {
                    AgentCleanupHistoryButton { scan(URL(fileURLWithPath: report.project)) }.disabled(busy)
                    Button { scan(URL(fileURLWithPath: report.project)) } label: { Image(systemName: "arrow.clockwise") }
                        .help("重新检查工作树").disabled(busy)
                }
                Button("选择项目") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = "检查工作树"
                    if panel.runModal() == .OK, let url = panel.url { scan(url) }
                }.buttonStyle(LumaButton(primary: true)).disabled(busy).accessibilityIdentifier("worktrees.choose")
            }
            Text("查看项目关联的工作树、改动和进程工作目录。合并关系依据本机保存的上游引用，线上 PR 状态未知。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            if let report {
                Text(report.project).font(.caption.monospaced()).textSelection(.enabled)
                ForEach(report.trees) { tree in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(tree.path).font(.caption.monospaced()).textSelection(.enabled)
                            if let status = tree.status {
                                Text("暂存 \(status.stagedEntries)　修改 \(status.modifiedEntries)　未跟踪 \(status.untrackedEntries)　忽略 \(status.ignoredEntries)")
                                    .font(.caption).monospacedDigit()
                            }
                            if let upstream = tree.upstream {
                                Text("上游 " + upstream + (tree.aheadOfUpstream.map { " · 本地领先 \($0) 个提交" } ?? "")).font(.caption)
                            }
                            if let base = tree.defaultRemoteRef, let merged = tree.mergedIntoDefault {
                                Text(base + (merged ? " 已包含此提交" : " 尚未包含此提交")).font(.caption)
                            }
                            ForEach(tree.protections, id: \.self) { reason in
                                Label(reason, systemImage: "lock").font(.caption).foregroundStyle(LumaTheme.secondary)
                            }
                            ForEach(tree.ignoredDirectories) { usage in
                                HStack {
                                    Image(systemName: "folder").foregroundStyle(LumaTheme.mint)
                                    VStack(alignment: .leading) {
                                        Text(usage.relative).font(.caption.monospaced()).textSelection(.enabled)
                                        Text(usage.category + " · Git 已忽略 · 仅查看").font(.caption2).foregroundStyle(LumaTheme.secondary)
                                    }
                                    Spacer()
                                    Text((usage.complete ? "" : "至少 ") + lumaBytes(usage.allocatedBytes)).font(.caption).monospacedDigit()
                                }
                            }
                            ForEach(tree.caches) { item in
                                HStack {
                                    Text(item.relative).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
                                    Spacer()
                                    Text(lumaBytes(item.allocatedBytes)).font(.caption).monospacedDigit()
                                    Button("核对缓存") { review = Review(project: URL(fileURLWithPath: report.project), tree: tree, cache: item) }
                                        .disabled(busy)
                                }
                            }
                        }.padding(.leading, 5).frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        HStack {
                            Text(tree.branch ?? (tree.detached ? "分离的 HEAD" : "未知分支")).font(.headline)
                            Spacer()
                            Text(tree.protections.first ?? (tree.caches.isEmpty ? "无可清理字节码" : "\(tree.caches.count) 个可重建缓存"))
                                .font(.caption).foregroundStyle(tree.caches.isEmpty ? LumaTheme.secondary : LumaTheme.mint)
                        }
                    }.padding(10).lumaGlassSurface(tint: LumaTheme.mint, radius: 11)
                }
                if report.partial { Text("部分结果超出检查范围或无法核对。").font(.caption).foregroundStyle(LumaTheme.warm) }
            }
            if !feedback.isEmpty { Text(feedback).font(.callout).foregroundStyle(LumaTheme.warm) }
        }.padding(18).lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
        .sheet(item: $review) { selection in
            VStack(alignment: .leading, spacing: 14) {
                Text("将这个 Python 字节码移入废纸篓？").font(.title3.bold())
                Text(selection.id).font(.caption.monospaced()).textSelection(.enabled)
                Text("此缓存被 Git 忽略，对应的 Python 源文件已纳入版本控制。下次导入模块时可重新生成，也可在清理记录中撤销。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                HStack {
                    Spacer()
                    Button("取消") { review = nil }.keyboardShortcut(.cancelAction)
                    Button("移入废纸篓") { review = nil; recycle(selection) }.buttonStyle(LumaButton(primary: true))
                }
            }.padding(20).frame(width: 450)
        }
    }

    private func scan(_ url: URL) {
        guard !busy else { return }
        busy = true; feedback = ""; report = nil
        Task { @MainActor in
            defer { busy = false }
            do { report = try await Task.detached(priority: .utility) { try WorktreeAudit.inspect(project: url) }.value }
            catch { feedback = error.localizedDescription }
        }
    }

    private func recycle(_ selection: Review) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                feedback = try await Task.detached(priority: .utility) {
                    try WorktreeAudit.recycle(project: selection.project, tree: selection.tree, cache: selection.cache)
                }.value
            } catch { feedback = error.localizedDescription }
            report = try? await Task.detached(priority: .utility) { try WorktreeAudit.inspect(project: selection.project) }.value
        }
    }
}
