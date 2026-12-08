import AppKit
import SwiftUI

@MainActor struct AccountAutoSetupView: View {
    @ObservedObject private var book = AccountBook.shared
    @State private var status: [AccountProvider: String] = [:]
    @State private var confirmed: [AccountProvider: UUID] = [:]
    @State private var installed: Set<AccountProvider> = []
    @State private var job: Task<Void, Never>?
    @State private var loginPending: AccountProvider?
    private let setup = AccountAutoSetup()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label("本机账号", systemImage: "person.crop.circle.badge.checkmark").font(.headline)
                    Spacer()
                    detectButton
                }
                VStack(alignment: .leading, spacing: 7) {
                    Label("本机账号", systemImage: "person.crop.circle.badge.checkmark").font(.headline)
                    detectButton
                }
            }
            Text("检测后，已登录的账号会出现在「账户与配额」。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            ForEach(AccountAutoSetup.providers) { provider in
                HStack(spacing: 12) {
                    let linked = confirmed[provider].map { id in book.state.profiles.contains { $0.id == id } } ?? false
                    Image(systemName: linked ? "checkmark.circle.fill" : "terminal")
                        .foregroundStyle(linked ? LumaTheme.mint : LumaTheme.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(provider.title).font(.subheadline.weight(.medium))
                        Text(status[provider] ?? (installed.contains(provider) ? "已找到 CLI" : "未找到 CLI"))
                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                    Spacer()
                    if installed.contains(provider) && !linked {
                        Button("官方登录…") { login(provider) }
                            .disabled(job != nil)
                            .accessibilityLabel("打开 " + provider.title + " 官方登录")
                    }
                }.padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            }
            if installed.isEmpty { Text("安装客户端后可再次检测。").font(.caption).foregroundStyle(LumaTheme.secondary) }
        }
        .onAppear { updateInstalled() }
        .onDisappear { job?.cancel(); job = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard let provider = loginPending, job == nil else { return }
            loginPending = nil
            detect([provider])
        }
    }

    private var detectButton: some View {
        Button {
            updateInstalled()
            detect(AccountAutoSetup.providers.filter(installed.contains))
        } label: {
            if job == nil { Text("检测并接入已登录账号") }
            else { ProgressView().controlSize(.small) }
        }.buttonStyle(LumaButton(primary: true)).disabled(job != nil)
            .accessibilityIdentifier("autoSetup.accounts.detect")
    }

    private func updateInstalled() {
        installed = Set(AccountAutoSetup.providers.filter { (try? setup.executable($0)) != nil })
    }

    private enum Check { case linked(AccountProvider, [AccountAutoSetup.Reading]), unavailable(AccountProvider, String) }

    private func detect(_ providers: [AccountProvider]) {
        guard job == nil, !providers.isEmpty else { return }
        for provider in providers {
            status[provider] = "正在向客户端确认…"
            confirmed[provider] = nil
        }
        let backend = setup
        job = Task {
            await withTaskGroup(of: Check.self) { group in
                for provider in providers {
                    group.addTask(priority: .utility) {
                        do { return .linked(provider, try backend.observe(provider)) }
                        catch let issue as AccountAutoSetup.Issue { return .unavailable(provider, issue.localizedDescription) }
                        catch { return .unavailable(provider, "未能核对客户端状态，可在官方 CLI 中检查登录后重试。") }
                    }
                }
                for await result in group {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    switch result {
                    case .linked(let provider, let readings):
                        do {
                            confirmed[provider] = try book.linkNative(readings).first
                            if let single = readings.first, readings.count == 1 {
                                status[provider] = single.title + " · " + (single.snapshot.notes.first ?? "已接入")
                            } else { status[provider] = "已接入 " + String(readings.count) + " 个服务商连接。" }
                        } catch { status[provider] = "已确认登录，保存账号失败。" }
                    case .unavailable(let provider, let message): status[provider] = message
                    }
                }
            }
            if !Task.isCancelled { job = nil }
        }
    }

    private func login(_ provider: AccountProvider) {
        do {
            let command = try setup.loginCommand(provider)
            loginPending = provider
            status[provider] = "请在官方客户端完成登录，返回栖光后会重新检测。"
            Task {
                if !(await SessionTerminal.launch(command: command)) {
                    loginPending = nil
                    status[provider] = "终端未能打开，请检查系统自动化权限后重试。"
                }
            }
        } catch { status[provider] = error.localizedDescription }
    }
}
