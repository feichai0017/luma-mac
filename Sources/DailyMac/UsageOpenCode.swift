import Foundation
import SQLite3
import Darwin

final class UsageOpenCodeReader {
    private var previous: (path: String, stamps: [UsageFileStamp?], data: UsageDataset)?
    private static let rows = 20_000

    private func stamps(_ path: String) -> [UsageFileStamp?] {
        [UsageFileStamp.regular(path), UsageFileStamp.regular(path + "-wal"), UsageFileStamp.regular(path + "-journal")]
    }

    func read(_ url: URL, info: inout UsageCoverage) throws -> UsageDataset {
        let path = url.standardizedFileURL.path
        let initial = stamps(path)
        guard initial[0] != nil else { info.unavailable = true; return UsageDataset() }
        if let previous, previous.path == path, previous.stamps == initial {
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
        let projection = """
            SELECT m.id, m.time_created,
              CASE WHEN length(CAST(m.data AS BLOB)) <= 1048576 AND json_valid(m.data)
                   THEN json_extract(m.data, '$.role', '$.providerID', '$.modelID',
                     '$.tokens.input', '$.tokens.output', '$.tokens.reasoning',
                     '$.tokens.cache.read', '$.tokens.cache.write', '$.cost')
              END
            """
        let localPath = "CASE WHEN length(CAST(m.data AS BLOB)) <= 1048576 AND json_valid(m.data) THEN json_extract(m.data, '$.path.cwd') END"
        let limit = "ORDER BY m.rowid DESC LIMIT \(Self.rows + 1)"
        let withSession = "\(projection), COALESCE(\(localPath),s.directory) FROM message AS m LEFT JOIN session AS s ON s.id=m.session_id \(limit)"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, withSession, -1, &stmt, nil) != SQLITE_OK {
            // Legacy ledgers may have only a message table.
            let legacy = "\(projection), \(localPath) FROM message AS m \(limit)"
            guard sqlite3_prepare_v2(db, legacy, -1, &stmt, nil) == SQLITE_OK else {
                info.unavailable = true; return UsageDataset()
            }
        }
        defer { sqlite3_finalize(stmt) }
        var result = UsageDataset()
        var row = 0
        var status = sqlite3_step(stmt)
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            if row >= Self.rows || DispatchTime.now().uptimeNanoseconds > deadline { result.limited = true; break }
            row += 1
            if let blob = sqlite3_column_blob(stmt, 2) {
                let length = Int(sqlite3_column_bytes(stmt, 2))
                if length <= 4096, let id = sqlite3_column_text(stmt, 0), sqlite3_column_bytes(stmt, 0) <= 256 {
                    let bytes = Data(bytes: blob, count: length)
                    if let fields = try? JSONSerialization.jsonObject(with: bytes) as? [Any],
                       fields.count == 9, fields[0] as? String == "assistant" {
                        if var event = Self.event(fields, dateMillis: sqlite3_column_int64(stmt, 1), id: String(cString: id)) {
                            if sqlite3_column_bytes(stmt, 3) < 4096, let directory = sqlite3_column_text(stmt, 3) {
                                event.cwd = usageDirectory(String(cString: directory))
                            }
                            result.events.append(event)
                        } else { result.unverified += 1 }
                    }
                } else { result.limited = true }
            } else { result.limited = true }
            status = sqlite3_step(stmt)
        }
        try Task.checkCancellation()
        info.files = 1
        info.limited = result.limited
        info.unverifiedEvents = result.unverified
        if status != SQLITE_DONE && status != SQLITE_ROW { info.unavailable = true; result.limited = true; info.limited = true }
        // A busy DB may change during a scan. A bounded time slice should get a fresh attempt next time.
        if !info.unavailable, initial == stamps(path), DispatchTime.now().uptimeNanoseconds < deadline {
            previous = (path, initial, result)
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
