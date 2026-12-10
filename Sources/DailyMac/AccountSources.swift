import Foundation

enum AccountProvider: String, CaseIterable, Codable, Identifiable {
    case codex, claude, deepseek, openrouter, openai, copilot, gemini, cursor, kimi, minimax, antigravity, opencode, harness, kiro, warp, droid
    var id: Self { self }

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .deepseek: return "DeepSeek"
        case .openrouter: return "OpenRouter"
        case .openai: return "OpenAI API"
        case .copilot: return "GitHub Copilot"
        case .gemini: return "Gemini CLI"
        case .cursor: return "Cursor"
        case .kimi: return "Kimi"
        case .minimax: return "MiniMax"
        case .antigravity: return "Antigravity"
        case .opencode: return "OpenCode"
        case .harness: return "DeepSeek Harness"
        case .kiro: return "Kiro"
        case .warp: return "Warp"
        case .droid: return "Factory Droid"
        }
    }

    var dashboard: URL {
        let address: String
        switch self {
        case .codex: address = "https://chatgpt.com/codex/settings/usage"
        case .claude: address = "https://claude.ai/settings/usage"
        case .deepseek, .harness: address = "https://platform.deepseek.com/usage"
        case .openrouter: address = "https://openrouter.ai/activity"
        case .openai: address = "https://platform.openai.com/usage"
        case .copilot: address = "https://github.com/settings/copilot"
        case .gemini: address = "https://aistudio.google.com/"
        case .cursor: address = "https://cursor.com/dashboard"
        case .kimi: address = "https://www.kimi.com/code"
        case .minimax: address = "https://platform.minimax.io/"
        case .antigravity: address = "https://antigravity.google/"
        case .opencode: address = "https://opencode.ai/zen"
        case .kiro: address = "https://app.kiro.dev/"
        case .warp: address = "https://docs.warp.dev/support-and-community/plans-and-billing/credits/"
        case .droid: address = "https://app.factory.ai/"
        }
        return URL(string: address)!
    }

    var manualHint: String {
        switch self {
        case .kiro: return "在 Kiro 的 Account & Billing 查看用量，然后手动记录。"
        case .warp: return "在 Warp 的 Settings → Billing and usage 查看额度，然后手动记录。"
        case .droid: return "在 Factory 的 Settings → Usage 查看额度，或在 Droid 输入 /limits 后手动记录。"
        default: return AccountSource.manual.hint
        }
    }

    var sources: [AccountSource] {
        switch self {
        case .deepseek, .harness: return [.manual, .deepseek]
        case .openrouter: return [.manual, .routerKey, .routerCredits]
        case .openai: return [.manual, .openAICost]
        #if LUMA_STORE
        case .codex, .claude: return [.manual]
        #else
        case .codex: return [.codexLive, .manual]
        case .claude: return [.claudeStatus, .manual]
        #endif
        case .opencode: return [.opencodeGo, .manual]
        case .cursor: return [.cursorWeb, .manual]
        case .warp: return [.warpCredits, .manual]
        case .kiro: return [.kiroCredits, .manual]
        case .gemini: return [.geminiQuota, .manual]
        case .antigravity: return [.antigravityQuota, .manual]
        case .droid: return [.factoryLimits, .factoryPersonal, .manual]
        case .copilot: return [.githubCredits, .manual]
        case .kimi: return [.kimiCN, .kimiGlobal, .manual]
        case .minimax: return [.minimaxPlan, .manual]
        }
    }
}

enum AccountSource: String, Codable {
    case manual, deepseek, routerKey, routerCredits, openAICost, codexLive, claudeStatus, kimiCN, kimiGlobal, minimaxPlan, githubCredits
    case nativeLogin
    case opencodeGo, cursorWeb, warpCredits, kiroCredits, geminiQuota, antigravityQuota, factoryLimits, factoryPersonal

    var title: String {
        switch self {
        case .nativeLogin: return "本机客户端登录"
        case .codexLive: return "Codex 订阅实时查询"
        case .claudeStatus: return "Claude Code 实时会话配额"
        case .kimiCN: return "Kimi Code · 国内"
        case .kimiGlobal: return "Kimi Code · 国际"
        case .minimaxPlan: return "MiniMax Token Plan"
        case .opencodeGo: return "OpenCode Go 订阅额度"
        case .cursorWeb: return "Cursor 独立网页登录"
        case .warpCredits: return "Warp 月度 Credits（实验性）"
        case .kiroCredits: return "Kiro 用量窗口"
        case .geminiQuota: return "Gemini CLI 项目配额"
        case .antigravityQuota: return "Antigravity 模型配额"
        case .factoryLimits: return "Droid 订阅窗口"
        case .factoryPersonal: return "Factory Enterprise 个人用量"
        case .githubCredits: return "Copilot 个人 AI Credits"
        case .manual: return "手动记录"
        case .deepseek: return "DeepSeek 余额"
        case .routerKey: return "OpenRouter 密钥用量"
        case .routerCredits: return "OpenRouter 账户余额"
        case .openAICost: return "OpenAI 组织费用"
        }
    }

    var hint: String {
        switch self {
        case .nativeLogin: return "通过官方 CLI 复核已接入的本机身份。Codex 订阅同时读取可用的官方配额窗口。"
        case .codexLive: return "保存后可在终端通过 Codex 官方登录。不同档案各有自己的 CODEX_HOME，刷新直接查询该身份。"
        case .claudeStatus: return "保存后登录并启动此档案中的 Claude Code。收到服务端响应时，官方状态栏会提供配额窗口。"
        case .kimiCN, .kimiGlobal: return "使用该地区用户明确授权的 Kimi Code 访问令牌，读取服务端提供的用量窗口。"
        case .minimaxPlan: return "使用国际站 MiniMax Token Plan 密钥，读取各模型的窗口与周额度。"
        case .opencodeGo: return "使用当前订阅或团队成员的 Go API Key，查询滚动 5 小时、周、月使用比例和重置时间。"
        case .cursorWeb: return "保存后点「在独立窗口打开此账号的官方用量页」并登录 Cursor。刷新使用此档案的独立网页会话。"
        case .warpCredits: return "使用 Warp 个人 API Key 查询月度 Credits。服务可能限制第三方客户端；限流时可打开 Warp 的 Billing and usage。"
        case .kiroCredits: return "使用已获准查询 GetUsageLimits 的 Kiro OAuth 访问令牌。组织账号可填写 AWS Profile ARN。访问令牌过期后需更换。"
        case .geminiQuota, .antigravityQuota:
            #if LUMA_STORE
            return "使用获准访问该产品的 Google OAuth 访问令牌，可指定项目 ID。令牌到期后需更换。"
            #else
            return "可用你注册的桌面客户端登录 Google 并自动续期，也可填写已有访问令牌。配额按所选产品与项目读取。"
            #endif
        case .factoryLimits: return "使用 Factory 个人 API Key 获取该订阅公开的 5 小时、周和月窗口。"
        case .factoryPersonal: return "Enterprise 成员的 Factory API Key 可按 UTC 月读取本人的 Factory Standard Credits。"
        case .githubCredits: return "使用该 GitHub 账号获准读取个人计费数据的 token。此接口按月报告用量，组织代付额度需在组织账单查看。"
        case .manual: return "可以从官方页面抄录额度使用率和重置时间。"
        case .deepseek: return "需要 DeepSeek 平台 API Key，读取该平台账户的余额。"
        case .routerKey: return "需要 OpenRouter 普通 API Key，只读取这把密钥的用量和额度。"
        case .routerCredits: return "需要 OpenRouter Management Key，读取账户累计充值和消费。"
        case .openAICost: return "需要 OpenAI 组织 Admin Key，读取 UTC 本月截至刷新时的组织费用。"
        }
    }
}

struct AccountMetric: Codable, Equatable {
    enum Kind: String, Codable { case balance, purchased, spent, limit, granted, paid, percentage }
    struct Window: Codable, Hashable {
        let pool: String
        let position: String
        let minutes: Int?
    }
    let title: String
    let value: Decimal
    let unit: String
    let kind: Kind
    var window: Window?
    var resetsAt: Date?

    var display: String {
        let number = NSDecimalNumber(decimal: value)
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 8
        let formatted = formatter.string(from: number) ?? number.stringValue
        if number != .zero, formatted == formatter.string(from: NSDecimalNumber.zero) { return number.stringValue + " " + unit }
        return unit == "%" ? formatted + "%" : formatted + " " + unit
    }
}

struct AccountSnapshot: Codable, Equatable {
    let updated: Date
    let metrics: [AccountMetric]
    var notes: [String]
    var accountFingerprint: String? = nil
    var completeQuotaWindows: Bool?
    var quotaRestricted: Bool?
    var quotaScopeFingerprint: String?

    /// Codex can omit ordinaryUsageAllowed. A new percentage or reset time
    /// alone does not supersede an explicit restriction.
    func preservingRestriction(from previous: Self?) -> Self {
        guard previous?.quotaRestricted == true, quotaRestricted == nil else { return self }
        var result = self
        result.quotaRestricted = true
        result.notes.append("上次官方报告的限制仍在等待服务端确认解除。")
        return result
    }
}

enum AccountFailure: LocalizedError {
    case input, missingKey, connection, response, unauthorized, limited, server(Int), oversized, keychain, persistence, incomplete, wrongIdentity

    var errorDescription: String? {
        switch self {
        case .input: return "请检查名称、额度和提醒数值。"
        case .missingKey: return "请编辑此账号，填写此数据源所需的密钥。"
        case .connection: return "请求未完成，请检查网络后重试。"
        case .response: return "服务商返回了无法识别的数据。"
        case .unauthorized: return "服务商拒绝访问，请检查密钥类型和读取权限。"
        case .limited: return "服务商限制了请求频率，请稍后再刷新。"
        case .server(let code): return "服务商返回 HTTP \(code)。"
        case .oversized: return "响应超过大小限制。"
        case .wrongIdentity: return "当前身份与这份档案登记的账号不同。请切回原账号，或为新身份另建档案。"
        case .keychain: return "系统钥匙串读写失败。"
        case .persistence: return "账号记录保存失败。"
        case .incomplete: return "服务商返回了部分组织费用，本次数据未计入。"
        }
    }
}

private final class AccountNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AccountAPI {
    typealias Transport = (URLRequest) async throws -> (Data, Int)
    var transport: Transport = fetch

    private static func fetch(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: AccountNoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let reply = response as? HTTPURLResponse else { throw AccountFailure.response }
        guard (200..<300).contains(reply.statusCode) else { return (Data(), reply.statusCode) }
        let cap = 512 * 1024
        guard response.expectedContentLength <= cap else { throw AccountFailure.oversized }
        var data = Data()
        for try await byte in bytes {
            guard data.count < cap else { throw AccountFailure.oversized }
            data.append(byte)
        }
        return (data, reply.statusCode)
    }

    func snapshot(_ source: AccountSource, key: String, now: Date = Date(), scope: String? = nil) async throws -> AccountSnapshot {
        guard !key.isEmpty, key.utf8.count <= 8192, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AccountFailure.missingKey }
        if ProviderUsage.remoteSources.contains(source) { return try await ProviderUsage.fetch(source, key: key, scope: scope, now: now, transport: transport) }
        if source == .githubCredits { return try await githubUsage(key:key,now:now) }
        let url: URL
        switch source {
        case .nativeLogin, .codexLive, .claudeStatus, .githubCredits, .cursorWeb, .warpCredits, .kiroCredits, .geminiQuota, .antigravityQuota, .factoryLimits, .factoryPersonal, .opencodeGo: throw AccountFailure.input
        case .kimiCN: url = URL(string:"https://api.kimi.com/coding/v1/usages")!
        case .kimiGlobal: url = URL(string:"https://api.kimi.ai/coding/v1/usages")!
        case .minimaxPlan: url = URL(string:"https://www.minimax.io/v1/token_plan/remains")!
        case .manual: throw AccountFailure.input
        case .deepseek: url = URL(string: "https://api.deepseek.com/user/balance")!
        case .routerKey: url = URL(string: "https://openrouter.ai/api/v1/key")!
        case .routerCredits: url = URL(string: "https://openrouter.ai/api/v1/credits")!
        case .openAICost:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            guard let interval = calendar.dateInterval(of: .month, for: now) else { throw AccountFailure.input }
            var parts = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            let start = Int(interval.start.timeIntervalSince1970)
            let end = Int(now.timeIntervalSince1970)
            guard end > start else { return .init(updated: now, metrics: [], notes: ["UTC 新月份刚刚开始。"]) }
            parts.queryItems = [URLQueryItem(name: "start_time", value: String(start)),
                                URLQueryItem(name: "end_time", value: String(end)),
                                URLQueryItem(name: "bucket_width", value: "1d"), URLQueryItem(name: "limit", value: "31")]
            url = parts.url!
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let data: Data
        let status: Int
        do { (data, status) = try await transport(request) }
        catch let failure as AccountFailure { throw failure }
        catch { throw AccountFailure.connection }
        switch status {
        case 200..<300: break
        case 401, 403: throw AccountFailure.unauthorized
        case 429: throw AccountFailure.limited
        default: throw AccountFailure.server(status)
        }
        do { return try decode(source, data, now) }
        catch let failure as KimiQuotaConflict { throw failure }
        catch let failure as AccountFailure { throw failure }
        catch { throw AccountFailure.response }
    }

    private func decode(_ source: AccountSource, _ data: Data, _ now: Date) throws -> AccountSnapshot {
        struct Deep: Decodable {
            struct Row: Decodable { let currency, total_balance, granted_balance, topped_up_balance: String }
            let is_available: Bool
            let balance_infos: [Row]
        }
        struct RouterCredits: Decodable { let total_credits, total_usage: Decimal }
        struct RouterKey: Decodable {
            let usage: Decimal
            let usage_monthly, usage_weekly, usage_daily, limit, limit_remaining: Decimal?
            let limit_reset: String?
        }
        struct Organization: Decodable {
            struct Bucket: Decodable {
                struct Result: Decodable {
                    struct Amount: Decodable { let value: Decimal; let currency: String }
                    let amount: Amount
                }
                let results: [Result]
            }
            let data: [Bucket]
            let has_more: Bool
        }
        let decoder = JSONDecoder()
        var metrics: [AccountMetric] = []
        var notes: [String] = []
        func add(_ title: String, _ value: Decimal?, _ unit: String, _ kind: AccountMetric.Kind) {
            if let value { metrics.append(.init(title: title, value: value, unit: unit, kind: kind)) }
        }
        func currency(_ raw: String) throws -> String {
            let upper = raw.uppercased()
            guard upper.utf8.count == 3, upper.utf8.allSatisfy({ (65...90).contains($0) }) else { throw AccountFailure.response }
            return upper
        }
        switch source {
        case .kimiCN, .kimiGlobal, .minimaxPlan: return try LiveQuota.subscription(source,data:data,now:now)
        case .manual, .nativeLogin, .codexLive, .claudeStatus, .githubCredits, .cursorWeb, .warpCredits, .kiroCredits, .geminiQuota, .antigravityQuota, .factoryLimits, .factoryPersonal, .opencodeGo: throw AccountFailure.input
        case .deepseek:
            let response = try decoder.decode(Deep.self, from: data)
            notes = [response.is_available ? "服务商报告账户可调用 API。" : "服务商报告账户当前无法调用 API。"]
            for row in response.balance_infos {
                let unit = try currency(row.currency)
                func amount(_ raw: String) throws -> Decimal {
                    guard raw.range(of: #"^-?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
                          let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { throw AccountFailure.response }
                    return value
                }
                add("可用余额", try amount(row.total_balance), unit, .balance)
                add("已充值余额", try amount(row.topped_up_balance), unit, .paid)
                add("赠送余额", try amount(row.granted_balance), unit, .granted)
            }
            if response.balance_infos.isEmpty { notes.append("平台暂未列出任何币种余额。") }
        case .routerCredits:
            let response = try decoder.decode(AccountEnvelope<RouterCredits>.self, from: data).data
            add("账户余额", response.total_credits - response.total_usage, "USD", .balance)
            add("累计充值", response.total_credits, "USD", .purchased)
            add("累计支出", response.total_usage, "USD", .spent)
        case .routerKey:
            let response = try decoder.decode(AccountEnvelope<RouterKey>.self, from: data).data
            add("密钥剩余额度", response.limit_remaining, "USD", .balance)
            add("累计用量", response.usage, "USD", .spent)
            add("今日用量", response.usage_daily, "USD", .spent)
            add("本周用量", response.usage_weekly, "USD", .spent)
            add("本月用量", response.usage_monthly, "USD", .spent)
            add("密钥额度", response.limit, "USD", .limit)
            if response.limit == nil { notes.append("服务商未报告密钥额度上限。") }
            if let period = response.limit_reset, let name = ["daily":"每日","weekly":"每周","monthly":"每月"][period] {
                notes.append("密钥额度按" + name + "重置。")
            }
        case .openAICost:
            let response = try decoder.decode(Organization.self, from: data)
            guard !response.has_more else { throw AccountFailure.incomplete }
            var totals: [String: Decimal] = [:]
            for bucket in response.data {
                for result in bucket.results { totals[try currency(result.amount.currency), default: 0] += result.amount.value }
            }
            for unit in totals.keys.sorted() { add("本月组织费用", totals[unit], unit, .spent) }
            notes.append("按 UTC 自然月汇总，截至本次刷新。")
            if totals.isEmpty { notes.append("此期间尚无费用记录。") }
        }
        return .init(updated: now, metrics: metrics, notes: notes)
    }
}

private struct AccountEnvelope<T: Decodable>: Decodable { let data: T }
