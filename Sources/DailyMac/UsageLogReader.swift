import Foundation
import Darwin

final class UsageLogReader {
    private struct Cached {
        var source: UsageAnalyticsSource
        var stamp: UsageFileStamp
        var data = UsageDataset()
        var offset: Int64 = 0
        var state = TurnState()
        var skippingLongLine = false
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
                                                    options: [.skipsSubdirectoryDescendants],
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
                    // Finder can mark an ordinary history directory or file invisible.
                    // Keep dot-prefixed implementation files out of traversal by name.
                    guard !file.lastPathComponent.hasPrefix(".") else { continue }
                    guard let meta = try? file.resourceValues(forKeys: Set(keys)), meta.isSymbolicLink == false else { continue }
                    if meta.isDirectory == true { children.append(file); continue }
                    if meta.isRegularFile == true, file.pathExtension == "jsonl", let modified = meta.contentModificationDate,
                       modified >= since { candidates.append((file, modified)) }
                }
                stack.append(contentsOf: children.sorted { $0.path < $1.path })
            }
        }
        info.unavailable = !found || enumerationFailed
        if candidates.count > 2048 { info.limited = true }
        return candidates.sorted { $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified }
            .prefix(2048).map(\.url)
    }

    func prune(source: UsageAnalyticsSource, files: Set<String>) {
        cached = cached.filter { $0.value.source != source || files.contains($0.key) }
    }

    func read(_ url: URL, source: UsageAnalyticsSource, budget: inout Int, info: inout UsageCoverage,
              deadline: UInt64 = .max) throws -> UsageDataset {
        guard let stamp = UsageFileStamp.regular(url.path), stamp.size >= 0 else { info.unavailable = true; return UsageDataset() }
        var progress = cached.removeValue(forKey: url.path) ?? Cached(source: source, stamp: stamp)
        if progress.source != source || progress.stamp != stamp { progress = Cached(source: source, stamp: stamp) }
        func output() -> UsageDataset {
            var data = progress.data
            if progress.offset < stamp.size { data.limited = true }
            info.files += 1
            info.limited = info.limited || data.limited
            info.unverifiedEvents += data.unverified
            return data
        }
        if progress.offset >= stamp.size {
            info.reused += 1
            cached[url.path] = progress
            return output()
        }
        // Reopen by identity, then continue from a whole-record boundary. We cache counters and
        // parsing state only. No substrings of a conversation survive between reads.
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { info.unavailable = true; return UsageDataset() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UsageFileStamp(st) == stamp else {
            info.unavailable = true; return UsageDataset()
        }
        while progress.offset < stamp.size, budget > 0, DispatchTime.now().uptimeNanoseconds < deadline {
            try Task.checkCancellation()
            let count = min(Int64(2 * 1024 * 1024), stamp.size - progress.offset)
            // Require a full chunk before resuming. A tiny remainder must not treat a valid
            // partial record as oversized. Other smaller files can use the remaining budget.
            guard count <= budget else { break }
            let raw: Data
            do {
                try handle.seek(toOffset: UInt64(progress.offset))
                raw = try handle.read(upToCount: Int(count)) ?? Data()
            } catch { info.unavailable = true; break }
            guard raw.count == count else { progress.data.limited = true; break }
            info.bytesRead += raw.count
            budget -= raw.count
            let atEOF = progress.offset + count == stamp.size
            let consumed = try parse(raw, eof: atEOF, progress: &progress)
            guard consumed > 0 else { progress.data.limited = true; break }
            progress.offset += Int64(consumed)
        }
        guard fstat(fd, &st) == 0, UsageFileStamp(st) == stamp else {
            // The descriptor still identifies the file we opened. The next scan rereads it.
            progress.data.limited = true
            return output()
        }
        if progress.offset == 0 && stamp.size > 0 { info.limited = true; return UsageDataset() }
        cached[url.path] = progress
        return output()
    }

    private func parse(_ raw: Data, eof: Bool, progress: inout Cached) throws -> Int {
        try raw.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let start = buffer.baseAddress else { return 0 }
            var position = 0, lines = 0
            while position < raw.count {
                if lines.isMultiple(of: 128) { try Task.checkCancellation() }
                let pointer = start.advanced(by: position)
                let end = memchr(pointer, 10, raw.count - position)
                let length = end.map { pointer.distance(to: UnsafeRawPointer($0)) } ?? (raw.count - position)
                if end == nil && !eof {
                    if position > 0 { return position }
                    // A single record exceeds a whole chunk. Ignore its continuation on the
                    // next pass. Large Codex response contents never carry a billing meter.
                    let prefix = Data(bytes: pointer, count: min(length, 128))
                    if !progress.skippingLongLine && (progress.source != .codex || !Self.unmeteredPrefix(prefix)) {
                        progress.data.limited = true
                    }
                    progress.skippingLongLine = true
                    return raw.count
                }
                position += length + (end == nil ? 0 : 1)
                lines += 1
                if progress.skippingLongLine { progress.skippingLongLine = false; continue }
                guard length > 0 else { continue }
                let record = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: pointer), count: length, deallocator: .none)
                if progress.source == .codex, Self.quickPrefixes.contains(where: { record.prefix(128).range(of: $0) != nil }) { continue }
                if progress.source == .codex && length > 1_048_576 && Self.unmeteredPrefix(Data(record.prefix(256))) { continue }
                guard length <= 1_048_576 else { progress.data.limited = true; continue }
                if progress.source == .codex {
                    guard record.range(of: Self.turnMark) != nil || record.range(of: Self.tokenMark) != nil ||
                          record.range(of: Self.sessionMark) != nil || record.range(of: Self.completedMark) != nil else { continue }
                    if let event = codex(record, state: &progress.state, unverified: &progress.data.unverified) {
                        progress.data.events.append(event)
                    }
                } else if record.range(of: Self.assistantMark) != nil,
                          let event = claude(record, unverified: &progress.data.unverified) {
                    progress.data.events.append(event)
                }
            }
            return position
        }
    }

    private static let sessionMark = Data(#""session_meta""#.utf8)
    private static let turnMark = Data("\"turn_context\"".utf8)
    private static let tokenMark = Data("\"last_token_usage\"".utf8)
    private static let assistantMark = Data(#""assistant""#.utf8)
    private static let completedMark = Data(#""task_complete""#.utf8)
    private static let quickPrefixes = [
        Data(#"","type":"response_item","payload":"#.utf8),
        Data(#"","type":"compacted","payload":"#.utf8),
        Data(#"","type":"event_msg","payload":{"type":"item_completed""#.utf8)
    ]

    private static func unmeteredPrefix(_ prefix: Data) -> Bool {
        if quickPrefixes.contains(where: { prefix.range(of: $0) != nil }) { return true }
        // Pretty-spaced records are rare in rollouts. Only use the slower match for
        // oversized lines whose top-level type determines whether missing data matters.
        let head = String(decoding: prefix, as: UTF8.self)
        let pattern = #"^\s*\{\s*(?:"timestamp"\s*:\s*"[0-9T:+.Z-]+"\s*,\s*)?"type"\s*:\s*(?:"(?:response_item|compacted)"|"event_msg"\s*,\s*"payload"\s*:\s*\{\s*"type"\s*:\s*"item_completed")"#
        return head.range(of: pattern, options: .regularExpression) != nil
    }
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
        if row.type == "event_msg", p.type == "task_complete", let at = date(row.timestamp),
           let id = p.turn_id ?? state.id, !id.isEmpty, id.utf8.count <= 256 {
            return UsageObservation(id: "complete/" + id, at: at, model: usageLabel(state.model, fallback: "Unknown"),
                                    provider: "Codex", amounts: .init(), cwd: state.cwd, activityOnly: true, activityGroup: id)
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
                                model: usageLabel(state.model, fallback: "Unknown"), provider: "Codex", amounts: amounts, cwd: state.cwd, pricingProvider: state.pricingProvider, activityGroup: id)
    }

    private func claude(_ line: Data, unverified: inout Int) -> UsageObservation? {
        guard let row = try? decoder.decode(Row.self, from: line), row.type == "assistant", row.isApiErrorMessage != true,
              let message = row.message, message.model != "<synthetic>", let id = message.id, !id.isEmpty,
              id.utf8.count <= 256, let at = date(row.timestamp) else { return nil }
        let model = usageLabel(message.model, fallback: "Unknown")
        guard let u = message.usage else {
            return UsageObservation(id: id, at: at, model: model, provider: "Claude Code", amounts: .init(),
                                    cwd: usageDirectory(row.cwd), activityOnly: true)
        }
        let read = u.cache_read_input_tokens ?? 0
        let write = u.cache_creation_input_tokens ?? 0
        guard valid(u.input_tokens, u.output_tokens, read, write) else { unverified += 1; return nil }
        let amounts = UsageAmounts(uncachedInput: u.input_tokens, cacheRead: read, cacheWrite: write, output: u.output_tokens, events: 1)
        guard amounts.total > 0 else { return nil }
        return UsageObservation(id: id, at: at, model: usageLabel(message.model, fallback: "Unknown"),
                                provider: "Claude Code", amounts: amounts, cwd: usageDirectory(row.cwd))
    }
}
