import Foundation

extension AccountSource {
    var usesLocalProfile: Bool { self == .codexLive || self == .claudeStatus }
    var reportsPercentage: Bool {
        [.manual, .nativeLogin, .codexLive, .claudeStatus, .kimiCN, .kimiGlobal, .minimaxPlan, .cursorWeb, .warpCredits, .kiroCredits, .geminiQuota, .antigravityQuota, .opencodeGo, .factoryLimits].contains(self)
    }
}

/// Some Kimi plans return both newer ratios and older integral counters in one
/// response. An upstream zero-ratio issue is corroborated by the counters on
/// those plans (MoonshotAI/kimi-code#3908 and #3951).
enum KimiQuotaConflict: LocalizedError {
    case inconsistent
    var errorDescription: String? { "Kimi 返回的额度数据不一致。请在官方页面核对；已有记录会保留。" }
}

private struct KimiQuotaReport: Decodable {
    struct Number: Decodable {
        let value: Decimal
        init(from decoder: Decoder) throws {
            let item = try decoder.singleValueContainer()
            if let n = try? item.decode(Decimal.self) { value = n; return }
            let text = try item.decode(String.self)
            guard text.utf8.count <= 40,
                  text.range(of:"^[0-9]+([.][0-9]+)?$", options:.regularExpression) == text.startIndex..<text.endIndex,
                  let result = Decimal(string:text,locale:Locale(identifier:"en_US_POSIX")) else { throw AccountFailure.incomplete }
            value = result
        }
    }
    struct Ratio: Decodable { let used_ratio: Number?; let reset_time: String? }
    struct Count: Decodable {
        let limit, used, remaining: Number?
        let resetTime: String?
        func observation() throws -> Observation? {
            guard let capacity = limit?.value, capacity > 0, capacity <= Decimal(UInt64.max) else { return nil }
            let units: Decimal
            if let used { units = used.value }
            else if let remaining { units = capacity - remaining.value }
            else { return nil }
            guard (0...capacity).contains(units), remaining.map({ $0.value == capacity - units }) ?? true else { throw KimiQuotaConflict.inconsistent }
            return Observation(ratio:units / capacity, reset:try LiveQuota.date(resetTime))
        }
    }
    struct Limit: Decodable {
        struct Duration: Decodable {
            let duration: Int?
            let timeUnit: String?
            var key: String? {
                switch (duration,timeUnit) {
                case (300,"TIME_UNIT_MINUTE"), (5,"TIME_UNIT_HOUR"): return "limit_5h"
                case (10_080,"TIME_UNIT_MINUTE"), (168,"TIME_UNIT_HOUR"), (7,"TIME_UNIT_DAY"): return "limit_7d"
                default: return nil
                }
            }
        }
        let window: Duration?
        let detail: Count?
    }
    struct Observation { let ratio: Decimal; let reset: Date? }
    let usages: [String:Ratio]?
    let usage: Count?
    let limits: [Limit]?

    func snapshot(now:Date) throws -> AccountSnapshot {
        let labels = [("limit_5h","5 小时"),("limit_7d","7 天"),("limit_month_total","月总量"),("limit_month_code","月度代码"),("overall","账户额度（周期未标明）")]
        var observed: [String:Observation] = [:], counters: [String:Observation] = [:]
        for (key,_) in labels where key != "overall" {
            guard let row = usages?[key], let ratio = row.used_ratio?.value else { continue }
            guard (0...1).contains(ratio) else { throw AccountFailure.incomplete }
            observed[key] = Observation(ratio:ratio,reset:try LiveQuota.date(row.reset_time))
        }
        func addCounter(_ count:Observation, key:String) throws {
            if let other = counters[key] {
                guard other.ratio == count.ratio, sameWindow(other.reset,count.reset) else { throw KimiQuotaConflict.inconsistent }
            }
            counters[key] = count
        }
        func sameWindow(_ left:Date?,_ right:Date?) -> Bool {
            guard let left, let right else { return true }
            // The old API emits fractional seconds, and the other field can be
            // truncated one second earlier for the same reset.
            return abs(left.timeIntervalSince(right)) <= 2
        }
        for row in limits ?? [] {
            if let key = row.window?.key, let counter = try row.detail?.observation() { try addCounter(counter,key:key) }
        }
        if let total = try usage?.observation() {
            // The top-level counter has no duration. It can corroborate a named
            // window only when both reset instants identify that exact window.
            let possible = observed.filter { ["limit_7d","limit_month_total"].contains($0.key) }
            let matches = possible.filter { total.reset != nil && $0.value.reset != nil && sameWindow(total.reset,$0.value.reset) }
            if possible.isEmpty { try addCounter(total,key:"overall") }
            else if matches.count == 1, let key = matches.first?.key { try addCounter(total,key:key) }
            else { throw KimiQuotaConflict.inconsistent }
        }
        var notes:[String] = [], metrics:[AccountMetric] = []
        for (key,title) in labels {
            let ratio = observed[key], count = counters[key]
            guard let reading = count ?? ratio else { continue }
            if let ratio, let count {
                guard sameWindow(ratio.reset,count.reset) else { throw KimiQuotaConflict.inconsistent }
                if ratio.ratio != count.ratio {
                    guard ratio.ratio == 0 && count.ratio > 0 else { throw KimiQuotaConflict.inconsistent }
                    notes.append(title + "依据同一响应的已用与总额度计数，供应商比例字段报告为零。")
                }
            }
            if let metric = LiveQuota.percentage(title + "已用",reading.ratio*100) { metrics.append(metric) }
            if let reset = reading.reset ?? ratio?.reset { notes.append(title + "重置于 " + LiveQuota.dateLabel(reset)) }
        }
        guard !metrics.isEmpty else { throw AccountFailure.incomplete }
        return .init(updated:now,metrics:metrics,notes:notes)
    }
}

enum LiveQuota {
    static func date(_ raw:String?) throws -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        guard let parsed = parser.date(from:raw) ?? ISO8601DateFormatter().date(from:raw) else { throw AccountFailure.incomplete }
        return parsed
    }

    static func dateLabel(_ date:Date) -> String {
        date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier:"zh_CN")))
    }
    static func percentage(_ title:String, _ value:Decimal?) -> AccountMetric? {
        guard let value, !value.isNaN, value >= 0, value <= 100 else { return nil }
        return .init(title:title,value:value,unit:"%",kind:.percentage)
    }
    static func subscription(_ source:AccountSource, data:Data, now:Date) throws -> AccountSnapshot {
        let decoder = JSONDecoder()
        var metrics: [AccountMetric] = [], notes: [String] = []
        if source == .kimiCN || source == .kimiGlobal {
            return try decoder.decode(KimiQuotaReport.self,from:data).snapshot(now:now)
        }
        if source == .minimaxPlan {
            struct Window: Decodable {
                let model_name:String; let current_interval_remaining_percent, current_weekly_remaining_percent: Decimal?
                let current_interval_status: Int?
                let end_time, weekly_end_time: Int64?
            }
            struct Report: Decodable {
                struct Status: Decodable { let status_code:Int }
                let model_remains:[Window]?; let base_resp:Status?
            }
            let report = try decoder.decode(Report.self,from:data)
            if let status = report.base_resp?.status_code, status != 0 { throw AccountFailure.unauthorized }
            for window in (report.model_remains ?? []).prefix(64) {
                let name = String(window.model_name.prefix(80))
                if window.current_interval_status == 3 { notes.append(name + " · 不可用"); continue }
                for (title,remaining,end) in [("当前窗口",window.current_interval_remaining_percent,window.end_time),("周窗口",window.current_weekly_remaining_percent,window.weekly_end_time)] {
                    guard let remaining, let metric = percentage(name + " · " + title + "已用",100-remaining) else { continue }
                    metrics.append(metric)
                    if let end, end > 1_000_000_000_000 && end < 4_110_000_000_000 {
                        notes.append(name+" · "+title+"重置于 "+dateLabel(Date(timeIntervalSince1970:Double(end)/1000)))
                    }
                }
            }
        } else { throw AccountFailure.input }
        guard !metrics.isEmpty || !notes.isEmpty else { throw AccountFailure.incomplete }
        return .init(updated:now,metrics:metrics,notes:notes)
    }
}

extension AccountAPI {
    func githubUsage(key:String,now:Date) async throws -> AccountSnapshot {
        func fetchGitHub(_ url:URL) async throws -> Data {
            var request = URLRequest(url:url,timeoutInterval:20)
            request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            request.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")
            request.setValue("2026-03-10",forHTTPHeaderField:"X-GitHub-Api-Version")
            let (data,status) = try await transport(request)
            switch status {
            case 200: return data
            case 401,403: throw AccountFailure.unauthorized
            case 429: throw AccountFailure.limited
            default: throw AccountFailure.server(status)
            }
        }
        struct Identity: Decodable { let login:String }
        let user = try JSONDecoder().decode(Identity.self, from:try await fetchGitHub(URL(string:"https://api.github.com/user")!)).login
        guard user.range(of:"^[a-zA-Z0-9_-]{1,100}$",options:.regularExpression) != nil else { throw AccountFailure.response }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let parts = calendar.dateComponents([.year,.month],from:now)
        var url = URLComponents(string:"https://api.github.com/users/"+user+"/settings/billing/ai_credit/usage")!
        url.queryItems = [.init(name:"year",value:parts.year.map(String.init)),.init(name:"month",value:parts.month.map(String.init))]
        struct Usage: Decodable {
            struct Item: Decodable { let unitType:String; let grossQuantity, netQuantity, netAmount:Decimal }
            let usageItems:[Item]
        }
        let report = try JSONDecoder().decode(Usage.self,from:try await fetchGitHub(url.url!))
        let rows = report.usageItems.filter { $0.unitType.lowercased() == "ai-credits" }
        guard rows.count == report.usageItems.count else { throw AccountFailure.incomplete }
        return .init(updated:now,metrics:[
            .init(title:"本月使用",value:rows.reduce(0){$0+$1.grossQuantity},unit:"AI credits",kind:.spent),
            .init(title:"本月净计费",value:rows.reduce(0){$0+$1.netAmount},unit:"USD",kind:.spent)
        ],notes:["GitHub 个人计费报告 · @"+user+"。账单可能延迟，单位由 GitHub 定义。"])
    }
}
