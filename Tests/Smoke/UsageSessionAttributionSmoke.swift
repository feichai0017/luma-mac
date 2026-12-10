import Foundation

enum UsageSessionAttributionSmoke {
    static func run(home: URL) async throws {
        let fm = FileManager.default
        let agy = UUID(), dsh = UUID(), second = UUID()
        let suite = "luma-ownership-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let book = ["profiles": [[ "id": agy.uuidString, "source": "manual", "provider": "antigravity"],
                                 [ "id": dsh.uuidString, "source": "manual", "provider": "harness"],
                                 [ "id": second.uuidString, "source":"deepseek", "provider":"harness"]]]
        prefs.set(try JSONSerialization.data(withJSONObject: book), forKey: "accountBook.v1")
        let ledger = UsageLedger(home: home, environment: [:], profileDefaults: prefs)
        func check(_ condition: Bool, line: Int = #line) throws {
            if !condition { throw DatedAgentUsageSmoke.Failed(line: line) }
        }
        func reject(_ operation: () async throws -> Void, line: Int = #line) async throws {
            do { try await operation() } catch is UsageOwnershipFiles.Issue { return }
            throw DatedAgentUsageSmoke.Failed(line: line)
        }
        func write(_ name: String, rows: [[String: Any]]) throws {
            let file = home.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
            try data.write(to: file, options: .atomic)
        }
        let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 900)
        let session = UUID().uuidString.lowercased()
        func prompt(_ index: Int, _ delta: Int) -> [String: Any] {
            ["step_index": index, "created_at": ISO8601DateFormatter().string(from: base.addingTimeInterval(Double(delta))),
             "source":"MODEL", "status":"DONE", "type":"PLANNER_RESPONSE", "model":"fixture", "input_tokens": index, "output_tokens": 1]
        }
        try write(".gemini/antigravity-cli/brain/" + session + "/.system_generated/logs/transcript.jsonl",
                  rows: [prompt(1, -20), prompt(2, 10), prompt(3, 30), prompt(4, 50), prompt(5, 250)])
        let raw = try await ledger.sessionCandidates(source: .antigravity, days: 7)
        try check(raw.count == 1 && raw[0].profileID == nil && raw[0].amounts.total == 20)
        let store = UsageOwnershipFiles(home: home)
        try check(!fm.fileExists(atPath: store.folder.path))
        func event(_ address: String?, _ offset: Double, _ id: String? = nil) throws -> AntigravityObservedAccount? {
            var data = ["product":"antigravity", "conversation_id":id ?? session, "plan_tier":"Pro",
                        "conversation_title":"private-title", "transcript_path":"/private-details"]
            data["email"] = address
            return try AntigravityStatusEvidence.capture(JSONSerialization.data(withJSONObject: data), home: home, at: base.addingTimeInterval(offset))
        }
        let account = try event("Alice@example.invalid", 0)!
        let before = try await ledger.observedAntigravity(days: 7)
        try check(before.first?.amounts.total == 0 && before.first?.isCurrent == true)
        try check(try event("alice@example.invalid", 20)?.id == account.id)
        let other = try event("Bob@example.invalid", 40)!
        try check(try event("Bob@example.invalid", 60)?.id == other.id)
        _ = try event("Bob@example.invalid", 300)
        let observed = try await ledger.observedAntigravity(days: 7)
        try check(observed.count == 2 && observed[0].amounts.total == 5 && observed[1].amounts.total == 3)
        let anonymous = try await ledger.report(days: 7, source: .antigravity)
        try check(anonymous.attributed.total == 0 && anonymous.unattributed.total == 20)
        try await ledger.linkAntigravity(account.id, to: agy, expected: nil)
        try await reject { try await ledger.linkAntigravity(other.id, to: agy, expected: nil) }
        let linked = try await ledger.report(days: 7, source: .antigravity)
        try check(linked.attributed.total == 3 && linked.unattributed.total == 17 && linked.profiles.first?.id == agy)
        let groups = try await ledger.sessionCandidates(source: .antigravity, days: 7)
        try check(groups.count == 3)
        let automatic = groups.first { $0.profileID == agy }!
        try await reject { try await ledger.assignSession(automatic.id, source: .antigravity, to: nil, expected: agy, days: 7) }
        try await reject { try await ledger.assignSession(raw[0].id, source: .antigravity, to: agy, expected: nil, days: 7) }
        try await ledger.linkAntigravity(account.id, to: nil, expected: agy)
        _ = try event(nil, 310)
        try check(try AntigravityStatusEvidence.current(home: home) == nil)
        let id = UUID().uuidString.lowercased()
        let time = Int(base.timeIntervalSince1970 * 1000)
        let path = ".dsh/sessions/aa/" + id + "/session.v4.jsonl"
        func assistant(_ seq: Int) -> [String: Any] {
            ["type":"assistant/message", "time": time + seq, "seq":seq, "data":["step":seq,"turn":1,
                "usage":["inputTokens":10, "outputTokens":seq]]]
        }
        var history: [[String: Any]] = [["type":"session", "id":id, "version":4],
            ["type":"request/header", "seq":1, "time":time, "data":["header":["config":["provider":"deepseek-account", "model":"native"]]]],
            assistant(2)]
        try write(path, rows: history)
        let first = try await ledger.sessionCandidates(source: .harness, days: 30)[0]
        try check(first.amounts.total == 12 && first.provider == "deepseek-account")
        try await reject { try await ledger.assignSession(first.id, source: .harness, to: agy, expected: nil, days: 30) }
        try await ledger.assignSession(first.id, source: .harness, to: dsh, expected: nil, days: 30)
        try await reject { try await ledger.assignSession(first.id, source: .harness, to: second, expected: nil, days: 30) }
        history.append(assistant(3))
        try write(path, rows: history)
        let reread = UsageLedger(home: home, environment: [:], profileDefaults: prefs)
        let split = try await reread.sessionCandidates(source: .harness, days: 7)
        try check(split.count == 2 && split.first?.profileID == nil && split.first?.amounts.total == 13)
        let report = try await reread.report(days: 7, source: .harness)
        try check(report.attributed.total == 12 && report.unattributed.total == 13)
        let remote = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        for name in try fm.contentsOfDirectory(atPath: store.folder.path) {
            let file = store.folder.appendingPathComponent(name)
            let stored = try String(contentsOf: file, encoding: .utf8)
            try check((try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            for marker in [session, id, "Alice", "example.invalid", "private-title", "/private-details"] {
                try check(!stored.contains(marker) && !remote.contains(marker))
            }
        }
        try check(!remote.contains(dsh.uuidString) && !remote.contains(account.id))
        try await reread.assignSession(split.last!.id, source: .harness, to: nil, expected: dsh, days: 7)
        try check(try await reread.report(days: 7, source: .harness).attributed.total == 0)
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let plugin = ".dsh/storages/luma-usage/v1/"
        func extensionFile(_ name: String, rows: [[String: Any]]) throws {
            try write(plugin + name, rows: rows)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: home.appendingPathComponent(plugin + name).path)
        }
        let grant = UUID().uuidString
        let flag = home.appendingPathComponent("Library/Application Support/Luma/HarnessLaunch/account-observer-v1")
        func authorize(_ value: String) throws {
            try fm.createDirectory(at: flag.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: flag, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: flag.path)
        }
        func heartbeat(_ account: String?, at ms: Int) throws {
            let row: [String: Any] = ["v":1, "account":account as Any? ?? NSNull(), "observedMS":ms,
                                      "grantHash":HarnessStatusEvidence.digest(grant)]
            try extensionFile("current.json", rows: [row])
        }
        try authorize(grant)
        try heartbeat(a, at: time)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:]) == nil)
        let liveMS = Int(Date().timeIntervalSince1970 * 1000)
        try heartbeat(a, at: liveMS)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:])?.id == a)
        try check(try await reread.observedHarness(days: 7).first?.amounts.total == 0)
        func receipt(_ seq: Int, _ account: String, _ offset: Int = 0) -> [String: Any] {
            ["v":1, "account":account, "session":HarnessStatusEvidence.digest(id), "seq":seq,
             "settledMS":time + seq + offset, "provider":"deepseek-account"]
        }
        history.append(["type":"request/header", "seq":4, "time":time + 4,
                        "data":["header":["config":["provider":"openai", "model":"external"]]]])
        history.append(assistant(5))
        try write(path, rows: history)
        try extensionFile("events.jsonl", rows: [receipt(2, a), receipt(2, a), receipt(3, b, 1), receipt(5, a)])
        let usage = try await reread.observedHarness(days: 7)
        try check(usage.first { $0.id == a }?.amounts.total == 12 && usage.first { $0.id == b }?.amounts.total == 0)
        let desktopGrant = UUID().uuidString
        let desktopFlag = flag.deletingLastPathComponent().appendingPathComponent("desktop-account-observer-v1")
        try Data(desktopGrant.utf8).write(to: desktopFlag)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: desktopFlag.path)
        try extensionFile("current-desktop.json", rows: [["v": 1, "account": b, "observedMS": liveMS,
                                                          "grantHash": HarnessStatusEvidence.digest(desktopGrant)]])
        try check(try HarnessStatusEvidence.presence(.desktop, home: home, environment: [:])?.identity?.id == b)
        try check(try HarnessStatusEvidence.presence(.web, home: home, environment: [:])?.identity?.id == a)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:]) == nil)
        try extensionFile("events-desktop.jsonl", rows: [receipt(2, b)])
        let ambiguous = try await reread.observedHarness(days: 7)
        try check(ambiguous.allSatisfy { $0.amounts.events == 0 && $0.partial })
        try extensionFile("events-desktop.jsonl", rows: [receipt(2, a)])
        let shared = try await reread.observedHarness(days: 7)
        try check(shared.first { $0.id == a }?.amounts.total == 12)
        try fm.removeItem(at: desktopFlag)
        try check(try HarnessStatusEvidence.presence(.desktop, home: home, environment: [:]) == nil)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:])?.id == a)
        try await reread.linkHarness(a, to: dsh, expected: nil)
        try await reject { try await reread.linkHarness(b, to: dsh, expected: nil) }
        let native = try await reread.report(days: 7, source: .harness)
        try check(native.attributed.total == 12 && native.unattributed.total == 28 && native.totals.total == 40)
        try fm.removeItem(at: flag)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:]) == nil)
        try check(try await reread.report(days: 7, source: .harness).attributed.total == 12)
        try authorize(UUID().uuidString)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:]) == nil)
        try authorize(grant)
        try extensionFile("events.jsonl", rows: [receipt(2, a), receipt(2, b), receipt(2, a)])
        let conflict = try await reread.report(days: 7, source: .harness)
        try check(conflict.attributed.total == 0 && conflict.coverage.first?.limited == true)
        try await reread.linkHarness(a, to: nil, expected: dsh)
        try heartbeat(nil, at: liveMS)
        try check(try HarnessStatusEvidence.current(home: home, environment: [:]) == nil)
        try AntigravityStatusEvidence.clear(home: home)
        try check(try await reread.observedAntigravity(days: 7).isEmpty)
        print("PASS account-bound session snapshots, fresh turns, stale selections, status intervals, sign-out, privacy and unbinding")
    }
}
