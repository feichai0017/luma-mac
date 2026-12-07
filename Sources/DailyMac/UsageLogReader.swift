import Foundation
import Darwin

final class UsageLogReader {
    private struct Cached {
        var source: UsageAnalyticsSource
        var stamp: UsageFileStamp
        var data: UsageDataset
    }
    private var cached: [String: Cached] = [:]
    private let decoder = JSONDecoder()
    private let plain = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func files(source: UsageAnalyticsSource, root: URL, since: Date, now: Date,
               info: inout UsageCoverage) throws -> [URL] {
        let fm = FileManager.default
        // Prefer newest date folders if an exceptionally large Codex history hits the traversal ceiling.
        let folders = source == .codex ? ["sessions", "archived_sessions"] : ["projects"]
        let deadline = DispatchTime.now().uptimeNanoseconds + 900_000_000
        var entries = 0
        var candidates: [(url: URL, modified: Date)] = []
        var found = false
        var enumerationFailed = false
        for name in folders {
            let base = root.appendingPathComponent(name).standardizedFileURL
            guard base.resolvingSymlinksInPath().path == base.path,
                  fm.fileExists(atPath: base.path) else { continue }
            found = true
            var stack = [base]
            while let folder = stack.popLast() {
                try Task.checkCancellation()
                guard entries < 12_000, DispatchTime.now().uptimeNanoseconds < deadline else { info.limited = true; break }
                let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
                guard let iterator = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles],
                                                    errorHandler: { _, _ in enumerationFailed = true; return false }) else {
                    enumerationFailed = true
                    continue
                }
                var children: [URL] = []
                for case let file as URL in iterator {
                    entries += 1
                    if entries > 12_000 { info.limited = true; break }
                    if entries % 64 == 0 {
                        try Task.checkCancellation()
                        if DispatchTime.now().uptimeNanoseconds >= deadline { info.limited = true; break }
                    }
                    guard let meta = try? file.resourceValues(forKeys: Set(keys)), meta.isSymbolicLink == false else { continue }
                    if meta.isDirectory == true { children.append(file); continue }
                    if meta.isRegularFile == true, file.pathExtension == "jsonl", let modified = meta.contentModificationDate,
                       modified >= since { candidates.append((file, modified)) }
                }
                stack.append(contentsOf: children.sorted { $0.path < $1.path })
            }
        }
        info.unavailable = !found || enumerationFailed
        if candidates.count > 128 { info.limited = true }
        return candidates.sorted { $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified }
            .prefix(128).map(\.url)
    }

    func prune(source: UsageAnalyticsSource, files: Set<String>) {
        cached = cached.filter { $0.value.source != source || files.contains($0.key) }
    }

    func read(_ url: URL, source: UsageAnalyticsSource, budget: inout Int, info: inout UsageCoverage) throws -> UsageDataset {
        guard let stamp = UsageFileStamp.regular(url.path), stamp.size >= 0 else { info.unavailable = true; return UsageDataset() }
        let count = min(Int64(UsageLedger.fileCap), stamp.size)
        guard count <= budget else { info.limited = true; return UsageDataset() }
        budget -= Int(count)
        func record(_ data: UsageDataset) {
            info.files += 1
            info.limited = info.limited || data.limited
            info.unverifiedEvents += data.unverified
        }
        if let old = cached[url.path], old.source == source, old.stamp == stamp {
            info.reused += 1
            record(old.data)
            return old.data
        }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { info.unavailable = true; return UsageDataset() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UsageFileStamp(st) == stamp else {
            info.unavailable = true; return UsageDataset()
        }
        let offset = stamp.size - count
        let raw: Data
        do {
            try handle.seek(toOffset: UInt64(offset))
            raw = try handle.read(upToCount: Int(count)) ?? Data()
        } catch {
            info.unavailable = true
            return UsageDataset()
        }
        info.bytesRead += raw.count
        var dataset = UsageDataset()
        dataset.limited = offset > 0
        var state = TurnState()
        var index = 0
        for line in raw.split(separator: 10, omittingEmptySubsequences: false) {
            defer { index += 1 }
            if index % 32 == 0 { try Task.checkCancellation() }
            guard !line.isEmpty, offset == 0 || index > 0 else { continue }
            guard line.count <= 1_048_576 else { dataset.limited = true; continue }
            if source == .codex {
                guard line.range(of: Self.turnMark) != nil || line.range(of: Self.tokenMark) != nil || line.range(of: Self.sessionMark) != nil else { continue }
                if let event = codex(line, state: &state, unverified: &dataset.unverified) { dataset.events.append(event) }
            } else if line.range(of: Self.usageMark) != nil, let event = claude(line, unverified: &dataset.unverified) {
                dataset.events.append(event)
            }
        }
        if fstat(fd, &st) == 0, UsageFileStamp(st) == stamp, raw.count == count {
            cached[url.path] = Cached(source: source, stamp: stamp, data: dataset)
        } else { dataset.limited = true }
        record(dataset)
        return dataset
    }

    private static let sessionMark = Data(#""session_meta""#.utf8)
    private static let turnMark = Data("\"turn_context\"".utf8)
    private static let tokenMark = Data("\"last_token_usage\"".utf8)
    private static let usageMark = Data("\"usage\"".utf8)
    private struct TurnState {
        var id: String?
        var model: String?
        var cwd: String?
        var sessionDirectory: String?
        var pricingProvider: String?
        var lastIn: Int64 = 0
        var lastOut: Int64 = 0
    }
    private struct Row: Decodable {
        struct Counters: Decodable {
            let input_tokens: Int64
            let output_tokens: Int64
            let cached_input_tokens, cache_read_input_tokens, cache_creation_input_tokens: Int64?
        }
        struct Message: Decodable { let id, model: String?; let usage: Counters? }
        struct Payload: Decodable {
            struct Info: Decodable { let last_token_usage, total_token_usage: Counters? }
            let type, turn_id, model, cwd, model_provider: String?
            let info: Info?
        }
        let type: String
        let timestamp, requestId, cwd: String?
        let isApiErrorMessage: Bool?
        let message: Message?
        let payload: Payload?
    }

    private func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return value.contains(".") ? fractional.date(from: value) : plain.date(from: value)
    }
    private func valid(_ tokens: Int64...) -> Bool { tokens.allSatisfy { (0...1_000_000_000_000).contains($0) } }

    private func codex(_ line: Data, state: inout TurnState, unverified: inout Int) -> UsageObservation? {
        guard let row = try? decoder.decode(Row.self, from: line), let p = row.payload else { return nil }
        if row.type == "session_meta" {
            state.sessionDirectory = usageDirectory(p.cwd)
            state.cwd = state.sessionDirectory
            state.pricingProvider = p.model_provider
            return nil
        }
        if row.type == "turn_context" {
            state.cwd = p.cwd == nil ? state.sessionDirectory : usageDirectory(p.cwd)
            state.id = p.turn_id.flatMap { $0.isEmpty || $0.utf8.count > 256 ? nil : $0 }
            state.model = p.model
            return nil
        }
        guard row.type == "event_msg", p.type == "token_count", let last = p.info?.last_token_usage else { return nil }
        let read = last.cached_input_tokens ?? 0
        guard let totals = p.info?.total_token_usage,
              valid(last.input_tokens, last.output_tokens, read, totals.input_tokens, totals.output_tokens),
              read <= last.input_tokens else { unverified += 1; return nil }
        let inputChange = totals.input_tokens - state.lastIn
        let outputChange = totals.output_tokens - state.lastOut
        state.lastIn = totals.input_tokens
        state.lastOut = totals.output_tokens
        if inputChange == 0, outputChange == 0 { return nil }
        guard inputChange == last.input_tokens, outputChange == last.output_tokens,
              let id = state.id, let at = date(row.timestamp) else { unverified += 1; return nil }
        let amounts = UsageAmounts(uncachedInput: last.input_tokens - read, cacheRead: read, output: last.output_tokens, events: 1)
        return UsageObservation(id: "\(id)/\(totals.input_tokens)/\(totals.output_tokens)", at: at,
                                model: usageLabel(state.model, fallback: "Unknown"), provider: "Codex", amounts: amounts, cwd: state.cwd, pricingProvider: state.pricingProvider)
    }

    private func claude(_ line: Data, unverified: inout Int) -> UsageObservation? {
        guard let row = try? decoder.decode(Row.self, from: line), row.type == "assistant", row.isApiErrorMessage != true,
              let message = row.message, message.model != "<synthetic>", let u = message.usage else { return nil }
        let read = u.cache_read_input_tokens ?? 0
        let write = u.cache_creation_input_tokens ?? 0
        guard valid(u.input_tokens, u.output_tokens, read, write), let id = message.id, !id.isEmpty, id.utf8.count <= 256,
              let at = date(row.timestamp) else { unverified += 1; return nil }
        let amounts = UsageAmounts(uncachedInput: u.input_tokens, cacheRead: read, cacheWrite: write, output: u.output_tokens, events: 1)
        guard amounts.total > 0 else { return nil }
        return UsageObservation(id: id, at: at, model: usageLabel(message.model, fallback: "Unknown"),
                                provider: "Claude Code", amounts: amounts, cwd: usageDirectory(row.cwd))
    }
}
