import Darwin
import Foundation
import SQLite3

enum SessionTarget: Identifiable, Sendable {
    case local(LocalSession), openCode(OpenCodeSession)
    var id: String { switch self { case .local(let row): return row.id; case .openCode(let row): return "OpenCode/" + row.id } }
    var source: String { switch self { case .local(let row): return row.source.rawValue; case .openCode: return "OpenCode" } }
    var title: String {
        switch self {
        case .local(let row): return row.project.isEmpty ? row.uuid.uuidString.lowercased() : row.project
        case .openCode(let row): return row.title
        }
    }
    var modified: Date { switch self { case .local(let row): return row.modified; case .openCode(let row): return row.modified } }
    var filename: String {
        switch self {
        case .local(let row): return row.source.rawValue + "-" + row.uuid.uuidString.lowercased() + ".md"
        case .openCode(let row): return "OpenCode-" + row.id + ".md"
        }
    }
    func activity(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                  environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        switch self {
        case .local(let row): return try SessionLibrary.activity(row, home: home)
        case .openCode(let row): return try OpenCodeSessions.activity(id: row.id, home: home, environment: environment)
        }
    }
    static func shouldConfirm(_ phase: String) -> Bool { phase != "已结束" }

    static func recent(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       environment: [String: String] = ProcessInfo.processInfo.environment) -> (rows: [Self], partial: Bool) {
        let local = SessionLibrary.scan(home: home)
        var rows = local.rows.prefix(4).map(Self.local)
        var partial = local.limited || local.inaccessible
        do {
            let index = try OpenCodeSessions.scan(home: home, environment: environment)
            rows += index.rows.prefix(4).map(Self.openCode)
        } catch OpenCodeDatabase.ReadError.missing { } catch { partial = true }
        rows.sort { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
        return (Array(rows.prefix(4)), partial)
    }
}

enum SessionMarkdown {
    struct Result { var messages = 0; var omitted = 0; var limited = false }

    static func save(_ target: SessionTarget, to destination: URL,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     environment: [String: String] = ProcessInfo.processInfo.environment,
                     outputLimit: Int = 64 * 1024 * 1024, didExportPage: (Int) -> Void = { _ in }) throws -> Result {
        try Task.checkCancellation()
        guard destination.isFileURL, destination.pathExtension.lowercased() == "md" else { throw CocoaError(.fileWriteInvalidFileName) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".luma-session-" + UUID().uuidString + ".tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: temporary); try? out.close() }
        var result = Result()
        var written = 0
        func write(_ text: String) throws {
            let bytes = Data(text.utf8)
            try out.write(contentsOf: bytes); written += bytes.count
        }
        func append(_ messages: [String]) throws {
            for line in messages {
                try Task.checkCancellation()
                let split = line.firstIndex(of: "　")
                let role = split.map { String(line[..<$0]) } ?? target.source
                let value = split.map { String(line[line.index(after: $0)...]) } ?? line
                if written + value.utf8.count > outputLimit { result.limited = true; return }
                try write("## " + role + "\n\n" + value + "\n\n")
                result.messages += 1
            }
        }
        try write("# " + target.source + " 会话\n\n")
        switch target {
        case .local(let row):
            let (handle, _) = try SessionLibrary.opened(row, home: home)
            defer { try? handle.close() }
            var before = stat(), after = stat()
            guard fstat(handle.fileDescriptor, &before) == 0 else { throw CocoaError(.fileReadUnknown) }
            var next: SessionLibrary.Cursor? = .init()
            while let cursor = next, !result.limited {
                try Task.checkCancellation()
                if cursor.offset >= 128 * 1024 * 1024 { result.limited = true; break }
                let page = try SessionLibrary.page(row, from: cursor, home: home)
                try append(page.messages)
                didExportPage(result.messages)
                result.omitted += page.omitted
                next = page.next
            }
            let (current, _) = try SessionLibrary.opened(row, home: home)
            defer { try? current.close() }
            guard fstat(current.fileDescriptor, &after) == 0, UsageFileStamp(before) == UsageFileStamp(after) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        case .openCode(let row):
            guard OpenCodeSessions.validID(row.id) else { throw OpenCodeDatabase.ReadError.incompatible }
            let db = try OpenCodeDatabase(OpenCodeDatabase.url(home: home, environment: environment))
            guard sqlite3_exec(db.handle, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw OpenCodeDatabase.ReadError.unavailable }
            defer { sqlite3_exec(db.handle, "ROLLBACK", nil, nil, nil) }
            // One read transaction fixes pagination even if a running client appends new parts.
            let exists = try db.statement("SELECT 1 FROM session WHERE id=?1 LIMIT 1") { stmt in
                sqlite3_bind_text(stmt,1,row.id,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK
                    && sqlite3_step(stmt) == SQLITE_ROW
            }
            guard exists else { throw OpenCodeDatabase.ReadError.missing }
            let skipped = """
                SELECT COUNT(*) FROM (
                  SELECT id FROM part WHERE session_id=?1 AND (length(CAST(data AS BLOB))>1048576 OR NOT json_valid(data))
                  UNION ALL SELECT id FROM message WHERE session_id=?1 AND (length(CAST(data AS BLOB))>1048576 OR NOT json_valid(data))
                )
                """
            result.omitted = try db.statement(skipped) { query in
                guard sqlite3_bind_text(query,1,row.id,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_ROW else { throw OpenCodeDatabase.ReadError.unavailable }
                return Int(sqlite3_column_int64(query,0))
            }
            let completed = try OpenCodeSessions.streamConversation(id: row.id, database: db) { page in
                try append(page)
                didExportPage(result.messages)
                return !result.limited
            }
            result.limited = result.limited || !completed
        }
        if result.limited || result.omitted > 0 {
            try write("> 部分导出。略过超长或无效记录 " + String(result.omitted) + " 条。"
                      + (result.limited ? "已达到导出读取或写入上限。" : "") + "\n")
        }
        try out.synchronize()
        try Task.checkCancellation()
        guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
}
