import Foundation

private final class TestVault: AccountCredentialStore {
    var items: [UUID: String] = [:]
    var interactiveReads: [Bool] = []
    func put(_ value: String, for id: UUID) throws { items[id] = value }
    func read(_ id: UUID, interactive: Bool) throws -> String { interactiveReads.append(interactive); guard let key = items[id] else { throw AccountFailure.missingKey }; return key }
    func remove(_ id: UUID) throws { items[id] = nil }
}

private actor TestGate {
    private var waiting: CheckedContinuation<Void, Never>?
    func pause() async { await withCheckedContinuation { waiting = $0 } }
    func started() -> Bool { waiting != nil }
    func release() { waiting?.resume(); waiting = nil }
}

@main struct AccountSmoke {
    static func main() async throws {
        try await sources()
        try await profiles()
        try nativeAccounts()
        try await monitor()
        try quotas()
        print("Account fixtures passed: four official API endpoints, errors, profile isolation, stale refresh, persisted selection, threshold crossings, opt-in refresh/backoff and local quota windows")
    }

    static let now = ISO8601DateFormatter().date(from: "2026-04-15T11:42:00Z")!
    static let deep = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"-0.26","granted_balance":"0.00","topped_up_balance":"-0.26"},{"currency":"USD","total_balance":"10.25","granted_balance":"1.00","topped_up_balance":"9.25"}]}"#
    static let router = #"{"data":{"usage":12.25,"usage_monthly":5.01,"usage_weekly":2.99,"usage_daily":0.01234567,"limit":50,"limit_remaining":37.75,"limit_reset":"weekly"}}"#
    static let credit = #"{"data":{"total_credits":75.12,"total_usage":75.23}}"#
    static let org = #"{"data":[{"results":[{"amount":{"currency":"usd","value":0.011}}]},{"results":[{"amount":{"currency":"usd","value":0.03}},{"amount":{"currency":"eur","value":1}}]}],"has_more":false}"#

    static func get(_ source: AccountSource, _ body: String, _ url: String) async throws -> AccountSnapshot {
        let endpoint = AccountAPI { request in
            precondition(request.url?.absoluteString == url)
            precondition(request.httpMethod == "GET" && request.httpBody == nil)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
            return (Data(body.utf8), 200)
        }
        return try await endpoint.snapshot(source, key: "fixture-key", now: now)
    }

    static func sources() async throws {
        let a = try await get(.deepseek, deep, "https://api.deepseek.com/user/balance")
        precondition(a.updated == now && a.metrics.count == 6 && a.metrics[0].value == -0.26 && a.metrics[3].unit == "USD")
        let b = try await get(.routerKey, router, "https://openrouter.ai/api/v1/key")
        precondition(b.metrics.count == 6 && b.metrics.first?.value == 37.75 && b.notes.first?.contains("每周") == true)
        let unlimited = try await get(.routerKey, #"{"data":{"usage":0,"limit":null,"limit_remaining":null}}"#, "https://openrouter.ai/api/v1/key")
        precondition(unlimited.metrics.count == 1 && unlimited.metrics[0].kind == .spent)
        let c = try await get(.routerCredits, credit, "https://openrouter.ai/api/v1/credits")
        precondition(c.metrics[0].value == -0.11 && c.metrics[0].kind == .balance)
        let start = Int(ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z")!.timeIntervalSince1970)
        let uri = "https://api.openai.com/v1/organization/costs?start_time=\(start)&end_time=\(Int(now.timeIntervalSince1970))&bucket_width=1d&limit=31"
        let d = try await get(.openAICost, org, uri)
        precondition(d.metrics.count == 2 && d.metrics[0].unit == "EUR" && d.metrics[1].value == Decimal(string: "0.041")!)
        do { _ = try await get(.openAICost, #"{"data":[],"has_more":true}"#, uri); preconditionFailure() } catch AccountFailure.incomplete {}
        for (source, code, json) in [(AccountSource.deepseek, 200, deep.replacingOccurrences(of: "-0.26", with: "10-ignored")),
                                      (.routerKey, 200, "{}"), (.routerCredits, 401, "secret echo"), (.routerKey, 429, ""),
                                      (.openAICost, 302, "")] {
            do { _ = try await AccountAPI { _ in (Data(json.utf8), code) }.snapshot(source, key: "fixture"); preconditionFailure() }
            catch { precondition(!error.localizedDescription.contains("secret echo")) }
        }
        for provider in AccountProvider.allCases {
            precondition(provider.dashboard.scheme == "https" && provider.dashboard.user == nil && provider.sources.contains(.manual))
        }
    }

    @MainActor static func profiles() async throws {
        let suite = "org.luma-mac.tests.accounts." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = TestVault()
        var status = 200
        let api = AccountAPI { _ in (Data(deep.utf8), status) }
        let grantVault = TestVault()
        let book = AccountBook(defaults: defaults, vault: vault, api: api, cpaVault: grantVault)
        let testGrant = AccountProfile(name: "account grant", provider: .codex, source: .manual)
        try book.save(testGrant, credential: "")
        try book.setCPAGrant(testGrant.id, value: "fixture-secret", digest: "fixture-digest")
        try book.save(testGrant, credential: "")
        let storedGrant = try book.cpaGrant(testGrant.id)
        precondition(storedGrant == "fixture-secret" && grantVault.interactiveReads == [true] && vault.items.isEmpty)
        precondition(!String(decoding: defaults.data(forKey: AccountBook.storageKey)!, as: UTF8.self).contains("fixture-secret"))
        try book.delete(testGrant.id)
        precondition(grantVault.items.isEmpty)
        let missing = AccountProfile(name: "Missing", provider: .deepseek, source: .deepseek)
        do { try book.save(missing, credential: ""); preconditionFailure() } catch AccountFailure.missingKey {}
        var a = AccountProfile(name: " 工作 ", provider: .deepseek, source: .deepseek)
        a.threshold = 0
        a.thresholdUnit = "CNY"
        try book.save(a, credential: "not-a-real-key")
        precondition(book.active?.name == "工作" && book.active?.snapshot == nil)
        await book.refresh(a.id)
        precondition(book.active?.warning != nil && book.active?.snapshot?.metrics.count == 6)
        status = 403
        await book.refresh(a.id)
        precondition(book.errors[a.id] != nil && book.active?.snapshot?.metrics.count == 6)
        a.thresholdUnit = "USD"
        try book.save(a, credential: "")
        precondition(book.active?.warning == nil && vault.items[a.id] == "not-a-real-key")
        var b = AccountProfile(name: "个人", provider: .deepseek, source: .manual)
        b.manualPercent = 90
        b.threshold = 80
        try book.save(b, credential: "")
        precondition(book.active?.id == b.id && book.active?.warning != nil && vault.items[b.id] == nil)
        b.manualPercent = 103
        do { try book.save(b, credential: ""); preconditionFailure() } catch AccountFailure.input {}
        try book.activate(a.id)
        let again = AccountBook(defaults: defaults, vault: vault, api: api)
        precondition(again.active?.id == a.id && again.state.profiles.count == 2)
        let bytes = defaults.data(forKey: AccountBook.storageKey)!
        precondition(!String(decoding: bytes, as: UTF8.self).contains("not-a-real-key"))
        let cursor = AccountProfile(name: "cursor removal", provider: .cursor, source: .cursorWeb)
        try book.save(cursor, credential: "")
        do {
            try await book.removeWithWebSession(cursor.id) { throw AccountFailure.persistence }
            preconditionFailure("Open WebKit session unexpectedly removed")
        } catch AccountFailure.persistence {}
        precondition(book.state.profiles.contains { $0.id == cursor.id })
        try await book.removeWithWebSession(cursor.id) {}
        precondition(!book.state.profiles.contains { $0.id == cursor.id })
        let gate = TestGate()
        let slowBook = AccountBook(defaults: defaults, vault: vault, api: AccountAPI { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer not-a-real-key")
            await gate.pause()
            return (Data(deep.utf8), 200)
        })
        let stale = Task { await slowBook.refresh(a.id) }
        while !(await gate.started()) { await Task.yield() }
        try slowBook.save(a, credential: "replacement-key")
        await gate.release()
        await stale.value
        precondition(slowBook.active?.snapshot == nil && slowBook.refreshing.isEmpty)
        try slowBook.delete(a.id)
        precondition(vault.items.isEmpty && slowBook.active?.id == b.id && slowBook.state.profiles.count == 1)
    }

    @MainActor static func monitor() async throws {
        let suite = "org.luma-mac.tests.quota-monitor." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = TestVault()
        var clock = now
        var status = 200
        var balance = "1"
        var alerts: [UUID] = []
        var calls = 0
        let api = AccountAPI { _ in
            calls += 1
            let json = #"{"data":{"total_credits":VALUE,"total_usage":0}}"#.replacingOccurrences(of: "VALUE", with: balance)
            return (Data(json.utf8), status)
        }
        let book = AccountBook(defaults: defaults, vault: vault, api: api, now: { clock }, notify: { alerts.append($0.id) })
        let monitor = AccountMonitor(book: book)
        var enabled = AccountProfile(name: "opt-in", provider: .openrouter, source: .routerCredits)
        let off = AccountProfile(name: "manual refresh only", provider: .deepseek, source: .deepseek)
        enabled.refreshMinutes = 15
        enabled.threshold = 5
        enabled.notifyOnThreshold = true
        try book.save(off, credential: "not-used")
        try book.save(enabled, credential: "fixture")
        await monitor.runDue(at: clock)
        precondition(calls == 0)
        clock.addTimeInterval(900)
        await monitor.runDue(at: clock)
        precondition(calls == 1 && alerts == [enabled.id] && vault.interactiveReads == [false])
        await book.refresh(enabled.id)
        precondition(calls == 2 && alerts.count == 1 && vault.interactiveReads.last == true)
        balance = "8"
        await book.refresh(enabled.id)
        balance = "0"
        await book.refresh(enabled.id)
        precondition(alerts.count == 2)
        status = 429
        await book.refresh(enabled.id)
        guard let failure = book.active else { preconditionFailure() }
        precondition(failure.failedAttempts == 1 && failure.nextRefresh == clock.addingTimeInterval(1800))
        let resumed = AccountBook(defaults: defaults, vault: vault, api: api, now: { clock }, notify: { _ in preconditionFailure() })
        precondition(resumed.active?.nextRefresh == failure.nextRefresh)
        await AccountMonitor(book: resumed).runDue(at: clock.addingTimeInterval(1799))
        precondition(calls == 5)
        enabled.refreshMinutes = nil
        try book.save(enabled, credential: "")
        precondition(book.active?.nextRefresh == nil)
        await monitor.runDue(at: clock.addingTimeInterval(86400))
        precondition(calls == 5)
    }

    static func quotas() throws {
        let json = #"{"timestamp":"2026-04-15T11:41:10.100Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":36.5,"window_minutes":300,"resets_at":1776355981},"secondary":{"used_percent":7,"window_minutes":10080}}}}"#
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = temporary.appendingPathComponent("sessions")
        let day = sessions.appendingPathComponent("2026/04/15")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Data((json + "\n" + json.replacingOccurrences(of: "11:41:10", with: "11:40:00")).utf8)
            .write(to: day.appendingPathComponent("rollout-1.jsonl"))
        let escaped = temporary.appendingPathComponent("foreign.txt")
        try Data(json.replacingOccurrences(of: "11:41:10", with: "11:41:59").utf8).write(to: escaped)
        try FileManager.default.createSymbolicLink(at: day.appendingPathComponent("rollout-2.jsonl"), withDestinationURL: escaped)
        let result = AccountLocalQuota.latest(sessions: sessions, now: now)!
        precondition(result.plan == "Plus" && result.windows[0].title == "5 小时窗口" && result.windows[0].used == 36.5)
        precondition(result.windows[1].title == "7 天窗口" && result.windows[1].reset == nil)
        precondition(abs(now.timeIntervalSince(result.observed) - 49.9) < 0.01)
        precondition(AccountLocalQuota.parse(Data(json.replacingOccurrences(of: "token_count", with: "other").utf8)) == nil)
        precondition(AccountLocalQuota.parse(Data(json.replacingOccurrences(of: "\"codex\"", with: "\"spark\"").utf8)) == nil)
    }
}
