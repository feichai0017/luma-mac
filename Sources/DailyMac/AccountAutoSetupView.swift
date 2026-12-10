import AppKit
import SwiftUI

@MainActor
struct AgentAccountActions: View {
    let client: AgentDiscoveryClient
    let tracked: Bool
    @ObservedObject private var book = AccountBook.shared
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        if client.accountProvider != nil || [.antigravity, .harness, .gemini].contains(client) {
            Menu {
                Button(client.accountProvider == nil ? "打开客户端" : "在客户端中登录…") { openClient() }
                if let provider = client.accountProvider, tracked, book.state.excludedNativeBindings?.isEmpty == false {
                    Button("恢复已移除的本机账号") { restore(provider) }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.body)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(LumaTheme.secondary).disabled(busy)
            .accessibilityLabel(client.title + " 的操作").help(client.title + " 的操作")
            .accessibilityIdentifier("discovery.actions." + client.rawValue)
            .alert(client.title, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func openClient() {
        busy = true
        Task {
            defer { busy = false }
            do {
                if let provider = client.accountProvider {
                    let command = try AccountAutoSetup().loginCommand(provider)
                    if !(await SessionTerminal.launch(command: command)) { message = "终端未能打开。" }
                } else if let app = desktop {
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init())
                } else {
                    let resolver = DefaultClientSwitch(forDiscovery: true)
                    let name = client == .gemini ? "gemini" : (client == .harness ? "dsh" : "agy")
                    guard let cli = resolver.executable(named: name, in: resolver.cliDirectories()) else {
                        message = "未找到可打开的客户端。"
                        return
                    }
                    let command = "cd " + SessionTerminal.shellQuoted(FileManager.default.homeDirectoryForCurrentUser.path)
                        + " && exec " + SessionTerminal.shellQuoted(cli.path)
                    if !(await SessionTerminal.launch(command: command)) { message = "终端未能打开。" }
                }
            } catch { message = error.localizedDescription }
        }
    }

    private var desktop: URL? {
        switch client {
        case .harness: return HarnessAutoSetup().desktop
        case .antigravity: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity")
        default: return nil
        }
    }

    private func restore(_ provider: AccountProvider) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let readings = try await Task.detached(priority: .userInitiated) { try AccountAutoSetup().observe(provider) }.value
                let removed = readings.filter { book.state.excludedNativeBindings?.contains($0.binding) == true }
                if removed.isEmpty { message = "当前登录的账号均已登记，或没有可恢复的账号。" }
                else {
                    let restored = try book.linkNative(removed)
                    message = "已恢复 \(restored.count) 个本机账号。"
                }
            } catch { message = error.localizedDescription }
        }
    }
}
