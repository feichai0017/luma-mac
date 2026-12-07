import AppKit
import SwiftUI

struct ClaudeDesktopRestoreView: View {
    private let store = ClaudeDesktopRestore()
    private let identifier = "com.anthropic.claudefordesktop"
    @State private var expanded = false
    @State private var phase: ClaudeDesktopRestore.Phase?
    @State private var created: Date?
    @State private var review: ClaudeDesktopRestore.Review?
    @State private var profiles: [ClaudeDesktopRestore.Profile] = []
    @State private var selected = ""
    @State private var busy = false
    @State private var message = ""
    @State private var action: Action?
    init(initiallyExpanded: Bool = false) {
        _expanded = State(initialValue: initiallyExpanded)
    }

    private enum Action: String, Identifiable {
        case capture = "创建导入前恢复点", register = "登记更改", restore = "还原原配置", discard = "放弃恢复点", activate = "启用所选配置"
        var id: String { rawValue }
        var explanation: String {
            switch self {
            case .capture: return "栖光会在当前用户的私人目录备份 Desktop 的两份模式设置、第三方配置索引和本机 profile。备份可能包含凭据，请在完成更改后及时登记。"
            case .register: return "将下列文件登记为本次变更，之后可逐字节还原。"
            case .restore: return "将登记的文件恢复原样，移除本次新建的配置文件。栖光会先检查外部编辑。"
            case .discard: return "删除私人恢复点。当前 Desktop 配置将继续生效。"
            case .activate: return "将所选配置设为 Desktop 下次启动使用的第三方配置，同时保存原始设置。"
            }
        }
    }

    var body: some View {
        DisclosureGroup("本机配置与精确回滚", isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    if let phase {
                        Label(phase == .captured ? "等待登记 Desktop 更改" : phase == .active ? "恢复点已就绪" : "发现中断的配置事务",
                              systemImage: "clock.arrow.circlepath").font(.headline)
                        if let created { Text(created.formatted(date: .abbreviated, time: .shortened)).font(.caption) }
                        if phase == .captured {
                            Text("现在可以打开 Claude Desktop 导入或编辑配置。完成后退出 Desktop，再查看本次文件变更。").font(.callout)
                            Button("查看文件变更") {
                                run(work: { try store.review() }) { changes in
                                    review = changes; message = changes.hashes.isEmpty ? "尚未发现配置变化。" : ""
                                }
                            }
                            if let review, !review.hashes.isEmpty {
                                ForEach(review.paths, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
                                Button("登记这 \(review.paths.count) 个文件…") { action = .register }
                            }
                        } else {
                            Button("还原原配置…", systemImage: "arrow.uturn.backward") { action = .restore }
                        }
                        Button("放弃此恢复点…", role: .destructive) { action = .discard }.buttonStyle(.link)
                    } else {
                        Text("更改前先退出 Claude Desktop。可为官方导入创建恢复点，也可启用 Desktop 已保存的配置并随时回滚。").font(.callout)
                        HStack {
                            Button("创建导入前恢复点…") { action = .capture }
                            Button("读取已保存配置") {
                                run(requireQuit: false, work: { try store.profiles() }) { list in
                                    profiles = list
                                    selected = profiles.first?.id ?? ""
                                    message = profiles.isEmpty ? "尚无本地第三方配置。" : ""
                                }
                            }
                        }
                        if !profiles.isEmpty {
                            HStack {
                                Picker("配置", selection: $selected) {
                                    ForEach(profiles) { Text($0.title).tag($0.id) }
                                }.frame(maxWidth: 300)
                                Button("启用并备份…") { action = .activate }
                            }
                        }
                    }
                    if busy { ProgressView().controlSize(.small) }
                    if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
                }
                .disabled(busy)
                .onAppear { run(requireQuit: false, work: {}, update: {}) }
            }
        }
        .accessibilityIdentifier("desktop.restore.panel")
        .alert(item: $action) { item in
            Alert(title: Text(item.rawValue + "？"),
                  message: Text(item.explanation + (item == .register ? "\n" + (review?.paths.joined(separator: "\n") ?? "") : "")),
                  primaryButton: item == .discard ? .destructive(Text(item.rawValue)) { perform(item) } : .default(Text(item.rawValue)) { perform(item) },
                  secondaryButton: .cancel(Text("取消")))
        }
    }
    private func run<T>(requireQuit: Bool = true, work: @escaping () throws -> T, update: @escaping (T) -> Void) {
        guard !busy else { return }
        if requireQuit && !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty {
            message = "Claude Desktop 仍在运行。请保存工作，用 ⌘Q 完全退出后重试。"; return
        }
        busy = true
        Task { @MainActor in
            do { update(try await Task.detached(priority: .userInitiated) { try work() }.value) }
            catch { message = error.localizedDescription }
            do {
                let snapshot = try await Task.detached(priority: .utility) { () -> (ClaudeDesktopRestore.Phase?, Date?) in
                    let r = try store.receipt()
                    return (r?.phase, r?.created)
                }.value
                phase = snapshot.0; created = snapshot.1
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
    private func perform(_ item: Action) {
        switch item {
        case .capture:
            run(work: { try store.capture() }) { message = "恢复点已保存。" }
        case .register:
            guard let approved = review else { return }
            run(work: { try store.register(approved) }) { review = nil; message = "已登记。需要时退出 Desktop 并点击还原。" }
        case .restore:
            run(work: { try store.restore() }) { merged in
                review = nil; profiles = []
                message = merged == 0 ? "原配置已逐字节核验。可重新打开 Claude Desktop。" : "已恢复切换前的配置选择，并保留 \(merged) 个文件中后来更改的其他设置。"
            }
        case .discard:
            run(requireQuit: false, work: { try store.discard() }) { review = nil; profiles = []; message = "恢复点已删除。" }
        case .activate:
            let domain = identifier as CFString
            let managed = ["inferenceProvider", "inferenceGatewayBaseUrl", "disableDeploymentModeChooser", "bootstrapUrl"].contains {
                CFPreferencesAppValueIsForced($0 as CFString, domain)
            }
            guard !managed else { message = "此 Desktop 配置由组织管理，请联系管理员。"; return }
            let id = selected
            run(work: { try store.activate(id: id) }) { message = "已保存恢复点并切换本机配置。重新打开 Claude Desktop 生效。" }
        }
    }
}
