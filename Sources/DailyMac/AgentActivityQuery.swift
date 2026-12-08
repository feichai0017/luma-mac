import Foundation

struct AgentCalendarLink {
    let date: Date

    init?(url: URL, now: Date = Date()) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "luma-workbench-tool", c.host == "usage-calendar", c.user == nil, c.password == nil,
              c.port == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
              let items = c.queryItems, items.count == 1, items[0].name == "date",
              let key = items[0].value, key.utf8.count == 10 else { return nil }
        let format = AgentActivityQuery.dateFormat(in: .current)
        guard let date = format.date(from: key), format.string(from: date) == key, date <= now else { return nil }
        self.date = date
    }

    static func address(_ formattedDay: String) -> String {
        "luma-workbench-tool://usage-calendar?date=" + formattedDay
    }
}

/// Calendar dates on the wire use the same local time zone as the desktop calendar.
enum AgentActivityQuery {
    enum InvalidDate: Error { case invalid }
    struct Day: Encodable {
        let date: String
        let sources: [UsageDailySource]
        let modelDetails: [DayModelDetail]?
    }
    struct DayModelDetail: Encodable {
        let source: UsageAnalyticsSource
        let amounts: UsageAmounts
        let models: [UsageModelBucket]
        let omittedModelRows: Int
    }
    struct Heatmap: Encodable {
        struct Series: Encodable {
            let source: UsageAnalyticsSource
            var states: [UsageDailySource.State]
            var tokens: [Int64?]
        }
        let timeZone: String
        let dates: [String]
        let series: [Series]
        let coverage: [UsageCoverage]
        let nextAction: String
    }
    struct CalendarResult: Encodable {
        let month: String
        let timeZone: String
        let nextAction: String
        let days: [Day]
        let coverage: [UsageCoverage]
    }

    fileprivate static func dateFormat(in timeZone: TimeZone) -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        format.isLenient = false
        return format
    }

    static func calendar(period: String?, ledger: UsageLedger = .shared, now: Date = Date(),
                         timeZone: TimeZone = .current) async throws -> CalendarResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let format = dateFormat(in: timeZone)
        var focus = now
        var selected: String?
        if let period {
            guard period.utf8.count == 7 || period.utf8.count == 10 else { throw InvalidDate.invalid }
            let key = period.count == 7 ? period + "-01" : period
            guard let date = format.date(from: key), key == format.string(from: date),
                  date <= now else { throw InvalidDate.invalid }
            focus = date
            if period.count == 10 { selected = key }
        }
        let report = try await ledger.month(containing: focus, now: now, calendar: calendar)
        let days = report.daily.compactMap { day -> Day? in
            let key = format.string(from: day.date)
            guard selected == nil || selected == key else { return nil }
            let details: [DayModelDetail]? = selected == nil ? nil : day.sources.compactMap { row in
                guard let amounts = row.amounts else { return nil }
                return DayModelDetail(source: row.source, amounts: amounts, models: row.models, omittedModelRows: row.omittedModelRows)
            }
            return Day(date: key, sources: day.sources, modelDetails: details)
        }
        return CalendarResult(month: String(format.string(from: focus).prefix(7)), timeZone: timeZone.identifier,
                              nextAction: AgentCalendarLink.address(format.string(from: focus)), days: days, coverage: report.coverage)
    }

    static func calendarPayload(period: String?) async throws -> Data {
        guard period == "26w" else { return try await MaintenanceReview.encode(calendar(period: period)) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let report = try await UsageLedger.shared.heatmap(now: Date(), calendar: calendar)
        let formatter = dateFormat(in: calendar.timeZone)
        let dates = report.days.map { formatter.string(from: $0.date) }
        let series = UsageAnalyticsSource.allCases.map { source in
            var row = Heatmap.Series(source: source, states: [], tokens: [])
            for day in report.days {
                let reading = day.sources.first { $0.source == source }
                row.states.append(reading?.state ?? .unknown)
                row.tokens.append(reading?.tokens)
            }
            return row
        }
        let result = Heatmap(timeZone: report.timeZone, dates: dates, series: series, coverage: report.coverage,
                             nextAction: AgentCalendarLink.address(formatter.string(from: report.through)))
        return try MaintenanceReview.encode(result)
    }

    static func connections() throws -> Data {
        let report = try AgentConnectionStatus.read(defaults: AgentQuotaReport.sharedDefaults,
                                                     clients: UsageAnalyticsSource.allCases.map(\.rawValue))
        return try MaintenanceReview.encode(report)
    }

    static func source(_ value: String) -> UsageAnalyticsSource? {
        UsageAnalyticsSource(rawValue: value == "dsh" ? "harness" : value)
    }

    static func usage(days: Int, source: UsageAnalyticsSource?, basis: String) async throws -> Data {
        if basis == "gateway" { return try MaintenanceReview.encode(GatewayUsageReport.read(days: days)) }
        let report = try await UsageLedger.shared.report(days: days, source: source, detailLimit: 48)
        return try MaintenanceReview.encode(report)
    }

    private static func cliUsage(_ flags: ArraySlice<String>) async throws -> Data {
        guard flags.count.isMultiple(of: 2) else { throw InvalidDate.invalid }
        var options: [String: String] = [:]
        var pairs = flags.makeIterator()
        while let key = pairs.next(), let value = pairs.next() {
            guard ["--days", "--source", "--basis"].contains(key), options.updateValue(value, forKey: key) == nil
            else { throw InvalidDate.invalid }
        }
        let basis = options["--basis"] ?? "sessions"
        let selected = options["--source"].flatMap(source)
        guard let days = Int(options["--days"] ?? "7"), [7, 30].contains(days),
              ["sessions", "gateway"].contains(basis),
              options["--source"] == nil || (basis == "sessions" && selected != nil)
        else { throw InvalidDate.invalid }
        return try await usage(days: days, source: selected, basis: basis)
    }

    static func cli(_ args: [String]) async -> Int32 {
        do {
            let data: Data
            switch args {
            case ["agent", "connections", "--json"]:
                data = try connections()
            case ["agent", "calendar", "--json"]:
                data = try await calendarPayload(period: nil)
            case ["agent", "calendar", "--json", "--weeks", "26"]:
                data = try await calendarPayload(period: "26w")
            case let values where Array(values.prefix(3)) == ["agent", "usage", "--json"]:
                data = try await cliUsage(values.dropFirst(3))
            default:
                guard args.count == 5, Array(args.prefix(3)) == ["agent", "calendar", "--json"],
                      (args[3] == "--month" && args[4].count == 7) || (args[3] == "--date" && args[4].count == 10)
                else { throw InvalidDate.invalid }
                data = try await calendarPayload(period: args[4])
            }
            FileHandle.standardOutput.write(data + Data([10]))
            return 0
        } catch {
            FileHandle.standardError.write(Data("agent calendar --json [--month YYYY-MM | --date YYYY-MM-DD | --weeks 26] | agent connections --json | agent usage --json [--days 7|30] [--source CLIENT | --basis gateway]\n".utf8))
            return 2
        }
    }
}
