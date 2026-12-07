import Darwin
import Foundation
import SQLite3

final class OpenCodeDatabase {
    private final class Budget {
        let deadline: UInt64?
        init(timed: Bool) { deadline = timed ? DispatchTime.now().uptimeNanoseconds + 2_000_000_000 : nil }
    }
    private let budget: Budget
    let handle: OpaquePointer
    enum ReadError: Error { case missing, unavailable, incompatible }

    static func url(home: URL, environment: [String: String]) -> URL {
        let dataHome: URL
        if let path = environment["XDG_DATA_HOME"], path.hasPrefix("/") { dataHome = URL(fileURLWithPath: path) }
        else { dataHome = home.appendingPathComponent(".local/share") }
        return dataHome.appendingPathComponent("opencode/opencode.db")
    }

    init(_ url: URL, timed: Bool = true) throws {
        budget = Budget(timed: timed)
        let path = url.standardizedFileURL.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { throw ReadError.missing }
        guard [path, path + "-wal", path + "-shm", path + "-journal"].allSatisfy({ name in
            URL(fileURLWithPath: name).resolvingSymlinksInPath().standardizedFileURL.path == name
                && (!fm.fileExists(atPath: name) || UsageFileStamp.regular(name) != nil)
        }) else { throw ReadError.unavailable }
        var connection: OpaquePointer?
        guard sqlite3_open_v2(path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let connection else { sqlite3_close(connection); throw ReadError.unavailable }
        handle = connection
        sqlite3_busy_timeout(handle, 200)
        sqlite3_exec(handle, "PRAGMA query_only=ON", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        sqlite3_progress_handler(handle, 500, { pointer in
            guard let pointer else { return 1 }
            let deadline = Unmanaged<Budget>.fromOpaque(pointer).takeUnretainedValue().deadline
            return Task.isCancelled || deadline.map { DispatchTime.now().uptimeNanoseconds >= $0 } == true ? 1 : 0
        }, Unmanaged.passUnretained(budget).toOpaque())
    }

    deinit { sqlite3_close(handle) }

    func statement<T>(_ query: String, perform: (OpaquePointer) throws -> T) throws -> T {
        var cursor: OpaquePointer?
        guard sqlite3_prepare_v2(handle, query, -1, &cursor, nil) == SQLITE_OK, let cursor else { throw ReadError.incompatible }
        defer { sqlite3_finalize(cursor) }
        return try perform(cursor)
    }
}
