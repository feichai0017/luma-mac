import CoreFoundation
import Darwin
import Foundation

extension WorktreeAudit {
    struct Cache: Identifiable, Encodable, Sendable {
        let relative: String
        let allocatedBytes: Int64
        fileprivate let stamp: CareStamp
        var id: String { relative }
        enum CodingKeys: String, CodingKey { case relative, allocatedBytes }
    }

    private static func openLocal(_ url: URL) -> Bool? {
        var pids = [pid_t](repeating: 0, count: 8)
        let result = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, url.path,
            UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return result < 0 ? nil : result > 0
    }

    private static func inspectBytecode(_ relative: String, in root: URL, tracked: Set<String>) -> Cache? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 32,
              parts.dropLast().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0 != ".git" }),
              parts[parts.count - 2] == "__pycache__", let file = parts.last,
              let suffix = file.range(of: #"\.cpython-3[0-9]{1,2}(\.opt-[0-9]+)?\.pyc$"#, options: .regularExpression),
              suffix.lowerBound != file.startIndex else { return nil }
        let sourceName = String(file[..<suffix.lowerBound]) + ".py"
        let sourceRelative = (parts.dropLast(2).map(String.init) + [sourceName]).joined(separator: "/")
        // Require version-controlled source. The case-folding check also protects
        // a tracked cache file on case-insensitive macOS volumes.
        guard tracked.contains(sourceRelative), !tracked.contains(relative),
              !tracked.contains(relative.folding(options: [.caseInsensitive], locale: nil)) else { return nil }
        let target = root.appendingPathComponent(relative)
        let source = root.appendingPathComponent(sourceRelative)
        guard target.path == CareFiles.canonical(target)?.path, source.path == CareFiles.canonical(source)?.path,
              let sourceStamp = CareStamp.read(source), sourceStamp.isRegular, sourceStamp.isOnline,
              CareLocality().location(target) == .local, CareLocality().location(source) == .local else { return nil }
        let fd = open(target.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var node = stat()
        // Close the read descriptor before asking the kernel about open files.
        guard fstat(fd, &node) == 0, node.st_mode & S_IFMT == S_IFREG, node.st_flags & UInt32(SF_DATALESS) == 0,
              node.st_nlink == 1, node.st_uid == getuid(), node.st_mode & 0o022 == 0, node.st_size > 17 else {
            close(fd); return nil
        }
        var header = [UInt8](repeating: 0, count: 17)
        let count = pread(fd, &header, header.count, 0)
        close(fd)
        let magic = Int(header[0]) | Int(header[1]) << 8
        guard count == header.count, (3000..<4000).contains(magic), header[2] == 13, header[3] == 10,
              [0, 1, 3].contains(header[4]), header[5...7].allSatisfy({ $0 == 0 }), header[16] & 127 == 99,
              openLocal(target) == false else { return nil }
        let stamp = CareStamp(node)
        guard stamp == CareStamp.read(target) else { return nil }
        return Cache(relative: relative, allocatedBytes: stamp.allocated, stamp: stamp)
    }

    static func bytecode(in root: URL, ignored: [String], tracked: Set<String>, deadline: TimeInterval) throws -> [Cache] {
        let folded = Set(tracked.map { $0.folding(options: [.caseInsensitive], locale: nil) })
        let protected = tracked.union(folded)
        var seen = Set<String>()
        var result: [Cache] = []
        var visited = 0
        func check(_ path: String) throws {
            guard visited < 2048, result.count < 128, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else {
                throw CareFailure("字节码检查达到范围上限")
            }
            visited += 1
            if seen.insert(path).inserted, let item = inspectBytecode(path, in: root, tracked: protected) { result.append(item) }
        }
        for path in ignored {
            if path.hasSuffix(".pyc") { try check(path); continue }
            guard path == "__pycache__/" || path.hasSuffix("/__pycache__/") else { continue }
            let parts = path.split(separator: "/")
            guard !parts.contains(".."), !parts.contains("."), !parts.contains(".git"), !path.hasPrefix("/") else { continue }
            let directory = root.appendingPathComponent(String(path.dropLast()))
            guard directory.path == CareFiles.canonical(directory)?.path,
                  CareLocality().location(directory) == .local, let stamp = CareStamp.read(directory), stamp.isDirectory, stamp.isOnline else { continue }
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw CareFailure("字节码目录无法核对") }
            guard let stream = fdopendir(fd) else { close(fd); throw CareFailure("字节码目录无法读取") }
            defer { closedir(stream) }
            while true {
                errno = 0
                guard let raw = readdir(stream) else {
                    if errno != 0 { throw CareFailure("字节码目录读取不完整") }
                    break
                }
                let name = withUnsafeBytes(of: &raw.pointee.d_name) { String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                guard let name else { throw CareFailure("字节码目录包含无法识别的路径") }
                try check(path + name)
            }
        }
        return result.sorted { $0.relative < $1.relative }
    }

    /// Moves just one reviewed and freshly re-identified cache, never the tree or its refs.
    /// The normal path uses the shared cleanup journal and supports restoring in the app.
    static func recycle(project: URL, tree: Tree, cache: Cache,
                        mover: ((NSURL, URL) throws -> String)? = nil) throws -> String {
        let fresh = try inspect(project: project)
        guard let currentTree = fresh.trees.first(where: { $0.path == tree.path && $0.head == tree.head }),
              let current = currentTree.caches.first(where: { $0.id == cache.id && $0.stamp == cache.stamp }) else {
            throw CareFailure("工作树、缓存或进程状态已变化，请重新检查")
        }
        let url = URL(fileURLWithPath: tree.path).appendingPathComponent(current.relative)
        guard let ref = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue(),
              (CFURLGetString(ref) as String).hasPrefix("file:///.file/id=") else { throw CareFailure("无法确认缓存身份") }
        var coordinatorError: NSError?
        var moved: Result<String, Error> = .failure(CareFailure("文件未移动"))
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMoving, error: &coordinatorError) { _ in
            moved = Result {
                guard url.path == CareFiles.canonical(url)?.path, openLocal(url) == false,
                      let actual = CFURLCreateFilePathURL(nil, ref, nil)?.takeRetainedValue(),
                      (actual as URL).standardizedFileURL.path == url.standardizedFileURL.path else { throw CareFailure("缓存正在使用或已移动") }
                let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW | O_EXLOCK)
                guard fd >= 0 else { throw CareFailure("无法锁定缓存") }
                defer { close(fd) }
                var node = stat()
                guard fstat(fd, &node) == 0, CareStamp(node) == current.stamp else { throw CareFailure("缓存身份已变化") }
                if let mover { return try mover(ref as NSURL, url) }
                return try AgentArtifactScanner.recordMove(ref as NSURL, at: url, label: "工作树 · Python 字节码",
                                                          bytes: current.allocatedBytes, journal: .standard)
            }
        }
        if let coordinatorError { throw coordinatorError }
        return try moved.get()
    }
}
