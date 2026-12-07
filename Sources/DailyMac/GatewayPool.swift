import Foundation

enum GatewayTrack: String, Codable, CaseIterable, Identifiable {
    case responses, messages, chat
    var id: Self { self }
    var label: String {
        switch self { case .responses: return "Codex · Responses"; case .messages: return "Claude · Messages"; case .chat: return "OpenCode · Chat" }
    }
    var path: String {
        switch self { case .responses: return "/v1/responses"; case .messages: return "/v1/messages"; case .chat: return "/v1/chat/completions" }
    }
    init?(path: String) {
        if path == "/v1/messages/count_tokens" { self = .messages; return }
        guard let item = Self.allCases.first(where: { $0.path == path }) else { return nil }
        self = item
    }
}

struct GatewayIdentity: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let provider: LocalGatewayProvider
}

struct GatewayChoice: Codable, Equatable {
    let identity: UUID
    let model: String?
}

struct GatewayPlan: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var routes: [GatewayTrack:GatewayChoice]

    @discardableResult mutating func assignCompatibleRoutes(to account: GatewayIdentity) -> [GatewayTrack] {
        var changed = [GatewayTrack]()
        for track in GatewayTrack.allCases where account.provider.paths.contains(track.path) && routes[track]?.identity != account.id {
            routes[track] = GatewayChoice(identity:account.id,model:nil)
            changed.append(track)
        }
        return changed
    }
}

struct GatewayConfiguration: Codable, Equatable {
    var identities: [GatewayIdentity] = []
    var plans: [GatewayPlan] = []
    var active: UUID?
    var port: UInt16 = 8766
    var resume = false
    var streamUsage: Bool?
    var activePlan: GatewayPlan? { plans.first { $0.id == active } }
}

struct GatewayPoolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

protocol GatewaySecrets {
    func read(_ id: UUID, interactive: Bool) throws -> String?
    func insert(_ secret: String, id: UUID) throws
    func remove(_ id: UUID) throws
}

struct GatewayRoute {
    let identity: UUID
    let provider: LocalGatewayProvider
    let key: String
    let model: String?
    var streamUsage = false
}

/// Each request takes one immutable route after local authentication. Replacing
/// the complete map makes a group switch atomic across all protocol lanes.
final class GatewayRoutes: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [GatewayTrack:GatewayRoute]
    init(_ entries: [GatewayTrack:GatewayRoute] = [:]) { self.entries = entries }

    func replace(_ new: [GatewayTrack:GatewayRoute]) {
        lock.lock(); defer { lock.unlock() }
        entries = new
    }

    func resolve(_ path: String) throws -> GatewayRoute {
        lock.lock(); defer { lock.unlock() }
        guard let track = GatewayTrack(path:path) else { throw LocalGatewayError(404) }
        guard let route = entries[track], route.provider.paths.contains(path) else { throw LocalGatewayError(503) }
        return route
    }
}

@MainActor final class GatewayPool {
    private let defaults: UserDefaults
    private let vault: GatewaySecrets
    private static let storageKey = "gateway.pool.v1"
    private static let localID = UUID(uuidString:"45F57CF8-FBC3-449C-A000-000000000001")!
    private(set) var state: GatewayConfiguration
    init(defaults: UserDefaults, vault: GatewaySecrets) {
        self.defaults = defaults
        self.vault = vault
        state = (defaults.data(forKey:Self.storageKey).flatMap { try? JSONDecoder().decode(GatewayConfiguration.self,from:$0) }) ?? GatewayConfiguration()
    }

    private func persist(_ next: GatewayConfiguration) throws {
        let data = try JSONEncoder().encode(next)
        defaults.set(data,forKey:Self.storageKey)
        state = next
    }
    private func label(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 96, value.rangeOfCharacter(from:.controlCharacters) == nil else { throw GatewayPoolError("请填写 1–96 字节的名称。") }
        return value
    }

    @discardableResult func add(name: String, provider: LocalGatewayProvider, secret: String) throws -> GatewayIdentity {
        let name = try label(name)
        guard state.identities.count < 64 else { throw GatewayPoolError("最多可以保存 64 个账号。") }
        guard provider == .ollama ? secret.isEmpty : LocalGatewayHeader.acceptsKey(secret) else { throw GatewayPoolError("请输入该账号的有效 API 密钥。") }
        guard !state.identities.contains(where: { $0.provider == provider && $0.name == name }) else { throw GatewayPoolError("该服务中已存在同名账号。") }
        let identity = GatewayIdentity(id:UUID(),name:name,provider:provider)
        var next = state; next.identities.append(identity)
        if provider != .ollama { try vault.insert(secret,id:identity.id) }
        do { try persist(next) } catch {
            if provider != .ollama { try? vault.remove(identity.id) }
            throw error
        }
        return identity
    }

    func removeIdentity(_ id: UUID) throws {
        guard state.identities.contains(where: { $0.id == id }) else { return }
        guard !state.plans.contains(where: { $0.routes.values.contains { $0.identity == id } }) else { throw GatewayPoolError("先在使用该账号的方案中移除它。") }
        var next = state; next.identities.removeAll { $0.id == id }
        try vault.remove(id)
        try persist(next)
    }

    private func validated(_ plan: GatewayPlan) throws -> GatewayPlan {
        let name = try label(plan.name)
        guard !plan.routes.isEmpty else { throw GatewayPoolError("请至少选择一种协议和对应账号。") }
        for (track, choice) in plan.routes {
            guard let identity = state.identities.first(where: { $0.id == choice.identity }), identity.provider.paths.contains(track.path) else {
                throw GatewayPoolError("所选账号不支持该协议。")
            }
            if let model = choice.model {
                guard model.range(of:"^[a-zA-Z0-9][a-zA-Z0-9_.:/-]{0,159}$",options:.regularExpression) == model.startIndex..<model.endIndex else { throw GatewayPoolError("模型 ID 格式无效。") }
            }
        }
        return .init(id:plan.id,name:name,routes:plan.routes)
    }

    func save(_ candidate: GatewayPlan) throws {
        let plan = try validated(candidate)
        var next = state
        if let i = next.plans.firstIndex(where: { $0.id == plan.id }) { next.plans[i] = plan }
        else {
            guard next.plans.count < 64 else { throw GatewayPoolError("最多可以保存 64 个方案。") }
            next.plans.append(plan)
        }
        guard !next.plans.contains(where: { $0.id != plan.id && $0.name == plan.name }) else { throw GatewayPoolError("方案名称已存在。") }
        if next.active == nil { next.active = plan.id }
        try persist(next)
    }

    func activate(_ id: UUID) throws {
        guard state.plans.contains(where: { $0.id == id }) else { throw GatewayPoolError("方案已移除。") }
        var next = state; next.active = id; try persist(next)
    }
    func removePlan(_ id: UUID) throws {
        var next = state; next.plans.removeAll { $0.id == id }
        if next.active == id { next.active = next.plans.first?.id }
        if next.active == nil { next.resume = false }
        try persist(next)
    }
    func setStreamUsage(_ enabled: Bool) throws {
        var next = state; next.streamUsage = enabled; try persist(next)
    }
    func settings(port: UInt16, resume: Bool) throws {
        guard port >= 1024 && port != 11434 else { throw GatewayPoolError("请选择 1024–65535 之间的端口，并保留 Ollama 使用的 11434。") }
        var next = state; next.port = port; next.resume = resume; try persist(next)
    }

    func snapshot(_ candidate: GatewayPlan, interactive: Bool) throws -> [GatewayTrack:GatewayRoute] {
        let plan = try validated(candidate)
        var result: [GatewayTrack:GatewayRoute] = [:], keys: [UUID:String] = [:]
        for (track,choice) in plan.routes {
            guard let node = state.identities.first(where: { $0.id == choice.identity }) else { throw GatewayPoolError("方案中的账号已移除。") }
            let key: String
            if node.provider == .ollama { key = "" }
            else if let cached = keys[node.id] { key = cached }
            else {
                guard let secret = try vault.read(node.id, interactive:interactive), LocalGatewayHeader.acceptsKey(secret) else { throw GatewayPoolError("无法读取方案所需的钥匙串凭证。") }
                keys[node.id] = secret; key = secret
            }
            result[track] = .init(identity:node.id,provider:node.provider,key:key,model:choice.model,streamUsage:state.streamUsage == true)
        }
        return result
    }

    func localToken(interactive: Bool) throws -> String {
        if let saved = try vault.read(Self.localID,interactive:interactive) {
            guard LocalGatewayHeader.acceptsKey(saved) else { throw GatewayPoolError("本地令牌损坏。") }
            return saved
        }
        guard interactive else { throw GatewayPoolError("请先手动启动一次网关并创建本地令牌。") }
        let fresh = try LocalGatewayHeader.localKey()
        do { try vault.insert(fresh,id:Self.localID) }
        catch { if let existing = try vault.read(Self.localID,interactive:true), LocalGatewayHeader.acceptsKey(existing) { return existing }; throw error }
        return fresh
    }
}
