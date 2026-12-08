import Foundation
import SQLite3
import Darwin

final class UsageOpenCodeReader {
    private var previous: [String: (stamps: [UsageFileStamp?], data: UsageDataset)] = [:]
    private static let rows = 20_000

    private func stamps(_ path: String) -> [UsageFileStamp?] {
        [UsageFileStamp.regular(path), UsageFileStamp.regular(path + "-wal"), UsageFileStamp.regular(path + "-journal")]
    }

    /// OpenCode stored message metadata as storage/message/<sessionID>/<messageID>.json
    /// before its SQLite migration. Installations may retain both generations.
    func readHistories(database: URL, legacy: URL?, deadline: UInt64, info: inout UsageCoverage) throws -> [UsageObservation] {
        var events: [UsageObservation] = []
        var dbNode = stat()
        let databasePresent = lstat(database.path, &dbNode) == 0 || errno != ENOENT
        if databasePresent { events = try read(database, info: &info).events }
        let databaseReadable = databasePresent && !info.unavailable
        let migratedIDs = Set(events.lazy.filter { !$0.activityOnly }.map(\.id))
        guard let legacy else { info.unavailable = !databaseReadable; return events }
        let scan = UsageAgentSources.Scan(UsageCoverage(source: .opencode))
        guard scan.directory(legacy) else {
            var node = stat()
            if lstat(legacy.path, &node) == 0 || errno != ENOENT { info.limited = true }
            info.unavailable = !databaseReadable
            return events
        }
        // OpenCode IDs sort by creation order. Give recent sessions and messages priority
        // when a tree exceeds the scan budget. Only the payload timestamp dates an event.
        let sessions = scan.children(legacy, directory: true).filter { $0.lastPathComponent.hasPrefix("ses_") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        scan.remaining = 16 * 1024 * 1024
        folders: for session in sessions {
            try Task.checkCancellation()
            if DispatchTime.now().uptimeNanoseconds >= deadline { scan.info.limited = true; break }
            let files = scan.children(session, directory: false).filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("msg_") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for file in files {
                try Task.checkCancellation()
                guard scan.info.files < 768, scan.timeLeft(), DispatchTime.now().uptimeNanoseconds < deadline else {
                    scan.info.limited = true; break folders
                }
                guard let stamp = UsageFileStamp.regular(file.path), stamp.size <= 1_048_576 else {
                    scan.info.limited = true; continue
                }
                let parsed = scan.file(file) { data in
                    Self.legacyMessage(data, session: session.lastPathComponent, id: file.deletingPathExtension().lastPathComponent)
                }
                if let parsed {
                    // The actively maintained ledger wins when migration left an older copy
                    // of the same transaction on disk, even if its meters were corrected.
                    events += parsed.events.filter { !migratedIDs.contains($0.id) }
                }
            }
        }
        info.files += scan.info.files
        info.bytesRead += scan.info.bytesRead
        info.reused += scan.info.reused
        info.unverifiedEvents += scan.info.unverifiedEvents
        info.limited = info.limited || scan.info.limited || (databasePresent && !databaseReadable)
        info.unavailable = !databaseReadable && !scan.found && scan.info.limited
        return events
    }

    private struct LegacyMessage: Decodable {
        struct Timestamp: Decodable { let created: Int64; let completed: Int64? }
        struct Directory: Decodable { let cwd: String? }
        struct Counters: Decodable {
            struct Cache: Decodable { let read, write: Int64? }
            let input, output: Int64
            let reasoning: Int64?
            let cache: Cache?
        }
        struct Failure: Decodable {}
        let role, id, sessionID: String
        let time: Timestamp
        let providerID, modelID: String?
        let path: Directory?
        let tokens: Counters?
        let cost: Double?
        let error: Failure?
    }

    private static func legacyMessage(_ raw: Data, session: String, id: String) -> UsageAgentSources.Parsed {
        var parsed = UsageAgentSources.Parsed()
        guard let message = try? JSONDecoder().decode(LegacyMessage.self, from: raw),
              message.sessionID == session, message.id == id, id.utf8.count <= 256 else {
            parsed.unverified = 1; return parsed
        }
        guard message.role == "assistant" else { return parsed }
        let tokens = message.tokens
        let fields: [Any?] = [message.role, message.providerID, message.modelID, tokens?.input, tokens?.output,
                              tokens?.reasoning, tokens?.cache?.read, tokens?.cache?.write, message.cost]
        if var observation = event(fields.map { $0 ?? NSNull() }, dateMillis: message.time.created, id: id) {
            observation.cwd = usageDirectory(message.path?.cwd)
            parsed.events = [observation]
        } else if let completed = message.time.completed, completed > 0, message.error == nil {
            parsed.events = [UsageObservation(id: id, at: Date(timeIntervalSince1970: Double(completed) / 1000),
                model: usageLabel(message.modelID, fallback: "Unknown"),
                provider: usageLabel(message.providerID, fallback: "OpenCode"), amounts: .init(), activityOnly: true)]
        } else { parsed.unverified = 1 }
        return parsed
    }

    func read(_ url: URL, info: inout UsageCoverage) throws -> UsageDataset {
        let path = url.standardizedFileURL.path
        let initial = stamps(path)
        guard initial[0] != nil else { info.unavailable = true; return UsageDataset() }
        if let previous = previous[path], previous.stamps == initial {
            info.reused = 1
            info.files = 1
            info.limited = previous.data.limited
            info.unverifiedEvents = previous.data.unverified
            return previous.data
        }
        guard let database = try? OpenCodeDatabase(url) else { info.unavailable = true; return UsageDataset() }
        defer { withExtendedLifetime(database) {} }
        let db = database.handle
        // Read metering fields and a working directory; never select conversation text.
        // OpenCode Session.getUsage stores output net of reasoning and input net of cache.
        let tokenFields = "'$.tokens.input', '$.tokens.output', '$.tokens.reasoning', '$.tokens.cache.read', '$.tokens.cache.write', '$.cost', '$.time.completed', '$.error'"
        let safe = "length(CAST(m.data AS BLOB)) <= 1048576 AND json_valid(m.data)"
        let v1 = """
            SELECT m.id, m.time_created, CASE WHEN \(safe) THEN json_extract(m.data,
              '$.role', '$.providerID', '$.modelID', \(tokenFields)) END
            """
        let v2 = """
            SELECT m.id, m.time_created, CASE WHEN \(safe) THEN json_insert(json_extract(m.data,
              '$.model.providerID', '$.model.id', \(tokenFields)), '$[#]', m.type) END
            """
        let cwd = "CASE WHEN \(safe) THEN json_extract(m.data, '$.path.cwd') END"
        let limit = "ORDER BY m.rowid DESC LIMIT \(Self.rows + 1)"
        let histories = [
            ["\(v2),s.directory FROM session_message AS m LEFT JOIN session_v2 AS s ON s.id=m.session_id WHERE m.type='assistant' \(limit)",
             "\(v2),NULL FROM session_message AS m WHERE m.type='assistant' \(limit)"],
            ["\(v1),COALESCE(\(cwd),s.directory) FROM message AS m LEFT JOIN session AS s ON s.id=m.session_id \(limit)",
             "\(v1),\(cwd) FROM message AS m \(limit)"]
        ]
        var result = UsageDataset(), recognized = false, rowsRead = 0
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        for (index, variants) in histories.enumerated() {
            var stmt: OpaquePointer?
            for query in variants {
                if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK { break }
            }
            guard let stmt else { continue }
            defer { sqlite3_finalize(stmt) }
            recognized = true
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                try Task.checkCancellation()
                if rowsRead >= Self.rows || DispatchTime.now().uptimeNanoseconds > deadline { result.limited = true; break }
                rowsRead += 1
                if let blob = sqlite3_column_blob(stmt, 2), sqlite3_column_bytes(stmt, 2) <= 4096,
                   let id = sqlite3_column_text(stmt, 0), sqlite3_column_bytes(stmt, 0) <= 256 {
                    let raw = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 2)))
                    if var fields = try? JSONSerialization.jsonObject(with: raw) as? [Any], fields.count == 11 {
                        if index == 0 { fields.insert(fields.removeLast(), at: 0) }
                        if fields[0] as? String == "assistant" {
                            var event = Self.event(fields, dateMillis: sqlite3_column_int64(stmt, 1), id: String(cString: id))
                            if event == nil, let completed = fields[9] as? NSNumber,
                               CFGetTypeID(completed) != CFBooleanGetTypeID(), completed.doubleValue > 0, fields[10] is NSNull {
                                event = UsageObservation(id: String(cString: id), at: Date(timeIntervalSince1970: completed.doubleValue / 1000),
                                    model: usageLabel(fields[2] as? String, fallback: "Unknown"),
                                    provider: usageLabel(fields[1] as? String, fallback: "OpenCode"), amounts: .init(), activityOnly: true)
                            }
                            if var event {
                                if sqlite3_column_bytes(stmt, 3) < 4096, let dir = sqlite3_column_text(stmt, 3) {
                                    event.cwd = usageDirectory(String(cString: dir))
                                }
                                result.events.append(event)
                            } else { result.unverified += 1 }
                        }
                    } else { result.limited = true }
                } else { result.limited = true }
                status = sqlite3_step(stmt)
            }
            if status != SQLITE_DONE && status != SQLITE_ROW { result.limited = true }
        }
        guard recognized else { info.unavailable = true; return result }
        try Task.checkCancellation()
        info.files = 1
        info.limited = result.limited
        info.unverifiedEvents = result.unverified
        // A busy DB may change during a scan. A bounded time slice should get a fresh attempt next time.
        if !info.unavailable, initial == stamps(path), DispatchTime.now().uptimeNanoseconds < deadline {
            if previous.count >= 16, previous[path] == nil { previous.removeValue(forKey: previous.keys.sorted()[0]) }
            previous[path] = (initial, result)
        }
        return result
    }

    private static func event(_ fields: [Any], dateMillis: Int64, id: String) -> UsageObservation? {
        func count(_ value: Any, optional: Bool = false) -> Int64? {
            if value is NSNull { return optional ? 0 : nil }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue >= 0, n.doubleValue <= 1e12, Double(n.int64Value) == n.doubleValue else { return nil }
            return n.int64Value
        }
        guard !id.isEmpty, dateMillis > 0, let input = count(fields[3]), let output = count(fields[4]),
              let reasoning = count(fields[5], optional: true), let read = count(fields[6], optional: true),
              let write = count(fields[7], optional: true) else { return nil }
        var amounts = UsageAmounts(uncachedInput: input, cacheRead: read, cacheWrite: write, output: output + reasoning, events: 1)
        guard amounts.total > 0 else { return nil }
        if let n = fields[8] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           n.doubleValue.isFinite, (0...1e12).contains(n.doubleValue) {
            amounts.recordedUSD = n.doubleValue
            amounts.costedEvents = 1
        }
        return UsageObservation(id: id, at: Date(timeIntervalSince1970: Double(dateMillis) / 1000),
                                model: usageLabel(fields[2] as? String, fallback: "Unknown"),
                                provider: usageLabel(fields[1] as? String, fallback: "OpenCode"), amounts: amounts)
    }
}
