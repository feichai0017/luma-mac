import Darwin
import Foundation

/// Only built-in, read-only Git plumbing runs against repository configuration.
/// Working-file comparisons run in a separate Git directory with an empty configuration.
struct WorktreeAuditGit {
    let deadline: TimeInterval
    private let clock = ProcessInfo.processInfo

    func run(_ executable: String, _ args: [String], environment: [String: String] = [:],
             cwd: URL? = nil, limit: Int = 4_194_304) throws -> (Int32, Data) {
        let end = min(deadline, clock.systemUptime + 6)
        guard end > clock.systemUptime, !Task.isCancelled else { throw CareFailure("超过本次检查时限") }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        proc.currentDirectoryURL = cwd ?? URL(fileURLWithPath: "/", isDirectory: true)
        proc.environment = [
            "LC_ALL": "C", "PATH": "/usr/bin:/bin", "HOME": "/dev/null", "XDG_CONFIG_HOME": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_ALLOW_PROTOCOL": "", "GIT_TERMINAL_PROMPT": "0",
            "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1", "GIT_LITERAL_PATHSPECS": "1"
        ].merging(environment) { _, new in new }
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        try proc.run()
        let readFD = pipe.fileHandleForReading.fileDescriptor
        defer {
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            proc.waitUntilExit()
            try? pipe.fileHandleForReading.close()
        }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while !Task.isCancelled && clock.systemUptime < end {
            var fds = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fds, 1, 80)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw CareFailure("无法读取检查结果") }
            let size = read(readFD, &buffer, buffer.count)
            if size < 0 && errno == EINTR { continue }
            guard size >= 0, result.count + size <= limit else { throw CareFailure("检查结果过大或无法读取") }
            if size == 0 {
                while proc.isRunning && clock.systemUptime < end && !Task.isCancelled { usleep(2_000) }
                guard !proc.isRunning else { break }
                return (proc.terminationStatus, result)
            }
            result.append(buffer, count: size)
        }
        throw CareFailure("检查超时或已取消")
    }

    func git(_ args: [String], env: [String: String] = [:], cwd: URL? = nil) throws -> (Int32, Data) {
        try run("/usr/bin/git", ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
            "-c", "core.untrackedCache=false", "-c", "core.alternateRefsCommand=/usr/bin/true",
            "-c", "gc.auto=0", "-c", "maintenance.auto=false"] + args, environment: env, cwd: cwd)
    }

    func output(_ args: [String], env: [String: String] = [:], cwd: URL? = nil) throws -> Data {
        let (status, data) = try git(args, env: env, cwd: cwd)
        guard status == 0 else { throw CareFailure("Git 无法核对该项") }
        return data
    }

    func line(_ args: [String]) throws -> String {
        let data = try output(args)
        guard data.last == 10, let text = String(data: data.dropLast(), encoding: .utf8),
              !text.isEmpty, !text.contains("\n") else { throw CareFailure("Git 路径或引用无法解析") }
        return text
    }

    static func fields(_ data: Data) throws -> [String] {
        guard data.isEmpty || data.last == 0 else { throw CareFailure("Git 返回了不完整的记录") }
        return try data.split(separator: 0).map {
            guard let field = String(data: $0, encoding: .utf8) else { throw CareFailure("路径含非 UTF-8 字节") }
            return field
        }
    }

    /// Snapshot only visible working directories. File-specific libproc checks supplement this
    /// before a cache file is offered or moved. Neither check establishes remote PR/agent state.
    func workingDirectories() -> [String]? {
        guard let (status, data) = try? run("/usr/sbin/lsof",
            ["-nP", "-a", "-u", String(getuid()), "-d", "cwd", "-F", "fn0"]), status == 0 else { return nil }
        let paths = data.split(separator: 0).compactMap { field -> String? in
            guard field.starts(with: [110, 47]) else { return nil }
            return String(data: field.dropFirst(), encoding: .utf8)
        }
        return paths.isEmpty ? nil : paths
    }

    func checkoutStatus(root: URL, admin: URL, common: URL, head: String) throws -> (WorktreeAudit.Status, [String], Set<String>) {
        let fm = FileManager.default
        let shadow = fm.temporaryDirectory.appendingPathComponent("luma-git-" + UUID().uuidString)
        try fm.createDirectory(at: shadow, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: shadow) }
        try fm.createDirectory(at: shadow.appendingPathComponent("refs"), withIntermediateDirectories: false)
        try fm.createDirectory(at: shadow.appendingPathComponent("info"), withIntermediateDirectories: false)
        try Data((head + "\n").utf8).write(to: shadow.appendingPathComponent("HEAD"))
        for name in ["exclude", "attributes"] {
            let source = common.appendingPathComponent("info/" + name)
            if let stamp = CareStamp.read(source) {
                guard stamp.isRegular, stamp.isOnline, stamp.size <= 1_048_576,
                      CareFiles.canonical(source)?.path == source.path else { throw CareFailure("Git 本地规则无法核对") }
                try fm.copyItem(at: source, to: shadow.appendingPathComponent("info/" + name))
            }
        }
        let index = admin.appendingPathComponent("index")
        guard let stamp = CareStamp.read(index), stamp.isRegular, stamp.isOnline, stamp.size <= 64 * 1024 * 1024,
              CareFiles.canonical(index)?.path == index.path else { throw CareFailure("Git 索引缺失或超出范围") }
        let env = ["GIT_DIR": shadow.path, "GIT_WORK_TREE": root.path, "GIT_INDEX_FILE": index.path,
                   "GIT_OBJECT_DIRECTORY": common.appendingPathComponent("objects").path]
        let tracked = try Self.fields(output(["ls-files", "-v", "--stage", "-z"], env: env, cwd: root))
        guard !tracked.contains(where: { !$0.hasPrefix("H ") || $0.hasPrefix("H 160000 ") }) else {
            throw CareFailure("索引包含子模块、冲突或跳过检查的路径")
        }
        let records = try Self.fields(output(["status", "--porcelain=v1", "-z", "--no-renames",
            "--untracked-files=normal", "--ignored=matching", "--ignore-submodules=all"], env: env, cwd: root))
        var status = WorktreeAudit.Status()
        var ignored: [String] = []
        for record in records {
            let bytes = record.utf8
            guard bytes.count >= 4, bytes[bytes.index(bytes.startIndex, offsetBy: 2)] == 32 else {
                throw CareFailure("无法解析 Git 工作区状态")
            }
            let xy = String(decoding: bytes.prefix(2), as: UTF8.self)
            switch xy {
            case "??": status.untrackedEntries += 1
            case "!!":
                status.ignoredEntries += 1
                ignored.append(String(decoding: bytes.dropFirst(3), as: UTF8.self))
            default:
                if xy.first != " " { status.stagedEntries += 1 }
                if xy.last != " " { status.modifiedEntries += 1 }
            }
        }
        guard stamp == CareStamp.read(index) else { throw CareFailure("检查期间 Git 索引发生变化") }
        let trackedPaths = Set(tracked.compactMap { row in
            row.firstIndex(of: "\t").map { String(row[row.index(after: $0)...]) }
        })
        return (status, ignored, trackedPaths)
    }
}
