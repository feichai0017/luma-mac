import Darwin
import Foundation
import SQLite3

/// The same request can be visible at both gateway layers and in the client session.
struct GatewayUsageReport: Encodable, Sendable {
    enum Source: String, Codable, CaseIterable { case localProxy, managedCPA }
    struct Totals: Encodable, Identifiable, Sendable {
        let source: Source
        var requests = 0
        var meteredRequests = 0
        var tokens: Int64?
        var reportedCostRequests = 0
        var reportedUSD: Double?
        var estimatedCostRequests = 0
        var estimatedUSD: Double?
        var unpricedRequests = 0
        var id: Source { source }
    }
    enum ReadError: Error { case invalidDays, unavailable, incompatible }
    static let databaseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Luma/Gateway/requests.sqlite3")
    let basis = "gateway"
    let retentionLimit = 2_000
    let days: Int
    let since: Date
    let through: Date
    let timeZone: String
    var available = false
    var partial = false
    var sources = Source.allCases.map { Totals(source: $0) }

    /// Decode only aggregate accounting fields, even when legacy receipts contain free text.
    private struct Fields: Decodable {
        let id: UUID
        let started: Date
        let fromCPA: Bool?
        let input, output: Int64?
        let complete: Bool?
        let reportedUSD, estimatedUSD: Double?
    }

    static func read(days: Int, databaseURL: URL = Self.databaseURL, now: Date = Date(),
                     calendar: Calendar = .current) throws -> Self {
        guard [7, 30].contains(days),
              let since = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) else {
            throw ReadError.invalidDays
        }
        var result = Self(days: days, since: since, through: now, timeZone: calendar.timeZone.identifier)
        // SQLite's NOFOLLOW also checks ancestors. macOS publishes /tmp and /var as root aliases.
        let original = databaseURL.path
        let path = original.hasPrefix("/tmp/") || original.hasPrefix("/var/") ? "/private" + original : original
        var node = stat()
        if lstat(path, &node) != 0 {
            guard errno == ENOENT else { throw ReadError.unavailable }
            return result
        }
        guard node.st_mode & S_IFMT == S_IFREG, node.st_uid == getuid() else { throw ReadError.unavailable }
        for suffix in ["-wal", "-shm", "-journal"] {
            let companion = path + suffix
            if lstat(companion, &node) == 0 {
                guard node.st_mode & S_IFMT == S_IFREG, node.st_uid == getuid() else { throw ReadError.unavailable }
            } else if errno != ENOENT { throw ReadError.unavailable }
        }
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let db = connection else {
            sqlite3_close(connection)
            throw ReadError.unavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF", nil, nil, nil)
        let sql = "SELECT seq, CASE WHEN length(record) <= 65536 THEN record END FROM receipts ORDER BY seq DESC LIMIT 2000"
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let cursor = prepared else {
            throw ReadError.incompatible
        }
        defer { sqlite3_finalize(cursor) }
        result.available = true
        var seen = Set<UUID>()
        let decoder = JSONDecoder()
        var count = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var firstSequence: Int64?
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { result.partial = true; break }
            let code = sqlite3_step(cursor)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw ReadError.unavailable }
            count += 1
            firstSequence = sqlite3_column_int64(cursor, 0)
            let size = Int(sqlite3_column_bytes(cursor, 1))
            guard size > 0, size <= 65_536, let bytes = sqlite3_column_blob(cursor, 1),
                  let row = try? decoder.decode(Fields.self, from: Data(bytes: bytes, count: size)) else {
                result.partial = true
                continue
            }
            guard row.started >= since, row.started <= now, seen.insert(row.id).inserted else { continue }
            let source: Source = row.fromCPA == true ? .managedCPA : .localProxy
            guard let index = result.sources.firstIndex(where: { $0.source == source }) else { continue }
            result.sources[index].requests += 1
            if row.complete != false, let input = row.input, let output = row.output,
               (0...1_000_000_000_000).contains(input), (0...1_000_000_000_000).contains(output) {
                result.sources[index].meteredRequests += 1
                result.sources[index].tokens = (result.sources[index].tokens ?? 0) + input + output
            }
            if let value = row.reportedUSD, let total = sum(value, with: result.sources[index].reportedUSD) {
                result.sources[index].reportedCostRequests += 1
                result.sources[index].reportedUSD = total
            } else if let value = row.estimatedUSD, let total = sum(value, with: result.sources[index].estimatedUSD) {
                result.sources[index].estimatedCostRequests += 1
                result.sources[index].estimatedUSD = total
            } else {
                result.sources[index].unpricedRequests += 1
            }
        }
        if count == result.retentionLimit || (firstSequence ?? 1) > 1 { result.partial = true }
        return result
    }

    private static func sum(_ value: Double, with existing: Double?) -> Double? {
        let result = (existing ?? 0) + value
        return value >= 0 && result.isFinite ? result : nil
    }
}
