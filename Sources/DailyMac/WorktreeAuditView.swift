import AppKit
import SwiftUI

struct WorktreeAuditView: View {
    let initialProject: URL?
    let retirements: WorktreeRetirements
    @State private var expanded = Set<String>()

    init(initialProject: URL? = nil, retirements: WorktreeRetirements = .standard) {
        self.initialProject = initialProject
        self.retirements = retirements
    }

    @State private var report: WorktreeAudit.Report?
    @State private var busy = false
    @State private var feedback = ""
    @State private var review: Review?
    @State private var proposed: DirectoryReview?
    @State private var pending: [WorktreeRetirements.Ticket] = []
    private struct DirectoryReview: Identifiable {
        let proposal: WorktreeAudit.Proposal
        var id: String { proposal.target.path }
    }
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
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(tree.path) }, set: {
                        if $0 { expanded.insert(tree.path) } else { expanded.remove(tree.path) }
                    })) {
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
                                        Text(usage.category + " · Git 已忽略").font(.caption2).foregroundStyle(LumaTheme.secondary)
                                    }
                                    Spacer()
                                    Text((usage.complete ? "" : "至少 ") + lumaBytes(usage.allocatedBytes)).font(.caption).monospacedDigit()
                                    if tree.protections.isEmpty && usage.relative.split(separator: "/").last == "node_modules" {
                                        Button("核对依赖") { prepare(report, tree, .dependencies(usage.relative)) }.disabled(busy)
                                            .accessibilityIdentifier("worktrees.previewDependencies")
                                    }
                                }
                            }
                            if tree.canRetire {
                                Button("核对整棵工作树") { prepare(report, tree, .checkout) }.disabled(busy)
                                    .accessibilityIdentifier("worktrees.previewRetirement")
                            } else if tree.protections.isEmpty && (tree.status?.ignoredEntries ?? 0) > 0 {
                                Text("有 Git 忽略的内容，可先单独核对。").font(.caption).foregroundStyle(LumaTheme.secondary)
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
                            Text(tree.protections.first ?? (tree.canRetire ? "可核对整棵工作树" : tree.caches.isEmpty ? "查看依赖与占用" : "\(tree.caches.count) 个可重建缓存"))
                                .font(.caption).foregroundStyle(tree.caches.isEmpty ? LumaTheme.secondary : LumaTheme.mint)
                        }
                    }.padding(10).lumaGlassSurface(tint: LumaTheme.mint, radius: 11)
                }
                if !pending.isEmpty {
                    Text("待放回的工作树").font(.headline)
                    ForEach(pending) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.branch).font(.callout.weight(.semibold))
                                Text(item.checkout.path).font(.caption.monospaced()).textSelection(.enabled)
                            }
                            Spacer()
                            Button("放回原位") { restore(item, project: URL(fileURLWithPath: report.project)) }.disabled(busy)
                                .accessibilityIdentifier("worktrees.restore")
                        }
                    }
                }
                if report.partial { Text("部分结果超出检查范围或无法核对。").font(.caption).foregroundStyle(LumaTheme.warm) }
            }
            if !feedback.isEmpty { Text(feedback).font(.callout).foregroundStyle(LumaTheme.warm) }
        }.padding(18).lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
        .task(id: initialProject) { if let initialProject, report == nil { scan(initialProject) } }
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
        .sheet(item: $proposed) { choice in
            let p = choice.proposal
            VStack(alignment: .leading, spacing: 12) {
                Text(p.removal == .checkout ? "回收整棵工作树？" : "回收 Node 依赖？").font(.title3.bold())
                Text(p.target.path).font(.caption.monospaced()).textSelection(.enabled)
                Text("\(p.branch) · \(p.head.prefix(10)) · \(p.content.files) 个文件 · \(lumaBytes(p.content.bytes))")
                    .font(.callout.monospacedDigit())
                Text(p.removal == .checkout
                     ? "分支和提交保存在仓库。工作目录及其专属 Git 登记将一起移入废纸篓。清空前，可用本页的「放回原位」恢复。"
                     : "此目录被 Git 忽略。移动后，依赖它的命令需要重新安装依赖或从清理记录放回目录。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                HStack { Spacer()
                    Button("取消") { proposed = nil }.keyboardShortcut(.cancelAction).accessibilityIdentifier("worktrees.cancel")
                    Button("移入废纸篓") { proposed = nil; apply(p) }.buttonStyle(LumaButton(primary: true))
                        .accessibilityIdentifier("worktrees.confirm")
                }
            }.padding(20).frame(width: 470)
        }
    }

    private func prepare(_ report: WorktreeAudit.Report, _ tree: WorktreeAudit.Tree, _ removal: WorktreeAudit.Removal) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let p = try await Task.detached(priority: .userInitiated) {
                    try WorktreeAudit.preview(project: URL(fileURLWithPath: report.project), tree: tree, removal: removal)
                }.value
                proposed = DirectoryReview(proposal: p)
            } catch { feedback = error.localizedDescription }
        }
    }

    private func apply(_ p: WorktreeAudit.Proposal) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            do {
                feedback = try await Task.detached(priority: .userInitiated) {
                    if p.removal == .checkout {
                        _ = try retirements.retire(p)
                        return "工作树已回收。可以从下方放回原位。"
                    }
                    return try WorktreeAudit.recycleDependencies(p)
                }.value
            } catch { feedback = error.localizedDescription }
            await reload(p.project)
            busy = false
        }
    }

    private func restore(_ ticket: WorktreeRetirements.Ticket, project: URL) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) { try retirements.restore(ticket, project: project) }.value
                feedback = "工作目录和 Git 登记已放回原位"
            } catch { feedback = error.localizedDescription }
            await reload(project)
            busy = false
        }
    }

    @MainActor private func reload(_ url: URL) async {
        do {
            let result = try await Task.detached(priority: .utility) {
                (try WorktreeAudit.inspect(project: url), try retirements.pending(project: url))
            }.value
            if report == nil, let ready = result.0.trees.first(where: { $0.protections.isEmpty }) {
                expanded.insert(ready.path)
            }
            report = result.0; pending = result.1
        } catch { feedback = error.localizedDescription }
    }

    private func scan(_ url: URL) {
        guard !busy else { return }
        busy = true; feedback = ""; report = nil; expanded.removeAll()
        Task { @MainActor in
            defer { busy = false }
            await reload(url)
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
