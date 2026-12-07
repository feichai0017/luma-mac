import SwiftUI

struct RemoteDriveView: View {
    @StateObject private var drive = RemoteDrive()
    @State private var page = 0
    @State private var shownGroups = 20
    private let pageSize = 40
    private var pageEntries: [RemoteEntry] {
        Array(drive.entries.dropFirst(page * pageSize).prefix(pageSize))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("远端云盘", systemImage: "cloud").font(.title3.weight(.semibold))
            Text("通过本机 rclone 浏览已配置的 Google Drive、OneDrive 和 Dropbox。目录和大小按需读取。")
                .font(.subheadline).foregroundStyle(LumaTheme.secondary)
            if drive.installation.executable == nil || drive.installation.config == nil {
                VStack(alignment: .leading, spacing: 9) {
                    Text(drive.installation.executable == nil ? "未检测到本地 rclone" : "未发现现有的 rclone 配置")
                        .font(.headline)
                    HStack {
                        Link("rclone 配置说明", destination: URL(string: "https://rclone.org/docs/")!)
                        Button("重新检测") { drive.refreshTools() }.buttonStyle(LumaButton())
                    }
                }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 12))
            } else {
                HStack(spacing: 12) {
                    Button(drive.accounts.isEmpty ? "读取已有账号" : "刷新账号") { page = 0; drive.connect() }
                        .buttonStyle(LumaButton(primary: drive.accounts.isEmpty)).disabled(drive.busy)
                    if !drive.accounts.isEmpty {
                        Menu("选择账号") {
                            ForEach(drive.accounts) { account in
                                Button(account.name + " · " + (account.provider ?? "")) { page = 0; drive.open(account) }
                            }
                        }.fixedSize().disabled(drive.busy)
                    }
                    if drive.busy {
                        ProgressView().controlSize(.small)
                        Button("取消") { drive.cancel() }.buttonStyle(LumaButton())
                    }
                }
            }
            if let account = drive.account {
                Text(account.name + ":/" + drive.components.joined(separator: "/"))
                    .font(.subheadline.monospaced()).textSelection(.enabled)
                HStack {
                    Button("上一级") { page = 0; drive.up() }.disabled(drive.components.isEmpty)
                    Button(drive.largeOnly ? "显示全部" : "仅看本层 ≥100 MiB 的文件") {
                        page = 0; drive.filterLarge(!drive.largeOnly)
                    }
                    Spacer()
                    Text("\(drive.entries.count) 项").font(.caption).foregroundStyle(LumaTheme.secondary)
                }.disabled(drive.busy)
                HStack {
                    Button { shownGroups = 20; drive.scanDuplicates() } label: {
                        Label("查找此目录中的重复文件", systemImage: "square.on.square")
                    }.buttonStyle(LumaButton()).disabled(drive.busy)
                    if let site = ["drive": "https://drive.google.com/drive/my-drive", "dropbox": "https://www.dropbox.com/home",
                                   "onedrive": "https://www.microsoft365.com/launch/onedrive"][account.type], let url = URL(string: site) {
                        Link("打开云盘网页版", destination: url)
                    }
                }
                if let report = drive.duplicateReport {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("找到 \(report.groups.count) 组重复文件").font(.headline)
                        Text("检查 \(report.inspected) 项，\(report.comparable) 项有唯一对象 ID 和可比的强哈希。最多检查下方 8 层目录。")
                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                        if report.partial {
                            Text("已达到单次 5,000 项或 1 MiB 的读取上限，可以进入子目录继续检查。")
                                .font(.caption).foregroundStyle(LumaTheme.warm)
                        }
                        ForEach(report.groups.prefix(shownGroups)) { group in
                            DisclosureGroup {
                                ForEach(group.members) { member in
                                    HStack {
                                        Text(account.name + ":" + (drive.components + [member.path]).joined(separator: "/"))
                                            .font(.caption.monospaced()).textSelection(.enabled)
                                        Spacer()
                                        if let url = RemoteDuplicateReport.googleFileURL(member, account: account) {
                                            Link("定位文件", destination: url)
                                        }
                                        Button("复制位置") {
                                            let location = account.name + ":" + (drive.components + [member.path]).joined(separator: "/")
                                            let pasteboard = NSPasteboard.general
                                            pasteboard.clearContents()
                                            pasteboard.setString(location, forType: .string)
                                        }
                                    }
                                }
                            } label: {
                                Text("\(group.members.count) 份 · 每份 \(lumaBytes(group.size)) · \(group.algorithm)").font(.callout)
                            }
                        }
                        if report.groups.count > shownGroups { Button("显示更多组") { shownGroups += 20 } }
                    }
                    .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 12))
                }
                if drive.partial {
                    Text("只展示本层已读取的样本，单次最多 2,000 项或 1 MiB 目录数据。")
                        .font(.caption).foregroundStyle(LumaTheme.warm)
                }
                LazyVStack(spacing: 6) {
                    ForEach(Array(pageEntries.enumerated()), id: \.offset) { _, entry in
                        HStack(spacing: 10) {
                            Image(systemName: entry.folder ? "folder" : "doc").foregroundStyle(LumaTheme.lavender)
                            Text(entry.name).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer()
                            if entry.folder {
                                let canOpen = entry.validComponent && drive.uniqueDirectory(entry)
                                Button(canOpen ? "打开" : "路径有歧义") { page = 0; drive.enter(entry) }
                                    .disabled(!canOpen || drive.busy)
                            } else {
                                Text(entry.size >= 0 ? lumaBytes(entry.size) : "大小未知")
                                    .font(.caption.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
                            }
                        }.padding(9).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if drive.entries.count > pageSize {
                    HStack {
                        Button("上一页") { page -= 1 }.disabled(page == 0)
                        Text("第 \(page + 1) 页").font(.caption)
                        Button("下一页") { page += 1 }.disabled((page + 1) * pageSize >= drive.entries.count)
                    }
                }
            }
            if let message = drive.message { Text(message).font(.callout).foregroundStyle(LumaTheme.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { drive.cancel() }
    }
}
