import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ClaudeScienceWorkspaceView: View {
    private enum Source: String, CaseIterable { case gateway = "栖光网关", cpa = "本机 CPA", custom = "自定义" }

    let cpa: CPALocalAPI?
    private let chooseNotebook: () -> URL?
    @ObservedObject private var gateway = LocalGatewayModel.shared
    @ObservedObject private var managed = CPAInstallModel.shared
    @ObservedObject private var notebook = ClaudeScienceNotebook.shared
    @State private var source: Source
    @State private var track = GatewayTrack.messages
    @State private var endpoint = "https://api.anthropic.com/v1"
    @State private var key = ""
    @State private var bearer = false
    @State private var model: String
    @State private var effort = ClaudeScienceClient.Effort.standard
    @State private var models = [String]()
    @State private var history = false
    @State private var task: Task<Void,Never>?
    @State private var note = ""
    @State private var skills = [URL]()
    @State private var showTools = false
    @State private var material: ClaudeScienceNotebookMaterial?
    @State private var selectedCell: Int?

    init(cpa: CPALocalAPI? = nil, initialModel: String = "", chooseNotebook: @escaping () -> URL? = Self.openNotebookPanel) {
        self.chooseNotebook = chooseNotebook
        self.cpa = cpa
        _source = State(initialValue: cpa == nil ? .gateway : .cpa)
        _model = State(initialValue: initialModel)
    }

    private var currentCPA: CPALocalAPI? { cpa ?? managed.service?.api }
    private var fixedModel: String? { source == .gateway ? gateway.state.activePlan?.routes[track]?.model : nil }
    private var routeName: String {
        switch source {
        case .gateway:
            guard let plan = gateway.state.activePlan, let choice = plan.routes[track],
                  let identity = gateway.state.identities.first(where: { $0.id == choice.identity }),
                  gateway.port != nil else { return "请在「本地 API 网关」启动包含此协议的方案。" }
            return plan.name + " · " + identity.name + " · " + identity.origin
        case .cpa:
            return currentCPA.map { "127.0.0.1:" + String($0.port) + " · 由 CPA 选择上游" } ?? "请连接已授权的本机 CPA。"
        case .custom:
            return (try? connection().address) ?? "输入网关 API 前缀和凭据，可使用本机回环地址。"
        }
    }
    private var draft: Binding<String> {
        Binding(get: { notebook.drafts[notebook.selected] ?? "" }, set: { notebook.drafts[notebook.selected] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("栖光研究工作区", systemImage: "book.pages").font(.title3.bold())
                    .accessibilityIdentifier("science.workspace")
                Spacer()
                Link("打开官方 Science ↗", destination: ClaudeScienceMigration.workspace)
                    .accessibilityIdentifier("science.official")
            }
            ClaudeScienceMigrationView(previewNotebook: readNotebook)
            sessionToolbar.disabled(task != nil)
            routes.disabled(task != nil)
            if !notebook.current.turns.isEmpty { conversation }
            TextEditor(text: draft)
                .font(.body).scrollContentBackground(.hidden).padding(6)
                .frame(minHeight: 82, idealHeight: 100, maxHeight: 152)
                .background(.black.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .topLeading) {
                    if draft.wrappedValue.isEmpty {
                        Text("输入研究问题，或引用文本材料后编辑…").foregroundStyle(.secondary)
                            .padding(10).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("研究问题与引用材料").accessibilityIdentifier("science.question")
            actions
            if let material { preview(material) }
            if !note.isEmpty { Text(note).font(.callout).foregroundStyle(LumaTheme.warm).textSelection(.enabled) }
            Text("只发送编辑框里的文字和勾选的上文。会话保留至栖光退出，可另存为本地副本。")
                .font(.caption).foregroundStyle(LumaTheme.secondary)
            DisclosureGroup("Claude Code 项目的 MCP 与 Skills", isExpanded: $showTools) {
                if showTools { AgentToolCatalogView(client: .claude).padding(.top, 8) }
            }
        }
        .padding(15).lumaGlassSurface(tint: LumaTheme.lavender)
        .onChange(of: source) { _, _ in resetRoute() }
        .onChange(of: track) { _, _ in resetRoute() }
        .onChange(of: key) { _, _ in models = []; history = false }
        .onChange(of: bearer) { _, _ in models = []; history = false }
        .onChange(of: gateway.state.activePlan) { _, _ in if source == .gateway { resetRoute() } }
        .onChange(of: currentCPA?.port) { _, _ in if source == .cpa { resetRoute() } }
        .onChange(of: notebook.selected) { _, _ in history = false; note = ""; material = nil; selectedCell = nil }
        .onDisappear { task?.cancel(); task = nil }
    }

    private var sessionToolbar: some View {
        HStack {
            Picker("会话", selection: $notebook.selected) {
                ForEach(notebook.sessions) { session in Text(session.title).lineLimit(1).tag(session.id) }
            }.accessibilityIdentifier("science.session")
            Button("新会话") { notebook.add() }.accessibilityIdentifier("science.new")
            Menu("会话副本") {
                Button("另存已完成的对话…") { save() }.disabled(notebook.current.turns.isEmpty)
                Button("以新会话打开副本…") { load(reference: false) }
                Divider()
                Button("关闭当前会话") { notebook.close() }
                Button("恢复刚关闭的会话") { notebook.reopen() }.disabled(notebook.lastClosed == nil)
            }.fixedSize().accessibilityIdentifier("science.files")
        }
    }

    private var routes: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("路由", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).accessibilityIdentifier("science.route")
                Picker("协议", selection: $track) {
                    Text("Messages").tag(GatewayTrack.messages)
                    Text("Responses").tag(GatewayTrack.responses)
                    Text("Chat").tag(GatewayTrack.chat)
                }.fixedSize().accessibilityIdentifier("science.protocol")
            }
            if source == .custom {
                HStack {
                    TextField("API 地址", text: Binding(get: { endpoint }, set: { endpoint = $0; key = ""; resetRoute() }))
                        .accessibilityIdentifier("science.endpoint")
                    SecureField("API Key", text: $key).frame(maxWidth: 175)
                        .accessibilityIdentifier("science.key")
                    if track == .messages { Toggle("Bearer", isOn: $bearer) }
                }.textFieldStyle(.roundedBorder)
            }
            HStack {
                if let fixedModel {
                    Text("方案指定 · " + fixedModel).lineLimit(1).truncationMode(.middle)
                    Spacer()
                } else {
                    TextField("模型 ID", text: $model).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("science.model")
                    if !models.isEmpty {
                        Menu("选择模型") {
                            ForEach(models, id: \.self) { id in Button(id) { model = id } }
                        }.fixedSize()
                    }
                    if source != .gateway {
                        Button("读取模型") { readModels() }.accessibilityIdentifier("science.models")
                    }
                }
                Picker("推理强度", selection: $effort) {
                    ForEach(ClaudeScienceClient.Effort.allCases, id: \.self) { Text($0.label) }
                }.fixedSize().accessibilityIdentifier("science.effort")
            }
            Text(routeName).font(.caption).foregroundStyle(LumaTheme.secondary).textSelection(.enabled)
                .accessibilityIdentifier("science.destination")
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(notebook.current.turns) { turn in
                        Text(turn.question).fontWeight(.medium).textSelection(.enabled)
                        Text(turn.answer).textSelection(.enabled).accessibilityIdentifier("science.answer")
                        HStack {
                            Text(turn.model + " · " + turn.origin)
                            if turn.incomplete { Text("回复达到长度限制") }
                        }.font(.caption).foregroundStyle(.secondary).id(turn.id)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 185)
            .onChange(of: notebook.current.turns.last?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 9) {
            Menu("引用材料") {
                Button("文本文件…") { load(reference: true) }
                Button("Jupyter Notebook 单元…") { readNotebook() }
            }.fixedSize().disabled(task != nil).accessibilityIdentifier("science.materials")
            Menu("引用技能") {
                Button("查找本机 Skills") {
                    run { skills = await Task.detached { AgentToolCatalog.existingSkills() }.value
                        note = skills.isEmpty ? "没有发现可引用的本机技能。" : "请选择要引用的技能，正文会先放入编辑框。" }
                }
                ForEach(skills, id: \.path) { url in
                    Button(url.lastPathComponent) { insert(url.appendingPathComponent("SKILL.md")) }.help(url.path)
                }
            }.fixedSize().disabled(task != nil)
            if !notebook.current.turns.isEmpty {
                Toggle("附带本会话前 \(notebook.current.turns.count) 轮", isOn: $history).font(.caption)
            }
            Spacer()
            if task != nil {
                ProgressView().controlSize(.small)
                Button("停止等待") { task?.cancel(); task = nil; note = "已停止等待，上游可能已处理本次请求。" }
            } else {
                Button("发送 · 可能计费") { send() }.buttonStyle(LumaButton(primary: true))
                    .disabled(draft.wrappedValue.isEmpty || (fixedModel ?? model).isEmpty || (try? connection()) == nil)
                    .accessibilityIdentifier("science.send")
            }
        }
    }

    private func resetRoute() {
        model = ""
        models = []
        history = false
        note = ""
    }

    private func connection() throws -> ClaudeScienceClient {
        if source == .custom { return try .init(base: endpoint, track: track, key: key, bearer: bearer) }
        if source == .gateway, gateway.state.activePlan?.routes[track] == nil { throw ClaudeScienceClient.Issue.route }
        guard let api = source == .gateway ? gateway.scienceConnection : currentCPA else { throw ClaudeScienceClient.Issue.route }
        return try .init(base: "http://127.0.0.1:\(api.port)/v1", track: track, key: api.key, bearer: track != .messages)
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        note = ""
        task = Task { @MainActor in
            do { try await action() }
            catch { if !Task.isCancelled { note = error.localizedDescription } }
            if !Task.isCancelled { task = nil }
        }
    }

    private func readModels() {
        run {
            let ids: [String]
            if source == .cpa, let api = currentCPA {
                let audience: CPALocalAPI.Audience = track == .messages ? .claude : (track == .responses ? .codex : .opencode)
                let listing = try await api.catalog(for: audience)
                ids = listing.ids
                if listing.evidence == .shared { note = "网关仅返回通用清单，当前协议下的模型尚未核实。" }
            } else {
                ids = try await connection().models()
            }
            try Task.checkCancellation()
            models = ids
            if model.isEmpty { model = ids.first ?? "" }
            if ids.isEmpty { note = "当前服务没有返回可用模型。" }
        }
    }

    private func send() {
        let session = notebook.current, question = draft.wrappedValue
        guard session.turns.count < 256 else { note = "此会话已满，请保存副本后新建会话。"; return }
        let context = history ? session.turns : []
        let modelID = fixedModel ?? model
        run {
            let client = try connection()
            let turn = try await client.message(model: modelID, effort: effort, question: question, history: context)
            try Task.checkCancellation()
            notebook.append(turn, to: session.id)
            history = false
        }
    }

    private func insert(_ file: URL) {
        do {
            let text = try ClaudeScienceSession.reference(file)
            draft.wrappedValue += "\n\n【引用材料】\n" + text + "\n【材料结束】\n"
            note = "已加入编辑框，发送前可检查或删除内容。"
        } catch { note = error.localizedDescription }
    }

    private func load(reference: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = reference ? [.plainText, .commaSeparatedText, .json, .init(filenameExtension: "md") ?? .text] : [.json]
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        if reference { insert(file); return }
        do { notebook.add(try ClaudeScienceSession.open(file)) }
        catch { note = error.localizedDescription }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Luma-Research-\(UUID().uuidString.prefix(8)).json"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do { try notebook.current.save(to: file); note = "已保存本次对话的本地副本。" }
        catch { note = "请在个人目录选择一个新文件名，现有文件已保留。" }
    }

    static func openNotebookPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipynb") ?? .json]
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func readNotebook() {
        guard let url = chooseNotebook() else { return }
        material = nil
        selectedCell = nil
        run {
            let parsed = try await Task.detached { try ClaudeScienceNotebookMaterial(url) }.value
            try Task.checkCancellation()
            material = parsed
            selectedCell = parsed.cells.first?.id
        }
    }

    @ViewBuilder private func preview(_ material: ClaudeScienceNotebookMaterial) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Notebook 单元").font(.headline)
            Text("只读取代码和 Markdown 的源文本，不执行代码。输出、附件和元数据不会加入草稿。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Picker("选择单元", selection: $selectedCell) {
                    ForEach(material.cells) { cell in Text(cell.label).tag(Optional(cell.id)) }
                }.accessibilityIdentifier("science.material.cell")
                Button("加入草稿") {
                    guard let selectedCell else { return }
                    do {
                        draft.wrappedValue = try material.adding(selectedCell, to: draft.wrappedValue)
                        self.material = nil
                        self.selectedCell = nil
                        note = "已加入所选单元，发送前可继续编辑。"
                    } catch { note = error.localizedDescription }
                }.accessibilityIdentifier("science.material.insert")
                Button("关闭") { self.material = nil; selectedCell = nil }
            }
            if let cell = material.cells.first(where: { $0.id == selectedCell }) {
                Text(verbatim: cell.preview).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(6).accessibilityIdentifier("science.material.preview")
                Text("源文本 \(cell.text.utf8.count.formatted()) 字节 · 预览前 600 字符")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if material.skipped > 0 {
                Text("另有 \(material.skipped) 个空白、未知格式或超出 96 KiB 的单元已略过。").font(.caption)
            }
        }.disabled(task != nil)
    }
}
