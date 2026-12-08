import Darwin
import Foundation

/// Reads only the token-meter projection. The transcript and credential store
/// are not inputs. A checkpoint is an all-time session total, not a daily event.
enum HarnessUsage {
    private struct Checkpoint: Decodable {
        let version: Int
        let record: Record

        struct Record: Decodable {
            let identity: Identity
            let rows: Rows
        }
        struct Identity: Decodable {
            let isSeeded: Bool
            let inheritedEventCount: Int
        }
        struct Rows: Decodable { let tokenUsage: UsageRow }
        struct UsageRow: Decodable {
            let ver: Int
            let val: State
        }
        struct State: Decodable {
            let totals: Buckets
            let last: Last?
        }
        struct Last: Decodable { let turn: Int; let step: Int }
        struct Buckets: Decodable {
            let uncachedInputTokens, cacheReadTokens, cacheWriteTokens, outputTokens: Int64

            var valid: Bool {
                [uncachedInputTokens, cacheReadTokens, cacheWriteTokens, outputTokens]
                    .allSatisfy { (0...9_000_000_000_000).contains($0) }
            }
        }
    }

    static func isInstalled(home: URL) -> Bool {
        let applications = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        if applications.contains(where: { Bundle(url: $0.appendingPathComponent("DeepSeek Harness.app"))?.bundleIdentifier == "com.deepseek.dsh" }) {
            return true
        }
        // "dsh" is also the name of an unrelated distributed shell. Check the
        // resolved official npm/desktop entry instead of matching the name.
        let bins = [home.appendingPathComponent(".local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"),
                    URL(fileURLWithPath: "/usr/local/bin")]
        return bins.contains { folder in
            let entry = folder.appendingPathComponent("dsh").resolvingSymlinksInPath()
            return FileManager.default.isExecutableFile(atPath: entry.path)
                && (entry.path.hasSuffix("/@deepseek-ai/dsh/lib/bin.js")
                    || entry.path.hasSuffix("/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh"))
        }
    }

    static func dataDirectory(home: URL) -> URL {
        if home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL,
           let configured = ProcessInfo.processInfo.environment["DSH_HOME"], configured.hasPrefix("/") {
            return URL(fileURLWithPath: configured, isDirectory: true).standardizedFileURL
        }
        return home.appendingPathComponent(".dsh", isDirectory: true)
    }

    static func read(home: URL, into agent: inout LocalAgentUsage) {
        agent.detail = "未发现兼容的本地会话计量摘要"
        let directory = dataDirectory(home: home).appendingPathComponent("storages/session_projcache/sessions", isDirectory: true)
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().standardizedFileURL.path else { return }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return }
        defer { close(folder) }
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [],
                    options: [.skipsSubdirectoryDescendants]) else { return }
        var candidates: [(name: String, modified: Int)] = []
        var incomplete = false
        for (index, item) in files.enumerated() {
            if index >= 4096 { incomplete = true; break }
            if Task.isCancelled { return }
            guard let url = item as? URL, !url.lastPathComponent.hasPrefix("."), url.pathExtension == "json" else { continue }
            var info = stat()
            let name = url.lastPathComponent
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else { continue }
            candidates.append((name, info.st_mtimespec.tv_sec))
        }
        candidates.sort { $0.modified == $1.modified ? $0.name < $1.name : $0.modified > $1.modified }
        incomplete = incomplete || candidates.count > 256
        var remaining = 32 * 1024 * 1024
        var input: Int64 = 0, output: Int64 = 0, cached: Int64 = 0
        var count = 0
        var newest: Int?
        var identities = Set<FileID>()
        let decoder = JSONDecoder()
        for file in candidates.prefix(256) {
            if Task.isCancelled { return }
            let fd = openat(folder, file.name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { incomplete = true; continue }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size > 0, info.st_size <= 2 * 1024 * 1024,
                  info.st_size <= remaining else { incomplete = true; continue }
            guard identities.insert(FileID(device: info.st_dev, inode: info.st_ino)).inserted else { continue }
            let size = Int(info.st_size)
            remaining -= size
            guard let bytes = try? handle.read(upToCount: size + 1), bytes.count == size,
                  let doc = try? decoder.decode(Checkpoint.self, from: bytes),
                  doc.version == 7, doc.record.rows.tokenUsage.ver == 2 else { incomplete = true; continue }
            let identity = doc.record.identity
            guard !identity.isSeeded && identity.inheritedEventCount == 0 else { continue }
            let state = doc.record.rows.tokenUsage.val
            let usage = state.totals
            guard usage.valid else { incomplete = true; continue }
            // Empty sessions also initialize a zero projection. Only count a
            // measured session, including a completed call reporting zero.
            let billedInput = usage.uncachedInputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
            guard state.last != nil || billedInput + usage.outputTokens > 0 else { continue }
            input += billedInput
            output += usage.outputTokens
            cached += usage.cacheReadTokens
            count += 1
            newest = max(newest ?? info.st_mtimespec.tv_sec, info.st_mtimespec.tv_sec)
        }
        guard count > 0, let newest else {
            if incomplete { agent.detail = "本次可读取范围内没有兼容的独立会话计量摘要。" }
            return
        }
        agent.inputTokens = input
        agent.outputTokens = output
        agent.cachedTokens = cached
        agent.observedAt = Date(timeIntervalSince1970: TimeInterval(newest))
        agent.usageCaption = "\(count) 个独立会话 · " + (incomplete ? "已读样本累计" : "本地累计")
        agent.detail = "来自 Harness 的 tokenUsage 会话摘要，按会话整个生命周期累计；仅计无继承历史的会话。输入含缓存读写，缓存列为命中读取。时间为最近摘要写入时间。"
        if incomplete { agent.detail += " 部分文件未计入。" }
    }

    private struct FileID: Hashable { let device: dev_t; let inode: ino_t }
}
