import Darwin
import Foundation
import SQLite3

struct AgentTimingSample: Encodable, Identifiable, Sendable {
    let id: String
    let source: String
    let since: Date
    let sampledAt: Date
    var latestCompletion: Date?
    var completedSamples = 0
    var medianElapsedMilliseconds: Double?
    var firstTokenSamples = 0
    var medianFirstTokenMilliseconds: Double?
    var rateSamples = 0
    var outputTokensPerElapsedSecond: Double?
    var limited = false
    var unavailable = false
}

enum AgentRuntimeTiming {
    private struct Observation {
        let at: Date
        let elapsed: Double
        let firstToken: Double?
        let output: Int64?
    }

    private struct LogEvent: Decodable {
        struct Payload: Decodable {
            let type, turn_id: String?
            let duration_ms, time_to_first_token_ms: Int64?
        }
        let type: String
        let timestamp, uuid, subtype: String?
        let durationMs: Int64?
        let payload: Payload?
    }

    private static func report(id: String, source: String, now: Date) -> AgentTimingSample {
        AgentTimingSample(id: id, source: source, since: now.addingTimeInterval(-86400), sampledAt: now)
    }

    private static func summarize(_ observations: [Observation], into result: inout AgentTimingSample) {
        func median(_ values: [Double]) -> Double? {
            let values = values.sorted()
            guard !values.isEmpty else { return nil }
            return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        }
        result.completedSamples = observations.count
        result.latestCompletion = observations.map(\.at).max()
        result.medianElapsedMilliseconds = median(observations.map(\.elapsed))
        let first = observations.compactMap(\.firstToken)
        result.firstTokenSamples = first.count
        result.medianFirstTokenMilliseconds = median(first)
        // Weight by actual elapsed duration, including queue, tool and client overhead.
        let paired = observations.filter { $0.output != nil }
        result.rateSamples = paired.count
        if !paired.isEmpty {
            let tokens = paired.compactMap(\.output).reduce(0, +)
            result.outputTokensPerElapsedSecond = Double(tokens) / (paired.map(\.elapsed).reduce(0, +) / 1000)
        }
    }

    static func read(home: URL, environment: [String: String], now: Date = Date()) -> [AgentTimingSample] {
        func root(_ key: String, _ fallback: String) -> URL {
            if let path = environment[key], path.hasPrefix("/") { return URL(fileURLWithPath: path) }
            return home.appendingPathComponent(fallback)
        }
        return [logs(.codex, root: root("CODEX_HOME", ".codex"), now: now),
                logs(.claude, root: root("CLAUDE_CONFIG_DIR", ".claude"), now: now),
                openCode(url: OpenCodeDatabase.url(home: home, environment: environment), now: now)]
    }

    private static func logs(_ family: UsageAnalyticsSource, root: URL, now: Date) -> AgentTimingSample {
        let codex = family == .codex
        var result = report(id: codex ? "codex" : "claude", source: codex ? "Codex · task_complete" : "Claude Code · turn_duration", now: now)
        var coverage = UsageCoverage(source: family)
        guard let files = try? UsageLogReader().files(source: family, root: root, since: result.since, now: now, info: &coverage) else {
            result.unavailable = true
            return result
        }
        let cap = 8
        result.limited = coverage.limited || files.count > cap
        result.unavailable = coverage.unavailable
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        let marker = Data((codex ? #""duration_ms""# : #""turn_duration""#).utf8)
        var observations: [String: Observation] = [:]
        for file in files.prefix(cap) {
            if Task.isCancelled { result.limited = true; break }
            // Open the complete parent chain without following links. Only decode timing fields.
            let parent = AgentArtifactFiles.openDir(file.deletingLastPathComponent())
            guard parent >= 0 else { result.unavailable = true; continue }
            let fd = openat(parent, file.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            close(parent)
            guard fd >= 0 else { result.unavailable = true; continue }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(),
                  st.st_flags & 0x40000000 == 0 else { result.unavailable = true; continue }
            let count = min(512 * 1024, Int(st.st_size))
            guard count > 0 else { continue }
            let offset = UInt64(st.st_size) - UInt64(count)
            result.limited = result.limited || offset > 0
            guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: count) else {
                result.unavailable = true
                continue
            }
            for (i, line) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
                if Task.isCancelled { result.limited = true; break }
                guard (offset == 0 || i != 0), line.range(of: marker) != nil,
                      let row = try? decoder.decode(LogEvent.self, from: line), let time = row.timestamp,
                      let date = fractional.date(from: time) ?? standard.date(from: time),
                      (result.since...now).contains(date) else { continue }
                let id: String?, duration: Int64?, first: Int64?
                if codex, row.type == "event_msg", row.payload?.type == "task_complete" {
                    id = row.payload?.turn_id
                    duration = row.payload?.duration_ms
                    first = row.payload?.time_to_first_token_ms
                } else if !codex, row.type == "system", row.subtype == "turn_duration" {
                    id = row.uuid
                    duration = row.durationMs
                    first = nil
                } else { continue }
                guard let id, (1...256).contains(id.utf8.count), let duration, duration > 0,
                      observations[id].map({ $0.at < date }) ?? true else { continue }
                let validFirst = first.flatMap { (0...duration).contains($0) ? Double($0) : nil }
                observations[id] = Observation(at: date, elapsed: Double(duration), firstToken: validFirst, output: nil)
            }
        }
        summarize(Array(observations.values), into: &result)
        return result
    }

    private static func openCode(url: URL, now: Date) -> AgentTimingSample {
        var result = report(id: "opencode", source: "OpenCode · assistant.time / tokens.output", now: now)
        var observations: [Observation] = []
        // Project only the fields used below from the newest 512 ledger rows.
        let sql = """
            SELECT CASE WHEN length(CAST(data AS BLOB)) <= 1048576 AND json_valid(data)
                        THEN json_extract(data,'$.role','$.time.created','$.time.completed','$.tokens.output') END
            FROM message ORDER BY rowid DESC LIMIT 513
            """
        do {
            let db = try OpenCodeDatabase(url)
            try db.statement(sql) { cursor in
                var rows = 0
                while true {
                    let status = sqlite3_step(cursor)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw OpenCodeDatabase.ReadError.unavailable }
                    guard rows < 512, !Task.isCancelled else { result.limited = true; break }
                    rows += 1
                    guard let bytes = sqlite3_column_blob(cursor, 0), (1...512).contains(sqlite3_column_bytes(cursor, 0)) else {
                        result.limited = true
                        continue
                    }
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(cursor, 0)))
                    guard let values = try? JSONSerialization.jsonObject(with: data) as? [Any], values.count == 4,
                          values[0] as? String == "assistant", let created = integer(values[1]), let completed = integer(values[2]),
                          created > 0, completed > created else { continue }
                    let at = Date(timeIntervalSince1970: Double(completed) / 1000)
                    guard (result.since...now).contains(at) else { continue }
                    let output = integer(values[3]).flatMap { (0...1_000_000_000_000).contains($0) ? $0 : nil }
                    observations.append(.init(at: at, elapsed: Double(completed - created), firstToken: nil, output: output))
                }
            }
        } catch { result.unavailable = true }
        summarize(observations, into: &result)
        return result
    }

    private static func integer(_ value: Any) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              Double(number.int64Value) == number.doubleValue else { return nil }
        return number.int64Value
    }
}
