import Foundation
import CryptoKit

/// Reads only the opt-in extension's anonymized account observations.
/// A presence observation alone cannot identify a request or its cost.
enum HarnessStatusEvidence {
    typealias Issue = UsageOwnershipFiles.Issue
    enum Host: CaseIterable { case desktop, web
        var grantFile: String { self == .desktop ? "desktop-account-observer-v1" : "account-observer-v1" }
        var heartbeat: String { self == .desktop ? "current-desktop.json" : "current.json" }
        var events: String { self == .desktop ? "events-desktop.jsonl" : "events.jsonl" }
    }
    struct Presence {
        let identity: UsageObservedIdentity?
        let observedAt: Date
    }
    private static let linkFile = "harness-links-v1.json"
    private struct Current: Decodable {
        let v: Int
        let account: String?
        let grantHash: String
        let observedMS: Int
    }
    private struct Event: Decodable {
        let v, seq, settledMS: Int
        let account, session, provider: String
    }
    struct Receipt: Hashable, Sendable {
        let session: String
        let seq, settledMS: Int
    }
    struct State {
        var accounts: [String: UsageObservedIdentity] = [:]
        var current: String?
        var receipts: [Receipt: String] = [:]
        var partial = false
    }
    static func digest(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func valid(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func location(_ home: URL, _ environment: [String: String]) -> UsageOwnershipFiles {
        let directory: URL
        if let raw = environment["DSH_HOME"], raw.hasPrefix("/"), raw.utf8.count < 4096,
           !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            directory = URL(fileURLWithPath: raw, isDirectory: true)
        } else { directory = home.appendingPathComponent(".dsh") }
        return UsageOwnershipFiles(folder: directory.appendingPathComponent("storages/luma-usage/v1"))
    }
    private static func identity(_ id: String, ms: Int, profile: UUID?) -> UsageObservedIdentity {
        .init(id: id, title: "DeepSeek · " + id.prefix(8), plan: nil,
              observedAt: Date(timeIntervalSince1970: Double(ms) / 1000), profileID: profile)
    }
    private static func links(home: URL) throws -> [String: UUID] {
        try UsageOwnershipFiles(home: home).read([String:UUID].self, linkFile) ?? [:]
    }
    static func presence(_ host: Host, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Presence? {
        let launch = home.resolvingSymlinksInPath().appendingPathComponent("Library/Application Support/Luma/HarnessLaunch")
        guard let data = try UsageOwnershipFiles(folder: launch).data(host.grantFile) else { return nil }
        guard data.count == 36, let grant = String(data: data, encoding: .utf8),
              UUID(uuidString: grant)?.uuidString == grant else { throw Issue.malformed }
        guard let row = try location(home, environment).read(Current.self, host.heartbeat) else { return nil }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        guard row.v == 1, row.observedMS > 0, row.observedMS <= now + 5_000 else { throw Issue.malformed }
        guard row.grantHash == digest(grant), row.observedMS >= now - 90_000 else { return nil }
        let observedAt = Date(timeIntervalSince1970: Double(row.observedMS) / 1000)
        guard let id = row.account else { return Presence(identity: nil, observedAt: observedAt) }
        guard valid(id) else { throw Issue.malformed }
        return Presence(identity: identity(id, ms: row.observedMS, profile: try links(home: home)[id]), observedAt: observedAt)
    }

    static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> UsageObservedIdentity? {
        let active = try Host.allCases.compactMap { try presence($0, home: home, environment: environment)?.identity }
        guard Set(active.map(\.id)).count == 1 else { return nil }
        return active.max { $0.observedAt < $1.observedAt }
    }

    static func load(home: URL, environment: [String: String]) throws -> State {
        var state = State()
        var conflicts = Set<Receipt>()
        var liveIDs = Set<String>()
        let files = location(home, environment)
        let links = try links(home: home)
        let latest = Int(Date().timeIntervalSince1970 * 1000) + 300_000
        for host in Host.allCases {
            do {
                if let active = try presence(host, home: home, environment: environment)?.identity {
                    liveIDs.insert(active.id)
                    if active.observedAt > state.accounts[active.id]?.observedAt ?? .distantPast {
                        state.accounts[active.id] = active
                    }
                }
            } catch { state.partial = true }
            do {
                if let data = try files.data(host.events) {
                    ingest(data, latest: latest, links: links, state: &state, conflicts: &conflicts)
                }
            } catch { state.partial = true }
        }
        state.current = liveIDs.count == 1 ? liveIDs.first : nil
        return state
    }

    private static func ingest(_ data: Data, latest: Int, links: [String: UUID], state: inout State,
                               conflicts: inout Set<Receipt>) {
        let decoder = JSONDecoder()
        for (index, line) in data.split(separator: 10, maxSplits: 50_000).enumerated() {
            if index >= 50_000 || Task.isCancelled { state.partial = true; break }
            guard line.count <= 1024, let row = try? decoder.decode(Event.self, from: line), row.v == 1,
                  row.provider == "deepseek-account", valid(row.account), valid(row.session), row.seq >= 0,
                  (1...latest).contains(row.settledMS), state.accounts.count < 64 || state.accounts[row.account] != nil else {
                state.partial = true
                continue
            }
            let receipt = Receipt(session: row.session, seq: row.seq, settledMS: row.settledMS)
            if conflicts.contains(receipt) { continue }
            if let old = state.receipts[receipt], old != row.account {
                state.receipts[receipt] = nil
                conflicts.insert(receipt)
                state.partial = true
                continue
            }
            state.receipts[receipt] = row.account
            let account = identity(row.account, ms: row.settledMS, profile: links[row.account])
            if account.observedAt > state.accounts[row.account]?.observedAt ?? .distantPast {
                state.accounts[row.account] = account
            }
        }
    }
    static func link(_ id: String, to profile: UUID?, expected: UUID?, allowed: Set<UUID>,
                     home: URL, environment: [String: String]) throws {
        let files = UsageOwnershipFiles(home: home)
        try files.locked {
            let state = try load(home: home, environment: environment)
            var links = try links(home: home).filter { allowed.contains($0.value) }
            guard state.accounts[id] != nil, links[id] == expected, (expected == nil) != (profile == nil) else { throw Issue.changed }
            if let profile {
                guard allowed.contains(profile), !links.values.contains(profile) else { throw Issue.changed }
            }
            links[id] = profile
            try files.save(links, linkFile)
        }
    }
}
