import Darwin
import Foundation

/// Reads only explicitly supported local data formats. The cache contains derived
/// events, never JSON, text, tool arguments or credentials. Each read is bounded.
enum UsageAgentSources {
    struct Parsed {
        var events: [UsageObservation] = []
        var limited = false
        var unverified = 0
        var blocksProjection = false
    }

    final class Scan {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        var remaining = 64 * 1024 * 1024
        var entries = 0
        var info: UsageCoverage
        private(set) var found = false

        init(_ coverage: UsageCoverage) { info = coverage }

        func timeLeft() -> Bool {
            let ok = !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline
            if !ok { info.limited = true }
            return ok
        }

        func directory(_ url: URL) -> Bool {
            var s = stat()
            return lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
                && url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
        }

        /// Use shallow directory enumerators and stop before retaining an unbounded listing.
        func children(_ url: URL, directory wantDirectory: Bool) -> [URL] {
            guard directory(url) else { return [] }
            var result: [URL] = []
            guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants], errorHandler: { _,_ in self.info.limited = true; return false }) else {
                info.limited = true
                return []
            }
            for case let child as URL in items {
                entries += 1
                guard entries <= 12_000, timeLeft() else { info.limited = true; break }
                guard !child.lastPathComponent.hasPrefix(".") else { continue }
                var s = stat()
                guard lstat(child.path, &s) == 0 else { info.limited = true; continue }
                if s.st_mode & S_IFMT == (wantDirectory ? S_IFDIR : S_IFREG) { result.append(child) }
            }
            return result
        }

        func file(_ url: URL, compressed: Bool = false, decode: (Data) -> Parsed) -> Parsed? {
            guard info.files < 768 else { info.limited = true; return nil }
            guard timeLeft(), let stamp = UsageFileStamp.regular(url.path),
                  url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else { return nil }
            info.files += 1
            if let cached = Cache.shared.lookup(url.path, stamp: stamp) {
                info.reused += 1
                found = true
                record(cached)
                return cached
            }
            let cap = min(remaining, 24 * 1024 * 1024)
            guard stamp.size >= 0, stamp.size <= cap, cap > 0 else { info.limited = true; return nil }
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { info.limited = true; return nil }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            var node = stat()
            guard fstat(fd, &node) == 0, node.st_uid == getuid(), UsageFileStamp(node) == stamp else {
                info.limited = true; return nil
            }
            let data: Data?
            if compressed {
                data = decompress(input, limit: cap)
            } else {
                data = stamp.size == 0 ? Data() : try? input.read(upToCount: Int(stamp.size) + 1)
            }
            guard let data, data.count <= cap, compressed || data.count == Int(stamp.size) else {
                info.limited = true; return nil
            }
            remaining -= data.count
            info.bytesRead += data.count
            var value = decode(data)
            guard fstat(fd, &node) == 0, UsageFileStamp(node) == stamp else { info.limited = true; return nil }
            if value.events.count > 30_000 { value.events = Array(value.events.prefix(30_000)); value.limited = true }
            found = true
            record(value)
            if !value.limited { Cache.shared.save(value, path: url.path, stamp: stamp) }
            return value
        }

        func databaseInspection(empty: Bool) {
            info.files += 1
            if empty { found = true } else { info.limited = true }
        }

        func record(_ data: Parsed) {
            info.limited = info.limited || data.limited
            info.unverifiedEvents += data.unverified
        }

        /// A standard zstd frame is also readable with the Node runtime shipped
        /// by the official Harness Desktop app. Both paths inherit a fixed small
        /// environment. Input is an already opened descriptor, never a command.
        private func decompress(_ input: FileHandle, limit: Int) -> Data? {
            let process = Process()
            process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
            if let decoder = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: FileManager.default.isExecutableFile(atPath:)) {
                process.executableURL = URL(fileURLWithPath: decoder)
                process.arguments = ["-d", "-q", "-c", "-M32MB"]
            } else {
                let app = Bundle(url: URL(fileURLWithPath: "/Applications/DeepSeek Harness.app"))
                guard app?.bundleIdentifier == "com.deepseek.dsh", let exe = app?.executableURL else { return nil }
                process.executableURL = exe
                process.environment?["ELECTRON_RUN_AS_NODE"] = "1"
                process.arguments = ["--no-addons", "-e", "const z=require('node:zlib');process.stdin.pipe(z.createZstdDecompress({params:{[z.constants.ZSTD_d_windowLogMax]:25}})).on('error',()=>process.exit(1)).pipe(process.stdout)"]
            }
            let pipe = Pipe()
            process.standardInput = input
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let fd = pipe.fileHandleForReading.fileDescriptor
            var complete = false
            defer {
                if !complete && process.isRunning { kill(process.processIdentifier, SIGKILL) }
                try? pipe.fileHandleForReading.close()
            }
            var data = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
            while timeLeft() {
                var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let status = poll(&ready, 1, 50)
                if status == 0 || (status < 0 && errno == EINTR) { continue }
                guard status > 0 else { return nil }
                let count = Darwin.read(fd, &chunk, chunk.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0, count <= limit - data.count else { return nil }
                if count == 0 {
                    while process.isRunning && timeLeft() { Thread.sleep(forTimeInterval: 0.002) }
                    guard !process.isRunning else { return nil }
                    complete = true
                    return process.terminationStatus == 0 ? data : nil
                }
                data.append(contentsOf: chunk.prefix(count))
            }
            return nil
        }
    }

    private final class Cache: @unchecked Sendable {
        static let shared = Cache()
        private let lock = NSLock()
        private var items: [String: (UsageFileStamp, Parsed)] = [:]
        private var count = 0
        func lookup(_ path: String, stamp: UsageFileStamp) -> Parsed? {
            lock.lock(); defer { lock.unlock() }
            guard let item = items[path], item.0 == stamp else { return nil }
            return item.1
        }
        func save(_ value: Parsed, path: String, stamp: UsageFileStamp) {
            lock.lock(); defer { lock.unlock() }
            if let old = items.removeValue(forKey: path) { count -= old.1.events.count }
            if count + value.events.count > 60_000 || items.count >= 512 { items.removeAll(); count = 0 }
            items[path] = (stamp, value)
            count += value.events.count
        }
    }

    static func read(source: UsageAnalyticsSource, home: URL, environment: [String:String], since: Date,
                     now: Date, info: inout UsageCoverage) throws -> [UsageObservation] {
        let scan = Scan(info)
        let events: [UsageObservation]
        switch source {
        case .harness:
            let root = usageDirectory(environment["DSH_HOME"]).map { URL(fileURLWithPath: $0, isDirectory: true) }
            events = UsageHarnessEvents.read(root: root ?? home.appendingPathComponent(".dsh"), scan: scan)
        case .antigravity:
            events = UsageAntigravityEvents.read(home: home, scan: scan)
        default: return []
        }
        try Task.checkCancellation()
        info = scan.info
        info.unavailable = !scan.found
        var seen: [String: UsageObservation] = [:]
        for event in events where event.at >= since && event.at <= now {
            if let old = seen[event.id], !old.activityOnly && (event.activityOnly || old.amounts.total >= event.amounts.total) { continue }
            seen[event.id] = event
        }
        return Array(seen.values)
    }

    static func lines(_ data: Data, _ body: (Data) -> Void, bad: () -> Void) {
        for line in data.split(separator: 10) {
            if Task.isCancelled { return }
            guard line.count <= 4 * 1024 * 1024 else { bad(); continue }
            body(Data(line))
        }
    }

    static func amounts(input: Int64, output: Int64, read: Int64, write: Int64, events: Int = 1) -> UsageAmounts? {
        guard [input, output, read, write].allSatisfy({ (0...9_000_000_000).contains($0) }) else { return nil }
        return UsageAmounts(uncachedInput: input, cacheRead: read, cacheWrite: write, output: output, events: events)
    }
}
