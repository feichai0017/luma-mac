import Foundation

/// Only observations made by the native watcher are exported. Account names and bindings
/// live in the account book and are deliberately absent from this model.
enum AgentConnectionStatus {
    static let discoveryKey = "agentDiscovery.preferences.v1"
    static let sharingKey = "agentDiscovery.shareStatus.v1"

    enum Login: String, Codable {
        case confirmed, connectionsOnly, unconfirmed, cliRequired, checkFailed

        var label: String {
            switch self {
            case .confirmed: return "登录已确认"
            case .connectionsOnly: return "已发现服务商连接"
            case .unconfirmed: return "尚未确认登录"
            case .cliRequired: return "需要客户端 CLI"
            case .checkFailed: return "等待重新核对"
            }
        }
    }

    struct Observation: Codable, Equatable {
        var installed: Bool
        var observedAt: Date
        var login: Login?
        var loginObservedAt: Date?

        func forDisplay(client: String, at date: Date = Date()) -> Self {
            guard client == "harness", let time = loginObservedAt, date.timeIntervalSince(time) > 90 else { return self }
            var copy = self
            copy.login = nil
            copy.loginObservedAt = nil
            return copy
        }
    }

    struct Row: Encodable {
        let client: String
        let tracked: Bool
        let observation: Observation?
    }

    struct Report: Encodable {
        var sharing: Bool
        var enabled: Bool?
        var clients: [Row]
    }

    private struct Saved: Decodable {
        struct Settings: Decodable { let enabled: Bool; let selected: [String] }
        let preferences: Settings
        let observations: [String: Observation]?
    }

    static func read(defaults: UserDefaults, clients: [String]) throws -> Report {
        guard defaults.bool(forKey: sharingKey) else { return Report(sharing: false, clients: []) }
        let saved = try defaults.data(forKey: discoveryKey).map { try JSONDecoder().decode(Saved.self, from: $0) }
        let selected = Set(saved?.preferences.selected ?? [])
        return Report(sharing: true, enabled: saved?.preferences.enabled ?? false, clients: clients.map { client in
            Row(client: client, tracked: selected.contains(client), observation: saved?.observations?[client]?.forDisplay(client: client))
        })
    }
}
