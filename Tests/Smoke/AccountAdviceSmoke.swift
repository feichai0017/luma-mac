import Foundation

@main
struct AccountAdviceSmoke {
    enum Failure: Error { case check(Int) }

    static func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try condition() else { throw Failure.check(line) }
    }

    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func profile(_ name: String, _ short: Int, _ long: Int, key: String = "codex") throws -> AccountProfile {
            let windows: [String: Any] = ["limitId": key,
                "primary": ["usedPercent": short, "windowDurationMins": 300, "resetsAt": now.timeIntervalSince1970 + 60],
                "secondary": ["usedPercent": long, "windowDurationMins": 10_080, "resetsAt": now.timeIntervalSince1970 + 3600]]
            let snapshot = try QuotaProfile.codexLimits(["rateLimits": windows], now: now, identity: name + "@fixture.invalid")
            return AccountProfile(name: name, provider: .codex, source: .codexLive, snapshot: snapshot)
        }
        let personal = try profile("personal", 5, 97), work = try profile("work", 35, 25)
        try check(work.snapshot?.accountFingerprint == QuotaProfile.codexIdentityFingerprint("WORK@fixture.invalid"))
        try check(work.snapshot?.accountFingerprint != personal.snapshot?.accountFingerprint)
        func compare(_ rows: [AccountProfile], at: Date = now, blocked: Set<UUID> = []) -> AccountAdvice {
            AccountAdvice(profiles: rows, source: .codexLive, unavailable: blocked, now: at)
        }
        let advice = compare([personal, work])
        guard case .preferred(work.id) = advice.outcome,
              case .measured(let reading) = advice.rows[0].state else { throw Failure.check(#line) }
        try check(reading.remaining == 3 && reading.limitingWindow.contains("7 天"))

        guard case .differentWindows = compare([personal, try profile("unrelated", 0, 0, key: "review")]).outcome,
              case .tied = compare([work, try profile("similar", 10, 35)]).outcome,
              case .exhausted = compare([try profile("one", 0, 100), try profile("two", 100, 0)]).outcome,
              case .insufficient = compare([personal, work], blocked: [work.id]).outcome,
              case .resetElapsed = compare([work], at: now.addingTimeInterval(60)).rows[0].state,
              case .outdated = compare([work], at: now.addingTimeInterval(900)).rows[0].state,
              case .outdated = compare([work], at: now.addingTimeInterval(-1)).rows[0].state else { throw Failure.check(#line) }

        let old = #"{"updated":123,"metrics":[{"title":"已用","unit":"%","value":1,"kind":"percentage"}],"notes":[]}"#
        var legacy = work
        legacy.snapshot = try JSONDecoder().decode(AccountSnapshot.self, from: Data(old.utf8))
        guard case .missing = compare([legacy], at: Date(timeIntervalSinceReferenceDate: 123)).rows[0].state else { throw Failure.check(#line) }
        let manual = AccountProfile(name: "manual", provider: .codex, source: .manual, manualPercent: 0)
        let external = AccountProfile(name: "native", provider: .codex, source: .nativeLogin, snapshot: work.snapshot)
        var failed = work
        failed.failedAttempts = 1
        guard compare([manual, external, failed]).rows.count == 1,
              case .refreshFailed = compare([failed]).rows[0].state else { throw Failure.check(#line) }

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        func claude(_ data: String) throws -> AccountAdvice {
            let snapshot = try QuotaProfile.captureClaude(Data(data.utf8), at: now, folder: folder)
            let profile = AccountProfile(name: "claude", provider: .claude, source: .claudeStatus, snapshot: snapshot)
            return AccountAdvice(profiles: [profile, work], source: .claudeStatus, unavailable: [], now: now)
        }
        let captured = try claude(#"{"rate_limits":{"five_hour":{"used_percentage":32,"resets_at":1800018000}}}"#)
        guard captured.rows.count == 1, case .measured(let claudeReading) = captured.rows[0].state,
              claudeReading.remaining == 68 else { throw Failure.check(#line) }
        let partial = try claude(#"{"rate_limits":{"five_hour":{"used_percentage":32,"resets_at":1800018000},"seven_day":{"used_percentage":120}}}"#)
        guard case .missing = partial.rows[0].state else { throw Failure.check(#line) }
        let unknownReset = try claude(#"{"rate_limits":{"five_hour":{"used_percentage":10}}}"#)
        guard case .missing = unknownReset.rows[0].state else { throw Failure.check(#line) }
        let suite = "account-advice-smoke-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data([0xff]), forKey: "accountBook.v1")
        let off = try AccountAdviceReport.read(defaults: defaults, now: now)
        try check(String(decoding: off, as: UTF8.self).contains(#""sharing":false"#))
        let one = try profile("private-name-1", 70, 40, key: "private-window")
        let two = try profile("private-name-2", 10, 35, key: "private-window")
        defaults.set(try JSONEncoder().encode(AccountBookState(profiles: [one, two])), forKey: "accountBook.v1")
        defaults.set(true, forKey: AgentQuotaReport.preference)
        let shared = try AccountAdviceReport.read(defaults: defaults, now: now)
        let text = String(decoding: shared, as: UTF8.self)
        guard let report = try JSONSerialization.jsonObject(with: shared) as? [String: Any],
              let clients = report["clients"] as? [[String: Any]],
              let codex = clients.first(where: { ($0["client"] as? String) == "codex" }) else { throw Failure.check(#line) }
        try check(codex["profilePosition"] as? Int == 2 && codex["minimumRemainingPercent"] as? Int == 65)
        try check(codex["limitingWindowMinutes"] as? Int == 10_080 && codex["observedAt"] != nil)
        try check(!text.contains("private") && !text.contains(two.id.uuidString))
        print("PASS account quota comparison, window scope, expiry, ties, failed/legacy records, isolated Claude capture and opt-in redaction")
    }
}
