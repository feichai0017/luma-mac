import SwiftUI

@MainActor
struct AgentDiscoveryView: View {
    @ObservedObject var monitor: AgentDiscoveryMonitor = .shared
    @State private var editing = false
    @State private var draft = Set<AgentDiscoveryClient>()
    @State private var discoverNew = true
    @State private var showMore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var choosing: Bool { editing || !monitor.preferences.hasConfigured }
    private var clients: [AgentDiscoveryClient] { AgentDiscoveryClient.allCases }
    private var installOnly: [AgentDiscoveryClient] { clients.filter { $0.accountProvider == nil } }
    private var visibleInstallChoices: [AgentDiscoveryClient] {
        guard !showMore else { return installOnly }
        return installOnly.filter { monitor.installed.contains($0) || draft.contains($0) || installOnly.prefix(4).contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if choosing {
                choiceHeader
                setting("跟踪账号切换", detail: "登录身份变化时，栖光会自动更新「账户与配额」。")
                choices(clients.filter { $0.accountProvider != nil })
                setting("跟踪客户端安装", detail: "也可以提前选择尚未安装的 Agent。")
                choices(visibleInstallChoices)
                if showMore || visibleInstallChoices.count < installOnly.count {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showMore.toggle() }
                    } label: {
                        Label(showMore ? "收起其他客户端" : "查看其他 \(installOnly.count - visibleInstallChoices.count) 个客户端",
                              systemImage: showMore ? "chevron.up" : "chevron.down")
                    }.buttonStyle(.link).font(.caption).accessibilityIdentifier("discovery.more")
                }
                Divider()
                Toggle(isOn: $discoverNew) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("提示新安装的 Agent")
                        Text("已关注的 Agent 或其他受支持的客户端安装后，菜单栏会显示「新发现」。")
                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                }.toggleStyle(.switch).tint(LumaTheme.mint).accessibilityIdentifier("discovery.discoverNew")
            } else {
                summaryHeader
                let pending = clients.filter { monitor.newClients.contains($0) }
                if !pending.isEmpty {
                    Text("新发现").font(.subheadline.weight(.semibold))
                    ForEach(pending) { client in
                        HStack(spacing: 8) {
                            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(LumaTheme.warm)
                            Text(client.title)
                            Spacer()
                            if monitor.preferences.selected.contains(client) {
                                Label("已跟踪", systemImage: "checkmark.circle")
                                    .font(.caption).foregroundStyle(LumaTheme.mint)
                                Button("知道了") { monitor.dismiss(client) }
                                    .accessibilityLabel("确认 " + client.title + " 已安装")
                                    .accessibilityIdentifier("discovery.ack." + client.rawValue)
                            } else {
                                Button("忽略") { monitor.dismiss(client) }
                                    .accessibilityLabel("忽略本次发现的 " + client.title)
                                Button(monitor.preferences.enabled ? "加入跟踪" : "加入并恢复跟踪") {
                                    monitor.configure(selected: monitor.preferences.selected.union([client]),
                                                      discoverNew: monitor.preferences.discoverNew)
                                }
                                .accessibilityLabel("将 " + client.title + " 加入跟踪")
                                .accessibilityIdentifier("discovery.add." + client.rawValue)
                            }
                        }.padding(.horizontal, 11).padding(.vertical, 6)
                    }
                }
                if !monitor.preferences.selected.isEmpty {
                    Text("已关注的 Agent").font(.subheadline.weight(.semibold))
                    VStack(spacing: 1) {
                        ForEach(clients.filter { monitor.preferences.selected.contains($0) }) { client in
                            HStack(spacing: 11) {
                                Image(systemName: client.accountProvider == nil ? "terminal" : "person.crop.circle")
                                    .frame(width: 18).foregroundStyle(LumaTheme.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(client.title).font(.body.weight(.medium))
                                    if let account = monitor.accountStatus[client], monitor.installed.contains(client) {
                                        Text(account).font(.caption).foregroundStyle(LumaTheme.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                                Spacer()
                                installLabel(client)
                            }.padding(.horizontal, 12).padding(.vertical, 8)
                        }
                    }.background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
                }
                if monitor.preferences.discoverNew && pending.isEmpty {
                    Label("新安装的受支持客户端会出现在这里和菜单栏中。", systemImage: "menubar.rectangle")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("discovery.panel")
        .onAppear {
            syncDraft()
            monitor.refreshInstallationPreview()
        }
    }

    private var choiceHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { choiceTitle; Spacer(); choiceActions }
            VStack(alignment: .leading, spacing: 9) { choiceTitle; choiceActions }
        }
    }

    private var choiceTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("选择要跟踪的 Agent").font(.title3.weight(.semibold))
            Text("栖光在菜单栏运行时，会持续检测所选客户端。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
        }
    }

    private var choiceActions: some View {
        HStack(spacing: 8) {
            if monitor.preferences.hasConfigured {
                Button("取消") { editing = false; syncDraft() }.buttonStyle(LumaButton())
            }
            Button(saveTitle) {
                monitor.configure(selected: draft, discoverNew: discoverNew)
                editing = false
            }
            .buttonStyle(LumaButton(primary: true)).disabled(draft.isEmpty && !discoverNew)
            .accessibilityIdentifier("discovery.save")
        }
    }

    private var saveTitle: String {
        if monitor.preferences.hasConfigured { return monitor.preferences.enabled ? "保存更改" : "保存并恢复" }
        return draft.isEmpty && discoverNew ? "仅开启新安装提示" : "开启后台发现"
    }

    private func setting(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(LumaTheme.secondary)
        }
    }

    private func choices(_ items: [AgentDiscoveryClient]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 7)], spacing: 7) {
            ForEach(items) { client in
                let selected = draft.contains(client)
                Toggle(isOn: Binding(get: { draft.contains(client) }, set: { on in
                    if on { draft.insert(client) } else { draft.remove(client) }
                })) {
                    HStack(spacing: 5) {
                        Text(client.title).font(.callout.weight(.medium))
                        Spacer(minLength: 0)
                        if monitor.hasInventory && monitor.installed.contains(client) {
                            Text("已安装").font(.caption2).foregroundStyle(LumaTheme.mint)
                                .fixedSize().accessibilityHidden(true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.checkbox).tint(LumaTheme.mint)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(selected ? LumaTheme.mint.opacity(0.12) : Color.white.opacity(0.044),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? LumaTheme.mint.opacity(0.35) : .clear))
                .accessibilityLabel(client.title)
                .accessibilityHint(monitor.hasInventory && monitor.installed.contains(client) ? "已安装" : "")
                .accessibilityIdentifier("discovery.choose." + client.rawValue)
            }
        }
    }

    private var summaryHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { status; Spacer(); manage }
            VStack(alignment: .leading, spacing: 8) { status; manage }
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            Image(systemName: monitor.preferences.enabled ? "antenna.radiowaves.left.and.right" : "pause.circle")
                .font(.title2).foregroundStyle(monitor.preferences.enabled ? LumaTheme.mint : LumaTheme.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(monitor.preferences.enabled ? "后台发现已开启" : "后台发现已暂停").font(.title3.weight(.semibold))
                if monitor.isChecking {
                    Text("正在检查客户端…").font(.caption).foregroundStyle(LumaTheme.secondary)
                } else if let date = monitor.lastChecked {
                    Text("最近检查 " + lumaTime(date)).font(.caption).foregroundStyle(LumaTheme.secondary)
                } else {
                    Text(monitor.preferences.enabled ? "正在等待首次检查" : "恢复后会重新检查")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
            }
        }.accessibilityIdentifier("discovery.status")
    }

    private var manage: some View {
        HStack(spacing: 8) {
            Button(monitor.preferences.enabled ? "暂停" : "恢复") {
                monitor.setEnabled(!monitor.preferences.enabled)
            }.buttonStyle(LumaButton()).accessibilityIdentifier("discovery.toggle")
            Button("管理选择") {
                syncDraft()
                editing = true
                monitor.refreshInstallationPreview()
            }.buttonStyle(LumaButton()).accessibilityIdentifier("discovery.edit")
        }
    }

    private func installLabel(_ client: AgentDiscoveryClient) -> some View {
        let installed = monitor.installed.contains(client)
        return Text(monitor.hasInventory ? (installed ? "已安装" : "待安装") : "待检查")
            .font(.caption).foregroundStyle(installed ? LumaTheme.mint : LumaTheme.secondary)
    }

    private func syncDraft() {
        draft = monitor.preferences.selected
        discoverNew = monitor.preferences.hasConfigured ? monitor.preferences.discoverNew : true
        showMore = false
    }
}

@MainActor
struct AgentDiscoveryMenuButton: View {
    @ObservedObject var monitor: AgentDiscoveryMonitor = .shared
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(monitor.preferences.enabled ? LumaTheme.mint : LumaTheme.secondary)
                Text("Agent 后台发现").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(detail).font(.caption)
                    .foregroundStyle(monitor.newClients.isEmpty ? LumaTheme.secondary : LumaTheme.warm)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(LumaTheme.secondary)
            }.padding(.horizontal, 9).padding(.vertical, 7).contentShape(Rectangle())
        }.buttonStyle(WorkspaceRowStyle())
            .accessibilityLabel("Agent 后台发现，" + detail)
            .accessibilityHint("打开后台发现设置")
            .accessibilityIdentifier("menu.agentDiscovery")
    }

    private var detail: String {
        guard monitor.preferences.hasConfigured else { return "设置" }
        guard monitor.preferences.enabled else { return "已暂停" }
        if !monitor.newClients.isEmpty { return "新发现 \(monitor.newClients.count) 个" }
        if monitor.isChecking { return "正在检查" }
        return monitor.preferences.selected.isEmpty ? "监测安装" : "跟踪 \(monitor.preferences.selected.count) 个"
    }
}
