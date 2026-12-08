import Foundation

/// The app, CLI and MCP subprocess all use this named domain, even when launched
/// outside the application bundle. Separate keys keep different products independent.
struct AgentRetentionSettings {
    private static let commandDefaults = "org.lumaworkbench.DailyMac"
    private static let gate = NSLock()
    private let defaults: UserDefaults
    static let products = AgentProductRule.all
    private static let known = Set(products.map(\.id))

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? (Bundle.main.bundleIdentifier == nil ? UserDefaults(suiteName: Self.commandDefaults) ?? .standard : .standard)
    }

    private func key(_ product: String) -> String { "agentRetention.keep." + product }

    func retainedProducts() -> Set<String> {
        Self.gate.lock()
        defer { Self.gate.unlock() }
        _ = defaults.synchronize()
        return Set(Self.known.filter { defaults.bool(forKey: key($0)) })
    }

    @discardableResult func setRetained(_ retained: Bool, product: String) -> Bool {
        guard Self.known.contains(product) else { return false }
        Self.gate.lock()
        defer { Self.gate.unlock() }
        if retained { defaults.set(true, forKey: key(product)) }
        else { defaults.removeObject(forKey: key(product)) }
        return defaults.synchronize()
    }

    /// Re-read after file coordination, immediately before the move. Changes
    /// from the app's settings view and the move are ordered in the same process.
    func withMovePermission<T>(for product: String, _ action: () throws -> T) throws -> T {
        Self.gate.lock()
        defer { Self.gate.unlock() }
        guard Self.known.contains(product), defaults.synchronize(), !defaults.bool(forKey: key(product)) else {
            throw AgentCleanupIssue("该 Agent 缓存已设为保留，或无法核对保留设置")
        }
        return try action()
    }
}
