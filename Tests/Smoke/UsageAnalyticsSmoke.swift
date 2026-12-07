import Foundation
import SQLite3

@main struct UsageAnalyticsSmoke {
    static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let now = Date()
        let iso = ISO8601DateFormatter()
        let date = iso.string(from: now.addingTimeInterval(-90))
        let older = iso.string(from: now.addingTimeInterval(-14 * 86400))
        func file(_ path: String, _ content: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url, options: .atomic)
            return url
        }
        func sql(_ db: OpaquePointer?, _ command: String) {
            precondition(sqlite3_exec(db, command, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        }
        func claude(_ id: String, _ output: Int, _ at: String) -> String {
            #"{"type":"assistant","timestamp":"\#(at)","message":{"id":"\#(id)","model":"claude-test","content":"PRIVATE FIXTURE","usage":{"input_tokens":10,"cache_read_input_tokens":5,"cache_creation_input_tokens":2,"output_tokens":\#(output)}}}"#
        }
        func codex(_ totalInput: Int, _ totalOutput: Int, _ input: Int, _ output: Int) -> String {
            #"{"type":"event_msg","timestamp":"\#(date)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cached_input_tokens":4},"total_token_usage":{"input_tokens":\#(totalInput),"output_tokens":\#(totalOutput)}}}}"#
        }
        let codexLines = [#"{"type":"turn_context","payload":{"turn_id":"abc","model":"gpt-test"}}"#,
                          codex(10, 8, 10, 8), codex(10, 8, 10, 8), codex(20, 12, 10, 4)].joined(separator: "\n")
        let one = try file(".codex/sessions/2026/03/01/one.jsonl", codexLines)
        _ = try file(".codex/archived_sessions/forked.jsonl", codexLines)
        let invalid = #"{"type":"event_msg","timestamp":"\#(date)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"output_tokens":50}}}}"#
        _ = try file(".codex/sessions/no-id.jsonl", invalid)
        let claudePath = ".claude/projects/fixture/project.jsonl"
        _ = try file(claudePath, [claude("msg-1", 3, date), claude("msg-1", 6, date), claude("old", 7, older)].joined(separator: "\n"))
        _ = try file(".claude/projects/fixture/subagents/sub.jsonl", claude("msg-1", 6, date))
        let otherFile = try file("outside.jsonl", claude("symlink", 100, date))
        try fm.createSymbolicLink(at: root.appendingPathComponent(".claude/projects/fixture/linked.jsonl"), withDestinationURL: otherFile)
        let sqliteURL = root.appendingPathComponent(".local/share/opencode/opencode.db")
        try fm.createDirectory(at: sqliteURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        precondition(sqlite3_open(sqliteURL.path, &db) == SQLITE_OK)
        sql(db, "PRAGMA journal_mode=WAL")
        sql(db, "CREATE TABLE message(id TEXT PRIMARY KEY,time_created INTEGER,data TEXT)")
        let msec = Int64(now.addingTimeInterval(-90).timeIntervalSince1970 * 1000)
        let oc = #"{"role":"assistant","providerID":"anthropic","modelID":"model-3","tokens":{"input":16,"output":6,"reasoning":3,"cache":{"read":4,"write":1}},"cost":0.023}"#
        sql(db, "INSERT INTO message VALUES('a',\(msec),'\(oc)'),('u',\(msec),'{\"role\":\"user\",\"prompt\":\"PRIVATE FIXTURE\"}')")
        let ledger = UsageLedger(home: root, environment: [:])
        let first = try await ledger.report(days: 7, now: now)
        let a = first.totals
        precondition(a.events == 4 && a.uncachedInput == 38 && a.cacheRead == 17 && a.cacheWrite == 3 && a.output == 27, String(describing: first))
        precondition(a.recordedUSD == 0.023 && a.costedEvents == 1 && a.total == 85)
        precondition(first.models.count == 3 && first.daily.count == 7 && first.daily.reduce(0) { $0 + $1.amounts.total } == a.total)
        precondition(first.coverage.first { $0.source == .codex }?.unverifiedEvents == 1)
        let json = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
        precondition(!json.contains("PRIVATE FIXTURE") && !json.contains(root.path) && !json.contains("msg-1"))
        let wider = try await ledger.report(days: 30, now: now)
        precondition(wider.totals.total == 109 && wider.daily.count == 30 && wider.coverage.allSatisfy { $0.files == $0.reused })
        let filtered = try await ledger.report(days: 7, source: .claude, now: now)
        precondition(filtered.totals.events == 1 && filtered.totals.recordedUSD == nil)
        _ = try file(claudePath, claude("msg-1", 4, date) + "\n" + claude("msg-2", 11, date))
        let changed = try await ledger.report(days: 7, source: .claude, now: now)
        precondition(changed.totals.events == 2 && changed.totals.total == 51 && changed.coverage[0].reused == 1)
        sql(db, "UPDATE message SET data = json_set(data, '$.cost', 0) WHERE id='a'")
        let replaced = try await ledger.report(days: 7, source: .opencode, now: now)
        precondition(replaced.totals.recordedUSD == 0 && replaced.totals.costedEvents == 1)
        // Metadata and on-demand previews must be scoped to the chosen session.
        sql(db, "ALTER TABLE message ADD COLUMN session_id TEXT")
        sql(db, "CREATE TABLE session(id TEXT PRIMARY KEY,title TEXT,directory TEXT,time_updated INTEGER,time_archived INTEGER)")
        sql(db, "CREATE TABLE part(id TEXT PRIMARY KEY,message_id TEXT,session_id TEXT,time_created INTEGER,data TEXT)")
        sql(db, "INSERT INTO session VALUES ('ses_A1','Selected','/work/O''Brien',10000,NULL),('ses_B2','Archived','/work/b',9000,10000),('bad;id','bad','/b',11000,NULL)")
        sql(db, "UPDATE message SET session_id = 'ses_A1' WHERE id='a'")
        sql(db, "UPDATE message SET session_id = 'ses_B2' WHERE id='u'")
        sql(db, """
            INSERT INTO part VALUES
                ('p1','a','ses_A1',1000,'{"type":"text","text":"expected"}'),
                ('p2','a','ses_A1',2000,'{"type":"tool","text":"excluded"}'),
                ('p3','a','ses_A1',3000,'{"type":"text","synthetic":true,"text":"excluded"}'),
                ('p4','u','ses_B2',4000,'{"type":"text","text":"other session"}'),
                ('p5','u','ses_A1',5000,'{"type":"text","text":"mismatched session"}')
            """)
        let sessions = try OpenCodeSessions.scan(home: root, environment: [:])
        precondition(sessions.rows.map(\.id) == ["ses_A1", "ses_B2"] && sessions.rows[1].archived)
        precondition(sessions.rows[0].command == #"cd -- '/work/O'\''Brien' && opencode --session ses_A1"#)
        let page = try OpenCodeSessions.page(id:"ses_A1",number:0,home:root,environment:[:])
        precondition(!page.more && !page.messages.isEmpty)
        let preview = try OpenCodeSessions.preview(id: "ses_A1", home: root, environment: [:])
        precondition(preview == ["OpenCode　expected"])
        do {
            _ = try OpenCodeSessions.preview(id: "' OR 1=1", home: root, environment: [:])
            preconditionFailure("invalid id accepted")
        } catch OpenCodeDatabase.ReadError.incompatible {}
        sqlite3_close(db)

        let unrelated = String(repeating: "x", count: UsageLedger.fileCap + 128)
        try Data((unrelated + "\n" + codexLines).utf8).write(to: one)
        let capped = try await ledger.report(days: 7, source: .codex, now: now)
        precondition(capped.totals.total == 32 && capped.coverage[0].limited)
        do { _ = try await ledger.report(days: 5); preconditionFailure("invalid period accepted") }
        catch UsageAnalyticsError.unsupportedPeriod {}
        let cancelled = Task {
            try await Task.sleep(nanoseconds: 1_000_000)
            return try await ledger.report(days: 30, now: now)
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("cancel failed") } catch is CancellationError {}

        // Performance fixture uses a separate home, no real project or user files.
        let perfRoot = root.appendingPathComponent("performance", isDirectory: true)
        let lines = 300
        let count = 32
        for f in 0..<count {
            let body = (0..<lines).map { claude("b-\(f)-\($0)", 16, date) }.joined(separator: "\n")
            _ = try file("performance/.claude/projects/test/session-\(f).jsonl", body)
        }
        let perf = UsageLedger(home: perfRoot, environment: [:])
        func measure() async throws -> (Double, UsageAnalyticsReport) {
            let start = DispatchTime.now().uptimeNanoseconds
            let report = try await perf.report(days: 30, source: .claude, now: now)
            return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, report)
        }
        let (cold, c) = try await measure()
        let (warm, w) = try await measure()
        precondition(w.totals.events == count * lines && w.totals.total == c.totals.total && w.coverage[0].bytesRead == 0 && w.coverage[0].reused == count)
        print(String(format: "Usage analytics smoke passed. %d files, %d events, %d JSONL bytes, cold %.1f ms, warm %.1f ms (0 log bytes reread).",
                     count, count * lines, c.coverage[0].bytesRead, cold, warm))
    }
}
