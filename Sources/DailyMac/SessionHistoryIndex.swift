import Darwin
import Foundation
import SQLite3

private let historyTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// Foundation can present the same system temporary directory as /tmp or
// /private/tmp. Normalize only Apple's aliases before O_NOFOLLOW traversal.
func historyPOSIXPath(_ path:String) -> String {
    if path.hasPrefix("/tmp/") || path.hasPrefix("/var/") { return "/private" + path }
    return path
}

enum HistoryError: LocalizedError {
    case cache, source, changed, missing
    var errorDescription: String? {
        switch self {
        case .cache: return "无法读写本机历史索引。请检查磁盘空间与缓存目录权限。"
        case .source: return "部分来源不可读或格式不受支持。"
        case .changed: return "原记录已改变，请刷新索引后再打开。"
        case .missing: return "这条原始记录已不可用。"
        }
    }
}

struct HistoryDoc {
    var key: String
    var source: String
    var session: String
    var title: String
    var project: String
    var archived: Bool
    var modified: Double
    var stamp: String
    var offset: Int64 = 0
    var anchor = ""
    var skipped = 0
}

struct HistoryMatch: Identifiable {
    let id: Int64
    let doc: HistoryDoc
    let locator: String
    let field: String
    let snippet: String
    let fingerprint:String
}

struct HistoryProgress {
    var documents = 0
    var records = 0
    var skipped = 0
    var unreadable = 0
    var readBytes: Int64 = 0
}

enum HistoryArg {
    case text(String), number(Int64), real(Double)
}

final class HistorySQL {
    let db: OpaquePointer
    init(path: String, readOnly: Bool) throws {
        var handle: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(historyPOSIXPath(path), &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle); throw HistoryError.cache
        }
        db = handle
        sqlite3_busy_timeout(db, 3000)
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    }
    deinit { sqlite3_close(db) }
    static func text(_ stmt: OpaquePointer, _ i: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt,i) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr,count:Int(sqlite3_column_bytes(stmt,i))), as:UTF8.self)
    }
    func exec(_ sql: String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { try Task.checkCancellation(); throw HistoryError.cache }
    }
    func prepare<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&s,nil) == SQLITE_OK, let s else { throw HistoryError.cache }
        defer { sqlite3_finalize(s) }
        return try body(s)
    }
    func bind(_ s: OpaquePointer, _ args: [HistoryArg]) throws {
        sqlite3_reset(s); sqlite3_clear_bindings(s)
        for (i,arg) in args.enumerated() {
            let n = Int32(i + 1)
            let status: Int32
            switch arg {
            case .text(let v): status = sqlite3_bind_text(s,n,v,Int32(v.utf8.count),historyTransient)
            case .number(let v): status = sqlite3_bind_int64(s,n,v)
            case .real(let v): status = sqlite3_bind_double(s,n,v)
            }
            guard status == SQLITE_OK else { throw HistoryError.cache }
        }
    }
    func write(_ sql: String, _ args: [HistoryArg]) throws {
        try prepare(sql) { s in
            try bind(s,args)
            guard sqlite3_step(s) == SQLITE_DONE else { try Task.checkCancellation(); throw HistoryError.cache }
        }
    }
    func rows<T>(_ sql: String, _ args: [HistoryArg] = [], map: (OpaquePointer) throws -> T) throws -> [T] {
        try prepare(sql) { s in
            try bind(s,args)
            var result = [T]()
            while true {
                try Task.checkCancellation()
                switch sqlite3_step(s) {
                case SQLITE_ROW: result.append(try map(s))
                case SQLITE_DONE: return result
                default: try Task.checkCancellation(); throw HistoryError.cache
                }
            }
        }
    }
    func transaction<T>(_ action: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do { let result = try action(); try exec("COMMIT"); return result }
        catch { sqlite3_exec(db,"ROLLBACK",nil,nil,nil); throw error }
    }
}

struct SessionHistoryStore {
    let folder: URL
    static var local: Self {
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return Self(folder:cache.appendingPathComponent("org.lumaworkbench.DailyMac/SessionHistory-v1", isDirectory:true))
    }
    private var database: URL { folder.appendingPathComponent("history.sqlite") }
    private let sidecars = ["history.sqlite", "history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal"]

    private func validateFolder() throws {
        var st = stat()
        guard folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path,
              lstat(folder.path,&st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(),
              st.st_mode & 0o077 == 0 else { throw HistoryError.cache }
        for name in sidecars {
            let path = folder.appendingPathComponent(name).path
            if lstat(path,&st) != 0 { guard errno == ENOENT else { throw HistoryError.cache }; continue }
            guard st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1,
                  st.st_mode & 0o077 == 0 else { throw HistoryError.cache }
        }
    }
    func open(readOnly: Bool = false) throws -> HistorySQL {
        if !readOnly {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        }
        try validateFolder()
        if !readOnly {
            let fd = Darwin.open(database.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw HistoryError.cache }
            close(fd)
        }
        let conn = try HistorySQL(path:database.path, readOnly:readOnly)
        if readOnly { try conn.exec("PRAGMA temp_store=MEMORY"); return conn }
        try conn.exec("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA temp_store=MEMORY; PRAGMA synchronous=NORMAL")
        let version = try conn.rows("PRAGMA user_version") { sqlite3_column_int($0,0) }.first ?? -1
        guard version == 0 || version == 1 else { throw HistoryError.cache }
        if version == 0 {
            try conn.transaction {
                try conn.exec("""
                CREATE TABLE IF NOT EXISTS docs(key TEXT PRIMARY KEY,source TEXT,session TEXT,title TEXT,project TEXT,archived INTEGER,modified REAL,stamp TEXT,offset INTEGER,anchor TEXT,skipped INTEGER);
                CREATE TABLE IF NOT EXISTS lines(id INTEGER PRIMARY KEY,doc TEXT REFERENCES docs(key) ON DELETE CASCADE,locator TEXT,field TEXT,body TEXT,fold TEXT);
                CREATE INDEX IF NOT EXISTS lines_doc ON lines(doc);
                CREATE VIRTUAL TABLE IF NOT EXISTS history_fts USING fts5(fold,content='lines',content_rowid='id',tokenize='trigram');
                CREATE TRIGGER IF NOT EXISTS lines_insert AFTER INSERT ON lines BEGIN INSERT INTO history_fts(rowid,fold) VALUES(new.id,new.fold); END;
                CREATE TRIGGER IF NOT EXISTS lines_delete AFTER DELETE ON lines BEGIN INSERT INTO history_fts(history_fts,rowid,fold) VALUES('delete',old.id,old.fold); END;
                CREATE TABLE IF NOT EXISTS state(key TEXT PRIMARY KEY,value TEXT);
                PRAGMA user_version=1;
                """)
            }
        }
        return conn
    }
    func purge() throws {
        var st = stat()
        if lstat(folder.path, &st) != 0 { guard errno == ENOENT else { throw HistoryError.cache }; return }
        try validateFolder()
        for name in sidecars {
            if unlink(folder.appendingPathComponent(name).path) != 0 && errno != ENOENT { throw HistoryError.cache }
        }
        if rmdir(folder.path) != 0 && errno != ENOTEMPTY { throw HistoryError.cache }
    }
    static let docColumns = "d.key,d.source,d.session,d.title,d.project,d.archived,d.modified,d.stamp,d.offset,d.anchor,d.skipped"
    static func doc(_ s: OpaquePointer, start: Int32 = 0) -> HistoryDoc {
        func t(_ i:Int32) -> String { HistorySQL.text(s,start+i) }
        return HistoryDoc(key:t(0),source:t(1),session:t(2),title:t(3),project:t(4),archived:sqlite3_column_int(s,start+5) != 0,
                   modified:sqlite3_column_double(s,start+6),stamp:t(7),offset:sqlite3_column_int64(s,start+8),
                   anchor:t(9),skipped:Int(sqlite3_column_int64(s,start+10)))
    }
    static func save(_ d: HistoryDoc, db: HistorySQL) throws {
        try db.write("""
            INSERT INTO docs VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(key) DO UPDATE SET source=excluded.source,session=excluded.session,
            title=excluded.title,project=excluded.project,archived=excluded.archived,modified=excluded.modified,stamp=excluded.stamp,
            offset=excluded.offset,anchor=excluded.anchor,skipped=excluded.skipped
            """,[.text(d.key),.text(d.source),.text(d.session),.text(d.title),.text(d.project),.number(d.archived ? 1:0),
            .real(d.modified),.text(d.stamp),.number(d.offset),.text(d.anchor),.number(Int64(d.skipped))])
    }
    static let metadata = "会话信息"
    static let insert = "INSERT INTO lines(doc,locator,field,body,fold) VALUES(?,?,?,?,?)"
    static func fold(_ s: String) -> String {
        s.folding(options:.caseInsensitive,locale:Locale(identifier:"en_US_POSIX")).precomposedStringWithCanonicalMapping
    }
    static func index(_ body:String, doc:String, locator:String, field:String, using stmt:OpaquePointer, db:HistorySQL) throws {
        guard !body.isEmpty else { return }
        try db.bind(stmt,[.text(doc),.text(locator),.text(field),.text(body),.text(fold(body))])
        guard sqlite3_step(stmt) == SQLITE_DONE else { try Task.checkCancellation(); throw HistoryError.cache }
    }
    static func indexMetadata(_ doc:HistoryDoc, db:HistorySQL) throws {
        try db.write("DELETE FROM lines WHERE doc=? AND field=?",[.text(doc.key),.text(metadata)])
        try db.prepare(insert) { try index([doc.title,doc.project,doc.session].filter { !$0.isEmpty }.joined(separator:"\n"),
                                         doc:doc.key,locator:"",field:metadata,using:$0,db:db) }
    }
    func search(_ needle:SessionNeedle, source:String = "", project:String = "", field:String = "",
                offset:Int = 0, limit:Int = 41) throws -> [HistoryMatch] {
        guard !needle.text.isEmpty else { return [] }
        let db = try open(readOnly:true)
        let folded = Self.fold(needle.text)
        let grams = folded.unicodeScalars.count >= 3 && !folded.contains("\0")
        var terms = [String](), args = [HistoryArg]()
        if grams {
            terms.append("history_fts MATCH ?")
            args.append(.text("\"" + folded.replacingOccurrences(of:"\"",with:"\"\"") + "\""))
        }
        terms.append(needle.sensitive ? "instr(l.body,?)>0" : "instr(l.fold,?)>0")
        args.append(.text(needle.sensitive ? needle.text : folded))
        if !source.isEmpty { terms.append("d.source=?"); args.append(.text(source)) }
        if !project.isEmpty { terms.append("instr(lower(d.project),lower(?))>0"); args.append(.text(project)) }
        if !field.isEmpty { terms.append("l.field=?"); args.append(.text(field)) }
        let join = grams ? "history_fts JOIN lines l ON l.id=history_fts.rowid" : "lines l"
        let sql = "SELECT " + Self.docColumns + ",l.id,l.locator,l.field,l.body FROM " + join +
            " JOIN docs d ON d.key=l.doc WHERE " + terms.joined(separator:" AND ") +
            " ORDER BY d.modified DESC,d.key,l.id LIMIT ? OFFSET ?"
        args += [.number(Int64(limit)),.number(Int64(offset))]
        return try db.rows(sql,args) { s in
            let body = HistorySQL.text(s,14)
            let preview = needle.range(in:body).map { needle.snippet(body,$0) } ?? String(body.prefix(100))
            return HistoryMatch(id:sqlite3_column_int64(s,11),doc:Self.doc(s),locator:HistorySQL.text(s,12),
                                field:HistorySQL.text(s,13),snippet:preview,fingerprint:HistoryFiles.hash(Data(body.utf8)))
        }
    }
}
