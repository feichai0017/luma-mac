import Foundation
import SQLite3
import Darwin

@main struct DatedAgentUsageSmoke {
    struct Failed: Error { let line: Int }
    static func check(_ condition: @autoclosure () -> Bool, _ line: Int = #line) throws {
        if !condition() { throw Failed(line: line) }
    }
    static func main() async throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let now = Date(), yesterday = now.addingTimeInterval(-86_400)
        let t = Int(yesterday.timeIntervalSince1970 * 1000), day = ISO8601DateFormatter().string(from: yesterday)
        let fileManager = FileManager.default
        func write(_ path: String, _ rows: [[String:Any]]) throws {
            let file = home.appendingPathComponent(path)
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let lines = try rows.map { try JSONSerialization.data(withJSONObject: $0) }
            try lines.reduce(into: Data()) { $0.append($1); $0.append(10) }.write(to: file)
        }
        func report(_ source: UsageAnalyticsSource) throws -> ([UsageObservation], UsageCoverage) {
            var info = UsageCoverage(source: source)
            let rows = try UsageAgentSources.read(source: source, home: home, environment: [:], since: yesterday.addingTimeInterval(-86400), now: now, info: &info)
            return (rows, info)
        }
        let conv = home.appendingPathComponent(".gemini/antigravity-cli/conversations")
        try fileManager.createDirectory(at: conv, withIntermediateDirectories: true)
        let dbFile = conv.appendingPathComponent(UUID().uuidString + ".db")
        try check(!UsageAntigravityEvents.confirmedEmpty(dbFile) && !fileManager.fileExists(atPath: dbFile.path))
        let missing = try report(.antigravity)
        try check(missing.1.unavailable)
        func sql(_ statement: String) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(dbFile.path, &db) == SQLITE_OK, sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { throw Failed(line: #line) }
        }
        try sql("PRAGMA user_version=1; CREATE TABLE steps(idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB); CREATE TABLE gen_metadata(idx INTEGER, data BLOB, size INTEGER)")
        let beforeRead = try Data(contentsOf: dbFile), beforeNames = try fileManager.contentsOfDirectory(atPath: conv.path)
        let empty = try report(.antigravity)
        try check(empty.0.isEmpty && !empty.1.limited && !empty.1.unavailable && empty.1.files == 1)
        let afterRead = try Data(contentsOf: dbFile), afterNames = try fileManager.contentsOfDirectory(atPath: conv.path)
        try check(afterRead == beforeRead && afterNames == beforeNames)
        let wal = URL(fileURLWithPath: dbFile.path + "-wal")
        try Data([0,1,2]).write(to: wal)
        try check(!UsageAntigravityEvents.confirmedEmpty(dbFile))
        try fileManager.removeItem(at: wal)
        try sql("INSERT INTO gen_metadata VALUES (0, X'00', 1)")
        let hasMetadata = try report(.antigravity)
        try check(hasMetadata.1.limited && hasMetadata.0.isEmpty)
        try sql("DELETE FROM gen_metadata; INSERT INTO steps(idx) VALUES (1)")
        try check(!UsageAntigravityEvents.confirmedEmpty(dbFile))
        try sql("DELETE FROM steps; PRAGMA user_version=2")
        try check(!UsageAntigravityEvents.confirmedEmpty(dbFile))
        try Data("broken".utf8).write(to: dbFile)
        try check(!UsageAntigravityEvents.confirmedEmpty(dbFile))
        let id = UUID().uuidString
        let stem = "/brain/" + id + "/.system_generated/logs/"
        let planner: [String: Any] = ["source":"MODEL","step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","model":"example","created_at":day,"input_tokens":10,"cache_read_tokens":7,"output_tokens":5]
        var noMeter = planner
        noMeter["step_index"] = 5
        noMeter.removeValue(forKey: "output_tokens")
        let checkpoint: [String: Any] = ["source":"SYSTEM","step_index":6,"type":"CHECKPOINT","status":"DONE","created_at":day,"input_tokens":3,"output_tokens":1]
        let modelPrompt: [String: Any] = ["source":"USER_EXPLICIT","step_index":2,"type":"USER_INPUT","status":"DONE","created_at":day,"content":"<USER_REQUEST>review this project</USER_REQUEST>"]
        var slash = modelPrompt; slash["step_index"] = 3; slash["content"] = "<USER_REQUEST> /help </USER_REQUEST>"
        for root in ["antigravity","antigravity-cli"] {
            try write(".gemini/" + root + stem + "transcript.jsonl", [modelPrompt, slash, planner, planner, noMeter, checkpoint])
            try write(".gemini/" + root + stem + "transcript_full.jsonl", [planner])
            try check(chflags(home.appendingPathComponent(".gemini/" + root + "/brain/" + id).path, UInt32(UF_HIDDEN)) == 0)
        }
        try write(".gemini/antigravity-cli/history.jsonl", [["type":"slash_command","timestamp":t,"workspace":"/private/tmp/fixture"],["type":"prompt","timestamp":t+1]])
        let opaque = ".gemini/antigravity-ide/conversations/" + UUID().uuidString + ".db"
        try write(opaque, [])
        let (a, ac) = try report(.antigravity)
        try check(a.count == 5 && a.filter(\.activityOnly).count == 3)
        try check(a.reduce(0) { $0 + $1.amounts.total } == 26 && ac.limited && !ac.unavailable)

        let h = "repository-20261208", path = ".dsh/sessions/shard/" + h + "/session.v4.jsonl"
        let meter: [String:Any] = ["inputTokens":4,"cacheReadTokens":3,"cacheWriteTokens":1,"outputTokens":2,"totalTokens":10]
        func r(_ seq: Int, _ type: String, _ data: [String: Any], _ offset: Int = 0) -> [String: Any] {
            ["seq":seq, "time":t + offset, "type":type, "data":data]
        }
        let slot: [String:Any] = ["turn":1,"step":0]
        let stream = [["type":"chunk","chunk":["type":"usage","usage":meter]]] as [[String: Any]]
        let used = slot.merging(["stream":stream]) { _, new in new }
        var larger = meter; larger["outputTokens"] = 7
        let settled = slot.merging(["usage":larger,"stream":stream]) { _, new in new }
        let rows: [[String:Any]] = [["type":"session","version":4,"id":h,"isSeeded":true,"cwd":"/private/tmp/fixture"],
            r(0,"turn/start",["turn":0]),
            r(1,"assistant/message",settled),r(2,"session/end-seed",["inherited":true]),
            r(3,"request/header",["header":["config":["model":"example","provider":"vendor"]]]),
            r(4,"user/message",["role":"user"]),
            r(5,"assistant/attempt",used),r(6,"assistant/message",settled),
            r(7,"llm/retry-started",slot),r(8,"assistant/attempt",used)]
        try write(path, rows)
        try check(chflags(home.appendingPathComponent(".dsh/sessions/shard").path, UInt32(UF_HIDDEN)) == 0)
        func dayKey(_ date: Date) -> String {
            let c = Calendar.current.dateComponents([.year,.month,.day], from: date)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        }
        let buckets = ["uncached":1, "cacheRead":2, "cacheWrite":3, "output":4]
        let projection: [String:Any] = ["version":7,"record":[
            "identity":["isSeeded":false,"inheritedEventCount":0,"cwd":"/private/tmp/fixture"],
            "rows":["contextActivity":["ver":7,"val":["days":[dayKey(yesterday):[
                "requests":1, "tokens":10, "cost":["vendor":["example":["off":buckets]]]]]]]]]
        ]
        for name in [h,"only-projection"] {
            try write(".dsh/storages/session_projcache/sessions/" + name + ".json", [projection])
        }
        try write(".dsh/storages/session_projcache/sessions/lifetime-only.json", [["version":7,"record":["identity":["isSeeded":false,"inheritedEventCount":0],"rows":["tokenUsage":["totals":["input":999]]]]]])
        let (rowsH, coverage) = try report(.harness)
        try check(!coverage.unavailable && coverage.limited)
        try check(rowsH.count == 4 && rowsH.filter(\.activityOnly).count == 1)
        try check(rowsH.reduce(0) { $0 + $1.amounts.total } == 35)
        try check(rowsH.filter { !$0.activityOnly }.allSatisfy { $0.model == "example" && $0.provider == "vendor" })
        // Raw and compressed readers must agree when the optional CLI decoder is available.
        if let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: fileManager.isExecutableFile(atPath:)) {
            let raw = home.appendingPathComponent(path), compressed = raw.appendingPathExtension("zstd")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: zstd)
            process.arguments = ["-q", "-o", compressed.path, "--", raw.path]
            try process.run(); process.waitUntilExit()
            try check(process.terminationStatus == 0)
            let encoded = try report(.harness).0
            try check(encoded.reduce(0) { $0 + $1.amounts.total } == 35 && encoded.count == rowsH.count)
        }
        let crossing = "midnight-case", midnight = Calendar.current.startOfDay(for: now)
        let before = Int(midnight.timeIntervalSince1970 * 1000) - 1000
        let after = before + 2100
        try write(".dsh/sessions/shard/" + crossing + "/session.v4.jsonl", [
            ["type":"session","version":4,"id":crossing,"isSeeded":false],
            ["type":"step/start","seq":1,"time":before,"data":slot],
            ["type":"assistant/message","seq":2,"time":after,"data":settled]
        ])
        let across = try report(.harness).0.first { $0.id == "dsh|" + crossing + "|2" }
        try check(across?.at == Date(timeIntervalSince1970: Double(before)/1000))
        let again = try report(.harness)
        try check(again.1.reused >= 2 && again.0.count == rowsH.count + 1)
        try await UsageSessionAttributionSmoke.run(home: home.appendingPathComponent("ownership"))
        try await forkHistory(home: home.appendingPathComponent("forks"), now: now)
        print("PASS dated Antigravity CLI/IDE and Harness events, real day boundaries, retry replacement, inherited records, opaque coverage and projection deduplication")
    }

    private static func forkHistory(home: URL, now: Date) async throws {
        typealias Object = [String: Any]
        let timestamp = Int(now.addingTimeInterval(-600).timeIntervalSince1970 * 1000)
        func event(_ seq: Int, _ type: String, _ data: Object) -> Object {
            ["seq": seq, "time": timestamp + seq, "type": type, "data": data]
        }
        func assistant(_ seq: Int, _ amount: Int) -> Object {
            event(seq, "assistant/message", ["turn": seq, "step": 0, "usage": ["inputTokens":amount, "outputTokens":0]])
        }
        func route(_ seq: Int, _ model: String) -> Object {
            event(seq, "request/header", ["header": ["config": ["provider":"deepseek-account", "model":model]]])
        }
        func marker(_ seq: Int) -> Object { event(seq, "session/end-seed", ["inherited":true]) }
        func write(_ id: String, _ seeded: Bool, _ rows: [Object], cut: Int? = nil) throws {
            let url = home.appendingPathComponent(".dsh/sessions/aa/" + id + "/session.v4.jsonl")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var header: Object = ["type":"session", "id":id, "version":4, "isSeeded":seeded]
            header["inheritedEventCount"] = cut
            var bytes = Data()
            for row in [header] + rows { bytes.append(try JSONSerialization.data(withJSONObject:row)); bytes.append(10) }
            try bytes.write(to:url)
        }
        let parent = [route(0,"parent"), assistant(1,10), event(2,"session/end-seed",[:])]
        let firstFork = parent + [marker(3), route(4,"child"), assistant(5,20)]
        let secondFork = firstFork + [marker(6), route(7,"grandchild"), assistant(8,30), assistant(9,4)]
        try write("parent",false,parent + [parent[1]]) // A repeated meter is settled once.
        try write("child",true,firstFork,cut:3)
        try write("grandchild",true,secondFork) // Official on-disk v4 omits the count.
        try write("no-local-header",true,firstFork + [marker(6), assistant(7,2)],cut:6)
        func read() throws -> ([UsageObservation], UsageCoverage) {
            var info = UsageCoverage(source:.harness)
            let found = try UsageAgentSources.read(source:.harness, home:home, environment:[:], since:now.addingTimeInterval(-86400),
                                                   now:now, info:&info)
            return (found,info)
        }
        let (good, coverage) = try read()
        let totals = Dictionary(grouping:good, by: { $0.usageSession ?? "" }).mapValues { $0.reduce(0) { $0 + $1.amounts.total } }
        try check(totals == ["parent":10,"child":20,"grandchild":34,"no-local-header":2] && !coverage.limited)
        try check(good.filter { $0.usageSession == "grandchild" }.allSatisfy { $0.model == "grandchild" && $0.harnessReceipt != nil })
        try check(good.first { $0.usageSession == "no-local-header" }.map { $0.provider == "unknown" && $0.harnessReceipt == nil } == true)
        try write("cut-mismatch",true,secondFork,cut:3)
        try write("cut-past-end",true,secondFork,cut:99)
        try write("cut-negative",true,secondFork,cut:-1)
        try write("missing-marker",true,parent)
        try write("invalid-marker",true,parent + [event(3,"session/end-seed",["inherited":"true"]), assistant(4,1000)])
        try write("gap",true,[route(0,"parent"),marker(2),assistant(3,1000)],cut:2)
        try write("unseeded-marked",false,firstFork)
        let projections = home.appendingPathComponent(".dsh/storages/session_projcache/sessions")
        try FileManager.default.createDirectory(at:projections,withIntermediateDirectories:true)
        let c = Calendar.current.dateComponents([.year,.month,.day],from:now)
        let key = String(format:"%04d-%02d-%02d",c.year!,c.month!,c.day!)
        let fallback: Object = ["version":7,"record":["identity":["isSeeded":false,"inheritedEventCount":0],
            "rows":["contextActivity":["ver":7,"val":["days":[key:["requests":1,"tokens":1000,
                "cost":["vendor":["wrong":["off":["uncached":1000,"cacheRead":0,"cacheWrite":0,"output":0]]]]]]]]]]]
        try JSONSerialization.data(withJSONObject:fallback).write(to:projections.appendingPathComponent("cut-mismatch.json"))
        let (withBroken, partial) = try read()
        try check(partial.limited && Set(withBroken.map(\.id)) == Set(good.map(\.id)))
        let ledger = UsageLedger(home:home, environment:[:])
        let candidates = try await ledger.sessionCandidates(source:.harness,days:7)
        try check(candidates.count == 4 && candidates.reduce(0) { $0 + $1.amounts.total } == 66)
        let evidence = home.appendingPathComponent(".dsh/storages/luma-usage/v1")
        try FileManager.default.createDirectory(at:evidence,withIntermediateDirectories:true)
        let account = String(repeating:"a",count:64)
        let receipts = evidence.appendingPathComponent("events.jsonl")
        var proof = Data()
        for seq in [1,5,8,9] {
            let row: Object = ["v":1,"account":account,"session":HarnessStatusEvidence.digest("grandchild"),
                               "seq":seq,"settledMS":timestamp+seq,"provider":"deepseek-account"]
            proof.append(try JSONSerialization.data(withJSONObject:row)); proof.append(10)
        }
        try proof.write(to:receipts)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:receipts.path)
        let observed = try await ledger.observedHarness(days:7)
        try check(observed.count == 1 && observed[0].amounts.total == 34)
    }
}
