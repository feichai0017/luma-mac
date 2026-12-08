import Foundation

enum ProviderUsageCases {
    enum Failure: Error { case mismatch }
    static func check(_ condition: Bool) throws { if !condition { throw Failure.mismatch } }
    static func antigravity(now: Date) async throws {
        let root = "https://cloudcode-pa.googleapis.com/v1internal:"
        let summary = "retrieveUserQuotaSummary", models = "fetchAvailableModels", verify = "retrieveUserQuota"
        typealias Reply = (method: String, code: Int, body: String)
        func run(_ replies: [Reply]) async throws -> AccountSnapshot {
            var calls = 0
            let snapshot = try await AccountAPI(transport: { request in
                guard calls < replies.count else { throw Failure.mismatch }
                let reply = replies[calls]
                calls += 1
                try check(request.url?.absoluteString == root + reply.method && request.httpMethod == "POST")
                try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
                try check(body == ["project": "fixture-project"])
                return (Data(reply.body.utf8), reply.code)
            }).snapshot(.antigravityQuota, key: "fixture", now: now, scope: "fixture-project")
            try check(calls == replies.count)
            return snapshot
        }
        let grouped = """
        {"groups":[{"displayName":"Claude and GPT models","buckets":[
          {"bucketId":"shared-5h","remainingFraction":0.25},
          {"bucketId":"shared-5h","remainingFraction":0.25},
          {"bucketId":"shared-weekly","window":"weekly","resetTime":"2026-11-09T00:00:00Z"},
          {"bucketId":"paused-weekly","window":"weekly","disabled":true,"remainingFraction":0},
          {"bucketId":"missing-5h","remainingFraction":null,"resetTime":"2026-11-09T00:00:00Z"},
          {"bucketId":"bad-5h","remainingFraction":true},
          {"bucketId":"no-data-5h"},{"bucketId":"bad-weekly","resetTime":"unreadable"}
        ]}],"models":{"ignored":{"quotaInfo":{"remainingFraction":0}}}}
        """
        let result = try await run([(summary, 200, grouped)])
        try check(result.metrics.map(\.value) == [75, 100])
        try check(result.metrics.map { $0.window?.minutes } == [300, 10080])
        try check(result.metrics.allSatisfy { $0.window?.pool == "Claude and GPT models" })
        try check(result.metrics[0].resetsAt == nil && result.metrics[1].resetsAt != nil)
        try check(result.notes.contains { $0.contains("重置时间未提供") } && result.notes.contains { $0.contains("缺少") })
        let legacy = #"{"models":{"public":{"quotaInfo":{"resetTime":"2026-11-09T00:00:00Z"}},"internal":{"isInternal":true,"quotaInfo":{"remainingFraction":0.1}}}}"#
        for first in [(summary, 404, "{}"), (summary, 403, "{}"), (summary, 200, #"{"groups":[]}"#)] {
            let fallback = try await run([first, (models, 200, legacy)])
            try check(fallback.metrics.map(\.value) == [100] && fallback.metrics.map(\.title) == ["public"])
            try check(fallback.notes.contains { $0.contains("分组窗口未提供") })
        }
        let catalog = #"{"models":{"public":{"quotaInfo":{"remainingFraction":1}}}}"#
        let verified = try await run([(summary, 404, "{}"), (models, 200, catalog),
                                      (verify, 200, #"{"buckets":[{"modelId":"public","remainingFraction":0.5}]}"#)])
        try check(verified.metrics.map(\.value) == [50])
        do { _ = try await run([(summary, 401, "{}")]); throw Failure.mismatch } catch AccountFailure.unauthorized {}
        do { _ = try await run([(summary, 429, "{}")]); throw Failure.mismatch } catch AccountFailure.limited {}
    }
    static func run() async throws {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        try await antigravity(now: now)
        let (start, end) = ProviderUsage.monthDates(now)
        let cases: [(AccountSource, String, [Decimal])] = [
            (.opencodeGo, #"{"usage":{"rolling":{"percent":17},"weekly":{"percent":21},"monthly":{"percent":26}}}"#, [17, 21, 26]),
            (.warpCredits, #"{"data":{"user":{"user":{"requestLimitInfo":{"isUnlimited":false,"requestsUsedSinceLastRefresh":40,"requestLimit":200}}}}}"#, [20, 200, 40]),
            (.geminiQuota, #"{"buckets":[{"modelId":"pro","remainingFraction":0.8},{"modelId":"pro","remainingFraction":0.25},{"modelId":"flash","remainingFraction":0.5}]}"#, [50, 75]),
            (.antigravityQuota, #"{"models":{"flash":{"quotaInfo":{"remainingFraction":0.25}},"unknown":{}}}"#, [75]),
            (.kiroCredits, #"{"usageBreakdownList":[{"resourceType":"CREDIT","usageLimitWithPrecision":100,"currentUsageWithPrecision":25,"currentOveragesWithPrecision":5}]}"#, [20, 25, 100]),
            (.factoryLimits, #"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":8},"weekly":{"usedPercent":63},"monthly":{"usedPercent":88}}}}"#, [8, 63, 88]),
            (.factoryPersonal, "{\"data\":[{\"date\":\""+end+"\",\"fsc\":456}],\"meta\":{\"start_date\":\""+start+"\",\"end_date\":\""+end+"\"}}", [456]),
            (.cursorWeb, #"{"individualUsage":{"overall":{"used":200,"limit":1000}}}"#, [20]),
            (.cursorWeb, #"{"individualUsage":{"plan":{"totalPercentUsed":45,"autoPercentUsed":3},"onDemand":{"used":250}}}"#, [45, 3, 2.5])
        ]
        for (source, json, values) in cases {
            let data = Data(json.utf8)
            if source == .cursorWeb {
                try check(try ProviderUsage.decode(source, data: data, now: now).metrics.map(\.value) == values)
            } else {
                let scope = source == .kiroCredits ? "arn:aws:codewhisperer:eu-central-1:123456789000:profile/test" : nil
                let snapshot = try await AccountAPI(transport: { request in
                    try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer account-A" && request.url?.scheme == "https")
                    if source == .kiroCredits { try check(request.url?.host == "q.eu-central-1.amazonaws.com") }
                    return (data, 200)
                }).snapshot(source, key: "account-A", now: now, scope: scope)
                try check(snapshot.metrics.map(\.value) == values && snapshot.updated == now)
            }
            do {
                _ = try ProviderUsage.decode(source, data: Data("{}".utf8), now: now)
                throw Failure.mismatch
            } catch is AccountFailure {}
        }
        do {
            _ = try ProviderUsage.validatedScope("https://example.test", for: .kiroCredits)
            throw Failure.mismatch
        } catch AccountFailure.input {}
        let account = UUID()
        let identity = Data(#"{"sub":"account-A"}"#.utf8)
        let fingerprint = try CursorQuotaSession.fingerprint(identity, profile: account)
        try check(fingerprint != (try CursorQuotaSession.fingerprint(Data(#"{"sub":"account-B"}"#.utf8), profile: account)))
        try check(fingerprint != (try CursorQuotaSession.fingerprint(identity, profile: UUID())))
        let grant = GoogleQuotaGrant(clientID: "client", clientSecret: nil, access: "old", refresh: "R+A&B", expires: now)
        let encoded = try grant.encoded()
        let renewed = try await GoogleQuotaGrant.unpack(encoded)!.renewed(now: now) { request in
            try check(request.url?.absoluteString == "https://oauth2.googleapis.com/token" && String(decoding: request.httpBody!, as: UTF8.self).contains("refresh_token=R%2BA%26B"))
            return (Data(#"{"access_token":"new","token_type":"Bearer","expires_in":3600}"#.utf8), 200)
        }
        try check(renewed.access == "new" && renewed.refresh == "R+A&B")
        print("Eight account-bound sources, missing data, AWS region selection and Google OAuth renewal passed")
    }
}
