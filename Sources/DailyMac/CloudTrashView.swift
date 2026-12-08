import SwiftUI

struct CloudTrashView: View {
    @ObservedObject private var store = CloudTrashStore.shared
    @State private var provider: CloudTrashProvider = .google
    @State private var token = ""
    @State private var remember = false
    #if !LUMA_STORE
    @State private var useBrowser = true
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var oauth: CloudTrashOAuthFlow?
    #endif
    @State private var selected = Set<String>()
    @State private var plan: Plan?
    @State private var probe = UUID()
    @State private var probeOwner: CloudTrashIdentity?
    @State private var confirmProbe = false
    @State private var historyLimit = 12
    private struct Plan: Identifiable {
        let id = UUID()
        let entries: [CloudTrashEntry]
        let receipt: CloudTrashReceipt?
        let recover: Bool
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            if let owner = store.owner { connected(owner) } else { connect }
            if store.busy { ProgressView().controlSize(.small) }
            if !store.feedback.isEmpty { Text(store.feedback).font(.callout).foregroundStyle(LumaTheme.warm).textSelection(.enabled) }
        }
        .onChange(of:store.entries) { _,_ in selected.removeAll() }
        .onDisappear {
            token = ""
            #if !LUMA_STORE
            oauth?.cancel(); clientSecret = ""
            #endif
        }
        .sheet(item:$plan) { p in
            VStack(alignment:.leading,spacing:13) {
                Text(p.recover ? "恢复云端文件" : "移入云端回收站").font(.title2.bold())
                Text((store.owner?.provider.rawValue ?? "") + " · " + (store.owner?.title ?? "")).font(.headline)
                Text(p.recover ? "恢复到原位置。同名对象会保留，存在冲突时操作停止。" : "此次操作会同步到同一云盘的其他设备。文件保留期限由云盘服务商决定。")
                let rows = p.receipt.map { [$0.item] } ?? p.entries
                ScrollView { VStack(alignment:.leading,spacing:6) { ForEach(rows) { row in
                    Text(row.path.isEmpty ? row.name : row.path).lineLimit(2)
                    Text(row.id + (row.bytes.map { " · " + lumaBytes($0) } ?? "")).font(.caption.monospaced()).foregroundStyle(.secondary)
                } }.frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:210)
                HStack {
                    Spacer(); Button("取消") { plan = nil }.keyboardShortcut(.cancelAction)
                    Button(p.recover ? "确认恢复" : "确认移入回收站") {
                        plan = nil; selected.removeAll()
                        store.run {
                            if let row = p.receipt { try await store.recover(row) }
                            else if p.recover, let item = p.entries.first { try await store.recoverListed(item) }
                            else { try await store.move(p.entries) }
                        }
                    }.buttonStyle(LumaButton(primary:true))
                }
            }.padding(22).frame(width:480)
        }
    }

    private var connect: some View {
        VStack(alignment:.leading,spacing:11) {
            Label("云端回收与恢复",systemImage:"trash").font(.title3.bold())
            Picker("云盘",selection:$provider) { ForEach(CloudTrashProvider.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).disabled(store.busy)
            Text(provider.scopes).font(.caption).foregroundStyle(LumaTheme.secondary)
            #if !LUMA_STORE
            Picker("授权方式",selection:$useBrowser) { Text("浏览器登录").tag(true); Text("已有令牌").tag(false) }.pickerStyle(.segmented).disabled(store.busy)
            if useBrowser {
                let settings = CloudTrashOAuthSettings(provider:provider,clientID:clientID,clientSecret:clientSecret)
                HStack { TextField("已注册桌面应用的 Client ID / App key",text:$clientID).textFieldStyle(.roundedBorder); Link("注册客户端",destination:settings.registration) }
                if provider == .google { SecureField("桌面客户端密钥（如有）",text:$clientSecret).textFieldStyle(.roundedBorder) }
                Text("注册回调地址 " + CloudTrashOAuthSettings.redirect).font(.caption.monospaced()).textSelection(.enabled)
                HStack {
                    Toggle("在钥匙串保存此授权",isOn:$remember).toggleStyle(.checkbox)
                    Spacer()
                    if let flow = oauth { Button("取消登录") { flow.cancel() } }
                    Button("在浏览器中登录") {
                        let save = remember
                        store.run {
                            let flow = try CloudTrashOAuthFlow(settings:settings)
                            oauth = flow
                            defer { oauth = nil; clientSecret = "" }
                            let credential = try await flow.authorize()
                            try await store.connect(settings.provider,token:credential.token,remember:save,credential:credential)
                        }
                    }.buttonStyle(LumaButton(primary:true)).disabled(store.busy || clientID.isEmpty)
                }
            } else { tokenEntry }
            #else
            tokenEntry
            #endif
            if !store.saved.isEmpty {
                ForEach(store.saved,id:\.stableID) { identity in
                    HStack {
                        Text(identity.provider.rawValue + " · " + identity.title).font(.callout); Spacer()
                        Button("使用已存授权") { store.run { try await store.reconnect(identity) } }
                        Button("忘记授权") { store.run { try store.forget(identity) } }
                    }.disabled(store.busy)
                }
            }
        }.onChange(of:provider) { _,_ in
            token = ""
            #if !LUMA_STORE
            clientID = ""; clientSecret = ""
            #endif
        }
    }
    private var tokenEntry: some View {
        VStack(alignment:.leading,spacing:10) {
            SecureField("输入此云盘的 OAuth 访问令牌",text:$token).textFieldStyle(.roundedBorder)
            HStack {
                Toggle("存入这台 Mac 的钥匙串",isOn:$remember).toggleStyle(.checkbox)
                Spacer()
                Button("连接云盘") {
                    let key = token, source = provider, save = remember
                    token = ""; store.run { try await store.connect(source,token:key,remember:save) }
                }.buttonStyle(LumaButton(primary:true)).disabled(store.busy || token.isEmpty)
            }
        }
    }

    private func connected(_ owner: CloudTrashIdentity) -> some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Label(owner.title,systemImage:"person.crop.circle").font(.headline)
                Text(owner.provider.rawValue).foregroundStyle(.secondary); Spacer()
                Link("官网回收站",destination:owner.trashURL)
                if owner.supportsRestore {
                    Button("验证恢复能力…") {
                        probe = UUID(); probeOwner = owner; confirmProbe = true
                    }.disabled(store.busy)
                    .alert("验证此账号的云盘回收与恢复？", isPresented: $confirmProbe) {
                        Button("取消", role: .cancel) {}
                        Button("创建测试文件并验证") {
                            let id = probe
                            guard let expected = probeOwner else { return }
                            store.run(errorContext: "请核对此测试文件：" + CloudTrashClient.probeName(id) + "。") {
                                try await store.verifyRecovery(probe: id, expected: expected)
                            }
                        }
                    } message: {
                        Text(owner.title + " 的云盘根目录将新建一个空文件，回收后恢复，并保留在原位。\n" + CloudTrashClient.probeName(probe))
                    }
                }
                Button("断开") { selected.removeAll(); store.disconnect() }.disabled(store.busy)
            }
            HStack {
                Button("云盘文件") { store.run { try await store.browse(trash:false) } }
                if owner.provider == .google { Button("回收站文件") { store.run { try await store.browse(trash:true) } } }
                Button("刷新") { store.run { try await store.browse() } }
                Spacer()
                if !store.folders.isEmpty { Button("上一级") { store.run { try await store.browse(up:true) } } }
            }.disabled(store.busy)
            Text(store.browsingTrash ? "云盘回收站" : "/" + store.folders.map(\.name).joined(separator:"/")).font(.caption.monospaced()).textSelection(.enabled)
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(store.entries) { entry in
                    HStack {
                        if !entry.folder && !entry.trashed && entry.mayTrash {
                            Toggle("",isOn:Binding(get:{selected.contains(entry.id)},set:{ on in
                                if on { selected.insert(entry.id) } else { selected.remove(entry.id) }
                            })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel("选择 "+entry.name)
                        }
                        Image(systemName:entry.folder ? "folder" : "doc")
                        Text(entry.name).lineLimit(1).truncationMode(.middle); Spacer()
                        if let size = entry.bytes { Text(lumaBytes(size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        if entry.folder && !store.browsingTrash {
                            Button("打开") { store.run { try await store.browse(into:entry) } }
                        } else if entry.trashed && entry.mayTrash {
                            Button("恢复…") { plan = .init(entries:[entry],receipt:nil,recover:true) }
                        }
                    }.padding(.vertical,5)
                    Divider()
                }
            }.disabled(store.busy)
            if store.entries.isEmpty { Text("当前位置没有可显示的文件。").foregroundStyle(.secondary) }
            if store.hasMore { Button("加载下一页") { store.run { try await store.browse(more:true) } }.disabled(store.busy) }
            if !selected.isEmpty {
                Button("核对回收 \(selected.count) 项") {
                    plan = .init(entries:store.entries.filter {selected.contains($0.id)},receipt:nil,recover:false)
                }.buttonStyle(LumaButton(primary:true)).disabled(store.busy || selected.count > 100)
                if selected.count > 100 { Text("每批最多 100 项。").font(.caption) }
            }
            if !store.accountRecords.isEmpty {
                Divider(); Text("此云盘的操作记录").font(.headline)
                ForEach(store.accountRecords.prefix(historyLimit)) { row in
                    VStack(alignment:.leading,spacing:4) {
                        HStack {
                            Text(row.item.name).lineLimit(1); Spacer()
                            Text(phase(row)).font(.caption).foregroundStyle(.secondary)
                            if [.restorePending,.trashPending,.trashed].contains(row.phase) {
                                Button("核对状态") { store.run { try await store.reconcile(row) } }
                            }
                            if [.trashed,.restorePending].contains(row.phase) && owner.supportsRestore {
                                Button("恢复…") { plan = .init(entries:[],receipt:row,recover:true) }
                            }
                        }
                        if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(LumaTheme.warm) }
                        if row.phase == .restorePending && row.owner.provider == .dropbox {
                            Text("恢复暂存位置 " + row.stagingPath).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }.disabled(store.busy)
                    Divider()
                }
                if store.accountRecords.count > historyLimit { Button("更多记录") { historyLimit += 16 } }
            }
            if !owner.supportsRestore { Text("此 OneDrive 工作或学校账户可在上方官网回收站恢复。").font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func phase(_ row:CloudTrashReceipt) -> String {
        switch row.phase {
        case .trashPending: return "回收结果待核对"
        case .trashed: return "已回收"
        case .restorePending: return "恢复结果待核对"
        case .restored: return "已恢复"
        case .unchanged: return "文件仍在云盘"
        }
    }
}
