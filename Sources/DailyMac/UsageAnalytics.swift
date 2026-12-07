import Darwin
import Foundation

enum UsageAnalyticsSource: String, CaseIterable, Codable, Sendable {
    case codex, claude, opencode

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .opencode: return "OpenCode"
        }
    }
}

struct UsageAmounts: Encodable, Sendable {
    var uncachedInput: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0
    var output: Int64 = 0
    var events = 0
    var costedEvents = 0
    var recordedUSD: Double?
    var total: Int64 { uncachedInput + cacheRead + cacheWrite + output }

    private enum CodingKeys: String, CodingKey {
        case total, uncachedInput, cacheRead, cacheWrite, output, events, costedEvents, recordedUSD
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(total, forKey: .total)
        try values.encode(uncachedInput, forKey: .uncachedInput)
        try values.encode(cacheRead, forKey: .cacheRead)
        try values.encode(cacheWrite, forKey: .cacheWrite)
        try values.encode(output, forKey: .output)
        try values.encode(events, forKey: .events)
        try values.encode(costedEvents, forKey: .costedEvents)
        try values.encodeIfPresent(recordedUSD, forKey: .recordedUSD)
    }

    mutating func add(_ value: UsageAmounts) {
        uncachedInput += value.uncachedInput
        cacheRead += value.cacheRead
        cacheWrite += value.cacheWrite
        output += value.output
        events += value.events
        costedEvents += value.costedEvents
        if let amount = value.recordedUSD { recordedUSD = (recordedUSD ?? 0) + amount }
    }
}

struct UsageDailyBucket: Encodable, Identifiable, Sendable {
    let date: Date
    var amounts = UsageAmounts()
    var id: Date { date }
}

struct UsageModelBucket: Encodable, Identifiable, Sendable {
    let source: UsageAnalyticsSource
    let provider: String
    let model: String
    var amounts = UsageAmounts()
    var id: [String] { [source.rawValue, provider, model] }
}

struct UsageProviderBucket: Encodable, Identifiable, Sendable {
    let source: UsageAnalyticsSource
    let provider: String
    var amounts = UsageAmounts()
    var id: [String] { [source.rawValue, provider] }
}

struct UsageCoverage: Encodable, Sendable {
    let source: UsageAnalyticsSource
    var files = 0
    var bytesRead = 0
    var reused = 0
    var limited = false
    var unavailable = false
    var unverifiedEvents = 0
}

struct UsageAnalyticsReport: Encodable, Sendable {
    let days: Int
    let since: Date
    let through: Date
    let timeZone: String
    let totals: UsageAmounts
    let daily: [UsageDailyBucket]
    let providers: [UsageProviderBucket]
    let models: [UsageModelBucket]
    let coverage: [UsageCoverage]
    let omittedProviderRows, omittedModelRows: Int
    let costBasis = "USD from OpenCode local message records; coverage is costedEvents/events."
}

struct UsageObservation: Sendable {
    let id: String
    let at: Date
    let model: String
    let provider: String
    let amounts: UsageAmounts
    var cwd: String? = nil
    var pricingProvider: String? = nil
}

struct UsageFileStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: Int64
    let seconds: Int
    let nanos: Int
    let changed: Int
    let changeNanos: Int

    init(_ status: stat) {
        device = status.st_dev
        inode = status.st_ino
        size = status.st_size
        seconds = status.st_mtimespec.tv_sec
        nanos = status.st_mtimespec.tv_nsec
        changed = status.st_ctimespec.tv_sec
        changeNanos = status.st_ctimespec.tv_nsec
    }

    static func regular(_ path: String) -> Self? {
        var s = stat()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        return Self(s)
    }
}

struct UsageDataset {
    var events: [UsageObservation] = []
    var limited = false
    var unverified = 0
}

enum UsageAnalyticsError: Error { case unsupportedPeriod }

actor UsageLedger {
    static let shared = UsageLedger()
    let home: URL
    let environment: [String: String]
    static let fileCap = 2 * 1024 * 1024
    static let byteBudget = 32 * 1024 * 1024
    private let logs = UsageLogReader()
    private let openCode = UsageOpenCodeReader()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home
        self.environment = environment
    }

    func report(days: Int, source: UsageAnalyticsSource? = nil, now: Date = Date(),
                calendar: Calendar = .current, detailLimit: Int = .max) throws -> UsageAnalyticsReport {
        guard [7, 30].contains(days) else { throw UsageAnalyticsError.unsupportedPeriod }
        let today = calendar.startOfDay(for: now)
        let since = calendar.date(byAdding: .day, value: 1 - days, to: today)!
        var daily = (0..<days).map { UsageDailyBucket(date: calendar.date(byAdding: .day, value: $0, to: since)!) }
        let dayStarts = daily.map(\.date)
        var models: [[String]: UsageModelBucket] = [:]
        var totals = UsageAmounts()
        var coverage: [UsageCoverage] = []
        for item in UsageAnalyticsSource.allCases where source == nil || source == item {
            try Task.checkCancellation()
            let (events, info) = try observations(source: item, since: since, now: now)
            for (i, event) in events.enumerated() {
                if i % 512 == 0 { try Task.checkCancellation() }
                // The boundaries are local midnights, including 23- and 25-hour days.
                var left = 0
                var right = dayStarts.count
                while right - left > 1 {
                    let middle = (left + right) / 2
                    if dayStarts[middle] <= event.at { left = middle } else { right = middle }
                }
                let index = left
                totals.add(event.amounts)
                daily[index].amounts.add(event.amounts)
                let key = [item.rawValue, event.provider, event.model]
                models[key, default: UsageModelBucket(source: item, provider: event.provider, model: event.model)].amounts.add(event.amounts)
            }
            coverage.append(info)
        }
        let ordered = models.values.sorted {
            $0.amounts.total == $1.amounts.total ? $0.id.lexicographicallyPrecedes($1.id) : $0.amounts.total > $1.amounts.total
        }
        var providers: [[String]: UsageProviderBucket] = [:]
        for row in ordered {
            let key = [row.source.rawValue, row.provider]
            providers[key, default: UsageProviderBucket(source: row.source, provider: row.provider)].amounts.add(row.amounts)
        }
        let grouped = providers.values.sorted {
            $0.amounts.total == $1.amounts.total ? $0.id.lexicographicallyPrecedes($1.id) : $0.amounts.total > $1.amounts.total
        }
        let limit = max(0, detailLimit)
        return UsageAnalyticsReport(days: days, since: since, through: now, timeZone: calendar.timeZone.identifier,
                                    totals: totals, daily: daily, providers: Array(grouped.prefix(limit)), models: Array(ordered.prefix(limit)),
                                    coverage: coverage, omittedProviderRows: max(0, grouped.count - limit),
                                    omittedModelRows: max(0, ordered.count - limit))
    }

    func observations(source item: UsageAnalyticsSource, since: Date, now: Date) throws -> ([UsageObservation], UsageCoverage) {
        var info = UsageCoverage(source: item)
        var unique: [String: UsageObservation] = [:]
        var conflictingPaths = Set<String>()
        func include(_ event: UsageObservation) {
            guard event.at >= since, event.at <= now else { return }
            // Claude streams partial copies; retain the largest metered response, then the latest.
            guard let previous = unique[event.id] else { unique[event.id] = event; return }
            if let a = previous.cwd, let b = event.cwd, a != b { conflictingPaths.insert(event.id) }
            var best = (previous.amounts.total, previous.at) >= (event.amounts.total, event.at) ? previous : event
            best.cwd = conflictingPaths.contains(event.id) ? nil : (event.cwd ?? previous.cwd)
            unique[event.id] = best
        }
        if item == .opencode {
            let database = OpenCodeDatabase.url(home: home, environment: environment)
            try openCode.read(database, info: &info).events.forEach(include)
        } else {
            let root = item == .codex ? configured("CODEX_HOME", or: ".codex") : configured("CLAUDE_CONFIG_DIR", or: ".claude")
            let files = try logs.files(source: item, root: root, since: since, now: now, info: &info)
            var budget = Self.byteBudget
            let readDeadline = DispatchTime.now().uptimeNanoseconds + 2_500_000_000
            for file in files {
                guard DispatchTime.now().uptimeNanoseconds < readDeadline else { info.limited = true; break }
                try Task.checkCancellation()
                let data = try logs.read(file, source: item, budget: &budget, info: &info)
                for event in data.events { include(event) }
            }
            logs.prune(source: item, files: Set(files.map(\.path)))
        }
        return (Array(unique.values), info)
    }

    private func configured(_ variable: String, or relative: String) -> URL {
        if let path = environment[variable], path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return home.appendingPathComponent(relative)
    }
}

// Reject control characters and oversized unexpected identifiers in labels and machine exports.
func usageLabel(_ label: String?, fallback: String) -> String {
    guard let label, !label.isEmpty, label.utf8.count <= 150,
          !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return fallback }
    return label
}

// Stored only on internal observations. Aggregate usage exports never include session paths.
func usageDirectory(_ path: String?) -> String? {
    guard let path, path.hasPrefix("/"), path.utf8.count < 4096,
          !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
    return path
}

struct UsageProjectResolver {
    var cache: [String: String] = [:]
    var limited = false
    private var resolutionNanos: UInt64 = 0

    mutating func path(_ directory: String?) -> String? {
        guard let directory else { return nil }
        if let known = cache[directory] { return known }
        guard cache.count < 2048, resolutionNanos < 1_000_000_000 else { limited = true; return nil }
        let started = DispatchTime.now().uptimeNanoseconds
        defer { resolutionNanos += DispatchTime.now().uptimeNanoseconds - started }
        let cwd = URL(fileURLWithPath: directory).standardizedFileURL.resolvingSymlinksInPath()
        var ancestor = cwd
        while ancestor.path != "/" {
            // .git can be a repository directory or a linked working-tree marker file.
            if FileManager.default.fileExists(atPath: ancestor.appendingPathComponent(".git").path) {
                cache[directory] = ancestor.path
                return ancestor.path
            }
            ancestor.deleteLastPathComponent()
        }
        cache[directory] = cwd.path
        return cwd.path
    }
}
