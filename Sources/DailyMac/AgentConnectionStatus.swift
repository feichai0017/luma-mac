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

    enum Attachment: String, Codable {
        case ready, waitingForClient, conflict, disconnected, failed

        var label: String {
            switch self {
            case .ready: return "已接入 · 等待客户端响应"
            case .waitingForClient: return "等待支持账号接入的客户端"
            case .conflict: return "现有客户端设置需要核对"
            case .disconnected: return "客户端已断开 · 可重新开启接入"
            case .failed: return "暂时无法接入 · 稍后自动重试"
            }
        }
    }

    struct Observation: Codable, Equatable {
        var installed: Bool
        var observedAt: Date
        var login: Login?
        var loginObservedAt: Date?
        var attachment: Attachment?

        func forDisplay(client: String, at date: Date = Date()) -> Self {
            guard ["harness", "antigravity"].contains(client), let time = loginObservedAt, date.timeIntervalSince(time) > 90 else { return self }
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
