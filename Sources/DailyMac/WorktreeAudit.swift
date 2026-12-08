import Foundation
import Darwin

/// Offline inventory of a user-supplied, absolute, local Git checkout.
/// JSON contains local paths and branch names. nil fields mean unknown, including
/// missing upstreams. Counts are Git porcelain entries (directories may be collapsed).
/// mergedIntoDefault and aheadOfUpstream refer to the locally cached remote refs.
enum WorktreeAudit {
    struct Status: Encodable, Sendable {
        var stagedEntries = 0
        var modifiedEntries = 0
        var untrackedEntries = 0
        var ignoredEntries = 0
        var hasWork: Bool { stagedEntries + modifiedEntries + untrackedEntries != 0 }
    }

    struct Tree: Encodable, Identifiable, Sendable {
        let path: String
        var id: String { path }
        var branch: String?
        var head: String?
        var primary = false
        var selected = false
        var locked = false
        var detached = false
        var prunable = false
        var status: Status?
        var visibleWorkingDirectoryInUse: Bool?
        var upstream: String?
        var aheadOfUpstream: Int?
        var defaultRemoteRef: String?
        var mergedIntoDefault: Bool?
        var protections: [String] = []
        var caches: [Cache] = []
        var ignoredDirectories: [DirectoryUsage] = []
        var canRetire: Bool { protections.isEmpty && status?.ignoredEntries == 0 && status?.hasWork == false }
    }

    struct Report: Encodable, Sendable {
        let project: String
        let trees: [Tree]
        let partial: Bool
    }

    struct DirectoryUsage: Encodable, Identifiable, Sendable {
        let relative: String
        let category: String
        let allocatedBytes: Int64
        let fileCount: Int
        let complete: Bool
        var id: String { relative }
    }

    // These are only size estimates of Git-ignored directories. A lockfile or a
    // familiar name cannot prove that the directory contains no personal changes.
    private static func ignoredDirectoryUsage(root: URL, ignored: [String], budget: inout AgentArtifactFiles.Budget)
        -> (rows: [DirectoryUsage], partial: Bool) {
        let names = ["node_modules": "Node 依赖", ".venv": "Python 虚拟环境", ".build": "Swift 构建",
                     "target": "构建产物", ".next": "Next.js 构建", ".gradle": "Gradle 缓存",
                     ".turbo": "Turborepo 缓存", ".dart_tool": "Dart 工具缓存"]
        var rows: [DirectoryUsage] = []
        var partial = false
        for path in ignored where path.hasSuffix("/") {
            let parts = path.dropLast().split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == ".git" }),
                  let leaf = parts.last, let kind = names[String(leaf)] else { continue }
            guard rows.count < 32 else { partial = true; break }
            let relative = String(path.dropLast())
            guard let rootInfo = AgentArtifactFiles.inspect(root, relative), rootInfo.st_mode & S_IFMT == S_IFDIR else {
                partial = true; continue
            }
            let snap = AgentArtifactFiles.snapshot(base: root, rule: .init(relative, .workspace), budget: &budget)
            rows.append(.init(relative: relative, category: kind, allocatedBytes: snap?.bytes ?? 0,
                              fileCount: snap?.files ?? 0, complete: snap?.complete == true))
            if snap?.complete != true { partial = true }
        }
        return (rows.sorted { $0.allocatedBytes > $1.allocatedBytes }, partial)
    }

    struct Layout {
        let common: URL
        let admin: URL
    }

    private static func physicalDirectory(_ path: URL) -> Bool {
        guard path.isFileURL, path.path.hasPrefix("/"), path.path == CareFiles.canonical(path)?.path,
              let stamp = CareStamp.read(path), stamp.isDirectory, stamp.isOnline else { return false }
        return true
    }

    // Validate both directions of the worktree registration before looking inside a
    // sibling. A stale or manually modified admin/gitdir file alone is not authority.
    private static func adminLine(_ url: URL) throws -> String {
        guard url.path == CareFiles.canonical(url)?.path, let stamp = CareStamp.read(url),
              stamp.isRegular, stamp.size > 1, stamp.size <= Int64(PATH_MAX) + 16,
              let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { throw CareFailure("Git 工作树登记无效") }
        let line = text.hasSuffix("\n") ? String(text.dropLast()) : text
        guard !line.contains("\0"), !line.contains("\n") else { throw CareFailure("Git 工作树路径无法核对") }
        return line
    }

    static func layout(_ root: URL) throws -> Layout {
        guard physicalDirectory(root), CareLocality().location(root) == .local else { throw CareFailure("请选择本机 Git 工作树的根目录") }
        let dot = root.appendingPathComponent(".git")
        if physicalDirectory(dot) { return Layout(common: dot, admin: dot) }
        let pointer = try adminLine(dot)
        guard pointer.hasPrefix("gitdir: ") else { throw CareFailure("未找到 Git 工作树登记") }
        let path = String(pointer.dropFirst(8))
        guard let admin = CareFiles.canonical(URL(fileURLWithPath: path, relativeTo: root)) else { throw CareFailure("工作树登记目录不可用") }
        let collection = admin.deletingLastPathComponent()
        let common = collection.deletingLastPathComponent()
        guard collection.lastPathComponent == "worktrees", common.lastPathComponent == ".git",
              physicalDirectory(admin), physicalDirectory(common),
              try adminLine(admin.appendingPathComponent("commondir")) == "../..",
              try CareFiles.canonical(URL(fileURLWithPath: adminLine(admin.appendingPathComponent("gitdir")), relativeTo: admin))?.path == dot.path else { throw CareFailure("工作树与 Git 登记不一致") }
        return Layout(common: common, admin: admin)
    }

    private static func originalSettingsAreSupported(_ git: WorktreeAuditGit, common: URL) -> Bool {
        let path = common.appendingPathComponent("config")
        guard path.path == CareFiles.canonical(path)?.path,
              let data = try? git.output(["config", "--file", path.path, "--no-includes", "--null", "--list"]),
              let fields = try? WorktreeAuditGit.fields(data) else { return false }
        // The isolated config is intentionally empty. With non-default normalization
        // or checkout behavior, a clean result from it would be ambiguous.
        return !fields.contains { field in
            let pair = field.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = pair[0].lowercased()
            let value = pair.count == 2 ? pair[1].lowercased() : ""
            if ["filter.", "include.", "includeif.", "extensions.", "submodule."].contains(where: key.hasPrefix) { return true }
            if ["core.excludesfile", "core.attributesfile", "core.worktree", "core.sparsecheckout", "core.ignorestat",
                "core.symlinks", "core.eol", "core.autocrlf", "core.splitindex"].contains(key) { return true }
            return key == "core.filemode" && value != "true"
        }
    }

    static func inspect(project: URL) throws -> Report {
        guard project.isFileURL, project.path.hasPrefix("/") else { throw CareFailure("请选择本机 Git 项目的绝对路径") }
        guard let root = CareFiles.canonical(project) else { throw CareFailure("项目目录不存在") }
        let base = try layout(root)
        guard physicalDirectory(base.common.appendingPathComponent("objects")) else { throw CareFailure("Git 对象目录不可用") }
        let git = WorktreeAuditGit(deadline: ProcessInfo.processInfo.systemUptime + 16)
        let db = ["--git-dir=" + base.common.path]
        let raw = try git.output(db + ["worktree", "list", "--porcelain", "-z"])
        let fields = try WorktreeAuditGit.fields(raw)
        var trees: [Tree] = []
        var footprintBudget = AgentArtifactFiles.Budget(entries: 30_000, perRoot: 6_000, deadline: git.deadline)
        var partial = false
        for field in fields {
            if field.hasPrefix("worktree ") {
                if trees.count == 32 { partial = true; break }
                let path = String(field.dropFirst(9))
                trees.append(Tree(path: path, primary: trees.isEmpty, selected: path == root.path))
            } else if let i = trees.indices.last {
                if field.hasPrefix("HEAD ") { trees[i].head = String(field.dropFirst(5)) }
                else if field.hasPrefix("branch refs/heads/") { trees[i].branch = String(field.dropFirst(18)) }
                else if field == "detached" { trees[i].detached = true }
                else if field == "locked" || field.hasPrefix("locked ") { trees[i].locked = true }
                else if field == "prunable" || field.hasPrefix("prunable ") { trees[i].prunable = true }
            }
        }
        guard !trees.isEmpty else { throw CareFailure("没有可核对的 Git 工作树") }
        let cwds = git.workingDirectories()
        let settingsOK = originalSettingsAreSupported(git, common: base.common)
        for i in trees.indices {
            var tree = trees[i]
            defer { trees[i] = tree }
            if tree.primary { tree.protections.append("主工作树") }
            if tree.selected { tree.protections.append("当前选择的工作树") }
            if tree.locked { tree.protections.append("Git 工作树已锁定") }
            if tree.detached { tree.protections.append("HEAD 已分离") }
            if tree.prunable { tree.protections.append("登记失效或目录缺失") }
            guard tree.path.hasPrefix("/"), let head = tree.head, head.count == 40,
                  head.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                tree.protections.append("提交或路径无法确认"); partial = true; continue
            }
            let checkout = URL(fileURLWithPath: tree.path, isDirectory: true)
            guard let real = try? layout(checkout), real.common.path == base.common.path,
                  (tree.primary ? real.admin.path == real.common.path : real.admin.path != real.common.path) else {
                tree.protections.append("目录与工作树登记无法相互核对"); partial = true; continue
            }
            tree.visibleWorkingDirectoryInUse = cwds.map { paths in
                paths.contains { $0 == tree.path || $0.hasPrefix(tree.path + "/") }
            }
            switch tree.visibleWorkingDirectoryInUse {
            case true?: tree.protections.append("有进程在此目录内工作")
            case nil: tree.protections.append("无法检查当前用户的进程工作目录")
            default: break
            }
            if ["index.lock", "HEAD.lock", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply",
                "rebase-merge", "sequencer", "BISECT_START"].contains(where: { CareStamp.read(real.admin.appendingPathComponent($0)) != nil }) {
                tree.protections.append("Git 操作正在进行")
            }
            var remote = "origin"
            if let branch = tree.branch, let line = try? git.line(db + ["for-each-ref",
                "--format=%(upstream)%09%(upstream:remotename)%09%(refname)", "refs/heads/" + branch]) {
                let parts = line.components(separatedBy: "\t")
                if parts.count == 3, parts[2] == "refs/heads/" + branch, parts[0].hasPrefix("refs/remotes/"),
                   !parts[1].isEmpty && parts[1] != "." {
                    tree.upstream = parts[0]
                    remote = parts[1]
                    if let count = try? git.line(db + ["rev-list", "--count", parts[0] + ".." + head, "--"]) {
                        tree.aheadOfUpstream = Int(count)
                    }
                }
            }
            if let baseRef = try? git.line(db + ["symbolic-ref", "--quiet", "refs/remotes/" + remote + "/HEAD"]),
               baseRef.hasPrefix("refs/remotes/" + remote + "/") {
                tree.defaultRemoteRef = baseRef
                if let (code, _) = try? git.git(db + ["merge-base", "--is-ancestor", head, baseRef]), code == 0 || code == 1 {
                    tree.mergedIntoDefault = code == 0
                }
            }
            if let ahead = tree.aheadOfUpstream {
                if ahead > 0 { tree.protections.append("有 \(ahead) 个提交领先本地上游引用") }
            } else { tree.protections.append("无法确认上游提交") }
            if tree.mergedIntoDefault != true {
                tree.protections.append(tree.mergedIntoDefault == false ? "提交未包含在本地记录的远端默认分支" : "无法确认远端默认分支的本地记录")
            }
            guard settingsOK else { tree.protections.append("工作树使用自定义 Git 配置，文件状态待核对"); partial = true; continue }
            do {
                let (status, ignored, tracked) = try git.checkoutStatus(root: checkout, admin: real.admin, common: real.common, head: head)
                tree.status = status
                let usage = ignoredDirectoryUsage(root: checkout, ignored: ignored, budget: &footprintBudget)
                tree.ignoredDirectories = usage.rows
                if usage.partial { partial = true }
                if status.hasWork { tree.protections.append("有暂存、修改或未跟踪项目") }
                if tree.protections.isEmpty {
                    tree.caches = try bytecode(in: checkout, ignored: ignored, tracked: tracked, deadline: git.deadline)
                }
            } catch { tree.protections.append(error.localizedDescription); partial = true }
        }
        return Report(project: root.path, trees: trees, partial: partial)
    }
}
