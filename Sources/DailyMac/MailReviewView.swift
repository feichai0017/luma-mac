import SwiftUI
import AppKit

struct MailReviewView: View {
    @State private var busy = false
    @State private var connected = false
    @State private var accounts: [MailAccount] = []
    @State private var account: MailAccount?
    @State private var folders: [MailFolder] = []
    @State private var folder: MailFolder?
    @State private var trash: MailFolder?
    @State private var messages: [MailReviewMessage] = []
    @State private var selected = Set<Int>()
    @State private var feedback: String?
    @State private var confirmation: MailConfirmation?

    private var chosen: [MailReviewMessage] { messages.filter { selected.contains($0.id) } }
    private var groups: [(key: String, value: [MailReviewMessage])] {
        Dictionary(grouping: messages, by: { $0.sender.isEmpty ? "未知发件人" : $0.sender })
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("邮件清理", systemImage: "envelope").font(.headline)
            Text("审阅 Apple 邮件里的订阅邮件。扫描仅使用所选邮箱的发件人、标题和订阅标头。")
                .font(.subheadline).foregroundStyle(LumaTheme.secondary)
            if !connected {
                Button("连接 Apple 邮件") { connect() }.buttonStyle(LumaButton(primary: true))
            } else {
                HStack {
                    Picker("账户", selection: Binding(get: { account }, set: { chooseAccount($0) })) {
                        Text("选择账户").tag(nil as MailAccount?)
                        ForEach(accounts) { Text($0.name).tag(Optional($0)) }
                    }
                    Button("刷新账户") { connect() }
                }
                if !folders.isEmpty {
                    Picker("扫描邮箱", selection: Binding(get: { folder }, set: { folder = $0; clearResults() })) {
                        Text("选择邮箱").tag(nil as MailFolder?)
                        ForEach(folders) { Text($0.title).tag(Optional($0)) }
                    }
                    Button("扫描订阅邮件") { scan() }.buttonStyle(LumaButton(primary: true)).disabled(folder == nil)
                    Text("按 Mail 索引检查前 80 封，只列最近 30 天带 List-Unsubscribe 标头的邮件。")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                ForEach(groups, id: \.key) { group in
                    DisclosureGroup("\(group.key)（\(group.value.count)）") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(group.value) { message in
                                HStack {
                                    Toggle(message.subject.isEmpty ? "无主题" : message.subject, isOn: Binding(
                                        get: { selected.contains(message.id) },
                                        set: { on in if on { selected.insert(message.id) } else { selected.remove(message.id) } }
                                    )).toggleStyle(.checkbox).disabled(message.mailID.isEmpty).lineLimit(2)
                                    Spacer()
                                    if let url = message.webLink {
                                        Button("退订网页") { confirmation = .web(url) }
                                    }
                                }
                            }
                        }.padding(.vertical, 5)
                    }
                }
                if !messages.isEmpty {
                    Picker("目标废纸篓", selection: $trash) {
                        Text("选择同一账户的废纸篓").tag(nil as MailFolder?)
                        ForEach(folders.filter { $0.isTrash && $0 != folder }) { Text($0.title).tag(Optional($0)) }
                    }
                    if folders.allSatisfy({ !$0.isTrash || $0 == folder }) {
                        Text("当前账户可读取的邮箱中未识别到废纸篓，可在 Apple 邮件中手动整理。").font(.caption)
                    }
                    Button("将所选 \(selected.count) 封移至废纸篓") {
                        if let account, let folder, let trash { confirmation = .move(account, folder, trash, chosen) }
                    }.disabled(selected.isEmpty || trash == nil)
                }
            }
            if busy { ProgressView().controlSize(.small) }
            if let feedback { Text(feedback).font(.caption).foregroundStyle(LumaTheme.secondary).textSelection(.enabled) }
        }
        .disabled(busy)
        .alert(item: $confirmation) { target in
            switch target {
            case .web(let url):
                return Alert(title: Text("打开退订网页？"),
                             message: Text("该邮件标头提供的地址位于 \(url.host ?? "")。浏览器将连接此网站，网站可能记录访问或处理退订。"),
                             primaryButton: .default(Text("在浏览器打开")) {
                                 if !NSWorkspace.shared.open(url) { feedback = "无法打开默认浏览器。" }
                             }, secondaryButton: .cancel(Text("取消")))
            case .move(let account, let source, let target, let rows):
                return Alert(title: Text("移动 \(rows.count) 封邮件？"),
                             message: Text("账户：\(account.name)\n从：\(source.title)\n到：\(target.title)\n邮件服务可能同步此移动，废纸篓保留时间由账户设置决定。"),
                             primaryButton: .destructive(Text("移至所选废纸篓")) { move(account, source, target, rows) },
                             secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func clearResults() {
        selected.removeAll(); messages = []; trash = nil; feedback = nil
    }

    private func connect() {
        busy = true
        account = nil; folder = nil; folders = []; accounts = []
        connected = false
        clearResults()
        Task { @MainActor in
            defer { busy = false }
            do {
                accounts = try await MailReviewBridge.accounts()
                connected = true
                if accounts.isEmpty { feedback = "Apple 邮件未返回已配置的账户。" }
            } catch { feedback = error.localizedDescription }
        }
    }

    private func chooseAccount(_ next: MailAccount?) {
        account = next; folder = nil; folders = []; clearResults()
        guard let next else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                folders = try await MailReviewBridge.folders(account: next)
                if folders.isEmpty { feedback = "此账户未返回可访问的邮箱。" }
            } catch { feedback = error.localizedDescription }
        }
    }

    private func scan() {
        guard let account, let folder else { return }
        clearResults(); busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await MailReviewBridge.scan(account: account, folder: folder)
                messages = result.messages ?? []
                feedback = "检查 \(result.inspected ?? 0) 封，发现 \(messages.count) 封订阅邮件。" +
                    ((result.unreadable ?? 0) > 0 ? "其中 \(result.unreadable ?? 0) 封未能读取。" : "")
            } catch { feedback = error.localizedDescription }
        }
    }

    private func move(_ account: MailAccount, _ source: MailFolder, _ target: MailFolder, _ rows: [MailReviewMessage]) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await MailReviewBridge.move(account: account, source: source, trash: target, selected: rows)
                let moved = Set(result.moved ?? [])
                messages.removeAll { moved.contains($0.id) }
                selected.subtract(moved)
                feedback = "已移动 \(moved.count) 封，未移动 \(result.failed?.count ?? 0) 封。"
            } catch { feedback = error.localizedDescription }
        }
    }
}

private enum MailConfirmation: Identifiable {
    case web(URL)
    case move(MailAccount, MailFolder, MailFolder, [MailReviewMessage])
    var id: String { switch self { case .web: return "web"; case .move: return "move" } }
}
