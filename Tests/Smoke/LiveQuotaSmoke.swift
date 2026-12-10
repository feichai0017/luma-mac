import Foundation

@main
struct LiveQuotaSmoke {
    enum Failure: Error { case unexpected }
    static func check(_ value: Bool) throws { if !value { throw Failure.unexpected } }

    static func main() async throws {
        try await ProviderUsageCases.run()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path:UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let first = try QuotaProfile.directory(UUID(),root:root)
        let second = try QuotaProfile.directory(UUID(),root:root)
        let isolatedClaude = QuotaProfile.claudeEnvironment(for:second.path)
        for setting in ["CLAUDE_CODE_USE_BEDROCK=0","CLAUDE_CODE_USE_VERTEX=0","CLAUDE_CODE_USE_FOUNDRY=0","CLAUDE_CONFIG_DIR="+second.path] {
            try check(isolatedClaude.contains(setting))
        }
        let now = Date()
        try check(first != second)
        let cli = root.appending(path:"fixture")
        let fixture = #"""
        #!/usr/bin/python3
        import json, os, sys
        assert sys.argv[1:] == ['-c', 'cli_auth_credentials_store="file"', 'app-server','--listen','stdio://']
        assert os.path.samefile(os.getcwd(), os.environ['CODEX_HOME'])
        assert 'OPENAI_API_KEY' not in os.environ
        for line in sys.stdin:
            req=json.loads(line)
            if 'id' not in req: continue
            if req['method']=='initialize': result={}
            elif req['method']=='account/read':
                workspace = 'switched' if req['id'] == 4 and os.path.exists('change-workspace') else 'starting'
                result={'account':{'type':'chatgpt','email':os.path.basename(os.getcwd()),'workspaceName': workspace}}
            elif req['method']=='account/rateLimits/read':
                result={'rateLimits':{'limitId':'codex','primary':{'usedPercent':32,'windowDurationMins':300}},
                        'rateLimitsByLimitId':{'another':{'secondary':{'usedPercent':82,'windowDurationMins':10080}}}}
            else: sys.exit(3)
            print(json.dumps({'id':req['id'],'result':result}),flush=True)
        """#
        try Data(fixture.utf8).write(to:cli)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        for folder in [first,second] {
            let snapshot = try QuotaProfile.codex(cli:cli,folder:folder,timeout:7,diagnostics:.standardError)
            try check(snapshot.metrics.map(\.value).sorted() == [32,82])
            try check(snapshot.notes.contains { $0.contains(folder.lastPathComponent) })
        }
        try Data().write(to: first.appending(path:"change-workspace"))
        do {
            _ = try QuotaProfile.codex(cli:cli,folder:first,timeout:7)
            throw Failure.unexpected
        } catch AccountFailure.wrongIdentity {}
        let suiteName = "luma-fixture-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:suiteName)!
        defer { defaults.removePersistentDomain(forName:suiteName) }
        let privateBook = #"{"profiles":[{"provider":"codex","name":"PRIVATE_NAME","source":"codexLive","snapshot":{"updated":1000,"notes":["PRIVATE_LOGIN"],"metrics":[{"kind":"percentage","unit":"%","title":"Quota","value":14}]}}]}"#
        defaults.set(Data(privateBook.utf8),forKey:"accountBook.v1")
        try check(String(decoding:try AgentQuotaReport.read(defaults:defaults),as:UTF8.self).contains(#""sharing":false"#))
        defaults.set(true,forKey:AgentQuotaReport.preference)
        let projection = String(decoding:try AgentQuotaReport.read(defaults:defaults),as:UTF8.self)
        try check(projection.contains("14") && !projection.contains("PRIVATE") && projection.contains("observedAt"))
        let event = #"{"transcript_path":"PRIVATE-PROMPT-FIXTURE","rate_limits":{"five_hour":{"used_percentage":24,"resets_at":4100000000},"seven_day":{"used_percentage":175}}}"#
        let claude = try QuotaProfile.captureClaude(Data(event.utf8),at:now,folder:first)
        let file = first.appending(path:"claude-quota.json")
        try check(claude.metrics.map(\.value) == [24])
        try check(!(try String(contentsOf:file,encoding:.utf8)).contains("PRIVATE-PROMPT-FIXTURE"))
        try check(!fm.fileExists(atPath:second.appending(path:"claude-quota.json").path))
        let kimi = #"{"usages":{"limit_5h":{"used_ratio":0.46,"reset_time":"2030-01-01T09:00:00Z"},"limit_7d":{"used_ratio":0}}}"#
        let mini = #"{"model_remains":[{"model_name":"M","current_interval_remaining_percent":83,"current_weekly_remaining_percent":95},{"model_name":"Unavailable","current_interval_status":3}],"base_resp":{"status_code":0}}"#
        for (source,body,values) in [(AccountSource.kimiCN,kimi,[46,0]),(.kimiGlobal,kimi,[46,0]),(.minimaxPlan,mini,[17,5])] {
            let api = AccountAPI(transport:{ req in
                try check(req.url?.scheme == "https" && req.value(forHTTPHeaderField:"Authorization") == "Bearer synthetic")
                return (Data(body.utf8),200)
            })
            let snap = try await api.snapshot(source,key:"synthetic",now:now)
            try check(snap.metrics.map(\.value) == values.map { Decimal($0) } && !snap.notes.isEmpty)
        }
        // Kimi's legacy count and new ratio fields can disagree on actually consumed windows.
        let both = #"{"usage":{"limit":"100","used":"100","resetTime":"2030-01-08T01:00:01.300Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"88","remaining":"12","resetTime":"2030-01-01T01:00:01.300Z"}}],"usages":{"limit_5h":{"used_ratio":"0","reset_time":"2030-01-01T01:00:00Z"},"limit_7d":{"used_ratio":0,"reset_time":"2030-01-08T01:00:00Z"},"limit_month_total":{"used_ratio":"0.34"}}}"#
        let reconciled = try LiveQuota.subscription(.kimiGlobal,data:Data(both.utf8),now:now)
        try check(reconciled.metrics.map(\.value) == [88,100,34] && reconciled.notes.contains { $0.contains("计数") })
        let legacy = #"{"usage":{"limit":"300","used":30},"limits":[{"window":{"timeUnit":"TIME_UNIT_MINUTE","duration":300},"detail":{"limit":100,"remaining":"28"}}]}"#
        let oldKimi = try LiveQuota.subscription(.kimiCN,data:Data(legacy.utf8),now:now)
        try check(oldKimi.metrics.map(\.value) == [72,10] && oldKimi.metrics.last!.title.contains("周期未标明"))
        for conflict in [
            both.replacingOccurrences(of:#""used_ratio":"0""#,with:#""used_ratio":0.55"#),
            both.replacingOccurrences(of:#""remaining":"12""#,with:#""remaining":"13""#),
            both.replacingOccurrences(of:"2030-01-01T01:00:01.300Z",with:"2030-01-01T03:00:00Z"),
            both.replacingOccurrences(of:"2030-01-08T01:00:01.300Z",with:"2030-01-08T03:00:00Z")
        ] {
            do { _ = try LiveQuota.subscription(.kimiCN,data:Data(conflict.utf8),now:now); throw Failure.unexpected }
            catch KimiQuotaConflict.inconsistent { }
        }
        try await checkPreservation(good:both, bad:both.replacingOccurrences(of:#""remaining":"12""#,with:#""remaining":"15""#))
        let git = AccountAPI(transport:{ req in
            try check(req.url?.host == "api.github.com")
            let path = req.url?.path
            if path == "/user" { return (Data(#"{"login":"fixture-owner"}"#.utf8),200) }
            try check(path == "/users/fixture-owner/settings/billing/ai_credit/usage" && req.url?.query?.contains("month=") == true)
            return (Data(#"{"usageItems":[{"unitType":"AI-credits","grossQuantity":19,"netQuantity":10,"netAmount":2}]}"#.utf8),200)
        })
        let billing = try await git.snapshot(.githubCredits,key:"synthetic",now:now)
        try check(billing.metrics.map(\.value) == [19,2] && billing.metrics.allSatisfy { $0.kind == .spent })
        if let installed = try? QuotaProfile.executable("codex") {
            do { _ = try QuotaProfile.codex(cli:installed,folder:second,timeout:15); throw Failure.unexpected }
            catch ProfileQuotaError.login { print("PASS installed Codex app-server handshake with isolated unsigned-in profile") }
        }
        print("PASS two isolated RPC accounts, per-model quotas, Claude status privacy, Kimi CN/global, MiniMax, GitHub personal credits")
    }
    @MainActor private static func checkPreservation(good:String, bad:String) async throws {
        final class Vault: AccountCredentialStore {
            func put(_ value:String,for id:UUID) throws {}
            func read(_ id:UUID,interactive:Bool) throws -> String { "fixture" }
            func remove(_ id:UUID) throws {}
        }
        actor Replies {
            var values:[String]
            init(_ values:[String]) { self.values = values }
            func next() -> Data { Data(values.removeFirst().utf8) }
        }
        let suite = "kimi-quota-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let replies = Replies([good,bad])
        let book = AccountBook(defaults:defaults,vault:Vault(),api:.init(transport:{ _ in (await replies.next(),200) }),notify:{ _ in })
        let profile = AccountProfile(name:"fixture",provider:.kimi,source:.kimiCN)
        try book.save(profile,credential:"fixture")
        await book.refresh(profile.id)
        let previous = book.active?.snapshot
        await book.refresh(profile.id)
        try check(previous != nil && book.active?.snapshot == previous && book.errors[profile.id]?.contains("不一致") == true)
    }

}
