import Darwin
import Foundation
import SQLite3

enum HistoryOpenCode {
    static func namespace(_ url:URL) -> String { "opencode:" + url.path + "\u{1f}" }
    static func fileStamp(_ url:URL) -> String {
        [url.path,url.path+"-wal"].map { path in
            var s = stat(); return lstat(path,&s) == 0 ? HistoryFiles.stamp(s) : "-"
        }.joined(separator:"|")
    }
    // OpenCode 2 stores user text on messages and streamed assistant text in ordinal parts.
    private struct Layout {
        let modern: Bool
        var sessions: String { modern ? "session_v2" : "session" }
        var messages: String { modern ? "session_message" : "message" }
        var parts: String { modern ? "session_part" : "part" }
        static func available(_ source: OpenCodeDatabase) throws -> [Self] {
            try source.statement("SELECT name FROM sqlite_master WHERE type='table' AND name IN ('session_v2','session') ORDER BY name DESC") { stmt in
                var layouts = [Self]()
                while true {
                    switch sqlite3_step(stmt) {
                    case SQLITE_DONE:
                        guard !layouts.isEmpty else { throw HistoryError.source }
                        return layouts
                    case SQLITE_ROW: layouts.append(Self(modern: HistorySQL.text(stmt,0) == "session_v2"))
                    default: throw HistoryError.source
                    }
                }
            }
        }
        static func containing(_ session: String, in source: OpenCodeDatabase) throws -> Self {
            for layout in try available(source) {
                let found = try source.statement("SELECT 1 FROM " + layout.sessions + " WHERE id=?") { stmt in
                    guard sqlite3_bind_text(stmt,1,session,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else { throw HistoryError.source }
                    return sqlite3_step(stmt) == SQLITE_ROW
                }
                if found { return layout }
            }
            throw HistoryError.changed
        }
    }
    static func collect(url:URL,db:HistorySQL,progress:inout HistoryProgress) throws {
        let stamp = "opencode-layout-2|" + url.path + "|" + fileStamp(url)
        let prefix = namespace(url), key = prefix
        if try db.rows("SELECT value FROM state WHERE key=?", [.text(key)],map:{ HistorySQL.text($0,0) }).first == stamp { return }
        let source:OpenCodeDatabase
        do { source = try OpenCodeDatabase(url,timed:false) }
        catch OpenCodeDatabase.ReadError.missing {
            try db.transaction {
                try db.write("DELETE FROM docs WHERE substr(key,1,length(?))=?",[.text(prefix),.text(prefix)])
                try db.write("INSERT OR REPLACE INTO state VALUES(?,?)",[.text(key),.text(stamp)])
            }
            return
        }
        guard sqlite3_exec(source.handle,"BEGIN",nil,nil,nil) == SQLITE_OK else { throw HistoryError.source }
        defer { sqlite3_exec(source.handle,"ROLLBACK",nil,nil,nil) }
        var sourceStat = stat()
        guard lstat(url.path,&sourceStat) == 0 else { throw HistoryError.source }
        let sourceIdentity = HistoryFiles.identity(sourceStat)
        var seen = Set<String>()
        for layout in try Layout.available(source) {
            try collectSessions(layout:layout,source:source,db:db,prefix:prefix,url:url,stamp:stamp,
                                sourceIdentity:sourceIdentity,progress:&progress,seen:&seen)
        }
        let existing = try db.rows("SELECT key FROM docs WHERE substr(key,1,length(?))=?", [.text(prefix),.text(prefix)]) { HistorySQL.text($0,0) }
        try db.transaction {
            for key in existing where !seen.contains(key) { try db.write("DELETE FROM docs WHERE key=?",[.text(key)]) }
            try db.write("INSERT OR REPLACE INTO state VALUES(?,?)",[.text(key),.text(stamp)])
        }
    }

    private static func collectSessions(layout: Layout,source:OpenCodeDatabase,db:HistorySQL,prefix:String,url:URL,stamp:String,
                                        sourceIdentity:String,progress:inout HistoryProgress,seen:inout Set<String>) throws {
        func hasClock(_ table:String) throws -> Bool {
            try source.statement("PRAGMA table_info(" + table + ")") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if HistorySQL.text(stmt,1) == "time_updated" { return true }
                }
                return false
            }
        }
        let dated = try hasClock(layout.parts) && hasClock(layout.messages)
        // OpenCode updates part timestamps during streaming, sometimes without touching
        // session.time_updated. Counts also capture deleted or newly added rows.
        let columns = dated ? """
            ,COALESCE(p.n,0),COALESCE(p.latest,0),COALESCE(m.n,0),COALESCE(m.latest,0)
            """ : ""
        let joins = dated ? """
            LEFT JOIN (SELECT session_id,COUNT(*) n,MAX(time_updated) latest FROM \(layout.parts) GROUP BY session_id) p ON p.session_id=s.id
            LEFT JOIN (SELECT session_id,COUNT(*) n,MAX(time_updated) latest FROM \(layout.messages) GROUP BY session_id) m ON m.session_id=s.id
            """ : ""
        let query = "SELECT s.id,s.title,s.directory,s.time_updated,s.time_archived IS NOT NULL " + columns + " FROM " + layout.sessions + " s " + joins
        try source.statement(query) { stmt in
            while true {
                try Task.checkCancellation()
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw HistoryError.source }
                let id = HistorySQL.text(stmt,0), docKey = prefix + id
                guard !id.isEmpty else { progress.skipped += 1; continue }
                if !seen.insert(docKey).inserted { continue }
                let modified = sqlite3_column_int64(stmt,3)
                let title = HistorySQL.text(stmt,1), project = usageDirectory(HistorySQL.text(stmt,2)) ?? ""
                let archived = sqlite3_column_int(stmt,4) != 0
                let signature = dated ? ([sourceIdentity,layout.sessions,String(modified),String(archived),url.path,title,project] + (5...8).map { String(sqlite3_column_int64(stmt,Int32($0))) }).joined(separator:"\u{1f}") : stamp
                let old = try db.rows("SELECT stamp FROM docs WHERE key=?",[.text(docKey)]) { HistorySQL.text($0,0) }.first
                if old != signature {
                    var doc = HistoryDoc(key:docKey,source:"OpenCode",session:id,title:title.isEmpty ? id : title,project:project,
                                         archived:archived,modified:Double(modified)/1000,stamp:signature)
                    try db.transaction {
                        try db.write("DELETE FROM docs WHERE key=?",[.text(docKey)])
                        try SessionHistoryStore.save(doc,db:db)
                        try db.prepare(SessionHistoryStore.insert) { insert in
                            try stream(id:id,in:source,layout:layout) { locator,field,body in
                                guard let field, let body else { doc.skipped += 1; return }
                                try SessionHistoryStore.index(body,doc:docKey,locator:locator,field:field,using:insert,db:db)
                            }
                        }
                        try SessionHistoryStore.save(doc,db:db)
                        try SessionHistoryStore.indexMetadata(doc,db:db)
                    }
                }
            }
        }
    }

    // Keep each record addressed by the source's immutable ID. Never page the
    // entire archive with OFFSET; sqlite3_step streams source rows individually.
    private static func stream(id:String, locator:String? = nil, in db:OpenCodeDatabase, layout:Layout,
                               consume:(String,String?,String?) throws -> Void) throws {
        let partKey = layout.modern ? "p.message_id || '#' || p.ordinal" : "p.id"
        let role = layout.modern ? "m.type" : "CASE WHEN json_valid(m.data) THEN json_extract(m.data,'$.role') END"
        let part = """
            SELECT \(partKey), CASE WHEN length(CAST(p.data AS BLOB))<=16777216 THEN p.data END, \(role)
            FROM \(layout.parts) p JOIN \(layout.messages) m ON m.id=p.message_id AND m.session_id=p.session_id
            WHERE p.session_id=?1
            """
        let message = """
            SELECT m.id, CASE WHEN length(CAST(m.data AS BLOB))<=16777216 THEN m.data END, \(layout.modern ? "m.type" : "''")
            FROM \(layout.messages) m WHERE m.session_id=?1
            """
        for (tag,base,pk) in [("p",part,partKey),("m",message,"m.id")] {
            if let locator, !locator.hasPrefix(tag + ":") { continue }
            let sql = locator == nil ? base : base + " AND " + pk + "=?2"
            try db.statement(sql) { s in
                guard sqlite3_bind_text(s,1,id,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else { throw HistoryError.source }
                if let locator {
                    let key = String(locator.dropFirst(2))
                    guard sqlite3_bind_text(s,2,key,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else { throw HistoryError.source }
                }
                while true {
                    try Task.checkCancellation()
                    switch sqlite3_step(s) {
                    case SQLITE_DONE: return
                    case SQLITE_ROW: break
                    default: throw HistoryError.source
                    }
                    let anchor = tag + ":" + HistorySQL.text(s,0)
                    guard let ptr = sqlite3_column_blob(s,1),
                          let value = try? JSONSerialization.jsonObject(with:Data(bytes:ptr,count:Int(sqlite3_column_bytes(s,1)))) as? [String:Any] else {
                        try consume(anchor,nil,nil); continue
                    }
                    if tag == "m" {
                        if layout.modern, HistorySQL.text(s,2) == "user", let text = value["text"] as? String, !text.isEmpty {
                            try consume(anchor, SessionSearchScope.conversation.rawValue,"你　" + text)
                        }
                        if let body = detail(value["error"]) { try consume(anchor,SessionSearchScope.errors.rawValue,body) }
                    } else if value["type"] as? String == "text",
                              value["synthetic"] as? Bool != true, value["ignored"] as? Bool != true,
                              let body = value["text"] as? String, !body.isEmpty {
                        let role = HistorySQL.text(s,2)
                        if role == "user" || role == "assistant" {
                            try consume(anchor,SessionSearchScope.conversation.rawValue,(role == "user" ? "你　" : "OpenCode　") + body)
                        }
                    } else if value["type"] as? String == "tool", let state = value["state"] as? [String:Any] {
                        let tool = (value["tool"] as? String ?? "工具") + "　"
                        if let args = detail(state["input"]) { try consume(anchor,SessionSearchScope.arguments.rawValue,tool+args) }
                        if state["status"] as? String == "error", let error = detail(state["error"]) {
                            try consume(anchor,SessionSearchScope.errors.rawValue,tool+error)
                        }
                    }
                }
            }
        }
    }
    static func original(_ hit:HistoryMatch, url:URL) throws -> String {
        let source = try OpenCodeDatabase(url)
        let layout = try Layout.containing(hit.doc.session, in:source)
        if hit.field == SessionHistoryStore.metadata {
            return try source.statement("SELECT COALESCE(NULLIF(title,''),id),directory,id FROM " + layout.sessions + " WHERE id=?") { s in
                guard sqlite3_bind_text(s,1,hit.doc.session,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
                      sqlite3_step(s) == SQLITE_ROW else { throw HistoryError.changed }
                return [HistorySQL.text(s,0),HistorySQL.text(s,1),HistorySQL.text(s,2)].filter { !$0.isEmpty }.joined(separator:"\n")
            }
        }
        var body:String?
        try stream(id:hit.doc.session,locator:hit.locator,in:source,layout:layout) { _,field,text in if field == hit.field { body = text } }
        guard let body else { throw HistoryError.changed }
        return body
    }
    private static func detail(_ value:Any?) -> String? {
        if let string = value as? String { return string }
        guard let value, JSONSerialization.isValidJSONObject(value), let bytes = try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys,.withoutEscapingSlashes]) else { return nil }
        return String(decoding:bytes,as:UTF8.self)
    }
}

extension SessionHistoryStore {
    func sync(home:URL = FileManager.default.homeDirectoryForCurrentUser,
              environment:[String:String] = ProcessInfo.processInfo.environment, profiles:[HistoryFiles.Profile] = HistoryFiles.Profile.registered()) throws -> HistoryProgress {
        let db = try open()
        var progress = HistoryProgress(), seen = Set<String>()
        let locations = HistoryFiles.locations(home,environment,profiles:profiles)
        for root in locations.files {
            try HistoryFiles.collect(root,db:db,progress:&progress,seen:&seen)
        }
        let existing = try db.rows("SELECT key FROM docs WHERE source<>'OpenCode'") { HistorySQL.text($0,0) }
        try db.transaction {
            for key in existing where !seen.contains(key) { try db.write("DELETE FROM docs WHERE key=?",[.text(key)]) }
        }
        let namespaces = Set(locations.databases.map(HistoryOpenCode.namespace))
        let previous = try db.rows("SELECT key FROM state UNION SELECT DISTINCT substr(key,1,instr(key,char(31))) FROM docs WHERE source='OpenCode'") { HistorySQL.text($0,0) }
        var discard = Set(previous).subtracting(namespaces)
        for url in locations.databases {
            do { try HistoryOpenCode.collect(url:url,db:db,progress:&progress) }
            catch is CancellationError { throw CancellationError() }
            catch let e as HistoryError where e == .cache { throw e }
            catch {
                progress.unreadable += 1; discard.insert(HistoryOpenCode.namespace(url))
            }
        }
        for key in discard {
            try db.transaction {
                try db.write("DELETE FROM docs WHERE substr(key,1,length(?))=?", [.text(key),.text(key)])
                try db.write("DELETE FROM state WHERE key=?", [.text(key)])
            }
        }
        let counts = try db.rows("SELECT count(*),COALESCE(sum(skipped),0),(SELECT COUNT(*) FROM lines) FROM docs") {
            (Int(sqlite3_column_int64($0,0)),Int(sqlite3_column_int64($0,1)),Int(sqlite3_column_int64($0,2)))
        }.first
        progress.documents = counts?.0 ?? 0; progress.skipped += counts?.1 ?? 0; progress.records = counts?.2 ?? 0
        return progress
    }
    func original(_ hit:HistoryMatch, home:URL = FileManager.default.homeDirectoryForCurrentUser,
                  environment:[String:String] = ProcessInfo.processInfo.environment, profiles:[HistoryFiles.Profile] = HistoryFiles.Profile.registered()) throws -> String {
        let locations = HistoryFiles.locations(home,environment,profiles:profiles)
        let text:String
        if hit.doc.source == "OpenCode" {
            guard let db = locations.databases.first(where:{ hit.doc.key == HistoryOpenCode.namespace($0) + hit.doc.session }) else { throw HistoryError.missing }
            text = try HistoryOpenCode.original(hit,url:db)
        } else { text = try HistoryFiles.original(hit,roots:locations.files) }
        guard HistoryFiles.hash(Data(text.utf8)) == hit.fingerprint else { throw HistoryError.changed }
        return text
    }
}

extension SessionHistoryStore {
    /// Resolve the original again at launch time. A saved search hit can outlive a
    /// profile, a replaced JSONL file, or a removed message in OpenCode.
    func resumeScript(_ hit: HistoryMatch, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      environment: [String: String] = ProcessInfo.processInfo.environment,
                      profiles: [HistoryFiles.Profile] = HistoryFiles.Profile.registered(),
                      temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
        _ = try original(hit, home: home, environment: environment, profiles: profiles)
        let doc = hit.doc, sources = HistoryFiles.locations(home, environment, profiles: profiles)
        let directory = usageDirectory(doc.project).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let modified = Date(timeIntervalSince1970: doc.modified)
        let target: SessionTarget, folder: URL
        if doc.source == "OpenCode" {
            guard let db = sources.databases.first(where: { HistoryOpenCode.namespace($0) + doc.session == doc.key }) else {
                throw HistoryError.source
            }
            target = .openCode(.init(id: doc.session, title: doc.title, directory: directory?.path ?? "", modified: modified, archived: doc.archived))
            folder = db.deletingLastPathComponent().deletingLastPathComponent()
        } else {
            guard let root = sources.files.first(where: {
                $0.source.rawValue == doc.source && historyPOSIXPath(doc.key).hasPrefix(historyPOSIXPath($0.url.path) + "/")
            }), let uuid = UUID(uuidString: doc.session) else { throw HistoryError.source }
            target = .local(.init(source: root.source, uuid: uuid, path: URL(fileURLWithPath: doc.key), modified: modified, archived: root.archived))
            folder = root.url.deletingLastPathComponent()
        }
        let isolated = historyPOSIXPath(folder.deletingLastPathComponent().path) == historyPOSIXPath(HistoryFiles.profileParent(home).path)
        return try SessionResumeScript.create(target: target, directory: directory, temporary: temporary, home: home,
                                              environment: environment, historyFolder: folder, isolated: isolated)
    }
}
