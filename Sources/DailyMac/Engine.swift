import Combine
import Darwin
import Foundation

struct DiskSnapshot: Sendable {
    var totalBytes: Int64 = 0
    var availableBytes: Int64 = 0

    static func read(at home: URL) -> Self {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: home.path),
              let capacity = attributes[.systemSize] as? NSNumber,
              let available = attributes[.systemFreeSize] as? NSNumber else { return Self() }
        return Self(totalBytes: capacity.int64Value, availableBytes: available.int64Value)
    }
}

struct CacheItem: Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    let path: String
    let bytes: Int64
    let partial: Bool
    var agentProduct: String? = nil
    var artifactKind: String? = nil
    var scanDevice: UInt64? = nil
    var scanInode: UInt64? = nil
}

struct LocalAgentUsage: Identifiable, Sendable {
    let id: String
    let title: String
    let installed: Bool
    let hasLocalData: Bool
    var inputTokens: Int64?
    var outputTokens: Int64?
    var cachedTokens: Int64?
    var observedAt: Date?
    var sampledEvents: Int = 0
    var detail: String
    var usageCaption: String? = nil
}

@MainActor
final class MacEngine: ObservableObject {
    @Published private(set) var disk: DiskSnapshot
    @Published private(set) var items: [CacheItem] = []
    @Published private(set) var progress = 0.0
    @Published private(set) var phase = "等待扫描"
    @Published private(set) var isScanning = false
    @Published private(set) var lastScan: Date?
    @Published private(set) var recentScan: CompletedSpaceScan?
    @Published private(set) var recentScanReadFailed = false
    @Published private(set) var agents: [LocalAgentUsage]
    @Published private(set) var isLoadingUsage = false

    private let home: URL
    private var scanTask: Task<Void, Never>?
    private var usageTask: Task<Void, Never>?
    private var scanID = UUID()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        disk = DiskSnapshot.read(at: self.home)
        agents = UsageReader.detect(at: self.home)
    }

    func loadRecentScan() async {
        guard lastScan == nil else { return }
        let store = ScanActivityStore(home: home)
        let result = await Task.detached(priority: .utility) { Result { try store.read().first } }.value
        guard !Task.isCancelled, lastScan == nil else { return }
        switch result {
        case .success(let latest):
            recentScan = latest
            recentScanReadFailed = false
        case .failure:
            recentScan = nil
            recentScanReadFailed = true
        }
    }

    func startScan() {
        guard !isScanning else { return }
        let request = UUID()
        scanID = request
        isScanning = true
        progress = 0
        phase = "正在检查缓存目录"
        let base = home
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let results = await CacheScanner.scan(home: base) { [weak self] fraction, name in
                await self?.updateScan(request, progress: fraction, phase: name)
            }
            guard !Task.isCancelled else { return }
            await self?.finishScan(request, results: results, disk: DiskSnapshot.read(at: base))
        }
    }

    func cancelScan() {
        guard isScanning, scanTask != nil else { return }
        scanTask?.cancel()
        scanTask = nil
        scanID = UUID()
        isScanning = false
        progress = 0
        phase = "扫描已取消"
    }

    func loadUsage() {
        guard !isLoadingUsage else { return }
        isLoadingUsage = true
        let base = home
        usageTask = Task.detached(priority: .utility) { [weak self] in
            let reports = UsageReader.read(at: base)
            guard !Task.isCancelled else { return }
            await self?.finishUsage(reports)
        }
    }

    private func updateScan(_ request: UUID, progress: Double, phase: String) {
        guard scanID == request else { return }
        self.progress = progress
        self.phase = phase
    }

    private func finishScan(_ request: UUID, results: [CacheItem], disk: DiskSnapshot) async {
        guard scanID == request else { return }
        scanTask = nil
        phase = "正在保存扫描摘要"
        let completed = CompletedSpaceScan(id: request, date: Date(), locations: results.count,
                                           bytes: results.reduce(0) { $0 + $1.bytes },
                                           partial: results.contains(where: \.partial))
        let store = ScanActivityStore(home: home)
        let saved = await Task.detached(priority: .utility) {
            Result { try store.append(completed) }
        }.value
        items = results
        self.disk = disk
        recentScan = completed
        recentScanReadFailed = false
        lastScan = completed.date
        progress = 1
        phase = completed.partial ? "扫描完成 · 部分目录为下限" : "扫描完成"
        if case .failure = saved { phase += " · 活动记录未保存" }
        isScanning = false
    }

    private func finishUsage(_ reports: [LocalAgentUsage]) {
        agents = reports
        isLoadingUsage = false
        usageTask = nil
    }

    deinit {
        scanTask?.cancel()
        usageTask?.cancel()
    }
}

private func metadata(_ url: URL) -> stat? {
    var record = stat()
    guard lstat(url.path, &record) == 0 else { return nil }
    return record
}

private func isDirectory(_ mode: mode_t) -> Bool { (mode & S_IFMT) == S_IFDIR }
private func isRegular(_ mode: mode_t) -> Bool { (mode & S_IFMT) == S_IFREG }

private func realDirectory(_ url: URL) -> Bool {
    guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path,
          let record = metadata(url) else { return false }
    return isDirectory(record.st_mode)
}

private enum CacheScanner {
    struct Location {
        let relative: String
        let title: String
        let detail: String
        let agentProduct: String?
        let artifactKind: String?

        init(_ relative: String, _ title: String, _ detail: String) {
            self.relative = relative
            self.title = title
            self.detail = detail
            self.agentProduct = nil
            self.artifactKind = nil
        }

        init(_ relative: String, product: String, kind: String, detail: String) {
            self.relative = relative
            self.title = "\(product) · \(kind)"
            self.detail = detail
            self.agentProduct = product
            self.artifactKind = kind
        }
    }

    static let locations = [
        Location("Library/Caches/Homebrew/downloads", "Homebrew 安装包", "下载的安装包和更新文件"),
        Location("Library/Caches/pip", "pip 包缓存", "Python 包下载与构建缓存"),
        Location(".cache/uv", "uv 包缓存", "Python 工具链维护的共享缓存"),
        Location(".npm/_cacache", "npm 内容缓存", "JavaScript 包管理器的下载内容"),
        Location(".cargo/registry/cache", "Cargo 包归档", "Rust 依赖包的本地下载归档"),
        Location(".rustup/downloads", "Rust 工具链下载", "工具链组件的下载文件"),
        Location(".cache/zig", "Zig 编译缓存", "不同项目可能共用编译结果"),
        Location("Library/Developer/Xcode/DerivedData", "Xcode 构建目录", "含索引、构建输出及可能的依赖检出"),
        Location("Library/Caches/ms-playwright", "Playwright 浏览器", "测试使用的浏览器运行时"),
        Location("Library/Caches/lima/download", "Lima 镜像下载", "虚拟机基础镜像的下载缓存"),
        Location(".codex/tmp/arg0", product: "Codex CLI", kind: "临时命令入口",
                 detail: "Codex 在本机维护的启动辅助目录，活跃会话可能正在使用。"),
        Location(".codex/tmp/path", product: "Codex CLI", kind: "临时 PATH 目录",
                 detail: "命令查找使用的临时目录，仅统计目录内的分配块，跳过符号链接。"),
        Location(".claude/cache", product: "Claude Code", kind: "CLI 缓存",
                 detail: "Claude Code 用户配置目录中的专用 cache 子目录。"),
        Location("Library/Application Support/Codex/Code Cache", product: "Codex 桌面端", kind: "代码缓存",
                 detail: "桌面渲染器缓存的脚本或 WebAssembly 代码。"),
        Location("Library/Application Support/Codex/GPUCache", product: "Codex 桌面端", kind: "GPU 缓存",
                 detail: "Codex 桌面渲染器维护的图形缓存。"),
        Location("Library/Application Support/Codex/Cache/Cache_Data", product: "Codex 桌面端", kind: "资源缓存",
                 detail: "桌面渲染器的本地资源缓存，仅统计文件元数据。"),
        Location("Library/Application Support/Claude/Code Cache", product: "Claude 桌面端", kind: "代码缓存",
                 detail: "Claude 桌面渲染器的脚本缓存，与 Claude Code 的会话数据分别计量。"),
        Location("Library/Application Support/Claude/GPUCache", product: "Claude 桌面端", kind: "GPU 缓存",
                 detail: "Claude 桌面渲染器维护的图形缓存。"),
        Location("Library/Application Support/Claude/Cache/Cache_Data", product: "Claude 桌面端", kind: "资源缓存",
                 detail: "桌面渲染器的本地资源缓存，仅统计文件元数据。"),
        Location("Library/Application Support/@deepseek-ai/dsh-desktop/Code Cache", product: "DeepSeek Harness", kind: "代码缓存",
                 detail: "Harness 桌面渲染器的脚本与 WebAssembly 缓存。"),
        Location("Library/Application Support/@deepseek-ai/dsh-desktop/GPUCache", product: "DeepSeek Harness", kind: "GPU 缓存",
                 detail: "Harness 桌面渲染器的图形缓存。"),
        Location("Library/Application Support/@deepseek-ai/dsh-desktop/Cache/Cache_Data", product: "DeepSeek Harness", kind: "资源缓存",
                 detail: "Harness 桌面端 Chromium 的资源缓存。")
    ]

    struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    static func scan(home: URL, report: @Sendable (Double, String) async -> Void) async -> [CacheItem] {
        var result: [CacheItem] = []
        var linkedFiles = Set<FileIdentity>()
        for (index, location) in locations.enumerated() {
            if Task.isCancelled { return [] }
            let root = home.appendingPathComponent(location.relative)
            await report(Double(index) / Double(locations.count), location.title)
            // A user-selected symlink can lead to an external disk or a different data class.
            var properties = stat()
            if lstat(root.path, &properties) != 0 {
                if errno == EACCES || errno == EPERM {
                    result.append(CacheItem(id: location.relative, title: location.title, detail: "当前进程没有读取权限",
                                            path: root.path, bytes: 0, partial: true,
                                            agentProduct: location.agentProduct, artifactKind: location.artifactKind))
                }
                continue
            }
            guard isDirectory(properties.st_mode), root.standardizedFileURL.path == root.resolvingSymlinksInPath().standardizedFileURL.path else { continue }
            var partial = false
            var allocated = Int64(properties.st_blocks) * 512
            var visited = 0
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                                                       options: [], errorHandler: { _, _ in partial = true; return true })
            if let walker {
                while let entry = walker.nextObject() as? URL {
                    if Task.isCancelled { return [] }
                    visited += 1
                    if visited > 20_000 || (visited % 96 == 0 && ProcessInfo.processInfo.systemUptime > deadline) {
                        partial = true
                        break
                    }
                    guard let s = metadata(entry) else { partial = true; continue }
                    if s.st_dev != properties.st_dev || (s.st_mode & S_IFMT) == S_IFLNK {
                        if isDirectory(s.st_mode) { walker.skipDescendants() }
                        continue
                    }
                    guard isDirectory(s.st_mode) || isRegular(s.st_mode) else { continue }
                    if isRegular(s.st_mode), s.st_nlink > 1 {
                        let key = FileIdentity(device: s.st_dev, inode: s.st_ino)
                        guard linkedFiles.insert(key).inserted else { continue }
                    }
                    allocated += Int64(s.st_blocks) * 512
                }
            } else { partial = true }
            result.append(CacheItem(id: location.relative, title: location.title, detail: location.detail,
                                    path: root.path, bytes: allocated, partial: partial,
                                    agentProduct: location.agentProduct, artifactKind: location.artifactKind,
                                    scanDevice: UInt64(UInt32(bitPattern: properties.st_dev)), scanInode: properties.st_ino))
        }
        return result.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }
}

private enum UsageReader {
    typealias Object = [String: Any]
    struct Source {
        let id, name: String
        let binaries: [String]
        let roots: [String]
    }
    static let sources = [
        Source(id: "codex", name: "Codex", binaries: ["codex", "/Applications/Codex.app"], roots: [".codex/sessions"]),
        Source(id: "claude", name: "Claude Code", binaries: ["claude", "~/.claude/local/claude"], roots: [".claude/projects"]),
        Source(id: "deepseek-harness", name: "DeepSeek Harness", binaries: [], roots: ["Library/Application Support/@deepseek-ai/dsh-desktop"]),
        Source(id: "antigravity", name: "Antigravity", binaries: ["agy", "antigravity", "/Applications/Antigravity.app"], roots: [".gemini/antigravity"]),
        Source(id: "opencode", name: "OpenCode", binaries: ["opencode", "~/.opencode/bin/opencode", "/Applications/OpenCode.app"], roots: [".local/share/opencode"])
    ]

    static func detect(at home: URL) -> [LocalAgentUsage] {
        let fm = FileManager.default
        return sources.map { source in
            let installed = (source.id == "deepseek-harness" && HarnessUsage.isInstalled(home: home)) || source.binaries.contains { name in
                if name.hasPrefix("/") { return fm.fileExists(atPath: name) }
                if name.hasPrefix("~/") { return fm.isExecutableFile(atPath: home.appendingPathComponent(String(name.dropFirst(2))).path) }
                return [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
                    .contains { fm.isExecutableFile(atPath: $0 + "/" + name) }
            }
            let data = source.roots.contains { realDirectory(home.appendingPathComponent($0)) } ||
                       (source.id == "deepseek-harness" && realDirectory(HarnessUsage.dataDirectory(home: home)))
            return LocalAgentUsage(id: source.id, title: source.name, installed: installed, hasLocalData: data,
                                   detail: data ? "已发现本地数据" : installed ? "已发现程序" : "未在常见位置发现")
        }
    }

    struct Reading {
        let date: Date
        let input, output: Int64
        let cached: Int64?
        let eventKey: String?
    }

    static func read(at home: URL) -> [LocalAgentUsage] {
        let now = Date()
        let threshold = now.addingTimeInterval(-7 * 86_400)
        var agents = detect(at: home)
        for i in agents.indices where !Task.isCancelled {
            let id = agents[i].id
            if id == "deepseek-harness" {
                if agents[i].hasLocalData { HarnessUsage.read(home: home, into: &agents[i]) }
                continue
            }
            guard id == "codex" || id == "claude" else {
                if agents[i].installed || agents[i].hasLocalData { agents[i].detail = "识别到产品，当前版本未接入用量源" }
                continue
            }
            guard agents[i].hasLocalData else { continue }
            let folders: [URL]
            if id == "codex" {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.dateFormat = "yyyy/MM/dd"
                let root = home.appendingPathComponent(".codex/sessions")
                folders = (0...8).map { root.appendingPathComponent(formatter.string(from: now.addingTimeInterval(-Double($0) * 86_400))) }
            } else {
                folders = immediateChildren(home.appendingPathComponent(".claude/projects"), limit: 250)
                    .filter { metadata($0).map { isDirectory($0.st_mode) } == true }
            }
            var files: [(URL, Date)] = []
            for folder in folders where !Task.isCancelled {
                for file in immediateChildren(folder, limit: 250) where file.pathExtension == "jsonl" {
                    guard let s = metadata(file), isRegular(s.st_mode) else { continue }
                    let modified = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec))
                    if modified >= threshold { files.append((file, modified)) }
                }
            }
            let candidates = files.sorted { $0.1 > $1.1 }.prefix(12)
            var newest: Reading?
            var unique = [String: Reading]()
            for (file, _) in candidates where !Task.isCancelled {
                for reading in readings(in: file, source: id, after: threshold, until: now) {
                    if newest.map({ $0.date < reading.date }) ?? true { newest = reading }
                    // Claude may write the same response repeatedly during streaming.
                    if let key = reading.eventKey, unique[key].map({ $0.date <= reading.date }) ?? true {
                        unique[key] = reading
                    }
                }
            }
            if !unique.isEmpty {
                let values = unique.values
                agents[i].inputTokens = values.reduce(0) { $0 + $1.input }
                agents[i].outputTokens = values.reduce(0) { $0 + $1.output }
                if values.allSatisfy({ $0.cached != nil }) {
                    agents[i].cachedTokens = values.reduce(0) { $0 + ($1.cached ?? 0) }
                }
                agents[i].observedAt = values.map(\.date).max()
                agents[i].sampledEvents = values.count
                agents[i].detail = "近 7 天已读样本 · \(values.count) 条去重调用；输入含缓存"
            } else if let newest {
                agents[i].inputTokens = newest.input
                agents[i].outputTokens = newest.output
                agents[i].cachedTokens = newest.cached
                agents[i].observedAt = newest.date
                agents[i].detail = "近 7 天抽样 · 最近一条计量记录；输入含缓存"
            } else {
                agents[i].detail = "近 7 天抽样范围内无可读计量记录"
            }
        }
        return agents
    }

    static func immediateChildren(_ folder: URL, limit: Int) -> [URL] {
        guard realDirectory(folder), let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [],
                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else { return [] }
        var children: [URL] = []
        for case let child as URL in enumerator {
            if children.count == limit || Task.isCancelled { break }
            children.append(child)
        }
        return children
    }

    static func readings(in file: URL, source: String, after: Date, until now: Date) -> [Reading] {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return [] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, isRegular(info.st_mode) else { return [] }
        let cap = 2 * 1024 * 1024
        let offset = max(0, Int64(info.st_size) - Int64(cap))
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let raw = try? handle.read(upToCount: cap) else { return [] }
        let lines = raw.split(separator: 10, omittingEmptySubsequences: false)
        let iso = ISO8601DateFormatter()
        let plain = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let tokenMarker = Data((source == "codex" ? "\"last_token_usage\"" : "\"usage\"").utf8)
        let turnMarker = Data("\"turn_context\"".utf8)
        var turnID: String?
        var previousTotals: (input: Int64, output: Int64)?
        var results: [Reading] = []
        for line in lines.dropFirst(offset > 0 ? 1 : 0) {
            if Task.isCancelled { return [] }
            let candidate = line.range(of: tokenMarker) != nil || (source == "codex" && line.range(of: turnMarker) != nil)
            guard candidate, let data = try? JSONSerialization.jsonObject(with: line) as? Object else { continue }
            let metrics: Object
            var cumulative: Object?
            var key: String?
            if source == "codex" {
                if data["type"] as? String == "turn_context" {
                    turnID = (data["payload"] as? Object)?["turn_id"] as? String
                    continue
                }
                guard data["type"] as? String == "event_msg", let event = data["payload"] as? Object,
                      event["type"] as? String == "token_count", let context = event["info"] as? Object,
                      let usage = context["last_token_usage"] as? Object else { continue }
                metrics = usage
                cumulative = context["total_token_usage"] as? Object
            } else {
                guard data["type"] as? String == "assistant", data["isApiErrorMessage"] as? Bool != true,
                      let message = data["message"] as? Object, message["model"] as? String != "<synthetic>",
                      let usage = message["usage"] as? Object else { continue }
                metrics = usage
                if let request = data["requestId"] as? String, !request.isEmpty, request.count <= 256,
                   let response = message["id"] as? String, !response.isEmpty, response.count <= 256 {
                    key = request + "/" + response
                }
            }
            func count(_ field: String, in object: Object) -> Int64? {
                guard let n = object[field] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue >= 0, n.doubleValue < 1e12, Double(n.int64Value) == n.doubleValue else { return nil }
                return n.int64Value
            }
            guard let ordinary = count("input_tokens", in: metrics), let output = count("output_tokens", in: metrics) else { continue }
            if source == "codex", let cumulative, let inputTotal = count("input_tokens", in: cumulative),
               let outputTotal = count("output_tokens", in: cumulative) {
                // A rate-limit update may re-emit the previous token snapshot. Prove the charge from the counts,
                // and retain a turn-scoped key so copies inherited by forked rollouts only contribute once.
                let baseline = previousTotals ?? (input: 0, output: 0)
                if let turnID, !turnID.isEmpty, turnID.count <= 256, ordinary + output > 0,
                   inputTotal - baseline.input == ordinary, outputTotal - baseline.output == output {
                    key = "\(turnID)/\(inputTotal)/\(outputTotal)"
                }
                previousTotals = (inputTotal, outputTotal)
            }
            guard let timestamp = data["timestamp"] as? String,
                  let date = iso.date(from: timestamp) ?? plain.date(from: timestamp),
                  date >= after, date <= now.addingTimeInterval(300) else { continue }
            let cached = count(source == "codex" ? "cached_input_tokens" : "cache_read_input_tokens", in: metrics)
            let totalInput = source == "claude" ? ordinary + (cached ?? 0) + (count("cache_creation_input_tokens", in: metrics) ?? 0) : ordinary
            results.append(Reading(date: date, input: totalInput, output: output, cached: cached, eventKey: key))
        }
        return results
    }
}
