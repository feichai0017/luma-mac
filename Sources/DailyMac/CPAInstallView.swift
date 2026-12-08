import AppKit
import SwiftUI

@MainActor final class CPAInstallModel: ObservableObject {
    static let shared = CPAInstallModel()
    private let store = CPAReleaseStore.standard
    @Published private(set) var state = CPAInstallation()
    @Published private(set) var release: CPARelease?
    @Published private(set) var service: CPAManagedService?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    private var collection: Task<Void,Never>?
    @Published private(set) var usageIssue = ""
    private var observer: NSObjectProtocol?
    init() {
        do { state = try store.load() } catch { message = error.localizedDescription }
        observer = NotificationCenter.default.addObserver(forName:NSApplication.willTerminateNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.service?.stop() }
        }
    }

    func perform(_ op: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; message = ""
        Task {
            defer { busy = false }
            do { try await op() } catch { message = error.localizedDescription }
        }
    }
    func check() { perform {
        self.release = try await CPAReleaseStore.latest()
        self.message = "已核对 GitHub 的最新稳定发行版。"
    } }
    func install() {
        guard service == nil, let release else { return }
        perform {
            try await self.store.install(release)
            self.state = try self.store.load()
            self.message = "已按 GitHub 资产摘要和作者校验清单验证安装包。"
        }
    }
    func rollback() {
        guard service == nil else { return }
        perform {
            let store = self.store
            try await Task.detached { try store.rollback() }.value
            self.state = try store.load()
            self.message = "已切换到保留的版本。"
        }
    }
    func start(port: UInt16, connected: @escaping (CPALocalAPI) -> Void) {
        guard service == nil else { return }
        perform {
            let store = self.store
            let child = try await Task.detached { try CPAManagedService.launch(store:store,port:port) }.value
            self.service = child
            child.process.terminationHandler = { [weak self] process in
                Task { @MainActor in
                    if self?.service?.process === process { self?.collection?.cancel(); self?.service = nil; self?.message = "CPA 已停止。" }
                }
            }
            do { try await child.waitUntilReady() }
            catch { child.stop(); throw error }
            self.message = "CPA 已在 127.0.0.1:\(port) 就绪。"
            connected(child.api)
            self.collect(child)
        }
    }
    private func collect(_ child: CPAManagedService) {
        collection?.cancel()
        collection = Task {
            while !Task.isCancelled && child.process.isRunning {
                do {
                    let records = try await CPAUsageQueue.read(child)
                    for record in records { try await GatewayJournal.shared.append(record) }
                    usageIssue = ""
                    try await Task.sleep(for:records.count == 16 ? .milliseconds(100) : .seconds(3))
                } catch {
                    if !Task.isCancelled { usageIssue = error.localizedDescription }
                    do { try await Task.sleep(for:.seconds(5)) } catch { return }
                }
            }
        }
    }
    func stop() {
        guard let service else { return }
        perform {
            service.stop()
            await Task.detached { service.process.waitUntilExit() }.value
            self.service = nil
            self.message = "CPA 已停止。"
        }
    }
    func authorize(claude: Bool) {
        guard let service else { return }
        perform {
            // Managed HOME also isolates the upstream login helper from other local CPA profiles.
            let args = ["/usr/bin/env","-i","HOME=" + self.store.root.path,"PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                        service.binary.path,"-config",service.config.path,claude ? "-claude-login" : "-codex-login"]
            guard await SessionTerminal.launch(command:args.map(SessionTerminal.shellQuoted).joined(separator:" ")) else {
                throw GatewayPoolError("终端未接受 CPA 授权命令。")
            }
            self.message = "请在官方授权页完成登录，然后刷新模型。"
        }
    }
}

struct CPAInstallView: View {
    @StateObject private var manager = CPAInstallModel.shared
    let port: UInt16?
    let connected: (CPALocalAPI) -> Void

    var body: some View {
        DisclosureGroup("本机安装与服务") {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text(manager.state.current?.tag ?? "尚未安装").font(.headline)
                    if let latest = manager.release { Text("GitHub " + latest.tag_name).foregroundStyle(.secondary) }
                    Spacer()
                    if manager.busy { ProgressView().controlSize(.small) }
                    Button("检查版本") { manager.check() }
                    if let release = manager.release, release.tag_name != manager.state.current?.tag {
                        Button(manager.state.current == nil ? "验证并安装" : "验证并升级") { manager.install() }.disabled(manager.service != nil)
                    }
                }
                if let previous = manager.state.previous {
                    Button("回滚到 " + previous.tag) { manager.rollback() }.disabled(manager.service != nil)
                }
                if manager.state.current != nil {
                    HStack {
                        if manager.service == nil { Button("在此端口启动") { if let port { manager.start(port:port,connected:connected) } }.disabled(port == nil) }
                        else {
                            Button("停止本机服务") { manager.stop() }
                            Menu("授权账号") {
                                Button("Codex") { manager.authorize(claude:false) }
                                Button("Claude") { manager.authorize(claude:true) }
                            }
                        }
                    }
                }
                Text("官方 macOS 发行包经 SHA-256 校验后安装在栖光的应用支持目录。托管服务仅监听回环地址。").font(.caption).foregroundStyle(.secondary)
                CPAProviderPluginView(service: manager.service).id(manager.service?.process.processIdentifier)
                if let service = manager.service {
                    CPAImportView(service: service).id(service.process.processIdentifier)
                    GatewayJournalView(identities:[])
                    if !manager.usageIssue.isEmpty { Text(manager.usageIssue).font(.caption).foregroundStyle(.secondary) }
                }
                if !manager.message.isEmpty { Text(manager.message).font(.caption).textSelection(.enabled) }
            }.padding(.top,6).disabled(manager.busy)
        }
    }
}
