import Darwin
import Foundation
import SQLite3

enum UsageAntigravityEvents {
    private struct Step: Decodable {
        let step_index: Int
        let source: String
        let type: String
        let status: String?
        let created_at: String
        let model: String?
        let input_tokens, output_tokens, cache_read_tokens: Int64?
    }

    private struct UserText: Decodable { let content: String }

    private struct History: Decodable {
        let type: String
        let timestamp: Int64
        let workspace: String?
    }

    private static func modelPrompt(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<USER_REQUEST>") {
            guard let end = text.range(of: "</USER_REQUEST>") else { return false }
            text = String(text[text.index(text.startIndex, offsetBy: "<USER_REQUEST>".count)..<end.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return !text.isEmpty && !text.hasPrefix("/") && !text.hasPrefix("<")
    }

    /// The v1 conversation database stores step payloads as private blobs. A
    /// positive row count cannot establish a date or token value, but two empty
    /// tables are conclusive for a stable, checkpointed v1 file.
    static func confirmedEmpty(_ url: URL) -> Bool {
        let path = url.path
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
              let initial = UsageFileStamp.regular(path), (512...16_777_216).contains(initial.size) else { return false }
        func noPendingWrites() -> Bool {
            for suffix in ["-wal", "-journal"] {
                var value = stat()
                if lstat(path + suffix, &value) == 0 {
                    guard value.st_mode & S_IFMT == S_IFREG, value.st_size == 0 else { return false }
                } else if errno != ENOENT { return false }
            }
            return true
        }
        guard noPendingWrites() else { return false }
        var database: OpaquePointer?
        // Immutable reads do not create WAL/SHM files. A live WAL/journal makes
        // this evidence insufficient, even when the main file looks empty.
        let uri = url.absoluteString + "?mode=ro&immutable=1"
        let rc = sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(database) }
        guard rc == SQLITE_OK, let database else { return false }
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 1_048_576)
        guard sqlite3_exec(database, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil) == SQLITE_OK else { return false }
        func truth(_ sql: String) -> Bool {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return false }
            return sqlite3_column_int(stmt, 0) == 1
        }
        guard truth("""
            SELECT (SELECT user_version FROM pragma_user_version) = 1 AND
                (SELECT COUNT(*) FROM pragma_table_list WHERE schema='main' AND type='table'
                 AND name IN ('steps', 'gen_metadata')) = 2
            """),
            truth("""
            SELECT NOT EXISTS (SELECT idx, step_type, status, metadata, step_payload FROM main.steps LIMIT 1)
               AND NOT EXISTS (SELECT idx, data, size FROM main.gen_metadata LIMIT 1)
            """) else { return false }
        return UsageFileStamp.regular(path) == initial && noPendingWrites()
    }

    static func read(home: URL, scan: UsageAgentSources.Scan) -> [UsageObservation] {
        var result: [UsageObservation] = []
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter(), plain = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for dir in ["antigravity-cli", "antigravity", "antigravity-ide"] {
            let root = home.appendingPathComponent(".gemini/" + dir)
            var supported = Set<String>()
            for session in scan.children(root.appendingPathComponent("brain"), directory: true) {
                guard scan.timeLeft() else { break }
                let id = session.lastPathComponent
                guard UUID(uuidString: id) != nil else { continue }
                let logs = session.appendingPathComponent(".system_generated/logs")
                let compact = logs.appendingPathComponent("transcript.jsonl")
                let full = logs.appendingPathComponent("transcript_full.jsonl")
                let file = UsageFileStamp.regular(compact.path) == nil ? full : compact
                guard let value = scan.file(file, decode: { data in
                    var parsed = UsageAgentSources.Parsed()
                    var rows: [Int: UsageObservation] = [:]
                    var turn: String?
                    UsageAgentSources.lines(data, { line in
                        guard let s = try? decoder.decode(Step.self, from: line), s.step_index >= 0,
                              let at = fractional.date(from: s.created_at) ?? plain.date(from: s.created_at) else {
                            parsed.unverified += 1; return
                        }
                        let key = "agy|" + id.lowercased() + "|" + String(s.step_index)
                        if s.type == "USER_INPUT", s.source == "USER_EXPLICIT", s.status == "DONE" {
                            guard let text = try? decoder.decode(UserText.self, from: line).content,
                                  modelPrompt(text) else { return }
                            turn = key
                            rows[s.step_index] = UsageObservation(id: key, at: at, model: "unknown",
                                provider: "antigravity", amounts: .init(), activityOnly: true, activityGroup: key)
                            return
                        }
                        let planner = s.source == "MODEL" && s.type == "PLANNER_RESPONSE"
                        let checkpoint = s.source == "SYSTEM" && s.type == "CHECKPOINT"
                        guard (planner || checkpoint), s.status == "DONE" else { return }
                        let amounts = s.input_tokens.flatMap { input in s.output_tokens.flatMap { output in
                            UsageAgentSources.amounts(input: input, output: output, read: s.cache_read_tokens ?? 0, write: 0)
                        } }
                        if amounts == nil && !planner { return }
                        if amounts == nil { parsed.unverified += 1 }
                        rows[s.step_index] = UsageObservation(id: key,
                            at: at, model: usageLabel(s.model, fallback: "unknown"), provider: "antigravity",
                            amounts: amounts ?? .init(), activityOnly: amounts == nil, activityGroup: turn, usageSession: id.lowercased())
                    }, bad: { parsed.limited = true })
                    parsed.events = Array(rows.values)
                    return parsed
                }) else { continue }
                supported.insert(id.lowercased())
                result += value.events
            }
            for file in scan.children(root.appendingPathComponent("conversations"), directory: false) {
                guard scan.timeLeft(), scan.info.files < 768 else { scan.info.limited = true; break }
                let id = file.deletingPathExtension().lastPathComponent.lowercased()
                guard !supported.contains(id), ["db", "pb"].contains(file.pathExtension) else { continue }
                scan.databaseInspection(empty: file.pathExtension == "db" && UUID(uuidString: id) != nil && confirmedEmpty(file))
            }
            if dir == "antigravity-cli" {
                let file = root.appendingPathComponent("history.jsonl")
                if let value = scan.file(file, decode: { data in
                    var parsed = UsageAgentSources.Parsed()
                    UsageAgentSources.lines(data, { line in
                        guard let entry = try? decoder.decode(History.self, from: line) else { parsed.unverified += 1; return }
                        guard entry.type == "prompt", entry.timestamp > 0 else { return }
                        let at = Date(timeIntervalSince1970: Double(entry.timestamp) / 1000)
                        parsed.events.append(UsageObservation(id: "agy|prompt|" + String(entry.timestamp),
                            at: at, model: "unknown", provider: "antigravity", amounts: .init(),
                            cwd: usageDirectory(entry.workspace), activityOnly: true))
                    }, bad: { parsed.limited = true })
                    return parsed
                }) { result += value.events }
            }
        }
        return result
    }
}
