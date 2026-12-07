import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class SessionRoute: ObservableObject {
    static let shared = SessionRoute()
    @Published var target: SessionTarget?
}

struct SessionRecentMenu: View {
    let openLibrary: () -> Void
    @State private var expanded = false
    @State private var rows: [SessionTarget]?
    @State private var partial = false

    var body: some View {
        DisclosureGroup("最近会话", isExpanded: $expanded) {
            if expanded {
                if let rows {
                    if rows.isEmpty { Text("未找到可读会话").font(.caption).foregroundStyle(.secondary) }
                    ForEach(rows) { row in
                        Button {
                            SessionRoute.shared.target = row
                            openLibrary()
                        } label: {
                            HStack {
                                Text(row.source).font(.caption.weight(.semibold))
                                Text(row.title).lineLimit(1).truncationMode(.middle); Spacer()
                                Image(systemName: "arrow.up.forward").accessibilityHidden(true)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help("在主窗口预览会话")
                    }
                    if partial { Text("部分目录未读完").font(.caption2).foregroundStyle(.secondary) }
                } else { ProgressView().controlSize(.small) }
            }
        }
        .font(.caption)
        .task(id: expanded, priority: .utility) {
            guard expanded else { return }
            rows = nil
            let worker = Task.detached(priority: .utility) { SessionTarget.recent() }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { rows = result.rows; partial = result.partial }
        }
    }
}

@MainActor final class SessionPins: ObservableObject {
    static let shared = SessionPins()
    @Published private(set) var ids: Set<String>
    private let defaults: UserDefaults
    private let key = "luma.sessionPins.v1"
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ids = Set(defaults.stringArray(forKey: key) ?? [])
    }
    func toggle(_ keyToPin: String) {
        if !ids.insert(keyToPin).inserted { ids.remove(keyToPin) }
        defaults.set(ids.sorted(), forKey: key)
    }
}

struct SessionPinButton: View {
    let id: String
    @ObservedObject private var pins = SessionPins.shared
    var body: some View {
        let pinned = pins.ids.contains(id)
        Button { pins.toggle(id) } label: { Image(systemName: pinned ? "pin.fill" : "pin") }
            .buttonStyle(.borderless).help(pinned ? "取消置顶" : "置顶会话")
            .accessibilityLabel(pinned ? "取消置顶会话" : "置顶会话")
    }
}

private enum SessionTerminalChoice: String, CaseIterable {
    case terminal = "Terminal", ghostty = "Ghostty", iTerm = "iTerm2"
    var bundleID: String {
        switch self { case .terminal: return "com.apple.Terminal"; case .ghostty: return "com.mitchellh.ghostty"; case .iTerm: return "com.googlecode.iterm2" }
    }
    @MainActor func launch(_ target: SessionTarget, directory: URL?) async -> Bool {
        let command: String
        switch target {
        case .local(let row): command = (directory.map { "cd -- " + SessionTerminal.shellQuoted($0.path) + " && " } ?? "") + row.command
        case .openCode(let row): guard OpenCodeSessions.validID(row.id) else { return false }; command = row.command
        }
        if self == .terminal { return await SessionTerminal.launch(command: command) }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        if self == .ghostty {
            // Run a login shell to obtain the user's CLI PATH. The command is assembled from a validated ID and quoted cwd.
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = ["-e", "/bin/zsh", "-lc", command]
            return (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil
        }
        return await Task.detached(priority: .userInitiated) {
            let script = """
            on run argv
                tell application id "com.googlecode.iterm2"
                    activate
                    set win to (create window with default profile)
                    tell current session of win to write text (item 1 of argv)
                end tell
            end run
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script, "--", command]
            proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
            do { try proc.run(); proc.waitUntilExit(); return proc.terminationStatus == 0 } catch { return false }
        }.value
    }
}

struct SessionActionsView: View {
    let target: SessionTarget
    let directory: URL?
    let ready: Bool
    @AppStorage("luma.sessionResumeTerminal.v1") private var preferred = SessionTerminalChoice.terminal.rawValue
    @State private var choices: [SessionTerminalChoice] = [.terminal]
    @State private var phase = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var check: Task<Void, Never>?
    @State private var export: Task<Void, Never>?
    @State private var status = ""
    private var choice: SessionTerminalChoice {
        choices.first { $0.rawValue == preferred } ?? .terminal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if export != nil { Button("取消导出") { export?.cancel() } }
                else { Button("导出 Markdown…") { selectFile() }.disabled(!ready) }
                Spacer()
                Picker("终端", selection: Binding(get: { choice }, set: { preferred = $0.rawValue })) {
                    ForEach(choices, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize().controlSize(.small)
                Button(busy ? "正在核对…" : "在终端恢复") {
                    busy = true
                    check = Task {
                        let selected = target
                        let state = await Task.detached(priority: .utility) { (try? selected.activity()) ?? "未知" }.value
                        guard !Task.isCancelled else { return }
                        phase = state
                        if SessionTarget.shouldConfirm(state) { busy = false; confirm = true }
                        else { launch() }
                    }
                }.buttonStyle(LumaButton(primary: true)).disabled(busy || !ready)
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
        .onAppear { choices = SessionTerminalChoice.allCases.filter { $0 == .terminal || NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil } }
        .onDisappear { check?.cancel(); export?.cancel() }
        .alert("在另一个终端恢复此会话？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("在终端恢复") { launch() }
        } message: {
            Text("刚刚核对的会话状态为「" + phase + "」。同时继续同一会话可能留下交错的记录。")
        }
    }

    private func launch() {
        busy = true
        Task {
            let ok = await choice.launch(target, directory: directory)
            status = ok ? "恢复命令已交给终端。" : "无法启动所选终端，可以从列表复制恢复命令。"
            busy = false
        }
    }

    private func selectFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = target.filename
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let selected = target
            status = "正在逐页导出对话正文…"
            export = Task {
                let worker = Task.detached(priority: .utility) { try SessionMarkdown.save(selected, to: url) }
                do {
                    let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    status = "已导出 \(result.messages) 条消息" + (result.limited || result.omitted > 0 ? "，文末已标注读取范围。" : "。")
                } catch is CancellationError { status = "导出已取消。" } catch { status = "导出失败：" + error.localizedDescription }
                export = nil
            }
        }
    }
}
