import Foundation
import Combine
import Security
import LocalAuthentication

protocol AccountCredentialStore {
    func put(_ value: String, for id: UUID) throws
    func read(_ id: UUID, interactive: Bool) throws -> String
    func remove(_ id: UUID) throws
}

struct AccountKeychain: AccountCredentialStore {
    var service = "org.luma-mac.accounts.v1"
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    func put(_ value: String, for id: UUID) throws {
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                          kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let match = query(id)
        let status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = match.merging(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AccountFailure.keychain }
        } else if status != errSecSuccess { throw AccountFailure.keychain }
    }

    func read(_ id: UUID, interactive: Bool) throws -> String {
        var match = query(id)
        if !interactive {
            let access = LAContext()
            access.interactionNotAllowed = true
            match[kSecUseAuthenticationContext as String] = access
        }
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        if status == errSecItemNotFound { throw AccountFailure.missingKey }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw AccountFailure.keychain }
        return value
    }

    func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountFailure.keychain }
    }
}

struct AccountProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var provider: AccountProvider
    var source: AccountSource
    var nativeBinding: String?
    var cpaGrantDigest: String?
    var quotaScope: String?
    var plan: String = ""
    var manualPercent: Decimal?
    var pinnedToMenu: Bool?
    var manualReset: Date?
    var manualObserved: Date?
    var threshold: Decimal?
    var thresholdUnit: String = "USD"
    var snapshot: AccountSnapshot?
    var refreshMinutes: Int?
    var notifyOnThreshold: Bool?
    var nextRefresh: Date?
    var failedAttempts: Int?
    var lastWarning: Bool?
    static let intervals = [1, 5, 15, 30, 60, 180]

    var metricList: [AccountMetric] {
        if source == .manual, let manualPercent {
            return [.init(title: "已用额度", value: manualPercent, unit: "%", kind: .percentage)]
        }
        return snapshot?.metrics ?? []
    }

    var warning: String? {
        guard let threshold else { return nil }
        switch source {
        case .manual:
            if let manualPercent, manualPercent >= threshold { return "记录的使用率已达提醒值。" }
        case .factoryPersonal:
            if metricList.contains(where: { $0.kind == .spent && $0.unit == "FSC" && $0.value >= threshold }) { return "本月个人 Credits 用量已达到提醒值。" }
        case .nativeLogin, .codexLive, .claudeStatus, .kimiCN, .kimiGlobal, .minimaxPlan, .cursorWeb, .warpCredits, .kiroCredits, .geminiQuota, .antigravityQuota, .opencodeGo, .factoryLimits:
            if metricList.contains(where:{ $0.kind == .percentage && $0.value >= threshold }) { return "最近记录的窗口使用率已达到提醒值。" }
        case .openAICost, .githubCredits:
            if metricList.contains(where: { $0.kind == .spent && $0.unit == thresholdUnit && $0.value >= threshold }) {
                return "最近一次刷新的本月费用已达预算提醒值。"
            }
        default:
            if metricList.contains(where: { $0.kind == .balance && $0.unit == thresholdUnit && $0.value <= threshold }) {
                return "最近一次刷新的余额已达到低余额提醒值。"
            }
        }
        return nil
    }

    func validated() throws -> Self {
        var clean = self
        clean.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.plan = plan.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.name.isEmpty, clean.name.count <= 80, clean.plan.count <= 120,
              (provider.sources.contains(source) || (source == .nativeLogin && [.codex, .claude, .opencode].contains(provider) && nativeBinding?.count == 64)) else { throw AccountFailure.input }
        clean.quotaScope = try ProviderUsage.validatedScope(quotaScope, for: source)
        if let manualPercent {
            guard !manualPercent.isNaN, (0...100).contains(manualPercent) else { throw AccountFailure.input }
        }
        if let threshold {
            guard !threshold.isNaN, threshold >= 0,
                  !source.reportsPercentage || threshold <= 100,
                  ["USD","CNY"].contains(thresholdUnit) else { throw AccountFailure.input }
        }
        if let refreshMinutes {
            guard source != .manual, Self.intervals.contains(refreshMinutes) else { throw AccountFailure.input }
        }
        if source != .manual {
            clean.manualObserved = nil
            clean.manualPercent = nil
            clean.manualReset = nil
        } else { clean.snapshot = nil }
        return clean
    }
}

struct AccountBookState: Codable, Equatable {
    var profiles: [AccountProfile] = []
    var activeID: UUID?
    var excludedNativeBindings: Set<String>?
}

@MainActor final class AccountBook: ObservableObject {
    static let shared = AccountBook()
    @Published private(set) var state: AccountBookState
    @Published private(set) var refreshing: Set<UUID> = []
    @Published private(set) var errors: [UUID: String] = [:]
    private var pending: [UUID: UUID] = [:]
    private var removing = Set<UUID>()
    private var cursorTasks: [UUID: Task<AccountSnapshot, Error>] = [:]
    private let defaults: UserDefaults
    private let vault: AccountCredentialStore
    private let cpaVault: AccountCredentialStore
    private let api: AccountAPI
    private let now: () -> Date
    private let notify: (AccountProfile) -> Void
    static let storageKey = "accountBook.v1"

    init(defaults: UserDefaults = .standard, vault: AccountCredentialStore = AccountKeychain(), api: AccountAPI = AccountAPI(),
         cpaVault: AccountCredentialStore = AccountKeychain(service: "org.luma-mac.accounts.cpa-grants.v1"),
         now: @escaping () -> Date = Date.init, notify: @escaping (AccountProfile) -> Void = AccountNotification.submit) {
        self.defaults = defaults
        self.vault = vault
        self.cpaVault = cpaVault
        self.api = api
        self.now = now
        self.notify = notify
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(AccountBookState.self, from: data) {
            state = saved
        } else { state = AccountBookState() }
    }

    var active: AccountProfile? { state.profiles.first(where: { $0.id == state.activeID }) ?? state.profiles.first }

    private func persist(_ new: AccountBookState) throws {
        guard let data = try? JSONEncoder().encode(new) else { throw AccountFailure.persistence }
        defaults.set(data, forKey: Self.storageKey)
        state = new
    }

    func pinToMenu(_ id: UUID, pinned: Bool) throws {
        guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { throw AccountFailure.input }
        var new = state
        new.profiles[index].pinnedToMenu = pinned
        try persist(new)
    }

    func activate(_ id: UUID) throws {
        guard state.profiles.contains(where: { $0.id == id }) else { throw AccountFailure.input }
        var new = state
        new.activeID = id
        try persist(new)
    }

    func save(_ edited: AccountProfile, credential: String) throws {
        guard !removing.contains(edited.id) else { throw AccountFailure.persistence }
        var profile = try edited.validated()
        var new = state
        let index = new.profiles.firstIndex(where: { $0.id == profile.id })
        let previous = index.map { state.profiles[$0] }
        // A profile's API identity is immutable. Switching sources always creates a fresh credential slot.
        if let previous {
            guard previous.source == profile.source, previous.provider == profile.provider, previous.nativeBinding == profile.nativeBinding else { throw AccountFailure.input }
            profile.snapshot = previous.quotaScope == profile.quotaScope ? previous.snapshot : nil
        } else { profile.snapshot = nil }
        profile.cpaGrantDigest = previous?.cpaGrantDigest
        let key = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.source != .manual && !profile.source.usesLocalProfile && profile.source != .cursorWeb && profile.source != .nativeLogin {
            if key.isEmpty {
                guard previous != nil else { throw AccountFailure.missingKey }
            } else {
                let google = profile.source == .geminiQuota || profile.source == .antigravityQuota
                let managed = google ? try GoogleQuotaGrant.unpack(key) : nil
                guard key.utf8.count <= (managed == nil ? 8192 : 32768), key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AccountFailure.missingKey }
                try vault.put(key, for: profile.id)
                profile.snapshot = nil
            }
        }
        let sameSchedule = previous?.quotaScope == profile.quotaScope && previous?.refreshMinutes == profile.refreshMinutes && key.isEmpty
        profile.failedAttempts = sameSchedule ? previous?.failedAttempts : nil
        profile.nextRefresh = profile.refreshMinutes.map { minutes in
            (sameSchedule ? previous?.nextRefresh : nil) ?? now().addingTimeInterval(Double(minutes * 60))
        }
        let sameWarning = previous?.quotaScope == profile.quotaScope && previous?.threshold == profile.threshold && previous?.thresholdUnit == profile.thresholdUnit
            && previous?.notifyOnThreshold == profile.notifyOnThreshold && key.isEmpty
        profile.lastWarning = sameWarning ? previous?.lastWarning : nil
        if let index { new.profiles[index] = profile } else { new.profiles.append(profile) }
        new.activeID = profile.id
        try persist(new)
        invalidate(profile.id)
    }

    #if !LUMA_STORE
    @discardableResult
    func linkNative(_ readings: [AccountAutoSetup.Reading], background: Bool = false) throws -> [UUID] {
        var new = state
        var linked: [UUID] = []
        for reading in readings {
            if let managed = reading.managedProfileID {
                // This profile already has its own quota source, schedule and identity checks.
                if new.profiles.contains(where: { $0.id == managed && $0.provider == reading.provider }) { linked.append(managed) }
                continue
            }
            if new.excludedNativeBindings?.contains(reading.binding) == true {
                if background { continue }
                new.excludedNativeBindings?.remove(reading.binding)
            }
            let index = new.profiles.firstIndex { $0.source == .nativeLogin && $0.provider == reading.provider && $0.nativeBinding == reading.binding }
            var profile = index.map { new.profiles[$0] } ?? AccountProfile(name: reading.title, provider: reading.provider, source: .nativeLogin, nativeBinding: reading.binding)
            guard !removing.contains(profile.id) else { continue }
            if background {
                // Identity-only probes preserve the latest quota observation and its timestamp.
                // The account refresh scheduler owns nextRefresh, backoff and threshold notifications.
                if profile.snapshot == nil || (reading.provider != .codex && profile.snapshot?.notes != reading.snapshot.notes) {
                    profile.snapshot = reading.snapshot
                }
            } else {
                if let previous = profile.snapshot?.quotaScopeFingerprint,
                   previous != reading.snapshot.quotaScopeFingerprint { throw AccountFailure.wrongIdentity }
                profile.snapshot = reading.snapshot.preservingRestriction(from: profile.snapshot)
                profile.failedAttempts = nil
                if let minutes = profile.refreshMinutes { profile.nextRefresh = now().addingTimeInterval(Double(minutes * 60)) }
            }
            profile = try profile.validated()
            if let index { new.profiles[index] = profile } else { new.profiles.append(profile) }
            if new.activeID == nil { new.activeID = profile.id }
            linked.append(profile.id)
        }
        if new != state { try persist(new) }
        if !background { linked.forEach(invalidate) }
        return linked
    }
    #endif

    func removeWithWebSession(_ id: UUID, erase: () async throws -> Void) async throws {
        guard removing.insert(id).inserted else { throw AccountFailure.persistence }
        defer { removing.remove(id) }
        let task = cursorTasks.removeValue(forKey: id)
        task?.cancel()
        invalidate(id)
        _ = await task?.result
        // Keep the profile available for a retry if WebKit still has a window open.
        try await erase()
        try delete(id)
    }

    func setCPAGrant(_ id: UUID, value: String?, digest: String?) throws {
        guard let index = state.profiles.firstIndex(where: { $0.id == id }),
              [.codex, .antigravity].contains(state.profiles[index].provider),
              (value == nil) == (digest == nil) else { throw AccountFailure.input }
        var new = state
        new.profiles[index].cpaGrantDigest = digest
        if let value { try cpaVault.put(value, for: id) }
        else { try cpaVault.remove(id) }
        try persist(new)
    }

    func cpaGrant(_ id: UUID) throws -> String {
        guard state.profiles.contains(where: { $0.id == id && $0.cpaGrantDigest != nil }) else {
            throw AccountFailure.missingKey
        }
        return try cpaVault.read(id, interactive: true)
    }

    func delete(_ id: UUID) throws {
        guard let profile = state.profiles.first(where: { $0.id == id }) else { return }
        if profile.cpaGrantDigest != nil { try cpaVault.remove(id) }
        if profile.source != .manual && !profile.source.usesLocalProfile && profile.source != .cursorWeb && profile.source != .nativeLogin { try vault.remove(id) }
        var new = state
        if profile.source == .nativeLogin, let binding = profile.nativeBinding {
            var excluded = new.excludedNativeBindings ?? []
            excluded.insert(binding)
            new.excludedNativeBindings = excluded
        }
        new.profiles.removeAll { $0.id == id }
        if new.activeID == id { new.activeID = new.profiles.first?.id }
        try persist(new)
        invalidate(id)
    }

    private func invalidate(_ id: UUID) {
        cursorTasks.removeValue(forKey: id)?.cancel()
        pending[id] = nil
        refreshing.remove(id)
        errors[id] = nil
    }

    func refreshAll() async {
        let ids = state.profiles.filter { $0.source != .manual }.map(\.id)
        await withTaskGroup(of:Void.self) { group in
            for (index,id) in ids.enumerated() {
                if index >= 3 { await group.next() }
                if Task.isCancelled { break }
                group.addTask { await self.refresh(id) }
            }
        }
    }

    func refresh(_ id: UUID, background: Bool = false) async {
        guard let profile = state.profiles.first(where: { $0.id == id }), profile.source != .manual,
              pending[id] == nil, !removing.contains(id) else { return }
        let generation = UUID()
        pending[id] = generation
        refreshing.insert(id)
        errors[id] = nil
        defer {
            if pending[id] == generation { pending[id] = nil; cursorTasks.removeValue(forKey: id); refreshing.remove(id) }
        }
        do {
            let snapshot: AccountSnapshot
            if profile.source == .cursorWeb {
                let instant = now()
                let task = Task { try await CursorQuotaSession.read(profile.id, expected: profile.snapshot?.accountFingerprint, now: instant) }
                cursorTasks[id] = task
                snapshot = try await task.value
            } else if profile.source == .nativeLogin {
                #if LUMA_STORE
                throw AccountFailure.input
                #else
                let readings = try await Task.detached(priority: .utility) {
                    try AccountAutoSetup().observe(profile.provider)
                }.value
                guard let reading = readings.first(where: { $0.binding == profile.nativeBinding }) else { throw AccountFailure.wrongIdentity }
                snapshot = reading.snapshot
                if let previous = profile.snapshot?.quotaScopeFingerprint, previous != snapshot.quotaScopeFingerprint {
                    throw AccountFailure.wrongIdentity
                }
                #endif
            } else if profile.source.usesLocalProfile {
                #if LUMA_STORE
                throw AccountFailure.input
                #else
                snapshot = try await QuotaProfile.snapshot(profile)
                try QuotaProfile.verifyContinuity(snapshot, previous: profile.snapshot)
                #endif
            } else {
                var key = try vault.read(id, interactive: !background)
                if [.geminiQuota, .antigravityQuota].contains(profile.source), let grant = try GoogleQuotaGrant.unpack(key) {
                    let updated = try await grant.renewed(now: now(), transport: api.transport)
                    guard pending[id] == generation else { return }
                    if updated.access != grant.access || updated.expires != grant.expires || updated.refresh != grant.refresh {
                        try vault.put(try updated.encoded(), for: id)
                    }
                    key = updated.access
                }
                snapshot = try await api.snapshot(profile.source, key: key, now: now(), scope: profile.quotaScope)
            }
            guard pending[id] == generation, let index = state.profiles.firstIndex(where: { $0.id == id }) else { return }
            var new = state
            let hadWarning = new.profiles[index].lastWarning == true
            new.profiles[index].snapshot = snapshot.preservingRestriction(from: profile.snapshot)
            new.profiles[index].failedAttempts = nil
            new.profiles[index].nextRefresh = profile.refreshMinutes.map { now().addingTimeInterval(Double($0 * 60)) }
            let shouldWarn = new.profiles[index].warning != nil
            new.profiles[index].lastWarning = shouldWarn
            try persist(new)
            if shouldWarn && !hadWarning && profile.notifyOnThreshold == true { notify(new.profiles[index]) }
        } catch {
            guard pending[id] == generation else { return }
            if let index = state.profiles.firstIndex(where: { $0.id == id }) {
                var new = state
                let attempts = min((new.profiles[index].failedAttempts ?? 0) + 1, 8)
                new.profiles[index].failedAttempts = attempts
                if let minutes = profile.refreshMinutes {
                    new.profiles[index].nextRefresh = now().addingTimeInterval(Double(min(86400, minutes * 60 * (1 << attempts))))
                }
                try? persist(new)
            }
            errors[id] = (error as? LocalizedError)?.errorDescription ?? AccountFailure.connection.localizedDescription
        }
    }
}
