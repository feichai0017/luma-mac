import SwiftUI

struct CPAProviderPluginView: View {
    let service: CPAManagedService?
    @State private var expanded = false
    @State private var snapshot: CPAProviderPlugins.Snapshot?
    @State private var busy = false
    @State private var message = ""
    @State private var selected: CPAProviderPlugins.Entry?
    @State private var removal = false

    private var client: CPAProviderPlugins? {
        guard let service else { return nil }
        return .local(port: service.api.port, key: service.managementKey, root: service.storeRoot) {
            service.process.isRunning && service.ownsListener
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if service == nil {
                    Text("启动栖光托管的 CPA 后，可查看已安装插件和官方商店。")
                } else {
                    HStack {
                        Button("刷新插件清单") { Task { await refresh() } }
                            .disabled(busy)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let snapshot {
                        Text("本机插件 · \(snapshot.installed.count)").font(.headline)
                        if snapshot.installed.isEmpty { Text("尚未安装插件。") }
                        ForEach(snapshot.installed) { installed in
                            HStack {
                                Text(installed.metadata?.name ?? installed.id)
                                if let version = installed.metadata?.version { Text(version).foregroundStyle(.secondary) }
                                Spacer()
                                Text(installed.effective_enabled ? "已生效" : "未生效").foregroundStyle(.secondary)
                                if let entry = snapshot.entries.first(where: { $0.id == installed.id && $0.removable }) {
                                    Button("移除", role: .destructive) { removal = true; selected = entry }
                                }
                            }
                        }
                        Text("官方商店 · 提供商").font(.headline)
                        if let issue = snapshot.storeIssue { Text(issue).foregroundStyle(.secondary) }
                        else if snapshot.entries.isEmpty { Text("官方商店当前没有提供商插件。") }
                        else {
                            ForEach(snapshot.entries) { entry in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(entry.name)
                                        Text([entry.author, entry.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if entry.installed { Text("已安装").foregroundStyle(.secondary) }
                                    else if entry.installable { Button("安装") { removal = false; selected = entry } }
                                    else { Text("条件不符").foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                    if !message.isEmpty { Text(message).textSelection(.enabled) }
                }
            }.font(.caption).padding(.top, 4).disabled(busy)
        } label: {
            Label("提供商插件", systemImage: "puzzlepiece.extension")
        }
        .onChange(of: expanded) { _, open in
            if open, snapshot == nil { Task { await refresh() } }
        }
        .alert(removal ? "移除所选插件？" : "安装所选提供商插件？", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { item in
            Button("取消", role: .cancel) {}
            Button(removal ? "移除" : "安装", role: removal ? .destructive : nil) {
                let action: CPAProviderPlugins.Action = removal ? .remove : .install
                Task { await change(action, item: item) }
            }
        } message: { item in
            Text(removal ? "CPA 将移除 \(item.name) 的插件文件和配置。" :
                    "\(item.name) 来自 CPA 官方商店，插件代码将在这台 Mac 的托管 CPA 进程内运行。")
        }
    }

    @MainActor private func refresh() async {
        guard let client, !busy else { return }
        busy = true
        defer { busy = false }
        do { snapshot = try await client.snapshot(); message = "" }
        catch { snapshot = nil; message = error.localizedDescription }
    }

    @MainActor private func change(_ action: CPAProviderPlugins.Action, item: CPAProviderPlugins.Entry) async {
        guard let client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.change(action, selected: item)
            message = action == .install ? "已核实 \(item.name) 的安装记录。" : "已确认移除 \(item.name)。"
        } catch { message = error.localizedDescription }
        do { snapshot = try await client.snapshot() }
        catch { snapshot = nil; message += " " + error.localizedDescription }
    }
}
