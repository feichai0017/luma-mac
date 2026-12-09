import Foundation
import CryptoKit

/// Reads only the opt-in extension's anonymized account observations.
/// A presence observation alone cannot identify a request or its cost.
enum HarnessStatusEvidence {
    typealias Issue = UsageOwnershipFiles.Issue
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
    static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> UsageObservedIdentity? {
        // Revoking and re-enabling the extension creates a new grant. A fresh
        // heartbeat from the previous launch must not survive that transition.
        let launch = home.resolvingSymlinksInPath().appendingPathComponent("Library/Application Support/Luma/HarnessLaunch")
        guard let data = try UsageOwnershipFiles(folder: launch).data("account-observer-v1") else { return nil }
        guard data.count == 36, let grant = String(data: data, encoding: .utf8),
              UUID(uuidString: grant)?.uuidString == grant else { throw Issue.malformed }
        guard let row = try location(home, environment).read(Current.self, "current.json") else { return nil }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        guard row.v == 1, row.observedMS > 0, row.observedMS <= now + 5_000 else { throw Issue.malformed }
        guard row.grantHash == digest(grant), row.observedMS >= now - 90_000 else { return nil }
        guard let id = row.account else { return nil }
        guard valid(id) else { throw Issue.malformed }
        return identity(id, ms: row.observedMS, profile: try links(home: home)[id])
    }
    static func load(home: URL, environment: [String: String]) throws -> State {
        var state = State()
        do {
            if let current = try current(home: home, environment: environment) {
                state.current = current.id
                state.accounts[current.id] = current
            }
        } catch { state.partial = true }
        guard let data = try location(home, environment).data("events.jsonl") else { return state }
        let decoder = JSONDecoder()
        let links = try links(home: home)
        var conflicts = Set<Receipt>()
        let latest = Int(Date().timeIntervalSince1970 * 1000) + 300_000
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
        return state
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
