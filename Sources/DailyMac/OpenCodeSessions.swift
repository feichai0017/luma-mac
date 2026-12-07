import Foundation
import SQLite3

struct OpenCodeSession: Sendable, Identifiable {
    let id: String
    let title: String
    let directory: String
    let modified: Date
    let archived: Bool

    var command: String {
        if directory.isEmpty { return "opencode --session " + id }
        let quoted = "'" + directory.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "cd -- \(quoted) && opencode --session \(id)"
    }
}

struct OpenCodeSessionIndex: Sendable {
    var rows: [OpenCodeSession] = []
    var limited = false
}

enum OpenCodeSessions {
    static func validID(_ id: String) -> Bool {
        guard id.hasPrefix("ses_"), (5...128).contains(id.utf8.count) else { return false }
        return id.utf8.dropFirst(4).allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }
    }

    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     environment: [String: String] = ProcessInfo.processInfo.environment) throws -> OpenCodeSessionIndex {
        let db = try OpenCodeDatabase(OpenCodeDatabase.url(home: home, environment: environment))
        let query = """
            SELECT substr(id, 1, 129), substr(title, 1, 180), substr(directory, 1, 4097),
                   time_updated, time_archived IS NOT NULL FROM session
            ORDER BY time_updated DESC, id DESC LIMIT 501
            """
        return try db.statement(query) { cursor in
            var index = OpenCodeSessionIndex()
            var seen = 0
            while true {
                try Task.checkCancellation()
                let status = sqlite3_step(cursor)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw OpenCodeDatabase.ReadError.unavailable }
                seen += 1
                if seen > 500 { index.limited = true; break }
                guard let id = text(cursor, 0), validID(id) else { continue }
                let directory = usageDirectory(text(cursor, 2)) ?? ""
                let time = sqlite3_column_int64(cursor, 3)
                guard time > 0 else { continue }
                let title = String((text(cursor, 1) ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
                index.rows.append(OpenCodeSession(id: id, title: title.isEmpty ? id : title, directory: directory,
                                                   modified: Date(timeIntervalSince1970: Double(time) / 1000),
                                                   archived: sqlite3_column_int(cursor, 4) != 0))
            }
            return index
        }
    }

    static func preview(id: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> [String] {
        guard validID(id) else { throw OpenCodeDatabase.ReadError.incompatible }
        let db = try OpenCodeDatabase(OpenCodeDatabase.url(home: home, environment: environment))
        // Limit the set of parts before projecting text and only join messages of the selected session.
        let query = """
            WITH recent AS (
                SELECT id, message_id, time_created FROM part WHERE session_id=?1
                ORDER BY time_created DESC, id DESC LIMIT 96
            )
            SELECT CASE WHEN length(CAST(m.data AS BLOB)) <= 1048576 AND json_valid(m.data)
                        THEN json_extract(m.data, '$.role') END,
                   CASE WHEN length(CAST(p.data AS BLOB)) <= 1048576 AND json_valid(p.data)
                        THEN CASE WHEN json_extract(p.data, '$.type')='text'
                            AND COALESCE(json_extract(p.data, '$.synthetic'),0)=0
                            AND COALESCE(json_extract(p.data, '$.ignored'),0)=0
                            THEN substr(json_extract(p.data, '$.text'), 1, 1600) END END
            FROM recent r JOIN part p ON p.id=r.id JOIN message m ON m.id=r.message_id
            WHERE p.session_id=?1 AND m.session_id=?1 ORDER BY r.time_created DESC, r.id DESC
            """
        return try db.statement(query) { cursor in
            guard sqlite3_bind_text(cursor, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw OpenCodeDatabase.ReadError.unavailable
            }
            var result: [String] = []
            while result.count < 24 {
                try Task.checkCancellation()
                let status = sqlite3_step(cursor)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw OpenCodeDatabase.ReadError.unavailable }
                guard let role = text(cursor, 0), role == "assistant" || role == "user",
                      let content = text(cursor, 1), !content.isEmpty else { continue }
                result.append((role == "user" ? "你　" : "OpenCode　") + content)
            }
            return result.reversed()
        }
    }

    enum Field: String, CaseIterable { case conversation = "对话正文", arguments = "工具参数", errors = "错误信息" }

    static func activity(id: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         environment: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date()) throws -> String {
        guard validID(id) else { throw OpenCodeDatabase.ReadError.incompatible }
        let db = try OpenCodeDatabase(OpenCodeDatabase.url(home: home, environment: environment))
        let sql = """
            WITH recent_parts AS (
                SELECT data, time_created FROM part WHERE session_id=?1 ORDER BY time_created DESC, id DESC LIMIT 64
            ), recent_messages AS (
                SELECT data, time_created FROM message WHERE session_id=?1 ORDER BY time_created DESC,id DESC LIMIT 32
            ), events AS (
                SELECT COALESCE(json_extract(data,'$.state.time.end'),json_extract(data,'$.state.time.start'),time_created) AS stamp,
                       CASE WHEN json_extract(data,'$.tool')='question' AND json_extract(data,'$.state.status') IN ('pending','running') THEN '等待输入'
                            WHEN json_extract(data,'$.state.status') IN ('pending','running','completed','error') THEN '运行中' END AS phase
                FROM recent_parts WHERE CASE WHEN length(CAST(data AS BLOB))<=1048576 AND json_valid(data)
                     THEN json_extract(data,'$.type')='tool' ELSE 0 END
                UNION ALL
                SELECT COALESCE(json_extract(data,'$.time.completed'),time_created) AS stamp,
                     CASE WHEN json_extract(data,'$.finish') IN ('stop','length','content-filter') OR json_type(data,'$.error')='object' THEN '已结束' END
                FROM recent_messages WHERE CASE WHEN length(CAST(data AS BLOB))<=1048576 AND json_valid(data)
                     THEN json_extract(data,'$.role')='assistant' ELSE 0 END
            )
            SELECT phase,stamp FROM events WHERE phase IS NOT NULL ORDER BY stamp DESC, (phase='已结束') DESC LIMIT 1
            """
        return try db.statement(sql) { cursor in
            guard sqlite3_bind_text(cursor,1,id,-1,unsafeBitCast(-1,to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw OpenCodeDatabase.ReadError.unavailable }
            let status = sqlite3_step(cursor)
            if status == SQLITE_DONE { return "未知" }
            guard status == SQLITE_ROW, let phase = text(cursor,0) else { throw OpenCodeDatabase.ReadError.unavailable }
            let age = now.timeIntervalSince1970 - Double(sqlite3_column_int64(cursor,1)) / 1000
            return phase == "已结束" || (0...300).contains(age) ? phase : "未知（活动记录过期）"
        }
    }

    struct TextPage {
        var messages: [String] = []
        var more = false
    }

    private static let conversationQuery = """
            SELECT json_extract(m.data,'$.role'), json_extract(p.data,'$.text')
            FROM part p JOIN message m ON p.message_id=m.id AND m.session_id=p.session_id
            WHERE p.session_id=?1 AND
                CASE WHEN length(CAST(m.data AS BLOB))<=1048576 AND json_valid(m.data)
                    THEN json_extract(m.data,'$.role') IN ('user','assistant') ELSE 0 END AND
                CASE WHEN length(CAST(p.data AS BLOB))<=1048576 AND json_valid(p.data)
                    THEN json_extract(p.data,'$.type')='text' AND json_type(p.data,'$.text')='text'
                        AND COALESCE(json_extract(p.data,'$.synthetic'),0)=0
                        AND COALESCE(json_extract(p.data,'$.ignored'),0)=0 ELSE 0 END
            ORDER BY p.time_created,p.id
            """

    // Hold one read transaction while emitting bounded pages, including long transcripts.
    static func streamConversation(id: String, database: OpenCodeDatabase,
                                   consume: ([String]) throws -> Bool) throws -> Bool {
        guard validID(id) else { throw OpenCodeDatabase.ReadError.incompatible }
        return try database.statement(conversationQuery) { cursor in
            guard sqlite3_bind_text(cursor,1,id,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw OpenCodeDatabase.ReadError.unavailable
            }
            var page: [String] = []
            var bytes = 0
            while true {
                try Task.checkCancellation()
                let status = sqlite3_step(cursor)
                if status == SQLITE_DONE {
                    return page.isEmpty ? true : try consume(page)
                }
                if status == SQLITE_INTERRUPT {
                    try Task.checkCancellation()
                    if !page.isEmpty { _ = try consume(page) }
                    return false
                }
                guard status == SQLITE_ROW, let role = text(cursor,0), let body = text(cursor,1) else {
                    throw OpenCodeDatabase.ReadError.unavailable
                }
                page.append((role == "user" ? "你　" : "OpenCode　") + body)
                bytes += body.utf8.count
                if page.count >= 16 || bytes >= 128 * 1024 {
                    guard try consume(page) else { return false }
                    page.removeAll(keepingCapacity: true); bytes = 0
                }
            }
        }
    }

    static func page(id:String, number:Int, home:URL = FileManager.default.homeDirectoryForCurrentUser,
                     environment:[String:String] = ProcessInfo.processInfo.environment, field: Field = .conversation) throws -> TextPage {
        guard validID(id), (0...1_000_000).contains(number) else { throw OpenCodeDatabase.ReadError.incompatible }
        let db = try OpenCodeDatabase(OpenCodeDatabase.url(home:home,environment:environment))
        let query: String
        switch field {
        case .conversation:
            query = conversationQuery + " LIMIT 17 OFFSET ?2"
        case .arguments, .errors:
            let condition = field == .arguments ? "json_type(p.data,'$.state.input') IN ('object','array','text')" : "json_extract(p.data,'$.state.status')='error' AND json_type(p.data,'$.state.error') IS NOT NULL"
            let value = field == .arguments ? "json_extract(p.data,'$.state.input')" : "json_extract(p.data,'$.state.error')"
            let messageErrors = field == .errors ? """
                UNION ALL SELECT time_created,id,'assistant',CAST(json_extract(data,'$.error') AS TEXT)
                FROM message WHERE session_id=?1 AND CASE WHEN length(CAST(data AS BLOB))<=1048576 AND json_valid(data)
                    THEN json_type(data,'$.error') IN ('object','text') ELSE 0 END
                """ : ""
            query = """
                SELECT role, detail FROM (
                    SELECT p.time_created AS stamp,p.id AS key,'assistant' AS role,
                           COALESCE(json_extract(p.data,'$.tool'),'工具') || '　' || \(value) AS detail
                    FROM part p JOIN message m ON p.message_id=m.id AND m.session_id=p.session_id
                    WHERE p.session_id=?1 AND CASE WHEN length(CAST(p.data AS BLOB))<=1048576 AND json_valid(p.data)
                        THEN json_extract(p.data,'$.type')='tool' AND \(condition) ELSE 0 END
                    \(messageErrors)
                ) ORDER BY stamp,key LIMIT 17 OFFSET ?2
                """
        }
        return try db.statement(query) { cursor in
            guard sqlite3_bind_text(cursor,1,id,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
                  sqlite3_bind_int64(cursor,2,Int64(number*16)) == SQLITE_OK else { throw OpenCodeDatabase.ReadError.unavailable }
            var page = TextPage()
            while true {
                try Task.checkCancellation()
                let code = sqlite3_step(cursor)
                if code == SQLITE_DONE { return page }
                guard code == SQLITE_ROW else { throw OpenCodeDatabase.ReadError.unavailable }
                if page.messages.count == 16 { page.more = true; return page }
                guard let role = text(cursor,0), let part = text(cursor,1) else { throw OpenCodeDatabase.ReadError.incompatible }
                page.messages.append((role == "user" ? "你　" : "OpenCode　")+part)
            }
        }
    }

    private static func text(_ cursor: OpaquePointer, _ field: Int32) -> String? {
        guard sqlite3_column_type(cursor, field) == SQLITE_TEXT, let pointer = sqlite3_column_text(cursor, field) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(cursor, field))), encoding: .utf8)
    }
}
