import AppKit
import SwiftUI

extension DefaultClientSwitch.Client {
    var title: String { switch self { case .codex: return "Codex"; case .claude: return "Claude Code"; case .opencode: return "OpenCode" } }
    func accepts(_ profile: AccountProfile) -> Bool {
        switch self {
        case .codex: return profile.source == .codexLive
        case .claude: return profile.source == .claudeStatus
        case .opencode: return profile.provider == .opencode && profile.source != .nativeLogin
        }
    }
}

struct DefaultClientSwitchView: View {
    @ObservedObject var book: AccountBook
    private var profiles: [AccountProfile] { book.state.profiles }
    @State private var expanded = false
    @State private var client = DefaultClientSwitch.Client.codex
    @State private var shell = DefaultClientSwitch.ShellFile.zsh
    @State private var choice = DefaultClientSwitch.Choice()
    @State private var installed = false
    @State private var message = ""
    @State private var busy = false
    @State private var setupConfirmation = false
    @State private var prompt: BindingPrompt?
    @State private var native = [DefaultClientSwitch.NativeAccount]()
    @State private var nativeLoaded = false
    private let store = DefaultClientSwitch()
    private struct BindingPrompt: Identifiable {
        let id: UUID
        let name: String
        let client: DefaultClientSwitch.Client
        let expected: DefaultClientSwitch.Choice
        let identity: DefaultClientSwitch.Identity
        let recommended: Bool
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            Button {
                expanded.toggle()
                if expanded { reload() }
            } label: {
                HStack {
                    Image(systemName:"arrow.triangle.2.circlepath").foregroundStyle(LumaTheme.mint)
                    Text("默认客户端账号与配额建议").font(.headline)
                    Spacer()
                    Image(systemName:expanded ? "chevron.up" : "chevron.down")
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("accounts.defaultClients")
            if expanded {
                Picker("默认客户端",selection:$client) {
                    ForEach(DefaultClientSwitch.Client.allCases,id:\.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).disabled(busy).accessibilityIdentifier("defaultClients.client")
                if let source = adviceSource(for: client), profiles.filter({ $0.source == source }).count >= 2 {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        AccountAdviceView(advice: advice(for: source, at: context.date), current: choice.current) { profile in
                            verify(profile, recommended: true)
                        }
                    }.disabled(busy)
                }
                if client == .opencode {
                    nativePanel
                    Divider()
                    Text("OpenCode 1.x · 独立登录档案").font(.subheadline.bold())
                }
                HStack {
                    Text("终端接入").font(.subheadline.bold())
                    Picker("终端启动文件",selection:$shell) {
                        ForEach(DefaultClientSwitch.ShellFile.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize().disabled(busy)
                    Button(installed ? "移除接入" : "接入终端") { setupConfirmation = true }.disabled(busy)
                    Spacer()
                }
                Text(installed ? "首次接入后打开新终端。之后直接输入 \(client.rawValue)，每次启动都会读取最新选择。运行中的回复继续使用原账号。" :
                    "接入后，在使用所选启动文件的终端内直接运行 \(client.rawValue)。自定义 ZDOTDIR 或以符号链接管理启动文件时，可手动将下面这行加入自己的配置。")
                    .font(.caption).foregroundStyle(.secondary)
                if !installed { Text(store.pathLine(shell)).textSelection(.enabled).font(.caption.monospaced()) }
                Button("复制供 IDE 或自动化使用的启动路径") {
                    do {
                        let file = try store.automationExecutable(client)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(file.path, forType: .string)
                        message = "已复制 " + file.lastPathComponent + " 启动器路径。将它填入工具的可执行文件设置，下次启动即可读取所选档案。"
                    } catch { message = error.localizedDescription }
                }.buttonStyle(.link).disabled(busy).accessibilityIdentifier("defaultClients.copyLauncher")
                let matching = profiles.filter(client.accepts)
                if client != .opencode {
                    let original = profiles.filter { $0.provider.rawValue == client.rawValue && $0.source == .nativeLogin }
                    if !original.isEmpty {
                        Text("原客户端登记的登录").font(.subheadline.bold())
                        ForEach(original) { profile in
                            HStack {
                                Text(profile.name)
                                Spacer()
                                Button(choice.current == nil ? "核对当前身份" : "核对并切回") { selectOriginal(profile) }
                                    .disabled(busy)
                            }
                        }
                        Text("核对栖光所见的原客户端目录。若原客户端已登出或换了账号，请先在官方客户端重新登录。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if matching.isEmpty {
                    Text(client == .opencode ? "先添加一个 OpenCode 账户档案，再从这里登录。" : "还没有独立登录档案。如需保留多个登录，可在账户与配额中添加。")
                        .foregroundStyle(.secondary)
                }
                ForEach(matching) { profile in
                    HStack {
                        Image(systemName:choice.current == profile.id ? "checkmark.circle.fill" : "person.crop.circle")
                            .foregroundStyle(choice.current == profile.id ? LumaTheme.mint : .secondary)
                        Text(profile.name)
                        Spacer()
                        if client == .opencode { Button("登录此档案") { loginOpenCode(profile) }.buttonStyle(.link) }
                        Button(choice.current == profile.id ? "核实身份" : "设为默认") { verify(profile) }
                            .accessibilityIdentifier("defaultClients.choose." + profile.id.uuidString)
                    }.disabled(busy)
                }
                if let current = choice.current {
                    HStack {
                        Button("恢复原客户端默认") {
                            do { try store.select(client, id:nil, expected:choice); reload(); message = "新启动的命令已恢复原客户端配置。" }
                            catch { message = error.localizedDescription }
                        }
                        if let prior = matching.first(where:{ $0.id == choice.previous && $0.id != current }) {
                            Button("切回「" + prior.name + "」") { verify(prior) }
                        }
                    }.disabled(busy)
                }
                Text(client == .opencode ? "1.x 每个档案有独立的登录数据和会话库。服务商环境变量和项目模型仍可能决定实际推理账号。"
                    : "档案拥有独立设置、MCP、会话和历史。原配置仍在原处，恢复后可继续使用。直接打开桌面 App、指定可执行文件绝对路径或自定义 alias 的调用沿用其自身设置。")
                    .font(.caption).foregroundStyle(.secondary)
                if busy { ProgressView().controlSize(.small) }
                if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
            }
        }.padding(14).background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:14))
        .onChange(of:client) { _,_ in native = []; nativeLoaded = false; reload() }
        .onChange(of:shell) { _,_ in reload() }
        .alert(installed ? "移除终端接入？" : "将栖光加入普通终端命令？", isPresented:$setupConfirmation) {
            Button("取消", role:.cancel) {}
            Button(installed ? "移除" : "接入") {
                do { try store.setup(shell,enabled:!installed); reload(); message = "启动文件已更新。请重新打开终端。" }
                catch { message = error.localizedDescription }
            }
        } message: {
            Text("将编辑 " + (store.startupFile(shell).path as NSString).abbreviatingWithTildeInPath + " 中栖光的 PATH 配置段。你已有的 shell 设置会保留。")
        }
        .alert(item:$prompt) { entry in
            Alert(title:Text("确认「" + entry.name + "」的登录"),
                  message:Text(entry.identity.detail + "\n下次普通终端启动将使用此档案。"),
                  primaryButton:.default(Text("绑定并设为默认")) { apply(entry) }, secondaryButton:.cancel())
        }
    }
    private func reload() {
        do { choice = try store.choice(client); installed = try store.hasHook(shell); message = "" }
        catch { message = error.localizedDescription }
    }
    private func key(for id: UUID) -> String { "defaultClient.identity." + id.uuidString }
    private func adviceSource(for client: DefaultClientSwitch.Client) -> AccountSource? {
        switch client {
        case .codex: return .codexLive
        case .claude: return .claudeStatus
        case .opencode: return nil
        }
    }
    private func advice(for source: AccountSource, at date: Date) -> AccountAdvice {
        AccountAdvice(profiles: profiles, source: source,
                      unavailable: book.refreshing.union(book.errors.keys), now: date)
    }
    private func verify(_ profile: AccountProfile, recommended: Bool = false) {
        let target = client, before = choice, store = self.store
        busy = true; message = ""
        Task {
            do {
                let identity = try await Task.detached(priority:.userInitiated) { try store.identity(target,id:profile.id) }.value
                busy = false
                let entry = BindingPrompt(id:profile.id, name:profile.name, client:target, expected:before, identity:identity, recommended:recommended)
                if let bound = UserDefaults.standard.string(forKey:key(for:profile.id)) {
                    guard bound == (identity.binding ?? "opencode-v1-profile") else {
                        message = "此档案的官方登录身份已变化。请核对当前登录，或为新身份新建档案。"; return
                    }
                    apply(entry)
                } else { prompt = entry }
            } catch { busy = false; message = error.localizedDescription }
        }
    }
    private func apply(_ entry: BindingPrompt) {
        guard let profile = profiles.first(where: { $0.id == entry.id && entry.client.accepts($0) }) else {
            message = "该档案已经移除，请刷新列表。"; return
        }
        if entry.client != .opencode, let recorded = profile.snapshot?.accountFingerprint,
           recorded != QuotaProfile.subscriptionFingerprint(entry.identity.binding, for: entry.client) {
            message = "当前登录与此档案的上次配额身份不同。请核对登录，或为新账号另建档案。"; return
        }
        if entry.recommended {
            guard let source = adviceSource(for: entry.client), profile.snapshot?.accountFingerprint != nil,
                  case .preferred(entry.id) = advice(for: source, at: Date()).outcome else {
                message = "配额记录或建议已变化，请查看最新比较。"; return
            }
        }
        let target = store
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try target.select(entry.client, id: entry.id, expected: entry.expected) {
                        if entry.client == .codex, profile.snapshot?.quotaScopeFingerprint != nil {
                            let current = try QuotaProfile.codex(cli: target.executable(.codex), folder: target.ensureProfile(entry.id))
                            try QuotaProfile.verifyContinuity(current, previous: profile.snapshot)
                            if entry.recommended, current.quotaRestricted == true { throw AccountFailure.limited }
                            return
                        }
                        guard try target.identity(entry.client, id: entry.id).binding == entry.identity.binding
                        else { throw AccountFailure.wrongIdentity }
                    }
                }.value
                UserDefaults.standard.set(entry.identity.binding ?? "opencode-v1-profile",forKey:key(for:entry.id))
                reload()
                message = entry.identity.detail + " · " + (installed ? "已核对默认档案。" : "已核对档案。请接入终端，或手动将栖光目录加入 PATH。")
            } catch { reload(); message = error.localizedDescription }
        }
    }
    private func selectOriginal(_ profile: AccountProfile) {
        let previous = choice
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try AccountAutoSetup().selectOriginal(profile, expected: previous)
                }.value
                reload()
                message = "已核实「" + profile.name + "」为原客户端的当前登录。普通终端沿用原客户端环境。"
            } catch { reload(); message = error.localizedDescription }
        }
    }
    private func loginOpenCode(_ profile: AccountProfile) {
        do {
            let folder = try store.ensureProfile(profile.id), cli = try store.executable(.opencode)
            let args = ["/usr/bin/env"] + DefaultClientSwitch.removed(.opencode).flatMap { ["-u",$0] } +
                        ["XDG_DATA_HOME=" + folder.path,cli.path,"auth","login"]
            Task { if !(await SessionTerminal.launch(command:args.map(DefaultClientSwitch.quote).joined(separator:" "))) { message = DefaultClientFailure.terminal.localizedDescription } }
        } catch { message = error.localizedDescription }
    }

    @ViewBuilder private var nativePanel: some View {
        HStack {
            Text("OpenCode · 原生账号").font(.subheadline.bold())
            Spacer()
            Button("读取已登录账号") {
                busy = true; message = ""
                Task {
                    defer { busy = false }
                    do {
                        let s = store
                        native = try await Task.detached { try s.nativeAccounts() }.value
                        nativeLoaded = true
                    } catch { message = "该版本未返回原生账号列表，1.x 请使用下方独立档案。"; native = []; nativeLoaded = false }
                }
            }.disabled(busy)
        }
        if nativeLoaded && native.isEmpty { Text("原生客户端尚未登记账号。").font(.caption) }
        ForEach(native) { row in
            HStack {
                Label(row.label + " · " + row.provider,systemImage:row.active ? "checkmark.circle.fill" : "person.crop.circle")
                Spacer()
                if !row.active { Button("切换") { switchNative(row) }.disabled(busy || choice.current != nil) }
            }
        }
        Text(choice.current == nil ? "支持 auth switch 的版本可直接切换服务商的已登录账户，栖光会复查官方活动账号。" : "恢复原客户端默认后，可切换 OpenCode 自身账户库中的身份。")
            .font(.caption).foregroundStyle(.secondary)
    }
    private func switchNative(_ row: DefaultClientSwitch.NativeAccount) {
        guard let old = native.first(where:{ $0.provider == row.provider && $0.active }) else { return }
        busy = true; message = ""
        let s = store
        Task {
            defer { busy = false }
            do {
                native = try await Task.detached { try s.switchNative(row,expecting:old.key) }.value
                message = "OpenCode 当前活动身份为「" + row.label + "」。可点击旧账号切回。"
            } catch { message = error.localizedDescription }
        }
    }
}
