import AppKit
import SwiftUI

struct CloudStorageView: View {
    @State private var providers: [CareCloudRoot] = []
    @State private var loaded = false
    @State private var listing: CareCloudListing?
    @State private var selected = Set<URL>()
    @State private var scanning = false
    @State private var evicting = false
    @State private var showConfirmation = false
    @State private var message: String?
    @State private var limit = 30
    @State private var request = UUID()
    @State private var task: Task<Void,Never>?

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    Text("云存储").font(.title3.bold())
                    Text("查看同步目录的本机占用，管理 iCloud Drive 的下载副本。").font(.callout).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                if scanning || evicting { ProgressView().controlSize(.small) }
            }
            if providers.isEmpty && loaded {
                Text("本机没有识别到 iCloud Drive 或已注册的 CloudStorage 文件夹。").font(.callout).foregroundStyle(LumaTheme.secondary)
            }
            ForEach(providers) { provider in
                HStack(spacing:12) {
                    Image(systemName:provider.iCloud ? "icloud" : "externaldrive.connected.to.line.below").foregroundStyle(LumaTheme.lavender)
                    VStack(alignment:.leading,spacing:3) {
                        Text(provider.name).font(.callout.bold())
                        Text(provider.url.path).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                    Spacer()
                    Button("选择子目录"){ choose(provider) }.buttonStyle(.link)
                    Button("查看文件"){ scan(provider,provider.url) }.buttonStyle(LumaButton())
                }.cloudTile().disabled(scanning || evicting)
            }
            if let message { Text(message).font(.callout).foregroundStyle(LumaTheme.mint).textSelection(.enabled) }
            if let listing {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(listing.directory.lastPathComponent).font(.headline)
                        Text(String(listing.items.count) + " 个文件 · 本机分配 " + lumaBytes(listing.items.reduce(0){ $0 + $1.allocated }))
                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                    Spacer()
                    if listing.provider.iCloud {
                        Button("移除本地下载（" + String(selected.count) + "）"){showConfirmation = true}
                            .buttonStyle(LumaButton(primary:true)).disabled(selected.isEmpty || scanning || evicting)
                    }
                }
                if listing.limited || listing.skipped > 0 {
                    Text("部分统计 · " + (listing.limited ? "达到单次目录条目上限。 " : "") + String(listing.skipped) + " 项未完整读取。")
                        .font(.caption).foregroundStyle(LumaTheme.warm)
                }
                if !listing.provider.iCloud { Text("第三方同步服务的上传状态以服务商为准。可在 Finder 中管理本机副本。").font(.caption).foregroundStyle(LumaTheme.secondary) }
                if listing.items.isEmpty { Text("当前范围内没有可列出的普通文件。").font(.callout).foregroundStyle(LumaTheme.secondary) }
                LazyVStack(spacing:7) {
                    ForEach(listing.items.prefix(limit)) { item in row(item,provider:listing.provider) }
                }
                if listing.items.count > limit { Button("显示更多文件"){limit += 30}.buttonStyle(LumaButton()) }
            }
        }
        .task {
            providers = await Task.detached(priority:.utility){ CareCloudFiles.roots() }.value
            loaded = true
        }
        .onDisappear { task?.cancel() }
        .sheet(isPresented:$showConfirmation) {
            VStack(alignment:.leading,spacing:12) {
                Text("移除 " + String(selected.count) + " 个本地下载？").font(.title3.bold())
                Text("将再次检查上传和冲突状态。文件保留在 iCloud Drive，日后打开时需要重新下载。").font(.callout).foregroundStyle(LumaTheme.secondary)
                ScrollView {
                    VStack(alignment:.leading,spacing:5) {
                        ForEach(selected.sorted{$0.path < $1.path},id:\.self) { Text($0.path).font(.caption).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    }
                }.frame(maxHeight:150)
                HStack {
                    Spacer()
                    Button("取消"){showConfirmation=false}.buttonStyle(LumaButton()).keyboardShortcut(.cancelAction)
                    Button("移除本地下载"){showConfirmation=false; evict()}.buttonStyle(LumaButton(primary:true))
                }
            }.padding(24).frame(width:490).preferredColorScheme(.dark)
        }
    }

    private func row(_ item: CareCloudItem,provider:CareCloudRoot) -> some View {
        HStack(spacing:10) {
            if provider.iCloud {
                Toggle(item.file.url.lastPathComponent,isOn:Binding(get:{selected.contains(item.id)},set:{ on in
                    if on { selected.insert(item.id) } else { selected.remove(item.id) }
                })).toggleStyle(.checkbox).labelsHidden()
                    .disabled(!item.status.permitsEviction || !item.file.stamp.isOnline || scanning || evicting)
                    .accessibilityLabel("选择 " + item.id.path)
            }
            VStack(alignment:.leading,spacing:3) {
                Text(item.id.lastPathComponent).font(.callout.bold()).lineLimit(1).truncationMode(.middle)
                Text(item.id.deletingLastPathComponent().path).font(.caption2).foregroundStyle(LumaTheme.secondary).lineLimit(1).truncationMode(.middle)
                Text(provider.iCloud ? item.status.label : (item.file.stamp.isOnline ? "本机可读 · 上传未知" : "云端占位 · 上传未知"))
                    .font(.caption).foregroundStyle(item.status.permitsEviction ? LumaTheme.mint : LumaTheme.secondary)
            }
            Spacer()
            VStack(alignment:.trailing,spacing:3) {
                Text("本机 " + lumaBytes(item.allocated)).font(.caption.bold())
                Text("文件 " + lumaBytes(item.file.stamp.size)).font(.caption2).foregroundStyle(LumaTheme.secondary)
            }
            Button {NSWorkspace.shared.activateFileViewerSelecting([item.id])} label:{Image(systemName:"arrow.up.right.square")}.buttonStyle(.plain).help("在 Finder 中查看")
        }.cloudTile()
    }

    private func choose(_ provider: CareCloudRoot) {
        let panel = NSOpenPanel()
        panel.directoryURL = provider.url; panel.canChooseDirectories = true
        panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "查看文件"
        if panel.runModal() == .OK,let chosen = panel.url { scan(provider,chosen) }
    }

    private func scan(_ provider:CareCloudRoot,_ folder:URL,keepMessage:Bool = false) {
        task?.cancel()
        let id = UUID()
        request = id
        scanning = true; selected.removeAll(); listing = nil; limit = 30
        if !keepMessage { message = nil }
        task = Task {
            let job = Task.detached(priority:.utility) { try CareCloudFiles.list(provider:provider,directory:folder) }
            do {
                let result = try await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
                if !Task.isCancelled && request == id { listing = result }
            } catch {
                if !Task.isCancelled && request == id { message = error.localizedDescription }
            }
            if request == id { scanning = false }
        }
    }

    private func evict() {
        guard let listing, !evicting, !selected.isEmpty else { return }
        let approved = selected
        evicting = true
        Task {
            let outcome = await Task.detached(priority:.utility) { CareCloudFiles.evict(listing:listing,selected:approved) }.value
            evicting = false
            message = "已向 iCloud 提交 " + String(outcome.moved) + " 个移除本地下载请求。"
            if let first = outcome.errors.first { message = (message ?? "") + " " + String(outcome.errors.count) + " 项未执行。 " + first }
            scan(listing.provider,listing.directory,keepMessage:true)
        }
    }
}

private extension View {
    func cloudTile() -> some View {
        self.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:12,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(LumaTheme.line,lineWidth:0.8))
    }
}
