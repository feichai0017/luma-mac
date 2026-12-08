import CoreFoundation
import CryptoKit
import Darwin
import Foundation

extension WorktreeAudit {
    enum Removal: Equatable { case checkout, dependencies(String) }
    struct Evidence: Equatable {
        let id: AgentCleanupIdentity
        let digest: Data
        let bytes: Int64
        let files: Int
    }
    struct Proposal {
        let project: URL
        let checkout: URL
        let target: URL
        let common: URL
        let admin: URL
        let branch: String
        let head: String
        let removal: Removal
        let content: Evidence
        let registration: Evidence
    }

    /// Hash metadata and names without following symbolic links. Git owns the
    /// tracked-content comparison. The original files, links and metadata go to Trash intact.
    static func evidence(_ url: URL, allowedFiles: Set<String>? = nil) throws -> Evidence {
        guard url.path == CareFiles.canonical(url)?.path, CareLocality().location(url) == .local else {
            throw CareFailure("请选择本机物理目录")
        }
        let root = AgentArtifactFiles.openDir(url)
        guard root >= 0 else { throw CareFailure("无法访问目标目录") }
        defer { close(root) }
        var first = stat()
        guard fstat(root, &first) == 0, first.st_uid == getuid() else { throw CareFailure("目录不属于当前用户") }
        var allowedDirs = Set<String>()
        for path in allowedFiles ?? [] {
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, allowedDirs.insert(parent).inserted { parent = (parent as NSString).deletingLastPathComponent }
        }
        var marks = [String](), bytes: Int64 = 0, files = 0
        var inodes = Set<ino_t>()
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        func record(_ node: stat, _ path: String) {
            marks.append("\(path.utf8.count):\(path)|\(node.st_dev):\(node.st_ino):\(node.st_mode):\(node.st_nlink):\(node.st_size):\(node.st_ctimespec.tv_sec):\(node.st_ctimespec.tv_nsec)")
        }
        func walk(_ fd: Int32, _ prefix: String, depth: Int) throws {
            let copy = dup(fd)
            guard copy >= 0 else { throw CareFailure("目录无法读取") }
            guard let dir = fdopendir(copy) else { close(copy); throw CareFailure("目录无法读取") }
            defer { closedir(dir) }
            while true {
                errno = 0
                guard let entry = readdir(dir) else { if errno != 0 { throw CareFailure("目录读取不完整") }; break }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                guard let name else { throw CareFailure("存在无法核对的文件名") }
                if name == "." || name == ".." { continue }
                guard marks.count < 100_000, depth < 96, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw CareFailure("目录超过本次完整核对的范围")
                }
                let path = prefix.isEmpty ? name : prefix + "/" + name
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == first.st_dev,
                      st.st_uid == getuid(), st.st_flags & UInt32(SF_DATALESS) == 0 else {
                    throw CareFailure("目录含跨卷、未下载或归属不明的文件")
                }
                record(st, path)
                switch st.st_mode & S_IFMT {
                case S_IFDIR:
                    if allowedFiles != nil && !allowedDirs.contains(path) { throw CareFailure("有未纳入 Git 的目录，保留工作树") }
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw CareFailure("子目录无法读取") }
                    defer { close(child) }
                    var opened = stat()
                    guard fstat(child, &opened) == 0, CareStamp(opened) == CareStamp(st) else { throw CareFailure("文件在检查时发生变化") }
                    try walk(child, path, depth: depth + 1)
                case S_IFREG, S_IFLNK:
                    if let allowedFiles, !allowedFiles.contains(path) { throw CareFailure("有未纳入 Git 的文件，保留工作树") }
                    files += 1
                    if inodes.insert(st.st_ino).inserted { bytes += Int64(st.st_blocks) * 512 }
                default: throw CareFailure("目录含套接字或其他特殊文件")
                }
            }
        }
        record(first, "")
        try walk(root, "", depth: 0)
        guard CareStamp.read(url) == CareStamp(first) else { throw CareFailure("目录在检查时发生变化") }
        let digest = SHA256.hash(data: Data(marks.sorted().joined(separator: "\0").utf8))
        return Evidence(id: .init(first), digest: Data(digest), bytes: bytes, files: files)
    }

    private static func unused(_ paths: [URL], journalParent: URL? = nil) throws {
        let git = WorktreeAuditGit(deadline: ProcessInfo.processInfo.systemUptime + 6)
        let (code, raw) = try git.run("/usr/sbin/lsof", ["-nP", "-a", "-u", String(getuid()), "-F", "pfn0"], limit: 16_777_216)
        guard code == 0 else { throw CareFailure("无法检查当前用户打开的文件") }
        var any = false
        var pid: pid_t?, descriptor: String?
        for token in raw.split(separator: 0) {
            let field = token.drop(while: { $0 == 10 })
            if field.first == 112 {
                pid = pid_t(String(decoding: field.dropFirst(), as: UTF8.self))
                descriptor = nil
                continue
            }
            if field.first == 102 { descriptor = String(decoding: field.dropFirst(), as: UTF8.self); continue }
            guard field.starts(with: [110, 47]) else { continue }
            guard let path = String(data: field.dropFirst(), encoding: .utf8) else { throw CareFailure("无法完整核对打开的路径") }
            any = true
            // AgentCleanupJournal pins the original parent while it writes the receipt.
            if pid == getpid(), let descriptor, Int(descriptor) != nil, path == journalParent?.path { continue }
            if paths.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") }) {
                throw CareFailure("有当前用户的进程正在使用此目录或其中的文件")
            }
        }
        guard any else { throw CareFailure("无法确认当前用户的进程占用") }
    }

    static func preview(project: URL, tree: Tree, removal: Removal, journalParent: URL? = nil) throws -> Proposal {
        let report = try inspect(project: project)
        guard let live = report.trees.first(where: { $0.path == tree.path }), live.protections.isEmpty,
              live.head == tree.head, live.branch == tree.branch, let head = live.head, let branch = live.branch,
              let status = live.status, !status.hasWork else { throw CareFailure("工作树有变更、未合并或正在使用，请重新检查") }
        let root = URL(fileURLWithPath: live.path, isDirectory: true)
        let layout = try self.layout(root)
        let git = WorktreeAuditGit(deadline: ProcessInfo.processInfo.systemUptime + 7)
        let (check, ignored, tracked) = try git.checkoutStatus(root: root, admin: layout.admin, common: layout.common, head: head)
        guard !check.hasWork else { throw CareFailure("工作区或暂存区有修改") }
        let target: URL
        let allowed: Set<String>?
        switch removal {
        case .checkout:
            guard live.canRetire, ignored.isEmpty else { throw CareFailure("请先单独核对 Git 忽略的文件，再回收整棵工作树") }
            target = root
            allowed = tracked.union([".git"])
        case .dependencies(let relative):
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.last == "node_modules", !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." || $0 == ".git" }),
                  ignored.contains(relative + "/"), !tracked.contains(where: {
                      let path = $0.folding(options: .caseInsensitive, locale: nil)
                      let candidate = relative.folding(options: .caseInsensitive, locale: nil)
                      return path == candidate || path.hasPrefix(candidate + "/")
                  }) else { throw CareFailure("只可复核 Git 已忽略且未跟踪的 node_modules") }
            target = root.appendingPathComponent(relative, isDirectory: true)
            allowed = nil
        }
        try unused([root, layout.admin], journalParent: journalParent)
        return Proposal(project: project, checkout: root, target: target, common: layout.common, admin: layout.admin,
                        branch: branch, head: head, removal: removal, content: try evidence(target, allowedFiles: allowed),
                        registration: try evidence(layout.admin))
    }

    static func recheck(_ old: Proposal, journalParent: URL? = nil) throws {
        let tree = Tree(path: old.checkout.path, branch: old.branch, head: old.head)
        let current = try preview(project: old.project, tree: tree, removal: old.removal, journalParent: journalParent)
        guard current.target.path == old.target.path, current.common.path == old.common.path, current.admin.path == old.admin.path,
              current.content == old.content, current.registration == old.registration else {
            throw CareFailure("文件或 Git 登记在预览后发生变化，请重新检查")
        }
    }

    static func moveDirectory(_ url: URL, label: String, expected: Evidence, journal: AgentCleanupJournal,
                              beforeMove: () throws -> Void) throws -> String {
        guard let ref = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue(),
              (CFURLGetString(ref) as String).hasPrefix("file:///.file/id=") else { throw CareFailure("无法确认目录身份") }
        return try AgentArtifactScanner.recordMove(ref as NSURL, at: url, label: label, bytes: expected.bytes, journal: journal) {
            try beforeMove()
            guard try evidence(url) == expected,
                  let raw = CFURLCreateFilePathURL(nil, ref, nil)?.takeRetainedValue(),
                  CareFiles.canonical(raw as URL)?.path == url.path else { throw CareFailure("目录身份或内容已变化") }
        }
    }

    static func recycleDependencies(_ proposal: Proposal, journal: AgentCleanupJournal = .standard) throws -> String {
        guard case .dependencies = proposal.removal else { throw CareFailure("无效的依赖目录") }
        return try moveDirectory(proposal.target, label: "工作树 · node_modules", expected: proposal.content, journal: journal) {
            try recheck(proposal, journalParent: proposal.target.deletingLastPathComponent())
        }
    }

    static func checkAfterDeregistering(_ p: Proposal) throws {
        try unused([p.checkout])
        guard CareStamp.read(p.admin) == nil, try evidence(p.checkout) == p.content else {
            throw CareFailure("工作树在操作期间发生变化，已保留原文件")
        }
    }
}

/// A linked checkout and its registration form one recoverable unit. Keep their original
/// filesystem objects in Trash and store intent before the first move. A crash at either
/// move can be reconciled using the existing identity-based journals. Branch refs are never edited.
struct WorktreeRetirements {
    static let standard = Self(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Luma/RetiredWorktrees", isDirectory: true))
    let directory: URL

    struct Ticket: Identifiable, Codable {
        let id: UUID
        let common: URL
        let repository: AgentCleanupIdentity
        let checkout: URL
        let treeIdentity: AgentCleanupIdentity
        let admin: URL
        let adminIdentity: AgentCleanupIdentity
        let head: String
        let branch: String
        let date: Date
        var restored = false
    }

    private func identity(_ url: URL) -> AgentCleanupIdentity? {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { return nil }
        return AgentCleanupIdentity(s)
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("operation.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CareFailure("回收记录暂不可用") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CareFailure("回收记录暂不可用") }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func journal(_ id: UUID) -> AgentCleanupJournal {
        AgentCleanupJournal(directory: directory.appendingPathComponent(id.uuidString, isDirectory: true))
    }
    private func record(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    private func save(_ t: Ticket) throws { try JSONEncoder().encode(t).write(to: record(t.id), options: [.atomic]) }

    func pending(project: URL) throws -> [Ticket] {
        let layout = try WorktreeAudit.layout(project)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try locked {
            var rows = [Ticket]()
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
                let t = try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: url))
                if t.id == id && !t.restored && t.common.path == layout.common.path && t.repository == identity(layout.common) {
                    rows.append(t)
                }
            }
            return rows.sorted { $0.date > $1.date }
        }
    }

    @discardableResult func retire(_ p: WorktreeAudit.Proposal) throws -> Ticket {
        guard p.removal == .checkout else { throw CareFailure("需要完整工作树预览") }
        return try locked {
            try WorktreeAudit.recheck(p)
            guard let root = identity(p.common) else { throw CareFailure("仓库身份已变化") }
            var t = Ticket(id: UUID(), common: p.common, repository: root, checkout: p.checkout, treeIdentity: p.content.id,
                           admin: p.admin, adminIdentity: p.registration.id, head: p.head, branch: p.branch, date: Date())
            try save(t)
            let pair = journal(t.id)
            do {
                // Move only the linked tree's private registration, never the common refs or objects.
                _ = try WorktreeAudit.moveDirectory(p.admin, label: "工作树登记", expected: p.registration, journal: pair) {
                    try WorktreeAudit.recheck(p)
                }
                _ = try WorktreeAudit.moveDirectory(p.checkout, label: "Git 工作树", expected: p.content, journal: pair) {
                    try WorktreeAudit.checkAfterDeregistering(p)
                }
            } catch {
                let failure = error
                do { try restoreLocked(&t) }
                catch { throw CareFailure("回收中断。请在「待放回的工作树」核对并恢复原目录。") }
                throw failure
            }
            return t
        }
    }

    func restore(_ selection: Ticket, project: URL) throws {
        try locked {
            var t = try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: record(selection.id)))
            let current = try WorktreeAudit.layout(project)
            guard selection.id == t.id, current.common.path == t.common.path, identity(current.common) == t.repository else {
                throw CareFailure("回收记录与当前仓库不一致")
            }
            try restoreLocked(&t)
        }
    }

    private func restoreLocked(_ t: inout Ticket) throws {
        guard identity(t.common) == t.repository, t.admin.deletingLastPathComponent().path == t.common.appendingPathComponent("worktrees").path
            else { throw CareFailure("仓库登记位置已变化") }
        if t.restored { return }
        let pair = journal(t.id)
        let rows = try pair.entries()
        // A failed preflight leaves both original objects in place. Restoration after a crash
        // may likewise have finished both renames before the receipt's final write.
        if identity(t.checkout) == t.treeIdentity && identity(t.admin) == t.adminIdentity {
            t.restored = true; try save(t); return
        }
        guard identity(t.admin) == nil, identity(t.checkout) == nil || identity(t.checkout) == t.treeIdentity else {
            throw CareFailure("原位置已有其他目录或登记，请先在 Finder 核对")
        }
        let git = WorktreeAuditGit(deadline: ProcessInfo.processInfo.systemUptime + 7)
        let db = ["--git-dir=" + t.common.path]
        let branchRef = "refs/heads/" + t.branch
        func checkBranchAvailable() throws {
            let branches = try WorktreeAuditGit.fields(git.output(db + ["worktree","list","--porcelain","-z"]))
            guard try git.line(db + ["rev-parse","--verify",branchRef]) == t.head,
                  !branches.contains("branch " + branchRef), !branches.contains("worktree " + t.checkout.path) else {
                throw CareFailure("分支已变化或已由其他工作树签出。请先释放该分支并核对原提交 " + String(t.head.prefix(10)))
            }
        }
        try checkBranchAvailable()
        func putBack(_ url: URL, _ object: AgentCleanupIdentity, parentFD: Int32? = nil) throws {
            if identity(url) == object { return }
            guard identity(url) == nil, let row = rows.first(where: { $0.original.path == url.path && $0.item == object }) else {
                throw CareFailure("未找到可核实的原始目录回执")
            }
            try pair.restore(id: row.id, verifiedManagedParent: parentFD)
        }
        // Git removes its empty worktrees directory after the last registration is removed.
        // Recreate only this literal child of the original, pinned common repository.
        let repoFD = AgentArtifactFiles.openDir(t.common)
        guard repoFD >= 0 else { throw CareFailure("Git 仓库不可用") }
        defer { close(repoFD) }
        var repository = stat()
        guard fstat(repoFD, &repository) == 0, AgentCleanupIdentity(repository) == t.repository,
              mkdirat(repoFD, "worktrees", 0o755) == 0 || errno == EEXIST else { throw CareFailure("无法核对 Git 登记父目录") }
        let parentFD = openat(repoFD, "worktrees", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard parentFD >= 0 else { throw CareFailure("Git 登记父目录已被替换") }
        defer { close(parentFD) }
        var parent = stat()
        guard fstat(parentFD, &parent) == 0, parent.st_uid == getuid(), parent.st_dev == repository.st_dev else {
            throw CareFailure("Git 登记父目录的所有者或卷已变化")
        }
        // Only re-register the branch once the original checkout is in place.
        try putBack(t.checkout, t.treeIdentity)
        try checkBranchAvailable()
        try putBack(t.admin, t.adminIdentity, parentFD: parentFD)
        let restored = try WorktreeAudit.layout(t.checkout)
        guard restored.admin.path == t.admin.path && restored.common.path == t.common.path else {
            throw CareFailure("文件已放回，请核对 Git 登记")
        }
        t.restored = true
        try save(t)
    }
}
