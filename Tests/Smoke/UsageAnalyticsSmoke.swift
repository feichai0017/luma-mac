import Foundation
import SQLite3
import Darwin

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
        precondition(chflags(root.appendingPathComponent(".codex/sessions/2026").path, UInt32(UF_HIDDEN)) == 0)
        precondition(chflags(root.appendingPathComponent(claudePath).path, UInt32(UF_HIDDEN)) == 0)
        _ = try file(".claude/projects/fixture/.ignored.jsonl", claude("skipped-dot-file", 500, date))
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
        // OpenCode 2 stores evidence on session_message, with type in a column and
        // provider/model inside the nested model. V1 and V2 can live in the same DB.
        sql(db, "CREATE TABLE session_v2(id TEXT PRIMARY KEY, directory TEXT)")
        sql(db, "CREATE TABLE session_message(id TEXT PRIMARY KEY, session_id TEXT, type TEXT, time_created INTEGER, data TEXT)")
        sql(db, "INSERT INTO session_v2 VALUES('s2','/fixture')")
        let v2 = #"{"model":{"providerID":"anthropic","id":"model-3"},"time":{"completed":\#(msec)},"tokens":{"input":16,"output":6,"reasoning":3,"cache":{"read":4,"write":1}},"cost":0}"#
        sql(db, "INSERT INTO session_message VALUES('a','s2','assistant',\(msec),'\(v2)'),('second','s2','assistant',\(msec),'\(v2)'),('new-user','s2','user',\(msec),'{}')")
        let mixed = try await ledger.report(days: 7, source: .opencode, now: now)
        precondition(!mixed.coverage[0].unavailable && mixed.totals.events == 2 && mixed.totals.total == 60 && mixed.totals.costedEvents == 2)
        // Pre-SQLite OpenCode wrote metadata per message, separate from content parts.
        let legacyHome = root.appendingPathComponent("legacy-opencode")
        let legacyPath = "legacy-opencode/.local/share/opencode/"
        let legacyFolder = legacyPath + "storage/message/ses_old/"
        let oldMessage: [String: Any] = ["id": "msg_old", "sessionID": "ses_old", "role": "assistant",
            "time": ["created": msec, "completed": msec], "modelID": "model-3", "providerID": "anthropic",
            "tokens": ["input": 16, "output": 6, "reasoning": 3, "cache": ["read": 4, "write": 1]], "cost": 0.023]
        func oldFile(_ name: String, _ object: [String: Any]) throws {
            _ = try file(legacyFolder + name + ".json", String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
        }
        try oldFile("msg_old", oldMessage)
        precondition(chflags(root.appendingPathComponent(legacyFolder).path, UInt32(UF_HIDDEN)) == 0)
        precondition(chflags(root.appendingPathComponent(legacyFolder + "msg_old.json").path, UInt32(UF_HIDDEN)) == 0)
        try oldFile("msg_user", ["role": "user", "id": "msg_user", "sessionID": "ses_old", "time": ["created": msec]])
        try oldFile("msg_done", ["role": "assistant", "id": "msg_done", "sessionID": "ses_old",
                                 "time": ["created": msec, "completed": msec]])
        let oldLedger = UsageLedger(home: legacyHome, environment: [:])
        let oldReport = try await oldLedger.report(days: 7, source: .opencode, now: now)
        precondition(oldReport.totals.total == 30 && oldReport.totals.recordedUSD == 0.023 && !oldReport.coverage[0].unavailable)
        precondition(oldReport.daily.flatMap(\.sources).contains { $0.state == .metered && $0.activityOnlyEvents == 1 })
        var migratedDB: OpaquePointer?
        precondition(sqlite3_open(root.appendingPathComponent(legacyPath + "opencode.db").path, &migratedDB) == SQLITE_OK)
        sql(migratedDB, "CREATE TABLE message(id TEXT PRIMARY KEY,time_created INTEGER,data TEXT)")
        sql(migratedDB, "INSERT INTO message VALUES('msg_old',\(msec),'\(oc)'),('msg_extra',\(msec),'\(oc)')")
        sqlite3_close(migratedDB)
        let migrated = try await oldLedger.report(days: 7, source: .opencode, now: now)
        precondition(migrated.totals.events == 2 && migrated.totals.total == 60 && migrated.totals.recordedUSD == 0.046)
        var staleCopy = oldMessage
        staleCopy["tokens"] = ["input": 900, "output": 40]
        try oldFile("msg_old", staleCopy)
        let corrected = try await oldLedger.report(days: 7, source: .opencode, now: now)
        precondition(corrected.totals.total == 60 && corrected.totals.recordedUSD == 0.046)
        try oldFile("msg_wrong", oldMessage)
        let corrupt = try await oldLedger.report(days: 7, source: .opencode, now: now)
        precondition(corrupt.totals.events == 2 && corrupt.coverage[0].unverifiedEvents == 1)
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

        // An isolated profile is identified by its registered, app-owned root. Copies in
        // default and isolated profiles contribute once and cannot prove account ownership.
        let suite = "usage-profiles-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = UUID(), ignore = UUID()
        let book = ["profiles": [[ "id":profile.uuidString, "source":"claudeStatus", "provider":"claude"],
                                 [ "id":ignore.uuidString, "source":"manual", "provider":"claude"]]]
        defaults.set(try JSONSerialization.data(withJSONObject: book), forKey: "accountBook.v1")
        let prefix = "Library/Application Support/Luma/QuotaProfiles/"
        let localRoot = prefix + profile.uuidString.lowercased()
        let activity = #"{"type":"assistant","timestamp":"\#(date)","message":{"id":"output-without-metering","model":"claude-test"}}"#
        _ = try file(localRoot + "/projects/q/meter.jsonl",
                     [claude("profile-only", 3, date), claude("msg-1", 4, date), activity].joined(separator: "\n"))
        _ = try file(prefix + ignore.uuidString.lowercased() + "/projects/q/manual.jsonl", claude("ignored", 100, date))
        let managed = UsageLedger(home: root, environment: [:], profileDefaults: defaults)
        let scoped = try await managed.report(days: 7, source: .claude, now: now)
        precondition(scoped.attributed.total == 20 && scoped.unattributed.total == 51 && scoped.totals.total == 71)
        precondition(scoped.profiles.count == 1 && scoped.profiles[0].id == profile && scoped.profiles[0].available)
        let publicReport = String(decoding: try JSONEncoder().encode(scoped), as: UTF8.self)
        precondition(!publicReport.lowercased().contains(profile.uuidString.lowercased()) && !publicReport.contains(localRoot))
        precondition(scoped.daily.flatMap(\.sources).contains { $0.activityOnlyEvents == 1 && $0.state == .metered })
        let absent = try await managed.report(days: 7, source: .harness, now: now)
        precondition(absent.daily.flatMap(\.sources).allSatisfy { $0.state == .unknown && $0.tokens == nil })
        let calendar = Calendar(identifier: .gregorian)
        let month = try await managed.month(containing: now, now: now, calendar: calendar)
        precondition(month.daily.count == calendar.component(.day, from: now))
        precondition(month.daily.allSatisfy { Set($0.sources.map(\.source)) == Set(UsageAnalyticsSource.allCases) })
        let previous = calendar.date(byAdding: .month, value: -1, to: now)!
        let lastMonth = try await managed.month(containing: previous, now: now, calendar: calendar)
        precondition(lastMonth.daily.count == calendar.range(of: .day, in: .month, for: previous)!.count)
        do { _ = try await managed.month(containing: calendar.date(byAdding: .month, value: 1, to: now)!, now: now, calendar: calendar)
            preconditionFailure("future month accepted")
        } catch UsageAnalyticsError.unsupportedPeriod {}

        // A changed registry must invalidate both cached calendar views immediately.
        let tracked = try await managed.heatmap(now: now, calendar: calendar)
        defaults.removeObject(forKey: "accountBook.v1")
        let untrackedMonth = try await managed.month(containing: now, now: now, calendar: calendar)
        let untrackedHeat = try await managed.heatmap(now: now, calendar: calendar)
        func claudeTokens(_ days: [UsageHeatmapDay]) -> Int64 {
            days.flatMap(\.sources).filter { $0.source == .claude }.compactMap(\.tokens).reduce(0, +)
        }
        precondition(untrackedMonth.profiles.isEmpty && claudeTokens(tracked.days) - claudeTokens(untrackedHeat.days) == 20)

        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let clock = iso.date(from: "2026-03-10T19:00:00Z")!
        let endDay = pacific.startOfDay(for: clock)
        let startDay = pacific.date(byAdding: .day, value: -181, to: endDay)!
        let modelHome = root.appendingPathComponent("calendar-models")
        let onMarch8 = "2026-03-08T12:00:00Z"
        var modelLines = (1...10).map { i in
            claude("model-\(i)", i, onMarch8).replacingOccurrences(of: "claude-test", with: "model-\(i)")
        }
        modelLines += [
            modelLines[3],
            claude("included-start", 1, iso.string(from: startDay)),
            claude("excluded-start", 1, iso.string(from: startDay.addingTimeInterval(-1))),
            claude("included-end", 2, iso.string(from: clock)),
            claude("excluded-end", 2, iso.string(from: clock.addingTimeInterval(1))),
            #"{"type":"assistant","timestamp":"2026-03-09T12:00:00Z","message":{"id":"no-meter","model":"assistant"}}"#
        ]
        _ = try file("calendar-models/.claude/projects/test/day.jsonl", modelLines.joined(separator: "\n"))
        let calendarLedger = UsageLedger(home: modelHome, environment: [:])
        let heat = try await calendarLedger.heatmap(now: clock, calendar: pacific)
        precondition(heat.days.count == 182 && heat.since == startDay && heat.through == clock)
        precondition(heat.days.first?.date == startDay && heat.days.last?.date == endDay)
        let gaps = zip(heat.days, heat.days.dropFirst()).map { $1.date.timeIntervalSince($0.date) }
        precondition(gaps.contains(23 * 3600) && gaps.contains(25 * 3600))
        precondition(claudeTokens(heat.days) == 18 + 225 + 19)
        precondition(heat.days.flatMap(\.sources).allSatisfy { $0.amounts == nil && $0.models.isEmpty })
        precondition(heat.coverage.first { $0.source == .claude }?.files == 1)
        let details = try await calendarLedger.month(containing: clock, now: clock, calendar: pacific)
        let meteredDay = details.daily[7].sources.first { $0.source == .claude }!
        let activityDay = details.daily[8].sources.first { $0.source == .claude }!
        let heatDay = heat.days.first { $0.date == details.daily[7].date }!.sources.first { $0.source == .claude }!
        precondition(meteredDay.tokens == heatDay.tokens && meteredDay.tokens == 225)
        precondition(meteredDay.amounts?.uncachedInput == 100 && meteredDay.amounts?.cacheRead == 50)
        precondition(meteredDay.amounts?.cacheWrite == 20 && meteredDay.amounts?.output == 55)
        precondition(meteredDay.models.map(\.model) == (3...10).reversed().map { "model-\($0)" })
        let largest = meteredDay.models[0].amounts
        precondition(largest.uncachedInput == 10 && largest.cacheRead == 5 && largest.cacheWrite == 2 && largest.output == 10)
        precondition(meteredDay.omittedModelRows == 2 && meteredDay.amounts?.events == 10)
        precondition(activityDay.state == .activityOnly && activityDay.amounts == nil && activityDay.models.isEmpty)
        let wire = String(decoding: try JSONEncoder().encode(heat), as: UTF8.self)
        precondition(!wire.contains("model-10") && !wire.contains(modelHome.path) && wire.utf8.count < 96 * 1024)

        let unrelated = String(repeating: "x", count: 2 * 1024 * 1024 + 128)
        try Data((unrelated + "\n" + codexLines).utf8).write(to: one)
        let capped = try await ledger.report(days: 7, source: .codex, now: now)
        precondition(capped.totals.total == 32 && capped.coverage[0].limited)
        do { _ = try await ledger.report(days: 5); preconditionFailure("invalid period accepted") }
        catch UsageAnalyticsError.unsupportedPeriod {}
        // Bounded scans continue past a large unchanged log and keep the parsing context
        // across chunks. A rewritten or appended log is freshly checked by file identity.
        let bigHome = root.appendingPathComponent("bounded")
        let padding = String(repeating: #"{"type":"response_item","payload":{"type":"message"}}"# + "\n", count: 47_000)
        let large = try file("bounded/.codex/sessions/data.jsonl", codexLines + "\n" + padding + codex(30, 18, 10, 6))
        let bounded = UsageLedger(home: bigHome, environment: [:], byteBudget: 2 * 1024 * 1024)
        let partial = try await bounded.report(days: 7, source: .codex, now: now)
        precondition(partial.coverage[0].limited && partial.totals.total == 32)
        let complete = try await bounded.report(days: 7, source: .codex, now: now)
        precondition(!complete.coverage[0].limited && complete.totals.total == 48)
        let warmedFile = try await bounded.report(days: 7, source: .codex, now: now)
        precondition(warmedFile.coverage[0].bytesRead == 0 && warmedFile.totals.total == 48)
        let grow = try FileHandle(forWritingTo: large)
        try grow.seekToEnd()
        try grow.write(contentsOf: Data(("\n" + codex(40, 22, 10, 4)).utf8))
        try grow.close()
        _ = try await bounded.report(days: 7, source: .codex, now: now)
        let appended = try await bounded.report(days: 7, source: .codex, now: now)
        precondition(appended.totals.total == 62 && !appended.coverage[0].limited)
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
