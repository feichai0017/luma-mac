import Foundation
import CryptoKit

enum ProjectCostPeriod: String, CaseIterable {
    case week = "7 天", thirty = "30 天", month = "本月"

    func start(_ now: Date, calendar: Calendar) -> Date {
        if self == .month { return calendar.dateInterval(of: .month, for: now)!.start }
        return calendar.date(byAdding: .day, value: self == .week ? -6 : -29,
                             to: calendar.startOfDay(for: now))!
    }
}

struct ProjectBudget: Codable, Equatable {
    let dollars: Double
    let warningPercent: Double

    var isValid: Bool {
        dollars.isFinite && dollars >= 0.01 && dollars <= 1e12 && (1...100).contains(warningPercent)
    }

    enum Status { case unknown, under, approaching, exceeded }

    func status(total: Double?) -> Status {
        guard let total else { return .unknown }
        if total >= dollars { return .exceeded }
        return total >= dollars * warningPercent / 100 ? .approaching : .under
    }
}

// Holds only local budget preferences. Never persists transcripts or joins gateway receipts to guesses about a project.
final class ProjectBudgets: @unchecked Sendable {
    static let shared = ProjectBudgets(defaults: .standard)
    private let prefix = "luma.projectBudgetByPath.v1."
    private let defaults: UserDefaults
    private struct Entry: Codable { let path: String; let budget: ProjectBudget }

    init(defaults: UserDefaults) { self.defaults = defaults }

    // Per-project preferences avoid whole-map read/modify/write races between separate app processes.
    func snapshot() throws -> [String: ProjectBudget] {
        var found: [String: ProjectBudget] = [:]
        for (key, raw) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            guard let data = raw as? Data else { throw CocoaError(.fileReadCorruptFile) }
            let entry = try JSONDecoder().decode(Entry.self, from: data)
            guard entry.budget.isValid, usageDirectory(entry.path) != nil else { throw CocoaError(.fileReadCorruptFile) }
            found[entry.path] = entry.budget
        }
        return found
    }

    func set(_ budget: ProjectBudget?, for path: String) throws {
        guard usageDirectory(path) != nil, budget?.isValid != false else {
            throw GatewayPoolError("请输入有效的月预算和 1 至 100 之间的提醒百分比。")
        }
        let key = prefix + SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        if let budget {
            defaults.set(try JSONEncoder().encode(Entry(path: path, budget: budget)), forKey: key)
        } else { defaults.removeObject(forKey: key) }
    }
}

struct ProjectCostAmounts: Encodable {
    var tokens: Int64 = 0
    var events = 0
    var recordedUSD: Double?
    var estimatedUSD: Double?
    var unknown = 0
    var observedUSD: Double? {
        guard recordedUSD != nil || estimatedUSD != nil else { return nil }
        return (recordedUSD ?? 0) + (estimatedUSD ?? 0)
    }
    mutating func include(_ event: UsageObservation, estimate: Double?) {
        tokens += event.amounts.total
        events += 1
        if let usd = event.amounts.recordedUSD { recordedUSD = (recordedUSD ?? 0) + usd }
        else if let estimate { estimatedUSD = (estimatedUSD ?? 0) + estimate }
        else { unknown += 1 }
    }
}

struct ProjectCostRow: Identifiable {
    let path: String?
    var id: String { path ?? "" }
    var name: String { path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "未归属项目" }
    var range = ProjectCostAmounts()
    var month = ProjectCostAmounts()
    var sources: [UsageAnalyticsSource: ProjectCostAmounts] = [:]
    var models: [UsageAnalyticsSource: Set<String>] = [:]
}

struct ProjectCostReport {
    let since: Date
    let monthStart: Date
    let rows: [ProjectCostRow]
    let coverage: [UsageCoverage]
    let totals: ProjectCostAmounts
    let lookupLimited: Bool
}

extension UsageLedger {
    func projectCosts(_ period: ProjectCostPeriod, rates: [GatewayTariff], budgets: [String: ProjectBudget],
                      now: Date = Date(), calendar: Calendar = .current) throws -> ProjectCostReport {
        let since = period.start(now, calendar: calendar)
        let month = ProjectCostPeriod.month.start(now, calendar: calendar)
        var resolver = UsageProjectResolver()
        var grouped: [String: ProjectCostRow] = [:]
        var coverage: [UsageCoverage] = []
        var totals = ProjectCostAmounts()
        let tariffs = Dictionary(rates.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var catalog: [String: GatewayTariff] = [:]
        var missing = Set<String>()
        for path in budgets.keys { grouped[path] = ProjectCostRow(path: path) }

        func rate(_ event: UsageObservation, _ source: UsageAnalyticsSource) -> GatewayTariff? {
            let provider: LocalGatewayProvider?
            switch source {
            case .claude: provider = .anthropic
            case .codex:
                let upstream = event.pricingProvider?.lowercased() ?? "openai"
                provider = LocalGatewayProvider.allCases.first { $0.rawValue.lowercased() == upstream }
            case .antigravity, .harness: provider = nil
            case .opencode:
                provider = LocalGatewayProvider.allCases.first { $0.rawValue.lowercased() == event.provider.lowercased() }
            }
            guard let provider else { return nil }
            let key = provider.rawValue + "/" + event.model
            if let custom = tariffs[key] { return custom }
            if provider == .anthropic, event.model.hasPrefix("claude-sonnet-4-5"),
               event.amounts.uncachedInput + event.amounts.cacheRead + event.amounts.cacheWrite > 200_000 {
                return nil
            }
            if let hit = catalog[key] { return hit }
            if missing.contains(key) { return nil }
            var standard: GatewayTariff?
            switch provider {
            case .openAI: standard = GatewayTariff.standardOpenAI(model: event.model)
            case .anthropic:
                // Standard API-equivalent rates, USD per million tokens. A cache-write estimate
                // needs a user rate because most local logs do not distinguish cache lifetimes.
                let price: (Double, Double, Double)?
                switch event.model {
                case "claude-sonnet-4-5", "claude-sonnet-4-5-20250929", "claude-sonnet-4-6":
                    price = (3, 0.3, 15)
                case "claude-haiku-4-5", "claude-haiku-4-5-20251001": price = (1, 0.1, 5)
                default: price = nil
                }
                if let price {
                    standard = GatewayTariff(provider: provider, model: event.model, input: price.0,
                                             cached: price.1, output: price.2, cacheWrite: nil)
                }
            default: break
            }
            if let standard { catalog[key] = standard } else { missing.insert(key) }
            return standard
        }

        for source in UsageAnalyticsSource.allCases {
            let (events, info) = try observations(source: source, since: min(since, month), now: now)
            coverage.append(info)
            for (i, event) in events.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                guard !event.activityOnly else { continue }
                let path = resolver.path(event.cwd)
                let key = path ?? ""
                let a = event.amounts
                let estimate = a.recordedUSD == nil ? rate(event, source)?.estimate(
                    uncachedInput: a.uncachedInput, cacheRead: a.cacheRead,
                    cacheWritten: a.cacheWrite, outputTokens: a.output) : nil
                if event.at >= since {
                    grouped[key, default: .init(path: path)].range.include(event, estimate: estimate)
                    grouped[key, default: .init(path: path)].sources[source, default: .init()].include(event, estimate: estimate)
                    grouped[key, default: .init(path: path)].models[source, default: []].insert(event.model)
                    totals.include(event, estimate: estimate)
                }
                if event.at >= month { grouped[key, default: .init(path: path)].month.include(event, estimate: estimate) }
            }
        }
        let rows = grouped.values.filter { $0.range.events > 0 || ($0.path.flatMap { budgets[$0] } != nil) }.sorted {
            let a = ($0.range.observedUSD ?? -1, $0.range.tokens), b = ($1.range.observedUSD ?? -1, $1.range.tokens)
            return a == b ? $0.id < $1.id : a > b
        }
        return ProjectCostReport(since: since, monthStart: month, rows: rows, coverage: coverage,
                                 totals: totals, lookupLimited: resolver.limited)
    }
}

extension ProjectCostPeriod {
    init?(argument: String?) {
        switch argument {
        case "week": self = .week
        case "30d": self = .thirty
        case "month": self = .month
        default: return nil
        }
    }
}

struct ProjectCostQuery: Encodable {
    let since: Date
    let currency = "USD"
    let hasUsage: Bool
    let amounts: ProjectCostAmounts
    let incompleteCoverage: Bool

    init(report: ProjectCostReport, directory: String) {
        var resolver = UsageProjectResolver()
        let path = resolver.path(directory)
        let amounts = report.rows.first { $0.path == path && path != nil }?.range ?? ProjectCostAmounts()
        self.amounts = amounts
        since = report.since
        hasUsage = amounts.events > 0
        incompleteCoverage = report.lookupLimited || report.coverage.contains { $0.unavailable || $0.limited || $0.unverifiedEvents > 0 }
    }

    static func json(path: String, period: ProjectCostPeriod) async throws -> Data {
        let report = try await UsageLedger.shared.projectCosts(period, rates: GatewayTariffBook.shared.snapshot(), budgets: [:])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Self(report: report, directory: path))
    }
}
