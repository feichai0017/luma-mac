import CryptoKit
import Darwin
import Foundation

/// Anchors candidate traversal to directory descriptors. No symlink in a root or
/// beneath it is followed. Only metadata is inspected, even for transcripts.
enum AgentArtifactFiles {
    static func openDir(_ base: URL, components: [Substring] = []) -> Int32 {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        for name in base.path.split(separator: "/") + components {
            guard fd >= 0 else { return -1 }
            let next = openat(fd, String(name), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            fd = next
        }
        return fd
    }

    static func inspect(_ base: URL, _ relative: String) -> stat? {
        let parts = relative.split(separator: "/")
        guard let name = parts.last else { return nil }
        let parent = openDir(base, components: Array(parts.dropLast()))
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        var info = stat()
        guard fstatat(parent, String(name), &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return info
    }

    struct LargeFile: Encodable, Identifiable {
        let path: String
        let allocatedBytes: Int64
        var id: String { path }
    }

    struct Snapshot {
        var bytes: Int64 = 0
        var files = 0
        var seen = 0
        var complete = true
        var safe = true
        var newest: Int = 0
        var signature = ""
        var largeFiles: [LargeFile] = []
    }

    struct Budget {
        var entries = 50_000
        var perRoot = 6000
        var deadline = ProcessInfo.processInfo.systemUptime + 6
    }

    static func snapshot(base: URL, rule: AgentArtifactRule, includeLargeFiles: Bool = false, budget: inout Budget, checkOpenFiles: Bool = false) -> Snapshot? {
        let parts = rule.path.split(separator: "/")
        guard let name = parts.last else { return nil }
        let parent = openDir(base, components: Array(parts.dropLast()))
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        var root = stat()
        guard fstatat(parent, String(name), &root, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        var result = Snapshot()
        var marks: [String] = []
        var counted = Set<ino_t>()
        let maxItems = budget.perRoot
        func visit(_ directory: Int32, _ entry: String, _ relative: String, _ metadata: stat, _ level: Int, _ budget: inout Budget) {
            guard result.seen < maxItems, budget.entries > 0, level <= 40,
                  !Task.isCancelled, ProcessInfo.processInfo.systemUptime < budget.deadline else {
                result.complete = false
                return
            }
            budget.entries -= 1
            result.seen += 1
            result.newest = max(result.newest, metadata.st_mtimespec.tv_sec)
            // SF_DATALESS is the macOS file-provider placeholder flag. Visiting
            // a placeholder directory can ask the provider to materialize it.
            guard metadata.st_dev == root.st_dev, metadata.st_uid == getuid(), metadata.st_flags & 0x40000000 == 0 else {
                result.safe = false
                result.complete = false
                return
            }
            let type = metadata.st_mode & S_IFMT
            if checkOpenFiles {
                let path = base.appendingPathComponent(rule.path).path + relative
                var pid: pid_t = 0
                let count = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY),
                                              &pid, Int32(MemoryLayout<pid_t>.size))
                if count != 0 { result.safe = false }
            }
            if rule.recyclable {
                marks.append("\(relative.utf8.count):\(relative)|\(metadata.st_dev)|\(metadata.st_ino)|\(metadata.st_mode)|\(metadata.st_nlink)|\(metadata.st_size)|\(metadata.st_mtimespec.tv_sec).\(metadata.st_mtimespec.tv_nsec)|\(metadata.st_ctimespec.tv_sec).\(metadata.st_ctimespec.tv_nsec)")
            }
            if type == S_IFREG {
                if metadata.st_nlink != 1 { result.safe = false }
                if counted.insert(metadata.st_ino).inserted {
                    result.files += 1
                    let allocated = Int64(metadata.st_blocks) * 512
                    result.bytes += allocated
                    if includeLargeFiles && allocated >= 16 * 1024 * 1024 {
                        result.largeFiles.append(.init(path: rule.path + relative, allocatedBytes: allocated))
                        result.largeFiles.sort {
                            if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
                            return $0.path < $1.path
                        }
                        if result.largeFiles.count > 8 { result.largeFiles.removeLast() }
                    }
                }
                return
            }
            guard type == S_IFDIR else {
                result.safe = false
                result.complete = false
                return
            }
            let child = openat(directory, entry, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { result.complete = false; return }
            var opened = stat()
            guard fstat(child, &opened) == 0, opened.st_dev == metadata.st_dev, opened.st_ino == metadata.st_ino,
                  let stream = fdopendir(child) else { close(child); result.complete = false; return }
            defer { closedir(stream) }
            while true {
                errno = 0
                guard let item = readdir(stream) else {
                    if errno != 0 { result.complete = false }
                    break
                }
                let name = withUnsafeBytes(of: &item.pointee.d_name) { String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                guard let name else { result.complete = false; continue }
                if name == "." || name == ".." { continue }
                var node = stat()
                guard fstatat(child, name, &node, AT_SYMLINK_NOFOLLOW) == 0 else { result.complete = false; continue }
                visit(child, name, relative + "/" + name, node, level + 1, &budget)
                if result.seen >= maxItems || budget.entries <= 0 || ProcessInfo.processInfo.systemUptime >= budget.deadline || Task.isCancelled {
                    result.complete = false
                    break
                }
            }
        }
        visit(parent, String(name), "", root, 0, &budget)
        if rule.recyclable {
            result.safe = result.safe && root.st_mode & S_IFMT == S_IFDIR
            result.signature = SHA256.hash(data: Data(marks.sorted().joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return result
    }
}
