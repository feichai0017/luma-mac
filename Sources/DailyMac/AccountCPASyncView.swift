import SwiftUI
import UniformTypeIdentifiers

/// Keep the grant independent of the account's read-only quota credential.
struct AccountCPASyncView: View {
    let profile: AccountProfile
    @ObservedObject private var manager = CPAInstallModel.shared
    @State private var preview: CPAImport.Row?
    @State private var busy = false
    @State private var message = ""
    @State private var removing = false

    var body: some View {
        DisclosureGroup("同步到托管 CPA") {
            VStack(alignment: .leading, spacing: 8) {
                Text("首次选择本账号的 CPA 标准导出，确认后保存到这台 Mac 的钥匙串。同步会将授权副本交给本机账号池使用。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(profile.cpaGrantDigest == nil ? "关联授权文件…" : "更换授权…", action: choose)
                    if profile.cpaGrantDigest != nil {
                        Button("同步到账号池", action: sync).disabled(manager.service == nil)
                            .accessibilityIdentifier("accounts.cpa.sync")
                        Button("移除关联…") { removing = true }
                    }
                    if busy { ProgressView().controlSize(.small) }
                }.disabled(busy)
                if manager.service == nil { Text("请先在本机网关启动托管 CPA，再同步。").font(.caption).foregroundStyle(.secondary) }
                if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
            }.padding(.top, 6)
        }
        .alert(item: $preview) { row in
            Alert(title: Text("保存「\(profile.name)」的 CPA 授权？"),
                  message: Text(profile.provider.title + " · " + (row.record?.email ?? "") + "\n请确认这是本档案的账号。保存后可一键同步。"),
                  primaryButton: .default(Text("保存到钥匙串")) { save(row) }, secondaryButton: .cancel(Text("取消")))
        }
        .alert("从钥匙串移除本档案的 CPA 授权？", isPresented: $removing) {
            Button("移除", role: .destructive) {
                do {
                    try AccountBook.shared.setCPAGrant(profile.id, value: nil, digest: nil)
                    message = "已移除授权关联。"
                } catch { message = "无法移除，请检查钥匙串权限。" }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("已同步的副本由 CPA 独立管理。") }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        message = ""
        do {
            let record = try CPAImport.read(file)
            try record.checkProfile(profile)
            preview = .init(file: file, record: record.preview, status: .ready)
        } catch { message = (error as? CPAImport.Failure)?.message ?? "无法打开所选授权。" }
    }

    private func save(_ row: CPAImport.Row) {
        do {
            let value = try CPAImport.read(row.file)
            guard value.digest == row.record?.digest else { throw CPAImport.Failure("文件已变化，请重新选择。") }
            try value.checkProfile(profile)
            try AccountBook.shared.setCPAGrant(profile.id, value: String(decoding: value.payload, as: UTF8.self), digest: value.digest)
            message = "已关联，可同步到运行中的托管 CPA。"
        } catch { message = (error as? CPAImport.Failure)?.message ?? "无法保存授权，请检查钥匙串权限。" }
    }

    private func sync() {
        guard !busy, let service = manager.service, let digest = profile.cpaGrantDigest else { return }
        busy = true
        message = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let existing = try await CPAImport.index(service)
                guard let latest = AccountBook.shared.state.profiles.first(where: { $0.id == profile.id }),
                      latest.cpaGrantDigest == digest, manager.service?.process === service.process else {
                    throw CPAImport.Failure("档案或服务已变化，请重新核对。")
                }
                let data = Data(try AccountBook.shared.cpaGrant(profile.id).utf8)
                try CPAImport.parse(data).checkProfile(latest)
                let folder = service.config.deletingLastPathComponent().appendingPathComponent("accounts", isDirectory: true)
                let result = try await Task.detached(priority: .userInitiated) {
                    guard service.process.isRunning && service.ownsListener else { throw CPAImport.Failure("请重新启动托管 CPA。") }
                    return try CPAImport.installGrant(data, digest: digest, into: folder, existing: existing)
                }.value
                message = result.label
            } catch { message = (error as? CPAImport.Failure)?.message ?? "未能同步，请检查钥匙串与托管实例。" }
        }
    }
}
