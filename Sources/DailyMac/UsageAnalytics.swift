import Darwin
import Foundation

enum UsageAnalyticsSource: String, CaseIterable, Codable, Sendable {
    case codex, claude, opencode, antigravity, harness

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .opencode: return "OpenCode"
        case .antigravity: return "Antigravity"
        case .harness: return "DeepSeek Harness"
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

struct UsageDailySource: Encodable, Identifiable, Sendable {
    enum State: String, Encodable, Sendable { case metered, activityOnly, noRecords, unknown }
    let source: UsageAnalyticsSource
    let state: State
    let tokens: Int64?
    let activityOnlyEvents: Int
    var amounts: UsageAmounts? = nil
    var models: [UsageModelBucket] = []
    var omittedModelRows = 0
    var id: UsageAnalyticsSource { source }

    // The month grid and the protocol send compact cells. The selected-day
    // response explicitly includes these model details when requested.
    enum CodingKeys: String, CodingKey { case source, state, tokens, activityOnlyEvents }
}

struct UsageHeatmapDay: Encodable, Identifiable, Sendable {
    let date: Date
    let sources: [UsageDailySource]
    var id: Date { date }
}

struct UsageHeatmapReport: Encodable, Sendable {
    let since, through: Date
    let timeZone: String
    let days: [UsageHeatmapDay]
    let coverage: [UsageCoverage]
}

struct UsageProfileTotals: Identifiable, Sendable {
    let id: UUID
    let source: UsageAnalyticsSource
    var amounts = UsageAmounts()
    var available = false
    var partial = false
}

struct UsageDailyBucket: Encodable, Identifiable, Sendable {
    let date: Date
    var sources: [UsageDailySource] = []
    var amounts = UsageAmounts()
    var id: Date { date }
}

struct UsageModelBucket: Encodable, Identifiable, Sendable {
    let source: UsageAnalyticsSource
    let provider: String
    let model: String
    var amounts = UsageAmounts()
    var id: [String] { [source.rawValue, provider, model] }

    static func ranked(_ left: Self, _ right: Self) -> Bool {
        left.amounts.total == right.amounts.total ? left.id.lexicographicallyPrecedes(right.id) : left.amounts.total > right.amounts.total
    }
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
    var managedRoots = 0
    // The IDs stay in the UI process. Only the number of roots is exported.
    var profiles: [UUID: UsageProfileTotals] = [:]

    enum CodingKeys: String, CodingKey {
        case source, files, bytesRead, reused, limited, unavailable, unverifiedEvents, managedRoots
    }
}

struct UsageAnalyticsReport: Encodable, Sendable {
    let days: Int
    let since: Date
    let through: Date
    let timeZone: String
    let totals: UsageAmounts
    let attributed: UsageAmounts
    let unattributed: UsageAmounts
    let profiles: [UsageProfileTotals]
    let daily: [UsageDailyBucket]
    let providers: [UsageProviderBucket]
    let models: [UsageModelBucket]
    let coverage: [UsageCoverage]
    let omittedProviderRows, omittedModelRows: Int
    let costBasis = "USD recorded in the client ledger. A client may use its price catalog. Missing cost is unknown."
    enum CodingKeys: String, CodingKey {
        case days, since, through, timeZone, totals, attributed, unattributed, daily, providers, models
        case coverage, omittedProviderRows, omittedModelRows, costBasis
    }
}

struct UsageObservation: Sendable {
    let id: String
    let at: Date
    let model: String
    let provider: String
    let amounts: UsageAmounts
    var cwd: String? = nil
    var pricingProvider: String? = nil
    var activityOnly: Bool = false
    var activityGroup: String? = nil
    var profileID: UUID? = nil
    var usageSession: String? = nil
    var observedAccountID: String? = nil
    var harnessReceipt: HarnessStatusEvidence.Receipt? = nil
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
    static let shared = UsageLedger(profileDefaults: Bundle.main.bundleIdentifier == nil
        ? UserDefaults(suiteName: "org.lumaworkbench.DailyMac") : .standard)
    let home: URL
    let environment: [String: String]
    static let byteBudget = 1_024 * 1024 * 1024
    private let scanBudget: Int
    private let profileDefaults: UserDefaults?
    private let logs = UsageLogReader()
    private let openCode = UsageOpenCodeReader()
    // The Mac overview and the detail sheet often request the same month in quick succession.
    // Keep only a brief aggregate, never transcripts or raw addresses.
    private var lastMonth: (start: Date, day: Date, calendar: Calendar, registry: Int?, time: Date, report: UsageAnalyticsReport)?
    private var lastHeatmap: (day: Date, calendar: Calendar, registry: Int?, time: Date, report: UsageHeatmapReport)?

    private var registryFingerprint: Int? { profileDefaults?.data(forKey: "accountBook.v1")?.hashValue }

    func profileIDs(for source: UsageAnalyticsSource) throws -> Set<UUID> {
        guard let data = profileDefaults?.data(forKey: "accountBook.v1") else { return [] }
        guard data.count <= 8_000_000, let registry = try? JSONDecoder().decode(Registry.self, from: data),
              Set(registry.profiles.map(\.id)).count == registry.profiles.count else { throw UsageOwnershipFiles.Issue.malformed }
        return Set(registry.profiles.filter { $0.provider == source.rawValue }.map(\.id))
    }

    func invalidateOwnership() {
        lastMonth = nil
        lastHeatmap = nil
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         profileDefaults: UserDefaults? = nil, byteBudget: Int = UsageLedger.byteBudget) {
        self.scanBudget = max(2 * 1024 * 1024, byteBudget)
        self.profileDefaults = profileDefaults
        self.home = home
        self.environment = environment
    }

    func report(days: Int, source: UsageAnalyticsSource? = nil, now: Date = Date(),
                calendar: Calendar = .current, detailLimit: Int = .max) throws -> UsageAnalyticsReport {
        guard [7, 30].contains(days) else { throw UsageAnalyticsError.unsupportedPeriod }
        let today = calendar.startOfDay(for: now)
        let since = calendar.date(byAdding: .day, value: 1 - days, to: today)!
        return try aggregate(since: since, through: now, days: days, source: source, calendar: calendar, detailLimit: detailLimit)
    }

    func month(containing date: Date, now: Date = Date(), calendar: Calendar = .current) throws -> UsageAnalyticsReport {
        guard let interval = calendar.dateInterval(of: .month, for: date), interval.start <= now else {
            throw UsageAnalyticsError.unsupportedPeriod
        }
        let today = calendar.startOfDay(for: now)
        let registry = registryFingerprint
        if let cache = lastMonth, cache.start == interval.start, cache.day == today, cache.calendar == calendar, cache.registry == registry,
           (0..<30).contains(now.timeIntervalSince(cache.time)) { return cache.report }
        let previousInstant = Date(timeIntervalSinceReferenceDate: interval.end.timeIntervalSinceReferenceDate.nextDown)
        let through = min(now, previousInstant)
        let lastDay = calendar.startOfDay(for: through)
        guard let offset = calendar.dateComponents([.day], from: interval.start, to: lastDay).day, (0...30).contains(offset) else {
            throw UsageAnalyticsError.unsupportedPeriod
        }
        let report = try aggregate(since: interval.start, through: through, days: offset + 1, source: nil,
                                   calendar: calendar, detailLimit: 0, dailyModelLimit: 8)
        lastMonth = (interval.start, today, calendar, registry, now, report)
        return report
    }

    func heatmap(now: Date = Date(), calendar: Calendar = .current) throws -> UsageHeatmapReport {
        let today = calendar.startOfDay(for: now)
        let registry = registryFingerprint
        if let cache = lastHeatmap, cache.day == today, cache.calendar == calendar, cache.registry == registry,
           (0..<30).contains(now.timeIntervalSince(cache.time)) { return cache.report }
        let days = 26 * 7
        guard let since = calendar.date(byAdding: .day, value: 1 - days, to: today) else {
            throw UsageAnalyticsError.unsupportedPeriod
        }
        let aggregate = try aggregate(since: since, through: now, days: days, source: nil, calendar: calendar,
                                      detailLimit: 0, heatmapOnly: true)
        let report = UsageHeatmapReport(since: since, through: now, timeZone: calendar.timeZone.identifier,
                                        days: aggregate.daily.map { .init(date: $0.date, sources: $0.sources) }, coverage: aggregate.coverage)
        lastHeatmap = (today, calendar, registry, now, report)
        return report
    }

    private func aggregate(since: Date, through: Date, days: Int, source: UsageAnalyticsSource?,
                           calendar: Calendar, detailLimit: Int, dailyModelLimit: Int = 0,
                           heatmapOnly: Bool = false) throws -> UsageAnalyticsReport {
        var daily = (0..<days).map { UsageDailyBucket(date: calendar.date(byAdding: .day, value: $0, to: since)!) }
        let indices = Dictionary(uniqueKeysWithValues: daily.enumerated().map { ($1.date, $0) })
        var models: [[String]: UsageModelBucket] = [:]
        var totals = UsageAmounts(), attributed = UsageAmounts(), unattributed = UsageAmounts()
        var coverage: [UsageCoverage] = []
        var profiles: [UsageProfileTotals] = []
        for item in UsageAnalyticsSource.allCases where source == nil || source == item {
            try Task.checkCancellation()
            let (events, info) = try observations(source: item, since: since, now: through)
            var profileRows = info.profiles
            var counts = Array(repeating: UsageAmounts(), count: days)
            var dailyModels = Array(repeating: [[String]: UsageModelBucket](), count: dailyModelLimit > 0 ? days : 0)
            var activity = Array(repeating: Set<String>(), count: days)
            var meteredGroups = Array(repeating: Set<String>(), count: days)
            for (i, event) in events.enumerated() {
                if i % 512 == 0 { try Task.checkCancellation() }
                guard let index = indices[calendar.startOfDay(for: event.at)] else { continue }
                if event.activityOnly { activity[index].insert(event.activityGroup ?? event.id); continue }
                if let group = event.activityGroup { meteredGroups[index].insert(group) }
                counts[index].add(event.amounts)
                if heatmapOnly { continue }
                totals.add(event.amounts)
                daily[index].amounts.add(event.amounts)
                if let id = event.profileID, profileRows[id] != nil {
                    profileRows[id]?.amounts.add(event.amounts)
                    attributed.add(event.amounts)
                } else { unattributed.add(event.amounts) }
                let key = [item.rawValue, event.provider, event.model]
                models[key, default: UsageModelBucket(source: item, provider: event.provider, model: event.model)].amounts.add(event.amounts)
                if dailyModelLimit > 0 {
                    dailyModels[index][key, default: UsageModelBucket(source: item, provider: event.provider, model: event.model)].amounts.add(event.amounts)
                }
            }
            let incomplete = info.unavailable || info.limited || info.unverifiedEvents > 0
            for index in daily.indices {
                let tokens = counts[index].events > 0 ? counts[index].total : nil
                let unmetered = activity[index].subtracting(meteredGroups[index]).count
                let state: UsageDailySource.State
                if tokens != nil { state = .metered }
                else if unmetered > 0 { state = .activityOnly }
                else { state = incomplete ? .unknown : .noRecords }
                var row = UsageDailySource(source: item, state: state, tokens: tokens, activityOnlyEvents: unmetered)
                if dailyModelLimit > 0, tokens != nil {
                    let ranked = dailyModels[index].values.sorted(by: UsageModelBucket.ranked)
                    row.amounts = counts[index]
                    row.models = Array(ranked.prefix(dailyModelLimit))
                    row.omittedModelRows = max(0, ranked.count - dailyModelLimit)
                }
                daily[index].sources.append(row)
            }
            profiles += profileRows.values.sorted { $0.id.uuidString < $1.id.uuidString }
            coverage.append(info)
        }
        let ordered = models.values.sorted(by: UsageModelBucket.ranked)
        var providers: [[String]: UsageProviderBucket] = [:]
        for row in ordered {
            let key = [row.source.rawValue, row.provider]
            providers[key, default: UsageProviderBucket(source: row.source, provider: row.provider)].amounts.add(row.amounts)
        }
        let grouped = providers.values.sorted {
            $0.amounts.total == $1.amounts.total ? $0.id.lexicographicallyPrecedes($1.id) : $0.amounts.total > $1.amounts.total
        }
        let limit = max(0, detailLimit)
        return UsageAnalyticsReport(days: days, since: since, through: through, timeZone: calendar.timeZone.identifier,
                                    totals: totals, attributed: attributed, unattributed: unattributed, profiles: profiles,
                                    daily: daily, providers: Array(grouped.prefix(limit)), models: Array(ordered.prefix(limit)),
                                    coverage: coverage, omittedProviderRows: max(0, grouped.count - limit),
                                    omittedModelRows: max(0, ordered.count - limit))
    }

    func observations(source item: UsageAnalyticsSource, since: Date, now: Date) throws -> ([UsageObservation], UsageCoverage) {
        var info = UsageCoverage(source: item)
        if item == .antigravity || item == .harness {
            var rows = try UsageAgentSources.read(source: item, home: home, environment: environment, since: since, now: now, info: &info)
            do { try applyOwnership(to: &rows, source: item, info: &info) }
            catch { info.limited = true }
            return (rows, info)
        }
        var unique: [String: UsageObservation] = [:]
        func include(_ original: UsageObservation, from profile: UUID?) {
            guard original.at >= since, original.at <= now else { return }
            var event = original
            event.profileID = profile
            if let previous = unique[event.id] {
                // Stable event IDs deduplicate stream updates, archived copies and overlapping roots.
                var best = (previous.amounts.total, previous.at) >= (event.amounts.total, event.at) ? previous : event
                best.profileID = previous.profileID == profile ? profile : nil
                // Treat conflicting paths as unknown even when a third copy arrives.
                best.cwd = previous.cwd == event.cwd ? event.cwd : nil
                event = best
            }
            unique[event.id] = event
        }

        let roots = profileRoots(source: item, info: &info)
        var found = false, missing = false
        var budget = scanBudget
        let deadline = DispatchTime.now().uptimeNanoseconds + 4_000_000_000
        var retainedFiles = Set<String>()
        for (index, root) in roots.enumerated() {
            try Task.checkCancellation()
            guard DispatchTime.now().uptimeNanoseconds < deadline else { info.limited = true; break }
            var local = UsageCoverage(source: item)
            let remaining = roots.count - index
            let allowance = budget / remaining
            var rootBudget = allowance
            let start = DispatchTime.now().uptimeNanoseconds
            let rootDeadline = start + (deadline > start ? (deadline - start) / UInt64(remaining) : 0)
            if item == .opencode {
                let db = root.databaseOverride ?? root.url.appendingPathComponent("opencode/opencode.db")
                let json = root.databaseOverride == nil ? root.url.appendingPathComponent("opencode/storage/message") : nil
                try openCode.readHistories(database: db, legacy: json, deadline: rootDeadline, info: &local)
                    .forEach { include($0, from: root.id) }
            } else {
                let files = try logs.files(source: item, root: root.url, since: since, now: now, info: &local)
                retainedFiles.formUnion(files.map(\.path))
                for file in files {
                    guard DispatchTime.now().uptimeNanoseconds < rootDeadline else { local.limited = true; break }
                    try Task.checkCancellation()
                    let data = try logs.read(file, source: item, budget: &rootBudget, info: &local, deadline: rootDeadline)
                    data.events.forEach { include($0, from: root.id) }
                }
            }
            budget -= allowance - rootBudget
            if let id = root.id {
                info.managedRoots += 1
                info.profiles[id]?.available = !local.unavailable || local.files > 0
                info.profiles[id]?.partial = local.limited || local.unavailable || local.unverifiedEvents > 0
            }
            found = found || !local.unavailable || local.files > 0
            missing = missing || local.unavailable
            info.limited = info.limited || local.limited
            info.unverifiedEvents += local.unverifiedEvents
            info.files += local.files
            info.bytesRead += local.bytesRead
            info.reused += local.reused
        }
        info.unavailable = !found
        info.limited = info.limited || (found && missing)
        if item != .opencode { logs.prune(source: item, files: retainedFiles) }
        return (Array(unique.values), info)
    }

    private struct Scope { let url: URL; let id: UUID?; var databaseOverride: URL? = nil }
    private struct Registry: Decodable {
        struct Row: Decodable { let id: UUID; let source, provider: String }
        let profiles: [Row]
    }

    private func profileRoots(source: UsageAnalyticsSource, info: inout UsageCoverage) -> [Scope] {
        let variable: String, fallback: String
        switch source {
        case .codex: (variable, fallback) = ("CODEX_HOME", ".codex")
        case .claude: (variable, fallback) = ("CLAUDE_CONFIG_DIR", ".claude")
        case .opencode: (variable, fallback) = ("XDG_DATA_HOME", ".local/share")
        default: return []
        }
        let primary = configured(variable, or: fallback)
        let standard = home.appendingPathComponent(fallback)
        var roots = [Scope(url: primary, id: nil)]
        if primary.standardizedFileURL.path != standard.standardizedFileURL.path, FileManager.default.fileExists(atPath: standard.path) {
            roots.append(Scope(url: standard, id: nil))
        }
        if source == .opencode, let path = usageDirectory(environment["OPENCODE_DB"]) {
            let db = URL(fileURLWithPath: path).standardizedFileURL
            if !roots.contains(where: { $0.url.appendingPathComponent("opencode/opencode.db").standardizedFileURL.path == db.path }) {
                roots.insert(.init(url: db.deletingLastPathComponent(), id: nil, databaseOverride: db), at: 0)
            }
        }
        guard let data = profileDefaults?.data(forKey: "accountBook.v1") else { return roots }
        guard data.count <= 8_000_000, let book = try? JSONDecoder().decode(Registry.self, from: data) else {
            info.limited = true; return roots
        }
        let base = home.appendingPathComponent("Library/Application Support/Luma/QuotaProfiles")
        for row in book.profiles where row.provider == source.rawValue &&
            ((source == .codex && row.source == "codexLive") || (source == .claude && row.source == "claudeStatus")
             || (source == .opencode && row.source != "nativeLogin")) {
            let path = base.appendingPathComponent(row.id.uuidString.lowercased())
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            guard info.profiles.count < 40 else { info.limited = true; break }
            guard info.profiles[row.id] == nil else { continue }
            info.profiles[row.id] = .init(id: row.id, source: source, partial: true)
            if let index = roots.firstIndex(where: { $0.databaseOverride == nil && $0.url.standardizedFileURL.path == path.standardizedFileURL.path }) {
                roots[index] = Scope(url: path, id: row.id)
            } else { roots.append(Scope(url: path, id: row.id)) }
        }
        return roots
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
