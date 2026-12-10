import Foundation

/// Compares only the rate-limit windows reported for the selected CLI's isolated profiles.
struct AccountAdvice {
    static let maxAge: TimeInterval = 15 * 60

    struct Reading {
        let remaining: Decimal
        let limitingWindow: String
        let limitingWindowMinutes: Int
        let resetsAt: Date
        let coverage: Set<AccountMetric.Window>
    }

    enum State {
        case measured(Reading)
        case refreshFailed, missing, outdated, resetElapsed, restricted, unverifiedIdentity
    }

    struct Row: Identifiable {
        let profile: AccountProfile
        let state: State
        var id: UUID { profile.id }
    }

    enum Outcome {
        case insufficient, differentWindows, tied, exhausted
        case preferred(UUID)
    }

    let rows: [Row]
    let outcome: Outcome

    init(profiles: [AccountProfile], source: AccountSource, unavailable: Set<UUID>, now: Date) {
        rows = profiles.filter { profile in
            switch (source, profile.source, profile.provider) {
            case (.codexLive, .codexLive, .codex), (.claudeStatus, .claudeStatus, .claude): return true
            default: return false
            }
        }.map { profile in
            Row(profile: profile, state: Self.evaluate(profile, unavailable: unavailable, now: now))
        }
        let measured = rows.compactMap { row -> (UUID, Reading)? in
            guard case .measured(let reading) = row.state else { return nil }
            return (row.id, reading)
        }
        let restricted = rows.filter { if case .restricted = $0.state { return true }; return false }.count
        guard measured.count + restricted >= 2, let first = measured.first else { outcome = .insufficient; return }
        guard measured.allSatisfy({ $0.1.coverage == first.1.coverage }) else { outcome = .differentWindows; return }
        let maximum = measured.map { $0.1.remaining }.max()!
        guard maximum > 0 else { outcome = .exhausted; return }
        let leaders = measured.filter { $0.1.remaining == maximum }
        outcome = leaders.count == 1 ? .preferred(leaders[0].0) : .tied
    }

    private static func evaluate(_ profile: AccountProfile, unavailable: Set<UUID>, now: Date) -> State {
        guard !unavailable.contains(profile.id), (profile.failedAttempts ?? 0) == 0 else { return .refreshFailed }
        guard let snapshot = profile.snapshot else { return .missing }
        let age = now.timeIntervalSince(snapshot.updated)
        guard age >= 0, age < maxAge else { return .outdated }
        if snapshot.quotaRestricted == true { return .restricted }
        guard snapshot.completeQuotaWindows == true, !snapshot.metrics.isEmpty else { return .missing }
        guard snapshot.accountFingerprint != nil else { return .unverifiedIdentity }
        var coverage: Set<AccountMetric.Window> = []
        var limiting: (metric: AccountMetric, reset: Date)?
        for metric in snapshot.metrics {
            guard metric.kind == .percentage, metric.unit == "%", !metric.value.isNaN, (0...100).contains(metric.value),
                  let window = metric.window, let minutes = window.minutes, minutes > 0, let reset = metric.resetsAt,
                  coverage.insert(window).inserted else { return .missing }
            guard reset > now else { return .resetElapsed }
            if limiting.map({ metric.value > $0.metric.value || (metric.value == $0.metric.value && reset < $0.reset) }) ?? true {
                limiting = (metric, reset)
            }
        }
        guard let limiting, let minutes = limiting.metric.window?.minutes else { return .missing }
        return .measured(Reading(remaining: 100 - limiting.metric.value, limitingWindow: limiting.metric.title,
                                 limitingWindowMinutes: minutes, resetsAt: limiting.reset, coverage: coverage))
    }
}
