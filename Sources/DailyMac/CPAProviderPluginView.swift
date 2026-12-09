import SwiftUI

struct CPAProviderPluginView: View {
    let service: CPAManagedService?
    @State private var expanded = false
    @State private var showStore = false
    @State private var installed: [CPAProviderPlugins.Installed]?
    @State private var entries: [CPAProviderPlugins.Entry] = []
    @State private var search = ""
    @State private var busy = false
    @State private var loadingStore = false
    @State private var message = ""
    @State private var storeIssue = ""
    @State private var selected: CPAProviderPlugins.Action?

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
                        Text(installed.map { "本机插件 · " + String($0.count) } ?? "本机插件").font(.headline)
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("刷新") { Task { await refresh() } }
                    }
                    if !message.isEmpty { Text(message).textSelection(.enabled) }
                    if let installed {
                        if installed.isEmpty { Text("尚未安装插件。").foregroundStyle(.secondary) }
                        ForEach(installed) { item in
                            HStack {
                                Text(item.title)
                                if let version = item.metadata?.version { Text(version).foregroundStyle(.secondary) }
                                Spacer()
                                Text(item.status).foregroundStyle(.secondary)
                                if item.managed {
                                    if item.present {
                                        Button(item.enabled ? "停用" : "启用") { selected = .setEnabled(item, !item.enabled) }
                                    }
                                    Button("移除", role: .destructive) { selected = .remove(item) }
                                }
                            }
                        }
                    }
                    store
                }
            }.font(.caption).padding(.top, 4).disabled(busy)
        } label: {
            Label("提供商插件", systemImage: "puzzlepiece.extension")
        }
        .onChange(of: expanded) { _, open in
            if open { Task { await refresh() } }
        }
        .alert((selected?.title ?? "") + "所选插件？", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { action in
            Button("取消", role: .cancel) {}
            if case .remove = action {
                Button("移除", role: .destructive) { Task { await refresh(action) } }
            } else {
                Button(action.title) { Task { await refresh(action) } }
            }
        } message: { action in
            switch action {
            case .remove: Text("CPA 将移除 \(action.name) 的插件文件和配置。")
            case .setEnabled(_, false): Text("CPA 将停用 \(action.name)，保留插件文件和设置。")
            case .install, .setEnabled(_, true): Text("\(action.name) 来自 CPA 官方商店，插件代码将在这台 Mac 的托管 CPA 进程内运行。")
            }
        }
    }

    private var store: some View {
        DisclosureGroup("官方商店 · 提供商", isExpanded: $showStore) {
            VStack(alignment: .leading, spacing: 6) {
                if loadingStore { ProgressView().controlSize(.small) }
                else if !storeIssue.isEmpty { Text(storeIssue).foregroundStyle(.secondary) }
                else if entries.isEmpty { Text("官方商店当前没有提供商插件。") }
                else {
                    TextField("搜索名称、标识或作者", text: $search)
                    let results = entries.filter { entry in
                        search.isEmpty || [entry.name, entry.id, entry.author ?? ""].contains { $0.localizedCaseInsensitiveContains(search) }
                    }
                    if results.isEmpty { Text("没有匹配的提供商。") }
                    else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(results) { entry in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(entry.name)
                                            Text([entry.author, entry.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if installed?.contains(where: { $0.id == entry.id }) == true {
                                            Text("已安装").foregroundStyle(.secondary)
                                        } else if entry.installable {
                                            Button("安装") { selected = .install(entry) }.disabled(installed == nil)
                                        } else { Text("条件不符").foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        }.frame(height: min(230, CGFloat(results.count * 44)))
                    }
                }
            }.padding(.top, 4)
        }.onChange(of: showStore) { _, open in
            if open { Task { await refreshStore() } }
        }
    }

    @MainActor private func refreshStore() async {
        guard let client, !loadingStore else { return }
        loadingStore = true
        defer { loadingStore = false }
        do { entries = try await client.catalog(); storeIssue = "" }
        catch { entries = []; storeIssue = error.localizedDescription }
    }

    @MainActor private func refresh(_ action: CPAProviderPlugins.Action? = nil) async {
        guard let client, !busy else { return }
        busy = true
        message = ""
        if let action {
            do {
                try await client.change(action)
                message = "已确认" + action.title + " " + action.name + "。"
            } catch { message = error.localizedDescription }
        }
        do { installed = try await client.installedList() }
        catch { installed = nil; message += " " + error.localizedDescription }
        busy = false
        if showStore { await refreshStore() }
    }
}
