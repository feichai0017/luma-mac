import CoreFoundation
import Darwin
import Foundation

struct ProjectBuildItem: Identifiable {
    let relative: String
    let stamp: CareStamp
    let allocated: Int64
    let kind: String
    let status: String?
    var id: String { relative }
}

struct ProjectBuildReport {
    let root: URL
    let identity: CareStamp
    let items: [ProjectBuildItem]
    let partial: Bool
}

struct ProjectBuildReview {
    var minimum: Int64 = 64 * 1024 * 1024
    var maxEntries = 20_000
    var maxSeconds: TimeInterval = 5
    var locality = CareLocality()
    var rootAllowed: (URL) -> Bool = CareFiles.allowedRoot
    var inUse: (URL) -> Bool? = Self.openReferences

    private static let outputs: Set<String> = ["build", "dist", "out", "artifacts", "target", "output"]
    private static let containers: Set<String> = ["packages", "crates", "apps", "modules"]
    private static let protected: Set<String> = ["logs","log","reports","report","models","model","weights","checkpoints","checkpoint",
        "src","source","sources","scripts","script","docs","documents","backup","backups","dataset","datasets","fixtures","photos","results"]
    private static let excludedExtensions: Set<String> = ["app","bundle","framework","xcarchive","dsym","photoslibrary","sparsebundle","git","backupbundle"]
    private static let formats = ["tar.bz2","tar.gz","tar.xz","tar.zst","tbz2","tgz","txz","tar","iso","zip","7z"]
    private static func componentsAllowed(_ parts: [Substring]) -> Bool {
        guard !parts.isEmpty, parts.count <= 12 else { return false }
        return parts.allSatisfy { part in
            let name = part.lowercased()
            let words = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            return !part.isEmpty && !part.hasPrefix(".") && !name.contains("\0") && !protected.contains(name)
                && protected.isDisjoint(with: words)
                && !excludedExtensions.contains(String(name.split(separator: ".").last ?? ""))
                && !["node_modules", "vendor", "third_party"].contains(name)
        }
    }

    private static func rule(_ relative: String) -> String? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, componentsAllowed(parts), let first = parts.first?.lowercased() else { return nil }
        if outputs.contains(first) { return first }
        if parts.count >= 4 && containers.contains(first) && outputs.contains(parts[2].lowercased()) { return String(parts[0...2].joined(separator: "/")) }
        return nil
    }

    private static func format(_ name: String) -> String? {
        let lower = name.lowercased()
        return formats.first { lower.hasSuffix("." + $0) }
    }

    static func openReferences(_ url: URL) -> Bool? {
        var ids = [pid_t](repeating: 0, count: 16)
        let bytes = Int32(ids.count * MemoryLayout<pid_t>.size)
        let used = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, url.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &ids, bytes)
        guard used >= 0 else { return nil }
        return used > 0
    }

    private static func magic(_ fd: Int32, format: String) -> Bool {
        let offset: off_t
        let signatures: [[UInt8]]
        switch format {
        case "iso": offset = 32769; signatures = [Array("CD001".utf8)]
        case "tar": offset = 257; signatures = [Array("ustar".utf8)]
        case "tgz","tar.gz": offset = 0; signatures = [[0x1f, 0x8b, 0x08]]
        case "tar.bz2","tbz2": offset = 0; signatures = [Array("BZh".utf8)]
        case "tar.xz","txz": offset = 0; signatures = [[0xfd,0x37,0x7a,0x58,0x5a,0]]
        case "tar.zst": offset = 0; signatures = [[0x28,0xb5,0x2f,0xfd]]
        case "7z": offset = 0; signatures = [[0x37,0x7a,0xbc,0xaf,0x27,0x1c]]
        case "zip": offset = 0; signatures = [[0x50,0x4b,3,4], [0x50,0x4b,5,6], [0x50,0x4b,7,8]]
        default: return false
        }
        var header = [UInt8](repeating: 0, count: signatures.map(\.count).max()!)
        let read = pread(fd, &header, header.count, offset)
        return signatures.contains { read >= $0.count && header.starts(with: $0) }
    }

    /// Pin each parent without following links or crossing into another volume.
    private func openParent(_ relative: String, root: URL, identity: CareStamp) -> Int32? {
        var fd = AgentArtifactFiles.openDir(root)
        var info = stat()
        guard fd >= 0 else { return nil }
        guard fstat(fd, &info) == 0 && identity.sameObject(as: CareStamp(info)) else { close(fd); return nil }
        for part in relative.split(separator: "/").dropLast() {
            let child = openat(fd, String(part), O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard child >= 0 else { return nil }
            fd = child
            guard fstat(fd, &info) == 0, info.st_dev == identity.device, info.st_flags & UInt32(SF_DATALESS) == 0 else {
                close(fd); return nil
            }
        }
        return fd
    }

    private func inspect(_ relative: String, root: URL, identity: CareStamp) -> ProjectBuildItem? {
        guard Self.rule(relative) != nil, let name = relative.split(separator: "/").last.map(String.init),
              let format = Self.format(name), let parent = openParent(relative, root: root, identity: identity) else { return nil }
        defer { close(parent) }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == identity.device,
              info.st_mode & S_IFMT == S_IFREG, info.st_size >= minimum else { return nil }
        let stamp = CareStamp(info)
        let url = root.appendingPathComponent(relative)
        var status: String?
        if !stamp.isOnline || locality.location(url) != .local { status = "云端或本地状态不明" }
        else if info.st_uid != getuid() || info.st_nlink != 1 || info.st_mode & 0o022 != 0 { status = "共享、链接或所有者待核对" }
        else if Date().timeIntervalSince1970 - Double(stamp.mtime) < 86_400 { status = "最近 24 小时有写入" }
        else {
            let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            var actual = stat()
            if fd < 0 { status = "无法读取文件头" }
            else {
                if fstat(fd, &actual) != 0 || CareStamp(actual) != stamp || !Self.magic(fd, format: format) { status = "文件头或身份待核对" }
                close(fd)
            }
            if status == nil {
                switch inUse(url) {
                case .some(false): break
                case .some(true): status = "文件正在使用"
                case nil: status = "无法核对活动引用"
                }
            }
        }
        return .init(relative: relative, stamp: stamp, allocated: Int64(info.st_blocks) * 512, kind: format.uppercased(), status: status)
    }

    func scan(_ directory: URL) throws -> ProjectBuildReport {
        guard let canonical = CareFiles.canonical(directory), canonical.standardizedFileURL == directory.standardizedFileURL,
              rootAllowed(canonical), let identity = CareStamp.read(canonical), identity.isDirectory, identity.isOnline,
              locality.location(canonical) == .local else { throw CareFailure("请选择可核对的本地项目文件夹。") }
        var filesystem = statfs()
        let fd = AgentArtifactFiles.openDir(canonical)
        guard fd >= 0 else { throw CareFailure("无法打开所选文件夹。") }
        defer { close(fd) }
        guard fstatfs(fd, &filesystem) == 0, filesystem.f_flags & UInt32(MNT_LOCAL) != 0 else { throw CareFailure("请选择本机磁盘上的项目。") }
        var entries = 0
        var partial = false
        var found: [ProjectBuildItem] = []
        let end = ProcessInfo.processInfo.systemUptime + maxSeconds
        func hasBudget() -> Bool {
            entries < maxEntries && found.count < 180 && ProcessInfo.processInfo.systemUptime < end && !Task.isCancelled
        }
        // Walk into only known output roots or a single monorepo package level.
        func walk(_ current: Int32, prefix: [String], output: Bool) {
            let copy = dup(current)
            guard copy >= 0 else { partial = true; return }
            guard let stream = fdopendir(copy) else { close(copy); partial = true; return }
            defer { closedir(stream) }
            while hasBudget() {
                errno = 0
                guard let raw = readdir(stream) else { if errno != 0 { partial = true }; return }
                let name = withUnsafeBytes(of: &raw.pointee.d_name) { String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                guard let name else { partial = true; continue }
                if name == "." || name == ".." { continue }
                entries += 1
                guard !name.hasPrefix("."), Self.componentsAllowed([name[...]]) else { continue }
                var node = stat()
                guard fstatat(current, name, &node, AT_SYMLINK_NOFOLLOW) == 0 else { partial = true; continue }
                guard node.st_dev == identity.device, node.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
                let path = prefix + [name]
                let relative = path.joined(separator: "/")
                if node.st_mode & S_IFMT == S_IFDIR {
                    let known = (prefix.isEmpty || prefix.count == 2) && Self.outputs.contains(name.lowercased())
                    let container = prefix.isEmpty && Self.containers.contains(name.lowercased())
                    let package = prefix.count == 1 && Self.containers.contains(prefix[0].lowercased())
                    guard output || known || container || package else { continue }
                    guard path.count < 12 else { partial = true; continue }
                    let child = openat(current, name, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                    guard child >= 0 else { partial = true; continue }
                    var check = stat()
                    if fstat(child, &check) == 0, check.st_dev == node.st_dev, check.st_ino == node.st_ino {
                        walk(child, prefix: path, output: output || known)
                    } else { partial = true }
                    close(child)
                } else if output, node.st_size >= minimum, let item = inspect(relative, root: canonical, identity: identity) { found.append(item) }
            }
            partial = true
        }
        walk(fd, prefix: [], output: false)
        return .init(root: canonical, identity: identity, items: found.sorted {
            $0.allocated == $1.allocated ? $0.relative < $1.relative : $0.allocated > $1.allocated
        }, partial: partial)
    }

    func recycle(_ report: ProjectBuildReport, ids: Set<String>, journal: AgentCleanupJournal = .standard,
                 sink: ((NSURL) throws -> Void)? = nil) -> [AgentArtifactReceipt] {
        report.items.filter { ids.contains($0.id) }.map { row in
            func receipt(_ text: String, _ moved: Bool = false) -> AgentArtifactReceipt { .init(id: row.id, message: text, moved: moved) }
            let target = report.root.appendingPathComponent(row.relative)
            guard row.status == nil, rootAllowed(report.root), locality.location(report.root) == .local,
                  let cfRef = CFURLCreateFileReferenceURL(nil, target as CFURL, nil)?.takeRetainedValue(),
                  (CFURLGetString(cfRef) as String).hasPrefix("file:///.file/id=") else { return receipt("无法确认安全状态") }
            func matches() -> Bool {
                guard let current = inspect(row.relative, root: report.root, identity: report.identity), current.stamp == row.stamp,
                      current.status == nil, let actual = CFURLCreateFilePathURL(nil, cfRef, nil)?.takeRetainedValue() else { return false }
                return (actual as URL).standardizedFileURL.path == target.standardizedFileURL.path
            }
            guard matches() else { return receipt("文件、位置或使用状态已变化") }
            var failure: NSError?
            var result = receipt("系统未允许移动")
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forMoving, error: &failure) { _ in
                guard matches(), let parent = openParent(row.relative, root: report.root, identity: report.identity) else {
                    result = receipt("复核时发现变化"); return
                }
                defer { close(parent) }
                let fd = openat(parent, target.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_EXLOCK)
                guard fd >= 0 else { result = receipt("文件被占用或锁定"); return }
                defer { close(fd) }
                var st = stat()
                guard fstat(fd, &st) == 0, CareStamp(st) == row.stamp, st.st_nlink == 1 else {
                    result = receipt("文件身份已变化"); return
                }
                do {
                    if let sink {
                        try sink(cfRef as NSURL)
                        result = receipt("已移入废纸篓", true)
                    } else {
                        let message = try AgentArtifactScanner.recordMove(cfRef as NSURL, at: target, label: "项目归档 · " + report.root.lastPathComponent,
                                                                          bytes: row.allocated, journal: journal)
                        result = receipt(message, true)
                    }
                } catch { result = receipt(error.localizedDescription) }
            }
            return failure.map { receipt($0.localizedDescription) } ?? result
        }
    }
}
