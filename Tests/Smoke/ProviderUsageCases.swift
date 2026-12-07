import Foundation

enum ProviderUsageCases {
    enum Failure: Error { case mismatch }
    static func check(_ condition: Bool) throws { if !condition { throw Failure.mismatch } }
    static func run() async throws {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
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
