import AppKit
import SwiftUI

struct AgentToolCatalogView: View {
    let client: ConnectClient
    @State private var project: URL?
    @State private var skills = false
    @State private var name = ""
    @State private var endpoint = ""
    @State private var source: URL?
    @State private var choices: [URL] = []
    @State private var remoteSkills: [AgentRemoteSkills.Skill] = []
    @State private var communityQuery = ""
    @State private var hits: [AgentRemoteSkills.SearchHit] = []
    @State private var inspectedHit: AgentRemoteSkills.SearchHit?
    @State private var selectedRemote: AgentRemoteSkills.Skill?
    @State private var inspectedFile = ""
    @State private var downloaded: AgentRemoteSkills.Download?
    @State private var catalog: [CatalogServer] = []
    @State private var query = ""
    @State private var change: AgentToolCatalog.Change?
    @State private var busy = false
    @State private var note = ""
    @State private var showing = false
    @State private var installed: [AgentToolCatalog.Entry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("项目工具目录", systemImage: "puzzlepiece.extension").font(.title3.bold())
                Spacer()
                Button("选择项目") {
                    if let url = chooseFolder() { project = url; note = ""; refresh() }
                }
            }
            if let project { Text(project.path).font(.caption.monospaced()).textSelection(.enabled) }
            Picker("工具类型", selection: $skills) {
                Text("MCP 服务").tag(false)
                Text("Skills").tag(true)
            }.pickerStyle(.segmented)
            if skills {
                HStack {
                    Button("发现本机技能") {
                        work { choices = await Task.detached { AgentToolCatalog.existingSkills() }.value
                            note = "从客户端技能目录读到 \(choices.count) 个候选。" }
                    }
                    Button("查询官方技能") {
                        work {
                            let catalog = try await AgentRemoteSkills.catalog()
                            remoteSkills = catalog.skills
                            note = (catalog.cached ? "内置固定版本目录" : "GitHub 最新目录") + " · \(remoteSkills.count) 个技能。"
                        }
                    }
                    Button("选择技能目录") { if let directory = chooseFolder() { select(directory) } }
                    if !choices.isEmpty {
                        Menu("选择已发现技能（\(choices.count)）") {
                            ForEach(choices, id: \.path) { url in Button(url.path) { select(url) } }
                        }
                    }
                }
                HStack {
                    TextField("在 Skills.sh 查找技能", text: $communityQuery)
                    Button("搜索 Skills.sh") {
                        let term = communityQuery
                        work {
                            hits = []; inspectedHit = nil; selectedRemote = nil; source = nil; name = ""
                            hits = try await AgentRemoteSkills.searchCommunity(term)
                            note = "Skills.sh 返回 \(hits.count) 项。"
                        }
                    }.disabled(communityQuery.trimmingCharacters(in:.whitespacesAndNewlines).count < 2)
                }
                if !hits.isEmpty {
                    Menu("选择 Skills.sh 条目") {
                        ForEach(hits) { hit in Button(hit.title + " · " + hit.source) {
                            inspectedHit = hit; selectedRemote = nil; source = nil; name = ""; note = ""
                        } }
                    }
                }
                if let hit = inspectedHit {
                    HStack {
                        Text(hit.source).font(.caption.monospaced())
                        if let page = hit.page { Link("Skills.sh 来源", destination: page) }
                        if hit.github {
                            Button("核对固定版本") { resolve(hit, authenticated: false) }
                            if AgentRemoteSkills.githubCLI != nil {
                                Button("用已登录 gh 核对") { resolve(hit, authenticated: true) }
                                    .help("通过本机 gh 登录身份读取此 GitHub 仓库的提交和文件树")
                            }
                        }
                    }
                }
                if !remoteSkills.isEmpty {
                    Menu("选择 Anthropic 技能") {
                        ForEach(remoteSkills) { skill in
                            Button(skill.name) { inspectedHit = nil; selectedRemote = skill; source = nil; name = skill.name }
                        }
                    }
                }
                if let selectedRemote {
                    Text(selectedRemote.repository + " · " + selectedRemote.name + " · " + String(selectedRemote.files.count) + " 个文件")
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
                Text(source?.path ?? (selectedRemote == nil ? "选择本机技能包，或查询 Anthropic 官方目录。" : "审阅会读取指定版本的文件清单与说明。客户端可加载包内脚本。"))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                HStack {
                    TextField("在 MCP Registry 搜索 HTTPS 服务", text: $query)
                    Button("查询目录") {
                        let term = query
                        work { catalog = try await AgentToolCatalog.servers(search: term)
                            note = "目录返回 \(catalog.count) 个可登记的 HTTP 端点。" }
                    }
                }
                if !catalog.isEmpty {
                    Menu("选择目录中的服务") {
                        ForEach(catalog) { server in
                            Button(server.title + " · " + server.endpoint) {
                                endpoint = server.endpoint
                                let leaf = server.title.split(separator: "/").last.map(String.init) ?? server.title
                                name = String(leaf.lowercased().utf8.filter { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }.map { Character(UnicodeScalar($0)) }.prefix(64))
                            }
                        }
                    }
                }
                TextField("服务名称", text: $name)
                TextField("https://…", text: $endpoint)
            }
            if !installed.isEmpty {
                Menu("查看当前项目登记（\(installed.count)）") {
                    ForEach(installed, id: \.name) { entry in
                        Button(entry.name) {
                            name = entry.name
                            if skills { inspectedHit = nil; selectedRemote = nil; source = URL(fileURLWithPath: entry.value, isDirectory: true) }
                            else { endpoint = entry.value }
                        }
                    }
                }
            }
            HStack {
                Text(client.rawValue + " · " + (skills ? AgentToolCatalog.skillDir(client) : AgentToolCatalog.config(client)))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("审阅撤销") { review(remove: true) }.disabled(!ready || (skills && selectedRemote != nil))
                Button("审阅登记") { review(remove: false) }.disabled(!ready)
            }
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .textFieldStyle(.roundedBorder).disabled(busy).padding(.vertical, 8)
        .onChange(of: client) { _,_ in refresh() }
        .onChange(of: skills) { _,_ in name = skills ? (source?.lastPathComponent ?? "") : ""; refresh() }
        .sheet(isPresented: $showing) {
            if let change {
                VStack(alignment: .leading, spacing: 14) {
                    Text("核对项目工具变更").font(.title2.bold())
                    if let downloaded {
                        Picker("核对文件", selection: $inspectedFile) {
                            Text("变更与文件清单").tag("")
                            ForEach(downloaded.skill.files, id: \.path) { file in Text(file.path).tag(file.path) }
                        }
                    } else if let source = change.source {
                        Button("在 Finder 中核对来源文件") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                    }
                    ScrollView { Text(verbatim: reviewText(change)).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    HStack {
                        Spacer()
                        Button("取消") { showing = false }.keyboardShortcut(.cancelAction)
                        Button(change.remove ? "确认撤销" : "确认登记") {
                            showing = false
                            let payload = downloaded, library = Self.library
                            work { try await Task.detached {
                                if let payload {
                                    let folder = try AgentRemoteSkills.save(payload, library: library)
                                    guard folder.path == change.source?.path else { throw CatalogFailure("技能路径已变化。") }
                                }
                                try AgentToolCatalog.apply(change)
                            }.value
                                note = "已保存到该项目，重新加载客户端后生效。"; refresh() }
                        }
                    }
                }.padding(20).frame(width: 570, height: 370)
            }
        }
    }
    private func reviewText(_ change: AgentToolCatalog.Change) -> String {
        guard let downloaded else { return change.review }
        guard !inspectedFile.isEmpty, let bytes = downloaded.content[inspectedFile],
              let blob = downloaded.skill.files.first(where: { $0.path == inspectedFile }) else {
            return change.review + "\n\n" + downloaded.review
        }
        let head = blob.path + " · " + String(blob.size) + " B\nGit blob " + blob.sha + "\n\n"
        if bytes.contains(0) || String(data: bytes, encoding: .utf8) == nil { return head + "二进制文件" }
        return head + String(decoding: bytes.prefix(128 * 1024), as: UTF8.self) + (bytes.count > 128 * 1024 ? "\n（预览显示前 128 KiB）" : "")
    }
    private static var library: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Luma/SkillLibrary").standardizedFileURL
    }
    private var ready: Bool { project != nil && !busy && AgentToolCatalog.validName(name) && (skills ? (source != nil || selectedRemote != nil) : AgentToolCatalog.validEndpoint(endpoint)) }
    private func resolve(_ hit: AgentRemoteSkills.SearchHit, authenticated: Bool) {
        work {
            let verified = try await AgentRemoteSkills.resolve(hit, authenticated: authenticated)
            selectedRemote = verified; name = verified.name
            note = "已解析提交 " + verified.revision + "。"
        }
    }
    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func select(_ directory: URL) {
        inspectedHit = nil; selectedRemote = nil; source = directory.resolvingSymlinksInPath(); name = source?.lastPathComponent ?? ""
    }
    private func refresh() {
        installed = []
        guard let project else { return }
        do { installed = try AgentToolCatalog.entries(root: project, client: client, skills: skills) }
        catch { note = error.localizedDescription }
    }
    private func work(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true; note = ""
        Task { @MainActor in
            defer { busy = false }
            do { try await action() } catch { note = error.localizedDescription }
        }
    }
    private func review(remove: Bool) {
        guard let project else { return }
        let current = client, selected = skills ? source : nil, identifier = name, url = endpoint, remote = skills ? selectedRemote : nil
        downloaded = nil; inspectedFile = ""
        if let remote, !remove {
            work {
                let payload = try await AgentRemoteSkills.download(remote)
                let folder = AgentRemoteSkills.cached(remote, library: Self.library)
                change = try AgentToolCatalog.remoteChange(root: project, client: current, source: folder, payload: payload.content["SKILL.md"] ?? Data())
                downloaded = payload; showing = true
            }
            return
        }
        work { change = try await Task.detached {
            try AgentToolCatalog.prepare(root: project, client: current, name: identifier, endpoint: url, skill: selected, remove: remove)
        }.value; showing = true }
    }
}
