import SwiftUI

@MainActor
struct AgentDiscoveryView: View {
    @ObservedObject var monitor: AgentDiscoveryMonitor = .shared
    @State private var showOtherClients = false

    private let primary: [AgentDiscoveryClient] = [.codex, .claude, .opencode, .antigravity, .harness]
    private var others: [AgentDiscoveryClient] { AgentDiscoveryClient.allCases.filter { !primary.contains($0) } }
    private var paused: Bool { monitor.preferences.hasConfigured && !monitor.preferences.enabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(paused ? "自动接入已暂停" : "开启后，栖光会配置所选客户端，自动跟踪登录账号和用量。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if monitor.preferences.hasConfigured {
                    Button(paused ? "恢复" : "暂停") { monitor.setEnabled(paused) }
                        .buttonStyle(.link).font(.callout)
                        .accessibilityLabel(paused ? "恢复自动接入" : "暂停自动接入")
                        .accessibilityIdentifier("discovery.toggle")
                }
            }
            clientList(primary)
            DisclosureGroup(isExpanded: $showOtherClients) {
                clientList(others).padding(.top, 6)
            } label: {
                HStack(spacing: 8) {
                    Text("其他客户端的安装跟踪").accessibilityIdentifier("discovery.more")
                    let newCount = others.filter { monitor.newClients.contains($0) }.count
                    if newCount > 0 { Text("新发现 \(newCount) 个").font(.caption).foregroundStyle(LumaTheme.warm) }
                }
            }.font(.callout)
            Divider()
            HStack {
                Text("提示新安装的 Agent").font(.callout)
                Spacer()
                Toggle("提示新安装的 Agent", isOn: Binding(
                    get: { monitor.preferences.hasConfigured && monitor.preferences.discoverNew },
                    set: { update(selected: monitor.preferences.selected, discoverNew: $0) }
                )).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(LumaTheme.mint)
                    .accessibilityLabel("提示新安装的 Agent")
                    .accessibilityIdentifier("discovery.discoverNew")
            }.padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("discovery.panel")
        .onAppear { monitor.refreshInstallationPreview() }
    }

    private func clientList(_ clients: [AgentDiscoveryClient]) -> some View {
        VStack(spacing: 0) {
            ForEach(clients) { client in
                if client != clients.first { Divider().padding(.leading, 44) }
                clientRow(client)
            }
        }.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private func clientRow(_ client: AgentDiscoveryClient) -> some View {
        let selected = monitor.preferences.selected.contains(client)
        let observation = monitor.observation(for: client)
        let login = selected && !paused && observation?.installed == true ? observation?.login : nil
        let connected = (login == .confirmed || login == .connectionsOnly)
            && (observation?.attachment == nil || observation?.attachment == .ready)
        let detail = monitor.connectionDetail(for: client)
        return HStack(spacing: 12) {
            Image(systemName: connected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(connected ? LumaTheme.mint : LumaTheme.secondary.opacity(0.65))
                .frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(client.title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(LumaTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("discovery.detail." + client.rawValue)
            }
            Spacer(minLength: 8)
            if monitor.newClients.contains(client) {
                Button("新发现") { monitor.dismiss(client) }.buttonStyle(.link).font(.caption)
                    .help("标为已读").accessibilityLabel("确认已发现 " + client.title)
                    .accessibilityIdentifier("discovery.ack." + client.rawValue)
            }
            if monitor.installed.contains(client) { AgentAccountActions(client: client, tracked: selected && !paused) }
            Toggle(client.title, isOn: Binding(get: { monitor.preferences.selected.contains(client) }, set: { enabled in
                var selection = monitor.preferences.selected
                if enabled { selection.insert(client) } else { selection.remove(client) }
                update(selected: selection, discoverNew: monitor.preferences.hasConfigured && monitor.preferences.discoverNew)
            }))
            .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(LumaTheme.mint)
            .accessibilityLabel(client.title).accessibilityHint(detail)
            .accessibilityIdentifier("discovery.choose." + client.rawValue)
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func update(selected: Set<AgentDiscoveryClient>, discoverNew: Bool) {
        monitor.configure(selected: selected, discoverNew: discoverNew)
    }

}

extension AgentDiscoveryMonitor {
    func connectionDetail(for client: AgentDiscoveryClient) -> String {
        if isDisconnecting(client) { return "正在断开" }
        guard preferences.selected.contains(client) else { return installed.contains(client) ? "已安装 · 未开启" : "未开启" }
        guard preferences.enabled else { return "已暂停" }
        guard hasInventory, let observation = observation(for: client) else { return "等待检测" }
        guard observation.installed else { return "等待安装" }
        if let attachment = observation.attachment, attachment != .ready { return attachment.label }
        if let detail = accountStatus[client], observation.login != nil {
            let prefix = client.title + " · "
            return detail.hasPrefix(prefix) ? String(detail.dropFirst(prefix.count)) : detail
        }
        return observation.login?.label ?? observation.attachment?.label ?? (client.canObserveLogin ? "等待客户端响应" : "已安装")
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
                Text("Agent 自动接入").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(detail).font(.caption)
                    .foregroundStyle(monitor.newClients.isEmpty ? LumaTheme.secondary : LumaTheme.warm)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(LumaTheme.secondary)
            }.padding(.horizontal, 9).padding(.vertical, 7).contentShape(Rectangle())
        }.buttonStyle(WorkspaceRowStyle())
            .accessibilityLabel("Agent 自动接入，" + detail)
            .accessibilityHint("打开客户端接入设置")
            .accessibilityIdentifier("menu.agentDiscovery")
    }

    private var detail: String {
        guard monitor.preferences.hasConfigured else { return "设置" }
        guard monitor.preferences.enabled else { return "已暂停" }
        if !monitor.newClients.isEmpty { return "新发现 \(monitor.newClients.count) 个" }
        if monitor.isChecking { return "正在检查" }
        if monitor.preferences.selected.isEmpty { return monitor.preferences.discoverNew ? "监测安装" : "未选择客户端" }
        return "跟踪 \(monitor.preferences.selected.count) 个"
    }
}
