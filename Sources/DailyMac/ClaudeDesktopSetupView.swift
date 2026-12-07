import AppKit
import Darwin
import Security
import SwiftUI
import UniformTypeIdentifiers

struct ClaudeDesktopGatewayProfile {
    enum Auth: String, CaseIterable { case interactive = "网关网页登录", bearer = "Bearer 密钥", apiKey = "x-api-key 密钥" }
    let base:String
    struct Model:Identifiable,Equatable {
        var id = UUID()
        var name = ""
        var label = ""
        var supports1m = false
        var prefer1m = false
    }
    let models:[Model]
    let auth:Auth
    let key:String

    init(base:String,models:[Model],auth:Auth,key:String) {
        self.base = base; self.models = models; self.auth = auth; self.key = key
    }
    init(base:String,model:String,auth:Auth,key:String) {
        self.init(base:base,models:model.isEmpty ? [] : [Model(name:model)],auth:auth,key:key)
    }

    func document() throws -> Data {
        let base = base.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !base.isEmpty, base.utf8.count <= 2048, !base.contains("\\"), base.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              let parts = URLComponents(string:base), parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, parts.url != nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw ProfileError.endpoint }
        let endpoint = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard !endpoint.hasSuffix("/"), !endpoint.hasSuffix("/v1"), !endpoint.hasSuffix("/v1/messages") else { throw ProfileError.endpoint }
        var settings:[String:Any] = ["inferenceProvider":"gateway","inferenceGatewayBaseUrl":endpoint]
        guard models.count <= 128 else { throw ProfileError.model }
        var seen = Set<String>(), records = [[String:Any]]()
        for model in models {
            let name = model.name.trimmingCharacters(in:.whitespacesAndNewlines), label = model.label.trimmingCharacters(in:.whitespacesAndNewlines)
            guard CPALocalAPI.validModel(name), seen.insert(name).inserted, label.utf8.count <= 192,
                  label.rangeOfCharacter(from:.controlCharacters) == nil, !model.prefer1m || model.supports1m else { throw ProfileError.model }
            var record:[String:Any] = ["name":name]
            if !label.isEmpty { record["labelOverride"] = label }
            if model.supports1m { record["supports1m"] = true }
            if model.prefer1m { record["prefer1m"] = true }
            records.append(record)
        }
        if !records.isEmpty { settings["inferenceModels"] = records }
        if auth == .interactive {
            settings["inferenceCredentialKind"] = "interactive"
        } else {
            guard !key.isEmpty, key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ProfileError.key }
            settings["inferenceCredentialKind"] = "static"
            settings["inferenceGatewayAuthScheme"] = auth == .bearer ? "bearer" : "x-api-key"
            settings["inferenceGatewayApiKey"] = key
        }
        return try JSONSerialization.data(withJSONObject:settings,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
    }

    enum ProfileError:LocalizedError {
        case endpoint,model,key,save,backup,signature
        var errorDescription:String? {
            switch self {
            case .endpoint: return "请填写网关的 HTTPS 基础地址，去掉结尾的 /v1。"
            case .model: return "每个模型需要唯一 ID 和有效显示名。偏好 1M 的模型还须支持 1M。"
            case .key: return "请输入网关授予你的 API Key。"
            case .backup: return "请选择之前从 Claude Desktop 导出的完整 JSON 配置。"
            case .signature: return "未找到通过 Anthropic Developer ID 签名校验的 Claude Desktop。"
            case .save: return "请选择个人文件夹中的新 JSON 文件。"
            }
        }
    }

    // A fresh file, with owner-only permissions from its first byte. A failing
    // write removes only this new file; no existing application settings are replaced.
    func export(to file:URL) throws {
        try Self.save(try document(),to:file)
    }

    static func save(_ data:Data,to file:URL) throws {
        guard file.isFileURL, file.pathExtension.lowercased() == "json" else { throw ProfileError.save }
        let directory = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard !isPrivateConfiguration(directory) else { throw ProfileError.save }
        let target = directory.appendingPathComponent(file.lastPathComponent)
        let fd = Darwin.open(target.path,O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw ProfileError.save }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do {
            try handle.write(contentsOf:data); try handle.synchronize(); try handle.close()
        } catch {
            try? handle.close(); _ = unlink(target.path); throw ProfileError.save
        }
    }
}


extension ClaudeDesktopGatewayProfile {
    private static func isPrivateConfiguration(_ location: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let roots = [home + "/Library/Application Support/Claude", home + "/Library/Application Support/Claude-3p",
                     home + "/Library/Managed Preferences", "/Library/Managed Preferences"]
        let path = location.resolvingSymlinksInPath().standardizedFileURL.path
        return roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    static func backupData(at source:URL) throws -> Data {
        guard source.isFileURL, source.pathExtension.lowercased() == "json", !isPrivateConfiguration(source) else { throw ProfileError.backup }
        let fd = Darwin.open(source.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw ProfileError.backup }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true); defer { try? handle.close() }
        var meta = stat(); let limit = 1_048_576
        guard fstat(fd,&meta) == 0, (meta.st_mode & S_IFMT) == S_IFREG, (1...Int64(limit)).contains(meta.st_size),
              let bytes = try handle.read(upToCount:limit+1), bytes.count == meta.st_size,
              let json = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              (json["inferenceProvider"] as? String)?.isEmpty == false || json["bootstrapUrl"] is String else { throw ProfileError.backup }
        return bytes
    }

    static func verifyDesktop(_ url:URL) throws {
        var code:SecStaticCode?, requirement:SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "Q6L2SF6YDW" and identifier "com.anthropic.claudefordesktop""#
        guard SecStaticCodeCreateWithPath(url as CFURL,[],&code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString,[],&requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),requirement) == errSecSuccess else { throw ProfileError.signature }
    }
}

private final class ClaudeProbeRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) { completionHandler(nil) }
}

enum ClaudeGatewayCheck {
    enum ProbeError:LocalizedError {
        case status(Int), reply, model, login
        var errorDescription:String? {
            switch self {
            case .status(401),.status(403): return "网关拒绝了此凭据。网页登录的账号请在 Claude Desktop 中使用 Test connection。"
            case .status(404),.status(405): return "网关未提供这个端点。若缺少可选的 /v1/models，请手动指定模型，再测试 Messages。"
            case .status(let code): return "网关返回 HTTP \(code)。"
            case .reply: return "返回内容未通过协议校验。"
            case .model: return "请先在模型列表首位指定要测试的模型 ID。"
            case .login: return "网页登录由 Claude Desktop 完成，请在原厂配置页选择 Test connection。"
            }
        }
    }
    static func request(_ profile:ClaudeDesktopGatewayProfile, messages:Bool) throws -> URLRequest {
        let data = try profile.document()
        guard let config = try JSONSerialization.jsonObject(with:data) as? [String:Any], let base = config["inferenceGatewayBaseUrl"] as? String,
              let url = URL(string:base + (messages ? "/v1/messages" : "/v1/models")) else { throw ClaudeDesktopGatewayProfile.ProfileError.endpoint }
        var request = URLRequest(url:url); request.setValue("2023-06-01",forHTTPHeaderField:"anthropic-version")
        switch profile.auth {
        case .apiKey: request.setValue(profile.key,forHTTPHeaderField:"x-api-key")
        case .bearer: request.setValue("Bearer " + profile.key,forHTTPHeaderField:"Authorization")
        case .interactive: if messages { throw ProbeError.login }
        }
        if messages {
            guard let model = (config["inferenceModels"] as? [[String:Any]])?.first?["name"] as? String else { throw ProbeError.model }
            request.httpMethod = "POST"; request.setValue("application/json",forHTTPHeaderField:"Content-Type"); request.setValue("text/event-stream",forHTTPHeaderField:"Accept")
            let body:[String:Any] = ["model":model,"max_tokens":32,"stream":true,"messages":[["role":"user","content":"Call luma_gateway_check with an empty object."]],
                "tools":[["name":"luma_gateway_check","description":"Connection test","input_schema":["type":"object","properties":[String:Any]()]]],"tool_choice":["type":"tool","name":"luma_gateway_check"]]
            request.httpBody = try JSONSerialization.data(withJSONObject:body)
        }
        return request
    }
    static func modelIDs(_ data:Data) throws -> [String] {
        guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],let records = object["data"] as? [[String:Any]],records.count <= 2000 else { throw ProbeError.reply }
        var seen = Set<String>();return try records.compactMap { record in
            guard let name = record["id"] as? String,CPALocalAPI.validModel(name) else { throw ProbeError.reply }
            return seen.insert(name).inserted ? name : nil
        }
    }
    static func verifyStream(_ data:Data) throws {
        var started = false, tool = false, closed = false
        guard let text = String(data:data,encoding:.utf8) else { throw ProbeError.reply }
        for line in text.components(separatedBy:.newlines) where line.hasPrefix("data:") {
            guard let event = try? JSONSerialization.jsonObject(with:Data(line.dropFirst(5).utf8)) as? [String:Any],let type = event["type"] as? String else { throw ProbeError.reply }
            if type == "error" || closed { throw ProbeError.reply }
            if type == "message_start" { started = true }
            if started, type == "content_block_start", let block = event["content_block"] as? [String:Any],block["type"] as? String == "tool_use",block["name"] as? String == "luma_gateway_check" { tool = true }
            if started,tool,type == "message_stop" { closed = true }
        }
        guard closed else { throw ProbeError.reply }
    }
    static func perform(_ request:URLRequest, configuration config:URLSessionConfiguration = .ephemeral) async throws -> String {
        config.urlCredentialStorage = nil;config.httpCookieStorage = nil;config.urlCache = nil;config.httpShouldSetCookies = false;config.timeoutIntervalForRequest = 12;config.timeoutIntervalForResource = 25
        let session = URLSession(configuration:config,delegate:ClaudeProbeRedirect(),delegateQueue:nil);defer { session.invalidateAndCancel() }
        let (stream,raw) = try await session.bytes(for:request)
        guard let response = raw as? HTTPURLResponse,response.url == request.url else { throw ProbeError.reply }
        guard response.statusCode == 200 else { throw ProbeError.status(response.statusCode) }
        let isMessages = request.httpMethod == "POST"
        if isMessages, response.mimeType != "text/event-stream" { throw ProbeError.reply }
        var data = Data();for try await byte in stream { guard data.count < 524_288 else { throw ProbeError.reply };data.append(byte) }
        if isMessages { try verifyStream(data);return "Messages 流式响应、工具调用和结束事件均已验证。" }
        let ids = try modelIDs(data);return "模型目录可读，本页面返回 \(ids.count) 个模型。"
    }
}

struct ClaudeDesktopSetupView:View {
    @State private var base = ""
    @State private var models:[ClaudeDesktopGatewayProfile.Model] = []
    @State private var auth = ClaudeDesktopGatewayProfile.Auth.interactive
    @State private var key = ""
    @State private var status = ""
    @State private var busy = false
    @State private var paidTest = false
    private var profile:ClaudeDesktopGatewayProfile { .init(base:base,models:models,auth:auth,key:key) }

    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("填写组织提供的网关和 Claude 模型。模型顺序会同步到 Desktop 的选择器，首项是默认模型。").font(.callout)
            TextField("HTTPS 网关基础地址（不含 /v1）",text:$base)
            Picker("验证方式",selection:$auth) { ForEach(ClaudeDesktopGatewayProfile.Auth.allCases,id:\.self) { Text($0.rawValue) } }
            if auth == .interactive {
                Text("在 Claude Desktop 中完成组织的网页登录。").font(.caption)
            } else {
                SecureField("网关 API Key",text:$key)
                Text("导出的 JSON 包含明文网关密钥，请选择私人目录。").font(.caption)
            }
            Divider()
            HStack {
                Text("模型顺序").font(.headline); Spacer()
                Button("添加模型") { models.append(.init()) }.disabled(models.count >= 128)
            }
            if models.isEmpty { Text("留空时，Desktop 会从网关的 /v1/models 发现模型。").font(.caption).foregroundStyle(.secondary) }
            ForEach($models) { $entry in
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        TextField("模型 ID",text:$entry.name); TextField("显示名（可选）",text:$entry.label)
                        Button { move(entry.id,by:-1) } label:{ Image(systemName:"arrow.up") }.disabled(entry.id == models.first?.id).accessibilityLabel("上移模型")
                        Button { move(entry.id,by:1) } label:{ Image(systemName:"arrow.down") }.disabled(entry.id == models.last?.id).accessibilityLabel("下移模型")
                        Button { models.removeAll { $0.id == entry.id } } label:{ Image(systemName:"minus.circle") }.accessibilityLabel("移除模型")
                    }
                    HStack {
                        Toggle("支持 1M",isOn:$entry.supports1m).onChange(of:entry.supports1m) { _,supported in if !supported { entry.prefer1m = false } }
                        Toggle("默认使用 1M",isOn:$entry.prefer1m).disabled(!entry.supports1m)
                    }.font(.caption)
                }
            }
            HStack {
                Button("检查模型目录") { runProbe(messages:false) }.disabled(busy || (try? profile.document()) == nil)
                Button("测试流式工具调用…") { paidTest = true }.disabled(busy || auth == .interactive || models.isEmpty || (try? profile.document()) == nil)
                if busy { ProgressView().controlSize(.small) }
            }
            Divider()
            HStack {
                Button("导出新配置…") { save() }.disabled((try? profile.document()) == nil)
                Button("备份旧配置…") { backup() }
                Button("打开 Claude Desktop") { openDesktop() }.disabled(busy)
            }
            Text("在 Desktop 的 Help → Troubleshooting 中启用 Developer Mode。打开 Developer → Configure Third-Party Inference，使用右上角的 Import configuration… 导入，核对后选择 Apply Changes 并重启。受组织管理的配置需要管理员调整。").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("恢复旧配置") {
                Text("更改前，可从 Desktop 的配置窗口导出原配置，再用“备份旧配置”保存副本。需要恢复时，在同一窗口导入该副本并重启；导出的脱敏配置需要重新填写密钥。在登录页选择 Anthropic 登录可回到标准 Desktop。").font(.caption)
            }
            HStack {
                Link("官方导入说明",destination:URL(string:"https://claude.com/docs/third-party/claude-desktop/in-app-configuration")!)
                Link("模型配置",destination:URL(string:"https://claude.com/docs/third-party/claude-desktop/models")!)
                Link("官方安装包",destination:URL(string:"https://claude.com/download")!)
            }.font(.caption)
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
        }.textFieldStyle(.roundedBorder).padding(.top,6)
        .onChange(of:auth) { _,_ in key = "";status = "" }
        .confirmationDialog("向网关发送一次测试请求？",isPresented:$paidTest) {
            Button("发送测试请求") { runProbe(messages:true) }
            Button("取消",role:.cancel) {}
        } message:{ Text("将使用第一个模型发送固定测试消息，输出上限 32 tokens。网关可能计费，工具调用仅校验格式。目的地：\(base)") }
    }
    private func move(_ id:UUID,by offset:Int) {
        guard let index = models.firstIndex(where:{ $0.id == id }),models.indices.contains(index+offset) else { return }
        models.swapAt(index,index+offset)
    }
    private func runProbe(messages:Bool) {
        guard !busy else { return };busy = true
        do {
            let request = try ClaudeGatewayCheck.request(profile,messages:messages)
            let host = request.url?.host ?? "网关"
            Task { @MainActor in
                defer { busy = false }
                do { status = host + " · " + (try await ClaudeGatewayCheck.perform(request)) }
                catch { status = host + " · " + error.localizedDescription }
            }
        } catch { busy = false;status = error.localizedDescription }
    }
    private func saveTarget(_ name:String) -> URL? {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json];panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func save() {
        guard let file = saveTarget("Claude-Desktop-Gateway.json") else { return }
        do { try profile.export(to:file);key = "";status = "已导出 " + file.lastPathComponent + "。可在 Claude Desktop 中导入。" }
        catch { status = error.localizedDescription }
    }
    private func backup() {
        let panel = NSOpenPanel();panel.allowedContentTypes = [.json];panel.canChooseDirectories = false;panel.title = "选择之前从 Claude Desktop 导出的 JSON"
        guard panel.runModal() == .OK,let source = panel.url else { return }
        do {
            let bytes = try ClaudeDesktopGatewayProfile.backupData(at:source)
            guard let target = saveTarget("Claude-Desktop-Backup.json") else { return }
            try ClaudeDesktopGatewayProfile.save(bytes,to:target)
            status = "已逐字节备份到 " + target.lastPathComponent + "。在原厂配置窗口重新导入可恢复。"
        } catch { status = error.localizedDescription }
    }
    private func openDesktop() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.anthropic.claudefordesktop") else { status = "尚未安装 Claude Desktop，可从官方安装包入口下载。";return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Task.detached(priority:.userInitiated) { try ClaudeDesktopGatewayProfile.verifyDesktop(url) }.value
                _ = try await NSWorkspace.shared.openApplication(at:url,configuration:.init())
                status = "已打开通过 Anthropic Developer ID 核验的 Claude Desktop。请在 Developer 菜单导入或恢复配置。"
            } catch { status = error.localizedDescription }
        }
    }
}
