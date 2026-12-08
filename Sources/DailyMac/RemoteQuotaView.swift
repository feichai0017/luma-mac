import SwiftUI

struct RemoteQuotaView: View {
    @AppStorage(RemoteQuota.preference) private var share = false
    @AppStorage("accountBook.remoteQuotaHost") private var savedHost = ""
    @State private var host = ""
    @State private var expanded = false
    @State private var result: RemoteQuota.Report?
    @State private var message = ""
    @State private var runner: ToolProcess?
    @State private var deadline: Task<Void, Never>?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("允许通过 SSH 登录此账户后读取匿名额度", isOn: $share)
                    .accessibilityIdentifier("quota.remote.share")
                Text("在另一台 Mac 开启远程登录，以同一系统账户建立受信任的 SSH 连接，并在栖光里允许额度共享。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                HStack {
                    TextField("SSH 主机别名或 user@host", text: $host)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("quota.remote.host")
                    Button(runner == nil ? "读取远端额度" : "取消") {
                        if runner != nil { clear() } else { refresh() }
                    }.disabled(runner == nil && RemoteQuota.sshArguments(host: host) == nil)
                        .accessibilityIdentifier("quota.remote.read")
                }
                if runner != nil { ProgressView().controlSize(.small) }
                if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
                if let result, result.sharing {
                    if result.accounts.isEmpty { Text("对方已开启共享，目前没有账号记录。").font(.callout) }
                    ForEach(Array(result.accounts.enumerated()), id: \.offset) { index, account in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(account.provider.title) · 档案 \(index + 1)").font(.headline)
                                Spacer()
                                if let date = account.observedAt {
                                    Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if account.metrics.isEmpty { Text("尚无可共享的计量").font(.caption) }
                            ForEach(Array(account.metrics.enumerated()), id: \.offset) { _, metric in
                                HStack {
                                    Text(metricLabel(metric))
                                    Spacer()
                                    Text(NSDecimalNumber(decimal: metric.value).stringValue + " " + metric.unit).monospacedDigit()
                                }.font(.callout)
                                if let reset = metric.resetsAt {
                                    Text("重置 " + reset.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }.padding(.vertical, 4)
                    }
                    if result.partial { Text("部分计量未包含在这次共享中。").font(.caption).foregroundStyle(.secondary) }
                }
            }.padding(.top, 8)
        } label: { Label("另一台 Mac 的额度", systemImage: "macbook.and.macmini").font(.headline) }
        .onAppear { host = savedHost }
        .onChange(of: host) { _, _ in clear() }
        .onChange(of: expanded) { _, open in if !open { clear() } }
        .onDisappear { clear() }
    }

    private func metricLabel(_ metric: RemoteQuota.Metric) -> String {
        let label: String
        switch metric.kind {
        case .balance: label = "余额"
        case .purchased: label = "已购"
        case .spent: label = "已用"
        case .limit: label = "限额"
        case .granted: label = "已获额度"
        case .paid: label = "付费额度"
        case .percentage: label = metric.use == .used ? "已用比例" : metric.use == .remaining ? "剩余比例" : "额度比例"
        }
        return metric.windowMinutes.map { "\(label) · \($0) 分钟窗口" } ?? label
    }

    private func clear() {
        deadline?.cancel()
        deadline = nil
        runner?.cancel()
        runner = nil
        result = nil
        message = ""
    }

    private func refresh() {
        guard let args = RemoteQuota.sshArguments(host: host) else { return }
        clear()
        let target = host
        let task = ToolProcess()
        runner = task
        do {
            try task.run(executable: URL(fileURLWithPath: "/usr/bin/ssh"), arguments: args,
                         prefixLimit: RemoteQuota.limit, discardErrors: true,
                         environment: ProcessInfo.processInfo.environment.filter { $0.key == "SSH_AUTH_SOCK" }) { response in
                guard runner === task else { return }
                deadline?.cancel()
                deadline = nil
                runner = nil
                guard response.code == 0, !response.truncated,
                      let report = try? RemoteQuota.decode(Data(response.output.utf8)) else {
                    message = "读取失败。请核对 SSH 主机信任、免交互登录和对方的栖光 Cask 版本。"
                    return
                }
                result = report
                savedHost = target
                if !report.sharing { message = "远端尚未开启额度共享。在对方的账号页打开「另一台 Mac 的额度」。" }
            }
            deadline = Task { @MainActor in
                try? await Task.sleep(for: .seconds(18))
                guard !Task.isCancelled, runner === task else { return }
                clear()
                message = "读取超时，请检查远端连接。"
            }
        } catch { clear(); message = "无法启动系统 SSH 客户端。" }
    }
}
