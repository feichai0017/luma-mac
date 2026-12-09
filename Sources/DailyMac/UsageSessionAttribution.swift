import Foundation

struct UsageSessionCandidate: Identifiable, Sendable {
    let id: String
    let sessionHint: String
    let firstActivity, lastActivity: Date
    let model, provider: String
    let amounts: UsageAmounts
    let profileID: UUID?
    let observedAccountID: String?
    let partial: Bool
}

struct UsageObservedAccount: Identifiable, Sendable {
    var id: String { identity.id }
    let identity: UsageObservedIdentity
    let amounts: UsageAmounts
    let partial: Bool
    let isCurrent: Bool
}

private struct UsageSessionAssignments {
    typealias Assignments = [String: UUID]
    let files: UsageOwnershipFiles
    let name: String

    init(home: URL, source: UsageAnalyticsSource) {
        files = UsageOwnershipFiles(home: home)
        name = "assigned-" + source.rawValue + "-v1.json"
    }

    func read() throws -> Assignments { try files.read(Assignments.self, name) ?? [:] }

    /// A change to a measurement, or replacing a projection with actual events,
    /// invalidates the old confirmation. No account is attached to future turns.
    static func key(_ row: UsageObservation) -> String {
        let amount = row.amounts
        return UsageOwnershipFiles.digest([row.id, String(row.at.timeIntervalSinceReferenceDate.bitPattern), row.provider, row.model,
            String(amount.uncachedInput), String(amount.cacheRead), String(amount.cacheWrite), String(amount.output), String(amount.events)])
    }

    struct Group: Hashable {
        let session, provider: String
        let profile: UUID?
        let observedAccount: String?
    }
    struct Selection {
        let candidate: UsageSessionCandidate
        let events: [String]
    }
    static func selections(_ rows: [UsageObservation], info: UsageCoverage) -> [Selection] {
        var groups: [Group: [UsageObservation]] = [:]
        for row in rows {
            guard let session = row.usageSession, !row.activityOnly, row.amounts.events > 0 else { continue }
            let group = Group(session: session, provider: row.provider, profile: row.profileID, observedAccount: row.observedAccountID)
            groups[group, default: []].append(row)
        }
        return groups.compactMap { group, events -> Selection? in
            guard let first = events.min(by: { $0.at < $1.at }), let last = events.max(by: { $0.at < $1.at }) else { return nil }
            let keys = events.map(key).sorted()
            let id = UsageOwnershipFiles.digest([info.source.rawValue, group.profile?.uuidString ?? "", group.observedAccount ?? ""] + keys)
            let hint = UUID(uuidString: group.session)?.uuidString.lowercased() ?? UsageOwnershipFiles.digest([group.session])
            var amounts = UsageAmounts()
            for row in events { amounts.add(row.amounts) }
            let candidate = UsageSessionCandidate(id: id, sessionHint: String(hint.prefix(8)), firstActivity: first.at,
                lastActivity: last.at, model: events.allSatisfy { $0.model == first.model } ? first.model : "多个模型",
                provider: group.provider, amounts: amounts, profileID: group.profile, observedAccountID: group.observedAccount,
                partial: info.limited || info.unavailable || info.unverifiedEvents > 0)
            return Selection(candidate: candidate, events: keys)
        }.sorted {
            let left = $0.candidate, right = $1.candidate
            return left.lastActivity == right.lastActivity ? left.id < right.id : left.lastActivity > right.lastActivity
        }
    }
}

extension UsageLedger {
    @discardableResult
    func applyOwnership(to rows: inout [UsageObservation], source: UsageAnalyticsSource,
                        info: inout UsageCoverage) throws -> (accounts: [String: UsageObservedIdentity], current: String?) {
        let valid = try profileIDs(for: source)
        let manual = try UsageSessionAssignments(home: home, source: source).read()
        let native = source == .antigravity ? try AntigravityStatusEvidence.load(home: home) : nil
        let harness = source == .harness ? try HarnessStatusEvidence.load(home: home, environment: environment) : nil
        let accounts = native?.accounts ?? harness?.accounts ?? [:]
        let current = native?.current ?? harness?.current
        if harness?.partial == true { info.limited = true }
        let linked = Set(manual.values).union(accounts.values.compactMap(\.profileID))
        for id in linked.intersection(valid) {
            info.profiles[id] = UsageProfileTotals(id: id, source: source, available: !info.unavailable,
                                                  partial: info.limited || info.unavailable || info.unverifiedEvents > 0)
        }
        guard !manual.isEmpty || native?.intervals.isEmpty == false || harness?.receipts.isEmpty == false else { return (accounts, current) }
        for index in rows.indices {
            guard let session = rows[index].usageSession, !rows[index].activityOnly, rows[index].amounts.events > 0 else { continue }
            let observed = native?.observed(session: session, at: rows[index].at)
                ?? rows[index].harnessReceipt.flatMap { harness?.receipts[$0] }
            if let account = observed, let identity = accounts[account] {
                rows[index].observedAccountID = account
                rows[index].profileID = identity.profileID.flatMap { valid.contains($0) ? $0 : nil }
            } else if !manual.isEmpty, let id = manual[UsageSessionAssignments.key(rows[index])], valid.contains(id) {
                rows[index].profileID = id
            }
        }
        return (accounts, current)
    }

    private func sessionHistory(source: UsageAnalyticsSource, days: Int) throws -> ([UsageObservation], UsageCoverage) {
        let calendar = Calendar.current, now = Date()
        guard [.antigravity, .harness].contains(source), [7, 30].contains(days),
              let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) else {
            throw UsageOwnershipFiles.Issue.unsupported
        }
        var info = UsageCoverage(source: source)
        let rows = try UsageAgentSources.read(source: source, home: home, environment: environment, since: start, now: now, info: &info)
        return (rows, info)
    }

    func sessionCandidates(source: UsageAnalyticsSource, days: Int) throws -> [UsageSessionCandidate] {
        var (rows, info) = try sessionHistory(source: source, days: days)
        try applyOwnership(to: &rows, source: source, info: &info)
        return UsageSessionAssignments.selections(rows, info: info).map(\.candidate)
    }

    func assignSession(_ id: String, source: UsageAnalyticsSource, to profileID: UUID?, expected: UUID?, days: Int) throws {
        var (rows, info) = try sessionHistory(source: source, days: days)
        let store = UsageSessionAssignments(home: home, source: source)
        try store.files.locked {
            try applyOwnership(to: &rows, source: source, info: &info)
            let valid = try profileIDs(for: source)
            guard (profileID == nil) != (expected == nil), let target = profileID ?? expected, valid.contains(target),
                  let selection = UsageSessionAssignments.selections(rows, info: info).first(where: { $0.candidate.id == id }),
                  selection.candidate.profileID == expected, selection.candidate.observedAccountID == nil else {
                throw UsageOwnershipFiles.Issue.changed
            }
            var assignments = try store.read().filter { valid.contains($0.value) }
            for key in selection.events { assignments[key] = profileID }
            try store.files.save(assignments, store.name)
        }
        invalidateOwnership()
    }

    func observedAntigravity(days: Int) throws -> [UsageObservedAccount] {
        try observedAccounts(source: .antigravity, days: days)
    }

    func observedHarness(days: Int) throws -> [UsageObservedAccount] {
        try observedAccounts(source: .harness, days: days)
    }

    private func observedAccounts(source: UsageAnalyticsSource, days: Int) throws -> [UsageObservedAccount] {
        var (rows, info) = try sessionHistory(source: source, days: days)
        let state = try applyOwnership(to: &rows, source: source, info: &info)
        let valid = try profileIDs(for: source)
        var sums: [String: UsageAmounts] = [:]
        for row in rows {
            if let id = row.observedAccountID { sums[id, default: .init()].add(row.amounts) }
        }
        return state.accounts.values.map { account in
            var identity = account
            if let id = account.profileID, !valid.contains(id) { identity.profileID = nil }
            return UsageObservedAccount(identity: identity, amounts: sums[account.id] ?? .init(),
                                        partial: info.limited || info.unavailable || info.unverifiedEvents > 0,
                                        isCurrent: state.current == account.id)
        }.sorted { $0.identity.observedAt > $1.identity.observedAt }
    }

    func linkAntigravity(_ id: String, to profileID: UUID?, expected: UUID?) throws {
        try AntigravityStatusEvidence.link(id, to: profileID, expected: expected, allowed: profileIDs(for: .antigravity), home: home)
        invalidateOwnership()
    }

    func linkHarness(_ id: String, to profileID: UUID?, expected: UUID?) throws {
        try HarnessStatusEvidence.link(id, to: profileID, expected: expected, allowed: profileIDs(for: .harness),
                                       home: home, environment: environment)
        invalidateOwnership()
    }
}
