import Foundation
import SQLite3

@main struct GatewayMeterSmoke {
    static func main() async throws {
        let id = UUID()
        func meter(_ provider: LocalGatewayProvider) -> GatewayMeter {
            GatewayMeter(route:.init(identity:id,provider:provider,key:"fixture-secret",model:nil),track:.chat,requested:"gpt-4.1",tariffs:[])
        }
        let suite = "luma-rates-" + UUID().uuidString
        let preferences = UserDefaults(suiteName:suite)!
        defer { preferences.removePersistentDomain(forName:suite) }
        let rates = GatewayTariffBook(defaults:preferences)
        let custom = GatewayTariff(provider:.openAI,model:"local-model-v2",input:2,cached:0.25,output:7,cacheWrite:nil)
        try rates.save(custom)
        precondition(GatewayTariffBook(defaults:preferences).snapshot() == [custom])
        var priced = GatewayMeter(route:.init(identity:id,provider:.openAI,key:"fixture",model:nil),track:.responses,requested:"其他模型",tariffs:rates.snapshot())
        let payloadWithUsage = Data(#"{"model":"local-model-v2","usage":{"input_tokens":100,"output_tokens":4,"input_tokens_details":{"cached_tokens":20}}}"#.utf8)
        priced.feed(payloadWithUsage)
        try rates.remove(custom)
        let atRequestTime = priced.finish(status:200,complete:true)
        precondition(atRequestTime.model == custom.model && atRequestTime.customTariff == custom && atRequestTime.reportedUSD == nil)
        precondition(abs((atRequestTime.estimatedUSD ?? 1) - 0.000193) < 1e-12 && rates.snapshot().isEmpty)
        var missing = meter(.openAI); missing.feed(payloadWithUsage)
        precondition(missing.finish(status:200,complete:true).estimatedUSD == nil)
        let customRate = GatewayTariff(provider: .custom, model: "supplier-model", input: 2, cached: 1, output: 4, cacheWrite: 3)
        var customMessages = GatewayMeter(route: .init(identity: id, provider: .custom, key: "fixture", model: nil, rates: [customRate]),
                                          track: .messages, requested: "supplier-model", tariffs: [])
        customMessages.feed(Data(#"{"model":"supplier-model","usage":{"input_tokens":10,"cache_read_input_tokens":6,"cache_creation_input_tokens":2,"output_tokens":3}}"#.utf8))
        let customBill = customMessages.finish(status: 200, complete: true)
        precondition(customBill.input == 18 && customBill.output == 3 && customBill.customTariff == customRate)
        precondition(abs((customBill.estimatedUSD ?? 1) - 0.000044) < 1e-12)
        let account = GatewayIdentity(id:id,name:"shared",provider:.openAI)
        let messages = GatewayChoice(identity:UUID(),model:"claude-sonnet-4-6")
        var plan = GatewayPlan(id:UUID(),name:"Three clients",routes:[.messages:messages,.chat:GatewayChoice(identity:id,model:"gpt-4.1")])
        precondition(plan.assignCompatibleRoutes(to:account) == [.responses])
        precondition(plan.routes[.chat]?.model == "gpt-4.1" && plan.routes[.chat]?.identity == plan.routes[.responses]?.identity && plan.routes[.messages] == messages)
        var m = meter(.openAI)
        m.begin(mime:"text/event-stream")
        let event = #"{"type":"response.completed","response":{"model":"gpt-4.1-2025-04-14","usage":{"input_tokens":200,"output_tokens":40,"input_tokens_details":{"cached_tokens":100}},"output_text":"private content"}}"#
        let bytes = Data(("data: " + event + "\r\n\r\ndata: [DONE]\n\n").utf8)
        for b in bytes { m.feed(Data([b])) }
        let r = m.finish(status:200,complete:true)
        precondition(r.identity == id && r.input == 200 && r.output == 40 && r.cacheRead == 100 && r.model == "gpt-4.1-2025-04-14")
        precondition(abs((r.estimatedUSD ?? 1)-0.00057) < 1e-12 && r.reportedUSD == nil)
        let journal = GatewayJournal(url:URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("history.sqlite"))
        try await journal.append(r)
        let rows = try await journal.recent()
        precondition(rows.count == 1 && rows[0].id == r.id && rows[0].identity == id)
        try await aggregateQA(root: URL(fileURLWithPath: CommandLine.arguments[1]))
        let saved = String(decoding:try JSONEncoder().encode(rows),as:UTF8.self)
        precondition(!saved.contains("private content") && !saved.contains("fixture-secret"))
        var chat = meter(.openRouter)
        chat.begin(mime:"text/event-stream")
        chat.feed(Data(repeating:97,count:GatewayMeter.cap+1))
        chat.feed(Data("\r\n\r\ndata: {\"model\":\"openai/gpt-4.1\",\"provider\":\"Azure\",\"usage\":{\"cost\":0,\"prompt_tokens\":16,\"completion_tokens\":2}}\n\n".utf8))
        let cr = chat.finish(status:200,complete:true)
        precondition(cr.input == 16 && cr.output == 2 && cr.reportedUSD == 0 && cr.node == "Azure" && cr.estimatedUSD == nil)
        var claude = meter(.anthropic)
        claude.begin(mime:"text/event-stream")
        for event in [#"{"type":"message_start","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":10,"cache_read_input_tokens":30,"cache_creation_input_tokens":5,"output_tokens":1}}}"#,
                      #"{"type":"message_delta","usage":{"output_tokens":9}}"#] { claude.feed(Data(("data: "+event+"\n\n").utf8)) }
        let ar = claude.finish(status:200,complete:true)
        precondition(ar.input == 45 && ar.output == 9 && ar.cacheRead == 30 && ar.cacheWrite == 5)
        var bad = meter(.openAI); bad.feed(Data(#"{"model":"sk-pasted-private","usage":{"prompt_tokens":true,"completion_tokens":-3}}"#.utf8))
        let br = bad.finish(status:200,complete:true)
        precondition(br.model == "其他模型" && br.input == nil && br.output == nil && br.estimatedUSD == nil)
        let options = Data(#"{"model":"gpt-4.1","stream":true,"stream_options":{"include_usage":false}}"#.utf8)
        let header = LocalGatewayHeader(length:options.count,path:"/v1/chat/completions",beta:nil,betaQuery:false)
        let request = try header.upstream(provider:.openAI,key:"fixture",body:options,streamUsage:true)
        precondition(request.httpBody == options)
        let payload = #"[{"timestamp":"2026-12-03T11:27:30Z","auth_index":"abcd0123abcd0123","provider":"codex","model":"gpt-4.1","response_model":"gpt-4.1-2025-04-14","fail":{"status_code":200,"body":"private content"},"latency_ms":20,"api_key":"fixture-secret","token_breakdown":{"quality":"complete","input":{"total_tokens":123,"cache_read_tokens":3},"output":{"total_tokens":8}},"cost_details":{"cost_in_usd_ticks":2500000000}}]"#
        let cpa = try CPAUsageQueue.decode(Data(payload.utf8))
        precondition(cpa.count == 1 && cpa[0].input == 123 && cpa[0].reportedUSD == 0.25 && cpa[0].cpaAccount == "abcd0123abcd0123")
        let serialized = String(decoding:try JSONEncoder().encode(cpa),as:UTF8.self)
        precondition(!serialized.contains("fixture-secret") && !serialized.contains("private content"))
        print("Gateway receipts passed: split SSE, overflow recovery, Claude cumulative usage, zero cost, cached pricing, request overrides, private and missing fields, stable durable identity, CPA accounting")
        if CommandLine.arguments.count == 4 {
            try await releaseQA(URL(fileURLWithPath:CommandLine.arguments[2]),port:UInt16(CommandLine.arguments[3])!)
        }
    }

    static func aggregateQA(root: URL) async throws {
        let file = root.appendingPathComponent("aggregate.sqlite3")
        let after = Date(timeIntervalSince1970: 1_798_289_422), before = after.addingTimeInterval(-31 * 86_400)
        let absent = try GatewayUsageReport.read(days: 7, databaseURL: file, now: after)
        precondition(!absent.available && !FileManager.default.fileExists(atPath: file.path))
        let journal = GatewayJournal(url: file)
        func receipt(_ cpa: Bool, input: Int?, output: Int?, real: Double?, estimate: Double?) -> GatewayReceipt {
            var r = GatewayReceipt(identity: nil, provider: nil, track: .messages, requested: "PRIVATE-MARKER")
            r.started = after
            r.fromCPA = cpa
            r.input = input
            r.output = output
            r.reportedUSD = real
            r.estimatedUSD = estimate
            r.cpaAccount = "PRIVATE-ACCOUNT"
            return r
        }
        let a = receipt(false, input: 8, output: 2, real: 0, estimate: 0.5)
        try await journal.append(a)
        try await journal.append(a)
        try await journal.append(receipt(false, input: 10, output: nil, real: nil, estimate: nil))
        var dated = receipt(false, input: 100, output: 20, real: 7, estimate: nil)
        dated.started = before
        try await journal.append(dated)
        var mid = receipt(true, input: 5, output: 9, real: nil, estimate: 0.125)
        mid.started = after.addingTimeInterval(-12 * 86_400)
        try await journal.append(mid)
        var failure = receipt(true, input: 99, output: 77, real: nil, estimate: nil)
        failure.complete = false
        try await journal.append(failure)
        let all = try GatewayUsageReport.read(days: 30, databaseURL: file, now: after)
        let local = all.sources.first { $0.source == .localProxy }!, cpa = all.sources.first { $0.source == .managedCPA }!
        precondition(all.available && !all.partial && local.requests == 2 && local.meteredRequests == 1 &&
                     local.tokens == 10 && local.reportedUSD == 0 && local.estimatedUSD == nil && local.unpricedRequests == 1)
        precondition(cpa.requests == 2 && cpa.meteredRequests == 1 && cpa.tokens == 14 && cpa.estimatedUSD == 0.125 && cpa.reportedUSD == nil)
        let week = try GatewayUsageReport.read(days: 7, databaseURL: file, now: after)
        precondition(week.sources.last?.requests == 1 && week.sources.last?.tokens == nil)
        let exported = String(decoding: try JSONEncoder().encode(all), as: UTF8.self)
        precondition(!exported.contains("PRIVATE") && !exported.contains(a.id.uuidString))
        // Simulate malformed and over-retention input without generating thousands of disk syncs.
        var opened: OpaquePointer?
        precondition(sqlite3_open(file.path, &opened) == SQLITE_OK)
        defer { sqlite3_close(opened) }
        precondition(sqlite3_exec(opened, "INSERT INTO receipts(record) VALUES(X'FF');", nil, nil, nil) == SQLITE_OK)
        let invalid = try GatewayUsageReport.read(days: 7, databaseURL: file, now: after)
        precondition(invalid.partial)
        let append = "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<2001) INSERT INTO receipts(record) SELECT (SELECT record FROM receipts WHERE seq=1) FROM n"
        precondition(sqlite3_exec(opened, append, nil, nil, nil) == SQLITE_OK)
        let capped = try GatewayUsageReport.read(days: 7, databaseURL: file, now: after)
        precondition(capped.partial && capped.sources.first?.requests == 1 && capped.sources.last?.requests == 0)
        print("PASS read-only, bounded session-independent gateway accounting, monetary provenance and partial coverage")
    }

    static func releaseQA(_ source: URL, port: UInt16) async throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("managed")
        let store = CPAReleaseStore(root:root)
        func apply(_ folder: URL) throws -> CPARelease {
            let release = try JSONDecoder().decode(CPARelease.self,from:Data(contentsOf:folder.appendingPathComponent("release.json")))
            let archive = try Data(contentsOf:folder.appendingPathComponent(release.archiveName),options:.mappedIfSafe)
            let sums = try Data(contentsOf:folder.appendingPathComponent("checksums.txt"))
            do { try release.verify(archive:archive,checksums:Data("bad".utf8)); preconditionFailure() } catch {}
            try store.stage(release,archive:archive,checksums:sums)
            return release
        }
        let first = try apply(source.appendingPathComponent("previous"))
        let second = try apply(source)
        var versions = try store.load()
        precondition(versions.current?.tag == second.tag_name && versions.previous?.tag == first.tag_name)
        try store.rollback()
        versions = try store.load()
        precondition(versions.current?.tag == first.tag_name)
        let service = try CPAManagedService.launch(store:store,port:port,diagnostics:.standardError)
        defer { service.stop(); service.process.waitUntilExit() }
        try await service.waitUntilReady()
        let models = try await service.api.models()
        let entries = try await CPAUsageQueue.read(service)
        precondition(models.isEmpty && entries.isEmpty)
        let portFile = root.appendingPathComponent("fixture.port")
        let stub = Process()
        stub.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        stub.arguments = ["Tests/Smoke/CPAFakeProvider.py", portFile.path]
        try stub.run()
        defer { stub.terminate(); stub.waitUntilExit() }
        for _ in 0..<30 {
            if FileManager.default.fileExists(atPath:portFile.path) { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        let upstreamPort = try String(contentsOf:portFile,encoding:.utf8)
        let local = """

        api-keys:
          openai-compatibility:
            - name: "fixture"
              base-url: "http://127.0.0.1:\(upstreamPort)/v1"
              keys:
                - api-key: "fixture-upstream-only"
              models:
                - name: "gpt-4.1"
                  alias: "gpt-4.1"

        """
        let initial = try String(contentsOf:service.config,encoding:.utf8)
        try (initial + local).write(to:service.config,atomically:true,encoding:.utf8)
        for _ in 0..<50 {
            if try await service.api.models().contains("gpt-4.1") { break }
            try await Task.sleep(for:.milliseconds(150))
        }
        let endpoint = URL(string:"http://127.0.0.1:\(port)/v1/chat/completions")!
        var request = URLRequest(url:endpoint,timeoutInterval:10)
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer " + service.api.key,forHTTPHeaderField:"Authorization")
        request.httpBody = Data(#"{"model":"gpt-4.1","messages":[{"role":"user","content":"fixture"}]}"#.utf8)
        let (_,response) = try await URLSession.shared.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GatewayPoolError("CPA fixture execution failed.") }
        var batch: [GatewayReceipt] = []
        for _ in 0..<30 {
            batch = try await CPAUsageQueue.read(service)
            if !batch.isEmpty { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard let row = batch.first, row.status == 200, row.cpaAccount?.count == 16, row.input == 11, row.output == 2, row.cacheRead == 3 else {
            throw GatewayPoolError("CPA fixture receipt mismatch: status=\(batch.first?.status ?? 0), input=\(batch.first?.input ?? -1), output=\(batch.first?.output ?? -1), cache=\(batch.first?.cacheRead ?? -1)")
        }
        print("Official CPA selected a real local fixture credential, served a completion and reported its 16-digit account index, 11 input, 2 output and 3 cached tokens.")
        print("Official CPA \(first.tag_name) → \(second.tag_name) → \(versions.current!.tag): SHA-256s, private installation, rollback and authenticated loopback models/usage queue passed")
    }
}
