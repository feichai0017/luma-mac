import Foundation
import SQLite3

actor GatewayJournal {
    static let shared = GatewayJournal(url: FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("Luma/Gateway/requests.sqlite3"))
    static let changed = Notification.Name("Luma.GatewayJournal.changed")
    private let url: URL
    private var database: OpaquePointer?
    init(url: URL) { self.url = url }
    deinit { sqlite3_close(database) }

    private func open() throws -> OpaquePointer {
        if let database { return database }
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,nil) == SQLITE_OK, let db else {
            sqlite3_close(db); throw GatewayPoolError("无法打开本机请求记录。")
        }
        sqlite3_busy_timeout(db,1500)
        guard sqlite3_exec(db,"CREATE TABLE IF NOT EXISTS receipts (seq INTEGER PRIMARY KEY, record BLOB NOT NULL)",nil,nil,nil) == SQLITE_OK else {
            sqlite3_close(db); throw GatewayPoolError("无法建立请求记录。")
        }
        database = db
        return db
    }

    func append(_ record: GatewayReceipt) throws {
        let db = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db,"INSERT INTO receipts(record) VALUES(?)",-1,&statement,nil) == SQLITE_OK else { throw GatewayPoolError("无法保存请求记录。") }
        defer { sqlite3_finalize(statement) }
        let bytes = try JSONEncoder().encode(record)
        _ = bytes.withUnsafeBytes { sqlite3_bind_blob(statement,1,$0.baseAddress,Int32($0.count),unsafeBitCast(-1,to:sqlite3_destructor_type.self)) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw GatewayPoolError("无法写入请求记录。") }
        sqlite3_exec(db,"DELETE FROM receipts WHERE seq <= (SELECT max(seq)-2000 FROM receipts)",nil,nil,nil)
        NotificationCenter.default.post(name:Self.changed,object:nil)
    }

    func recent(limit: Int = 2000) throws -> [GatewayReceipt] {
        let db = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT record FROM receipts ORDER BY seq DESC LIMIT ?",-1,&statement,nil) == SQLITE_OK else { throw GatewayPoolError("无法读取请求记录。") }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement,1,Int32(min(2000,max(1,limit))))
        var result = [GatewayReceipt]()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(statement,0) else { continue }
            let data = Data(bytes:bytes,count:Int(sqlite3_column_bytes(statement,0)))
            result.append(try JSONDecoder().decode(GatewayReceipt.self,from:data))
        }
        return result
    }
}
