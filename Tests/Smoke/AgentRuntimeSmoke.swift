import Foundation
import SQLite3

@main struct AgentRuntimeSmoke {
    static func main() throws {
        var sample = AgentProcessSample(sampledAt: Date())
        var agents: [String: AgentProcessSample.Row] = [:]
        func process(_ path: String, _ rss: Int64) {
            AgentRuntime.attribute(path: path, residentBytes: rss, rows: &agents, sample: &sample)
        }
        process("/Applications/Codex.app/Contents/MacOS/Codex", 200)
        process("/Applications/Codex.app/Contents/Frameworks/Codex Helper.app/Contents/MacOS/Codex Helper", 90)
        process("/bin/opencode", 95)
        process("/Users/user/.local/share/claude/versions/2.1.3", 10)
        process("/usr/bin/node", 15)
        process("/usr/bin/python3.12", 15)
        process("/work/Codex.app/not-a-bundle/node", 12)
        process("/bin/dsh", 5)
        process("/work/codex/other", 20)
        precondition(agents.count == 3 && agents["codex"]?.residentBytes == 290 && agents["codex"]?.processCount == 2)
        precondition(sample.sharedRuntimeProcesses == 3 && sample.otherProcesses == 2)
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let now = Date()
        let timestamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-10))
        let privateString = "private-marker-do-not-release"
        func log(_ relative: String, _ rows: [[String: Any]]) throws {
            let file = home.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for row in rows { data += try JSONSerialization.data(withJSONObject: row); data.append(10) }
            try data.write(to: file)
        }
        func codex(_ turn: String, _ elapsed: Int, _ first: Int) -> [String: Any] {
            ["type": "event_msg", "timestamp": timestamp, "payload": ["type": "task_complete", "turn_id": turn, "duration_ms": elapsed,
                "time_to_first_token_ms": first, "last_agent_message": privateString]]
        }
        try log(".codex/sessions/one.jsonl", [codex("private-turn-1", 2000, 200), codex("private-turn-2", 4000, 5000),
                                               ["type": "response_item", "timestamp": timestamp, "payload": ["type":"task_complete","turn_id":"other","duration_ms":500]]])
        try log(".codex/archived_sessions/duplicated.jsonl", [codex("private-turn-1", 2000, 200)])
        try log(".claude/projects/one.jsonl", [["type":"system","subtype":"turn_duration","durationMs":3500,"timestamp":timestamp,"uuid":"secret-uuid"]])
        let dbURL = OpenCodeDatabase.url(home: home, environment: [:])
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        precondition(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, "CREATE TABLE message(data TEXT)", nil, nil, nil) == SQLITE_OK)
        let tick = Int64(now.addingTimeInterval(-10).timeIntervalSince1970 * 1000)
        for (elapsed, tokens) in [(1000, "100"), (3000, "100"), (2000, "true"), (2000, "null"), (0, "999")] {
            let sql = """
                INSERT INTO message VALUES('{"role":"assistant","time":{"created":\(tick-Int64(elapsed)),"completed":\(tick)},"tokens":{"output":\(tokens)},"text":"\(privateString)"}')
                """
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(db)
        let timing = AgentRuntimeTiming.read(home: home, environment: [:], now: now)
        let c = timing[0], a = timing[1], o = timing[2]
        precondition(c.completedSamples == 2 && c.medianElapsedMilliseconds == 3000 && c.firstTokenSamples == 1 && c.medianFirstTokenMilliseconds == 200)
        precondition(c.rateSamples == 0 && c.outputTokensPerElapsedSecond == nil)
        precondition(a.completedSamples == 1 && a.medianElapsedMilliseconds == 3500 && a.medianFirstTokenMilliseconds == nil)
        precondition(o.completedSamples == 4 && o.medianElapsedMilliseconds == 2000 && o.rateSamples == 2 && o.outputTokensPerElapsedSecond == 50)
        let empty = AgentRuntimeTiming.read(home: home.appendingPathComponent("missing"), environment: [:], now: now)
        precondition(empty.allSatisfy { $0.unavailable && $0.completedSamples == 0 && $0.outputTokensPerElapsedSecond == nil })
        let report = AgentRuntime.snapshot(home: home, environment: [:])
        let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        for secret in [home.path, "secret-uuid", "private-turn", privateString, "last_agent_message", "pid"] {
            precondition(!json.contains(secret))
        }
        print("Agent runtime: process attribution, timing fields, deduplication, weighted rate, missing coverage and aggregate privacy passed")
    }
}
