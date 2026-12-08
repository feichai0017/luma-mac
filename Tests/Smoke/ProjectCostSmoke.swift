import Foundation
import SQLite3

@main struct ProjectCostSmoke {
    static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let repo = root.appendingPathComponent("repo")
        let sub = repo.appendingPathComponent("service")
        for path in [repo.appendingPathComponent(".git"), sub] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = ISO8601DateFormatter()
        let now = date.date(from: "2026-03-24T12:00:00Z")!
        let recent = now.addingTimeInterval(-1)
        let old = date.date(from: "2026-03-01T12:00:00Z")!
        let previousMonth = date.date(from: "2026-02-28T12:00:00Z")!
        func make(_ path: String, _ rows: [[String: Any]]) throws {
            let dest = root.appendingPathComponent(path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            try Data(data.joined(separator: "\n").utf8).write(to: dest)
            try fm.setAttributes([.modificationDate: now], ofItemAtPath: dest.path)
        }
        let usage = ["input_tokens": 1000, "cached_input_tokens": 100, "output_tokens": 500]
        let cx: [[String: Any]] = [
            ["type":"session_meta","payload":["cwd":repo.path,"model_provider":"openai"]],
            ["type":"turn_context","payload":["turn_id":"s-turn","model":"gpt-4.1"]],
            ["type":"event_msg","timestamp":date.string(from:recent),"payload":["type":"token_count","info":["last_token_usage":usage,"total_token_usage":usage]]]
        ]
        try make(".codex/sessions/current.jsonl", cx)
        try make(".codex/archived_sessions/duplicate.jsonl", cx)
        func claude(_ id: String, _ cwd: String?, _ at: Date, _ model: String) -> [String: Any] {
            var row: [String:Any] = ["type":"assistant","timestamp":date.string(from:at),
                "message":["id":id,"model":model,"usage":["input_tokens":100,"output_tokens":50]]]
            row["cwd"] = cwd
            return row
        }
        try make(".claude/projects/sample/s.jsonl", [
            claude("old", sub.path, old, "claude-test"), claude("prev", repo.path, previousMonth, "claude-test"),
            claude("a", sub.path, recent, "unknown"), claude("b", nil, recent, "unknown"),
            claude("c", sub.path, recent, "claude-test"), claude("c", sub.path, recent, "claude-test"),
            claude("conflict", sub.path, recent, "unknown"), claude("conflict", root.path, recent, "unknown")
        ])
        let dburl = root.appendingPathComponent(".local/share/opencode/opencode.db")
        try fm.createDirectory(at: dburl.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        precondition(sqlite3_open(dburl.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ statement: String) {
            precondition(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        }
        sql("CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER,data TEXT)")
        sql("CREATE TABLE session(id TEXT PRIMARY KEY,directory TEXT)")
        sql("INSERT INTO session VALUES('s','\(sub.path.replacingOccurrences(of:"'",with:"''"))')")
        let oc = #"{"role":"assistant","providerID":"openai","modelID":"gpt-4.1","tokens":{"input":100,"output":50},"cost":0.005}"#
        let zero = oc.replacingOccurrences(of: "0.005", with: "0")
        sql("INSERT INTO message VALUES('mx','s',\(Int(recent.timeIntervalSince1970 * 1000)),'\(oc)'),('free','s',\(Int(recent.timeIntervalSince1970 * 1000)),'\(zero)')")
        let ledger = UsageLedger(home: root, environment: [:])
        let userRate = GatewayTariff(provider:.anthropic, model:"claude-test", input:1, cached:0, output:2, cacheWrite:nil)
        let suite = "project-cost-test." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let book = ProjectBudgets(defaults: prefs)
        let budget = ProjectBudget(dollars: 0.01, warningPercent: 80)
        try book.set(budget, for: repo.path)
        let persisted = try ProjectBudgets(defaults: prefs).snapshot()
        precondition(persisted[repo.path] == budget)
        let week = try await ledger.projectCosts(.week, rates:[userRate], budgets:persisted, now:now, calendar:cal)
        precondition(week.coverage.filter { [.codex, .claude, .opencode].contains($0.source) }.allSatisfy { !$0.limited && !$0.unavailable })
        precondition(week.coverage.filter { [.antigravity, .harness].contains($0.source) }.allSatisfy { $0.unavailable })
        let project = week.rows.first { $0.path == repo.path }!
        let scoped = ProjectCostQuery(report: week, directory: sub.path)
        precondition(scoped.hasUsage && scoped.amounts.events == project.range.events && scoped.amounts.unknown == 1)
        let payload = String(decoding: try JSONEncoder().encode(scoped), as: UTF8.self)
        precondition(!payload.contains(repo.path) && !payload.contains("models") && !payload.contains("null"))
        let absent = ProjectCostQuery(report: week, directory: "/fixture-with-no-accounted-usage")
        precondition(!absent.hasUsage && absent.amounts.recordedUSD == nil && absent.amounts.events == 0)
        precondition(week.rows.count == 2 && project.sources.count == 3)
        precondition(project.range.events == 5 && project.range.tokens == 2100)
        precondition(project.range.recordedUSD == 0.005 && project.range.unknown == 1)
        let estimate = (900.0*2 + 100*0.5 + 500*8 + 100 + 50*2)/1e6
        precondition(abs(project.range.estimatedUSD! - estimate) < 1e-12)
        precondition(project.month.events == 6 && week.rows.first { $0.path == nil }?.range.unknown == 2)
        precondition(budget.status(total: project.month.observedUSD) == .exceeded)
        precondition(budget.status(total: nil) == .unknown && budget.status(total: 0.008) == .approaching)
        let thirty = try await ledger.projectCosts(.thirty,rates:[],budgets:[:],now:now,calendar:cal)
        let wide = thirty.rows.first { $0.path == repo.path }!
        precondition(wide.range.events == 7 && wide.month.events == 6 && wide.month.unknown == 3)
        precondition(thirty.coverage.allSatisfy { $0.files == $0.reused })
        let month = try await ledger.projectCosts(.month,rates:[userRate],budgets:[:],now:now,calendar:cal)
        precondition(month.totals.events == 8)
        do { try book.set(.init(dollars:-3,warningPercent:40),for:repo.path); preconditionFailure() }
        catch is GatewayPoolError {}
        try book.set(nil, for: repo.path)
        let cleared = try book.snapshot()
        precondition(cleared.isEmpty)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<16 {
                group.addTask {
                    let independent = ProjectBudgets(defaults: UserDefaults(suiteName: suite)!)
                    try independent.set(budget, for: repo.appendingPathComponent("fixture-\(i)").path)
                }
            }
            try await group.waitForAll()
        }
        let simultaneous = try book.snapshot()
        precondition(simultaneous.count == 16)
        try make(".claude/projects/sample/rates.jsonl", [claude("official", sub.path, recent, "claude-sonnet-4-6")])
        let withClaude = try await ledger.projectCosts(.week, rates: [userRate], budgets: [:], now: now, calendar: cal)
        let charged = withClaude.rows.first { $0.path == repo.path }!
        precondition(abs(charged.range.estimatedUSD! - estimate - (100.0*3 + 50*15)/1e6) < 1e-12)
        print("PASS project costs: 3 clients, split reported/estimated/unknown, duplicate and conflicting cwd, Git subtree attribution, 7/30/calendar month, budget persistence and threshold.")
    }
}
