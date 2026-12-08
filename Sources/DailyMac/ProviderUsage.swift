import Foundation
import CoreFoundation

/// Fixed origins and per-profile credentials keep scheduled refreshes tied to the selected account.
enum ProviderUsage {
    typealias Object = [String: Any]
    static let remoteSources: Set<AccountSource> = [.geminiQuota, .antigravityQuota, .kiroCredits, .warpCredits, .factoryLimits, .factoryPersonal, .opencodeGo]
    static func usesAccessToken(_ source: AccountSource) -> Bool { [.geminiQuota, .antigravityQuota, .kiroCredits].contains(source) }
    static func scopeLabel(_ source: AccountSource) -> String? {
        switch source {
        case .kiroCredits: return "组织 Profile ARN（个人账号可留空）"
        case .geminiQuota, .antigravityQuota: return "Google Cloud 项目 ID（可选）"
        default: return nil
        }
    }
    static func validatedScope(_ scope: String?, for source: AccountSource) throws -> String? {
        guard let scope = scope?.trimmingCharacters(in: .whitespacesAndNewlines), !scope.isEmpty else { return nil }
        guard scopeLabel(source) != nil, scope.utf8.count <= 256 else { throw AccountFailure.input }
        let pattern = source == .kiroCredits
            ? #"\Aarn:aws:codewhisperer:(us-east-1|eu-central-1):[0-9]{12}:profile/[A-Za-z0-9_-]+\z"#
            : #"\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z"#
        guard scope.range(of: pattern, options: .regularExpression) != nil else { throw AccountFailure.input }
        return scope
    }
    static func monthDates(_ now: Date) -> (String, String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        let month = String(format: "%04d-%02d-", day.year!, day.month!)
        return (month + "01", month + String(format: "%02d", day.day!))
    }
    static func fetch(_ source: AccountSource, key: String, scope: String?, now: Date,
                      transport: AccountAPI.Transport) async throws -> AccountSnapshot {
        let scope = try validatedScope(scope, for: source)
        let address: String
        var body: Object?
        switch source {
        case .geminiQuota, .antigravityQuota:
            address = "https://cloudcode-pa.googleapis.com/v1internal:" + (source == .geminiQuota ? "retrieveUserQuota" : "fetchAvailableModels")
            body = scope.map { ["project": $0] } ?? [:]
        case .kiroCredits:
            address = scope?.hasPrefix("arn:aws:codewhisperer:eu-central-1:") == true ? "https://q.eu-central-1.amazonaws.com/" : "https://codewhisperer.us-east-1.amazonaws.com/"
            body = scope.map { ["profileArn": $0] } ?? [:]
        case .warpCredits:
            address = "https://app.warp.dev/graphql/v2?op=GetRequestLimitInfo"
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let context: Object = ["clientContext": Object(), "osContext": ["category": "macOS", "name": "macOS", "version": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"]]
            body = ["operationName": "GetRequestLimitInfo", "variables": ["requestContext": context],
                    "query": "query GetRequestLimitInfo($requestContext: RequestContext!) { user(requestContext: $requestContext) { ... on UserOutput { user { requestLimitInfo { isUnlimited nextRefreshTime requestLimit requestsUsedSinceLastRefresh } } } } }"]
        case .opencodeGo: address = "https://opencode.ai/inference/go/v1/usage"
        case .factoryLimits: address = "https://api.factory.ai/api/billing/limits"
        case .factoryPersonal:
            let (start, end) = monthDates(now)
            address = "https://api.factory.ai/api/v1/analytics/cost/me/query?queryKey=headline_daily&startDate=" + start + "&endDate=" + end
        default: throw AccountFailure.input
        }
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 18)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue(source == .kiroCredits ? "application/x-amz-json-1.0" : "application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if source == .kiroCredits { request.setValue("AmazonCodeWhispererService.GetUsageLimits", forHTTPHeaderField: "X-Amz-Target") }
        if source == .warpCredits { request.setValue("luma-mac", forHTTPHeaderField: "x-warp-client-id") }
        if source == .antigravityQuota {
            // Keep the selected account and the existing Google origin for both APIs.
            var summary = request
            summary.url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!
            let (data, status) = try await transport(summary)
            switch status {
            case 200..<300:
                if let result = try groupedAntigravity(data, now: now) { return result }
            case 400, 403, 404, 405, 501: break // This deployment or account lacks the summary.
            case 401: throw AccountFailure.unauthorized
            case 429: throw AccountFailure.limited
            default: throw AccountFailure.server(status)
            }
            try Task.checkCancellation()
        }
        let (data, status) = try await transport(request)
        switch status {
        case 200..<300:
            let result = try decode(source, data: data, now: now)
            // Some fetchAvailableModels catalogs return a full allowance for every entry
            // even when usage is unknown. Cross-check the account bucket for that exact model.
            if source == .antigravityQuota, result.metrics.allSatisfy({ $0.value == 0 }) {
                var verify = request
                verify.url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!
                let (data, code) = try await transport(verify)
                guard code == 200 else { throw AccountFailure.incomplete }
                let buckets = try decode(.geminiQuota, data: data, now: now)
                let names = Set(result.metrics.map(\.title))
                let confirmed = buckets.metrics.filter { names.contains($0.title) }
                guard !confirmed.isEmpty else { throw AccountFailure.incomplete }
                return .init(updated: now, metrics: confirmed, notes: ["分组窗口未提供，列出经账号配额复核的同名模型。"] + buckets.notes.filter { note in confirmed.contains { note.hasPrefix($0.title + " ") } })
            }
            return result
        case 401, 403: throw AccountFailure.unauthorized
        case 429: throw AccountFailure.limited
        default: throw AccountFailure.server(status)
        }
    }

    /// Google uses proto3 JSON. An active bucket with only a reset timestamp
    /// represents zero remaining; a missing reading or disabled bucket does not.
    private static func groupedAntigravity(_ data: Data, now: Date) throws -> AccountSnapshot? {
        guard data.count <= 512 * 1024 else { throw AccountFailure.oversized }
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let groups = root["groups"] as? [Object] else { return nil }
        var metrics: [AccountMetric] = [], notes: [String] = []
        var readings: [String: AccountMetric] = [:]
        var omitted = false
        for group in groups {
            guard let name = label(group["displayName"]), let buckets = group["buckets"] as? [Object] else {
                omitted = true
                continue
            }
            for bucket in buckets {
                if bucket["disabled"] as? Bool == true { continue }
                let id = label(bucket["bucketId"])
                let window = label(bucket["window"])?.lowercased()
                let position: String, title: String, minutes: Int?
                if window == "5h" || (window == nil && id?.hasSuffix("-5h") == true) {
                    (position, title, minutes) = ("5h", "5 小时", 300)
                } else if window == "weekly" || (window == nil && id?.hasSuffix("-weekly") == true) {
                    (position, title, minutes) = ("weekly", "每周", 10080)
                } else if let windowName = label(bucket["displayName"]) ?? window ?? id {
                    (position, title, minutes) = (id ?? windowName, windowName, nil)
                } else {
                    omitted = true
                    continue
                }
                let reset = try? LiveQuota.date(bucket["resetTime"] as? String)
                guard let fraction = antigravityFraction(bucket, reset: reset) else { omitted = true; continue }
                let metric = AccountMetric(title: name + " · " + title + "已用", value: (1 - fraction) * 100,
                                           unit: "%", kind: .percentage,
                                           window: .init(pool: name, position: position, minutes: minutes), resetsAt: reset)
                let key = id ?? metric.title
                if let prior = readings[key] {
                    guard prior == metric else { throw AccountFailure.response }
                    continue
                }
                readings[key] = metric
                metrics.append(metric)
                notes.append(metric.title + (reset.map { " · 重置于 " + LiveQuota.dateLabel($0) } ?? " · 重置时间未提供"))
            }
        }
        guard !metrics.isEmpty else { return nil }
        if omitted { notes.append("部分分组窗口缺少可读的配额。") }
        return .init(updated: now, metrics: metrics, notes: notes)
    }

    private static func label(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.utf8.count <= 160 && text.rangeOfCharacter(from: .controlCharacters) == nil ? text : nil
    }

    private static func antigravityFraction(_ row: Object, reset: Date?) -> Decimal? {
        guard let value = row["remainingFraction"] else { return reset == nil ? nil : 0 }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, (0...1).contains(number.doubleValue) else { return nil }
        return number.decimalValue
    }

    static func decode(_ source: AccountSource, data: Data, now: Date) throws -> AccountSnapshot {
        guard data.count <= 512 * 1024, let root = try JSONSerialization.jsonObject(with: data) as? Object else { throw AccountFailure.response }
        var metrics: [AccountMetric] = [], notes: [String] = []
        func number(_ obj: Object, _ key: String) -> Decimal? {
            guard let n = obj[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
            return n.decimalValue
        }
        func add(_ label: String, _ n: Decimal, _ unit: String, _ kind: AccountMetric.Kind) {
            metrics.append(AccountMetric(title: label, value: n, unit: unit, kind: kind))
        }
        func percent(_ label: String, _ n: Decimal?) throws {
            guard let n, n >= 0, n <= 100 else { throw AccountFailure.incomplete }
            add(label, n, "%", .percentage)
        }
        func reset(_ value: Any?, label: String) {
            guard let raw = value as? String, let date = try? LiveQuota.date(raw) else { return }
            notes.append(label + "重置于 " + LiveQuota.dateLabel(date))
        }
        switch source {
        case .geminiQuota, .antigravityQuota:
            let buckets: [Object]
            if source == .geminiQuota {
                guard let rows = root["buckets"] as? [Object] else { throw AccountFailure.response }
                buckets = rows
            } else {
                guard let models = root["models"] as? [String: Object] else { throw AccountFailure.response }
                notes.append("分组窗口未提供，显示各模型已用配额。")
                buckets = models.compactMap { id, model in
                    guard model["isInternal"] as? Bool != true, model["apiProvider"] as? String != "API_PROVIDER_INTERNAL",
                          var quota = model["quotaInfo"] as? Object else { return nil }
                    quota["modelId"] = id
                    return quota
                }
            }
            var lowest: [String: (Decimal, String?)] = [:]
            for row in buckets {
                let remaining = source == .antigravityQuota
                    ? antigravityFraction(row, reset: try? LiveQuota.date(row["resetTime"] as? String))
                    : number(row, "remainingFraction")
                guard let id = row["modelId"] as? String, !id.isEmpty, id.utf8.count <= 128,
                      id.range(of: #"\A[A-Za-z0-9._:/-]+\z"#, options: .regularExpression) != nil,
                      let fraction = remaining else { continue }
                guard fraction <= 1 else { throw AccountFailure.response }
                if let prior = lowest[id], prior.0 <= fraction { continue }
                lowest[id] = (fraction, row["resetTime"] as? String)
            }
            for id in lowest.keys.sorted() {
                let (remaining, time) = lowest[id]!
                try percent(id, (1 - remaining) * 100)
                reset(time, label: id + " ")
            }
        case .opencodeGo:
            guard let usage = root["usage"] as? Object else { throw AccountFailure.response }
            for (key, label) in [("rolling", "5 小时"), ("weekly", "周"), ("monthly", "月")] {
                guard let window = usage[key] as? Object else { continue }
                try percent(label + "额度已用", number(window, "percent"))
                reset(window["resetsAt"], label: label)
            }
        case .cursorWeb:
            guard let individual = root["individualUsage"] as? Object else { throw AccountFailure.response }
            if let plan = individual["plan"] as? Object {
                if let total = number(plan, "totalPercentUsed") { try percent("套餐已用", total) }
                else if let used = number(plan, "used"), let limit = number(plan, "limit"), limit > 0 {
                    try percent("套餐已用", min(100, used / limit * 100))
                }
                for (key, label) in [("autoPercentUsed", "Auto 已用"), ("apiPercentUsed", "API 已用")] {
                    if let value = number(plan, key) { try percent(label, value) }
                }
            }
            if let overall = individual["overall"] as? Object, let used = number(overall, "used"),
               let limit = number(overall, "limit"), limit > 0 {
                try percent("个人总额度已用", min(100, used / limit * 100))
            }
            if let onDemand = individual["onDemand"] as? Object, let cents = number(onDemand, "used") { add("按需用量", cents / 100, "USD", .spent) }
            reset(root["billingCycleEnd"], label: "套餐")
        case .warpCredits:
            guard root["errors"] == nil, let data = root["data"] as? Object, let envelope = data["user"] as? Object,
                  let user = envelope["user"] as? Object, let info = user["requestLimitInfo"] as? Object,
                  let used = number(info, "requestsUsedSinceLastRefresh") else { throw AccountFailure.response }
            if info["isUnlimited"] as? Bool == true { notes.append("Warp 报告此账号的套餐无限额。") }
            else if let limit = number(info, "requestLimit"), limit > 0 { try percent("月额度已用", min(100, used / limit * 100)); add("月额度", limit, "Credits", .limit) }
            add("本期用量", used, "Credits", .spent)
            reset(info["nextRefreshTime"], label: "月额度")
        case .kiroCredits:
            let rows = (root["usageBreakdownList"] as? [Object] ?? []).filter { $0["resourceType"] as? String == "CREDIT" }
            guard rows.count == 1, let row = rows.first, let used = number(row, "currentUsageWithPrecision"),
                  let cap = number(row, "usageLimitWithPrecision"), cap > 0 else { throw AccountFailure.incomplete }
            let overage = number(row, "currentOveragesWithPrecision") ?? 0
            guard overage <= used else { throw AccountFailure.incomplete }
            if (row["bonuses"] as? [Object] ?? []).isEmpty {
                guard used - overage <= cap else { throw AccountFailure.incomplete }
                try percent("基础额度已用", (used - overage) / cap * 100)
            }
            else { notes.append("总用量含赠送 Credits，基础额度占比暂缺。") }
            add("本期总用量", used, "Credits", .spent)
            add("基础额度", cap, "Credits", .limit)
            if let stamp = number(row, "nextDateReset") ?? number(root, "nextDateReset") {
                let value = NSDecimalNumber(decimal: stamp).doubleValue
                if (1_000_000_000...10_000_000_000).contains(value) {
                    notes.append("重置于 " + LiveQuota.dateLabel(Date(timeIntervalSince1970: value)))
                }
            }
        case .factoryLimits:
            guard root["usesTokenRateLimitsBilling"] as? Bool == true, let limits = root["limits"] as? Object else { throw AccountFailure.incomplete }
            for name in ["standard", "core"] {
                guard let pool = limits[name] as? Object else { continue }
                for (key, label) in [("fiveHour", "5 小时"), ("weekly", "周"), ("monthly", "月")] {
                    guard let row = pool[key] as? Object else { continue }
                    let title = name.capitalized + " · " + label
                    if let time = row["windowEnd"] as? String, let date = try? LiveQuota.date(time), date <= now { continue }
                    try percent(title, number(row, "usedPercent"))
                    reset(row["windowEnd"], label: title)
                }
            }
        case .factoryPersonal:
            let (start, end) = monthDates(now)
            guard let meta = root["meta"] as? Object, meta["start_date"] as? String == start, meta["end_date"] as? String == end,
                  meta["has_more"] as? Bool != true, let rows = root["data"] as? [Object], rows.count <= 31 else { throw AccountFailure.incomplete }
            var seen = Set<String>(), total: Decimal = 0
            for row in rows {
                guard let date = row["date"] as? String, date.count == 10, date >= start, date <= end,
                      seen.insert(date).inserted, let value = number(row, "fsc") else { throw AccountFailure.incomplete }
                total += value
            }
            add("本月个人用量", total, "FSC", .spent)
            notes.append("Factory Standard Credits，按 UTC 月累计。")
        default: throw AccountFailure.input
        }
        guard !metrics.isEmpty else { throw AccountFailure.incomplete }
        return .init(updated: now, metrics: metrics, notes: notes)
    }
}

/// Serialized only into the account's Keychain slot. The account database contains no OAuth material.
struct GoogleQuotaGrant: Codable {
    private static let prefix = "luma-google-grant."
    let clientID: String
    let clientSecret: String?
    let access: String
    let refresh: String
    let expires: Date
    static func unpack(_ key: String) throws -> Self? {
        guard key.hasPrefix(prefix) else { return nil }
        guard let body = Data(base64Encoded: String(key.dropFirst(prefix.count))),
              let grant = try? JSONDecoder().decode(Self.self, from: body), grant.valid else { throw AccountFailure.unauthorized }
        return grant
    }
    private var valid: Bool {
        func printable(_ s: String, _ maxLength: Int) -> Bool {
            !s.isEmpty && s.utf8.count <= maxLength && s.utf8.allSatisfy { (33...126).contains($0) }
        }
        return printable(access, 8192) && printable(refresh, 8192) && printable(clientID, 512)
            && (clientSecret.map { printable($0, 1024) } ?? true)
    }
    func encoded() throws -> String {
        guard valid else { throw AccountFailure.unauthorized }
        return Self.prefix + (try JSONEncoder().encode(self)).base64EncodedString()
    }
    func renewed(now: Date, transport: AccountAPI.Transport) async throws -> Self {
        if expires.timeIntervalSince(now) > 60 { return self }
        var fields = ["client_id": clientID, "refresh_token": refresh, "grant_type": "refresh_token"]
        fields["client_secret"] = clientSecret
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.sorted { $0.key < $1.key }.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&").utf8)
        let (data, status) = try await transport(request)
        if [400, 401, 403].contains(status) { throw AccountFailure.unauthorized }
        guard status == 200, data.count <= 32768 else { throw AccountFailure.connection }
        struct Reply: Decodable { let access_token, token_type: String; let refresh_token: String?; let expires_in: Int }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.token_type.lowercased() == "bearer", (1...86400).contains(reply.expires_in) else { throw AccountFailure.response }
        let result = Self(clientID: clientID, clientSecret: clientSecret, access: reply.access_token, refresh: reply.refresh_token ?? refresh,
                          expires: now.addingTimeInterval(Double(reply.expires_in)))
        guard result.valid else { throw AccountFailure.response }
        return result
    }
}
