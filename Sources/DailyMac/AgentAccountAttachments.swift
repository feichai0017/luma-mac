import CryptoKit
import Foundation

/// Adapts the official client hooks to the same tracking switch as CLI logins.
final class AgentAccountAttachments {
    typealias Client = AgentDiscoveryClient
    typealias State = AgentConnectionStatus.Attachment
    static let clients: Set<Client> = [.antigravity, .harness]

    let home: URL
    let environment: [String: String]
    let harness: HarnessAutoSetup
    let luma: String?
    // The monitor serializes attachment operations. Most callbacks only replace the
    // heartbeat. Parse YAML again on relevant inode/ctime changes or after five minutes.
    private var readyDesktop: (stamps: [DiscoveryStamp?], checked: ContinuousClock.Instant)?
    private var moduleName: String?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         luma: String? = MCPAutoSetup.installedLuma(), applicationDirectories: [URL]? = nil) {
        self.home = home
        self.environment = environment
        self.luma = luma
        harness = HarnessAutoSetup(home: home, applicationDirectories: applicationDirectories, environment: environment)
    }

    private func statusLine() throws -> AntigravityStatusLine {
        try AntigravityStatusLine(home: home, executable: luma)
    }

    private func desktopStamps() throws -> [DiscoveryStamp?] {
        let name: String
        if let moduleName { name = moduleName }
        else {
            name = SHA256.hash(data: try harness.observerSource()).map { String(format: "%02x", $0) }.joined() + ".mjs"
            moduleName = name
        }
        let paths = [harness.dshHome.appendingPathComponent("profiles/desktop/cordis.patch.yml"),
                     harness.directory.appendingPathComponent("desktop-account-observer-v1"),
                     harness.directory.appendingPathComponent("account-salt-v1"),
                     harness.directory.appendingPathComponent(name)]
        return paths.map { DiscoveryStamp($0.path, follow: false) }
    }

    private func desktopState() throws -> HarnessAutoSetup.DesktopConnection {
        let now = ContinuousClock.now
        let before = try desktopStamps()
        if let cache = readyDesktop, before == cache.stamps, cache.checked.duration(to: now) < .seconds(300) {
            return .configured
        }
        readyDesktop = nil
        let state = try harness.desktopConnection()
        if state == .configured, try before == desktopStamps() { readyDesktop = (before, now) }
        return state
    }

    func previouslyConnected() -> Set<Client> {
        var result = Set<Client>()
        if (try? statusLine().state()) == .installed { result.insert(.antigravity) }
        if (try? harness.desktopConnection()) == .configured { result.insert(.harness) }
        return result
    }

    func reconcile(_ client: Client, mayInstall: Bool) throws -> State {
        switch client {
        case .antigravity:
            let paths = DefaultClientSwitch(home: home, environment: environment, forDiscovery: true)
            guard paths.executable(named: "agy", in: paths.cliDirectories()) != nil else { return .waitingForClient }
            let hook = try statusLine()
            switch try hook.state() {
            case .installed: return .ready
            case .conflict: return .conflict
            case .available:
                guard mayInstall else { return .disconnected }
                try hook.setEnabled(true)
                return .ready
            }
        case .harness:
            guard harness.desktop != nil else { return .waitingForClient }
            switch try desktopState() {
            case .configured: return .ready
            case .needsRepair: return .conflict
            case .disconnected:
                guard mayInstall else { return .disconnected }
                try harness.connectDesktop(automatic: true)
                return .ready
            }
        default: preconditionFailure("Unsupported account attachment")
        }
    }

    func disconnect(_ client: Client) throws {
        switch client {
        case .antigravity:
            let hook = try statusLine()
            if try hook.state() == .installed { try hook.setEnabled(false) }
        case .harness:
            readyDesktop = nil
            if try harness.hasDesktopGrant() || harness.desktopConnection() != .disconnected { try harness.disconnectDesktop() }
        default: break
        }
    }

    func antigravityPresence() throws -> HarnessStatusEvidence.Presence? {
        let state = try AntigravityStatusEvidence.load(home: home)
        guard let time = state.lastAt, (-5...90).contains(Date().timeIntervalSince(time)) else { return nil }
        return .init(identity: state.current.flatMap { state.accounts[$0] }, observedAt: time)
    }
}
