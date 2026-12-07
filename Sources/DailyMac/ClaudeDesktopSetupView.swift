import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

struct ClaudeDesktopGatewayProfile {
    enum Auth: String, CaseIterable { case interactive = "网关网页登录", bearer = "Bearer 密钥", apiKey = "x-api-key 密钥" }
    let base:String
    let model:String
    let auth:Auth
    let key:String

    func document() throws -> Data {
        let base = base.trimmingCharacters(in:.whitespacesAndNewlines)
        let model = model.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !base.isEmpty, base.utf8.count <= 2048, !base.contains("\\"), base.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              let parts = URLComponents(string:base), parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, parts.url != nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw ProfileError.endpoint }
        let endpoint = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard !endpoint.hasSuffix("/"), !endpoint.hasSuffix("/v1"), !endpoint.hasSuffix("/v1/messages") else { throw ProfileError.endpoint }
        var settings:[String:Any] = ["inferenceProvider":"gateway","inferenceGatewayBaseUrl":endpoint]
        if !model.isEmpty {
            guard CPALocalAPI.validModel(model) else { throw ProfileError.model }
            settings["inferenceModels"] = [["name":model]]
        }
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
        case endpoint,model,key,save
        var errorDescription:String? {
            switch self {
            case .endpoint: return "请填写网关的 HTTPS 基础地址，去掉结尾的 /v1。"
            case .model: return "请填写网关提供的 Claude 模型 ID 或留空以自动发现。"
            case .key: return "请输入网关授予你的 API Key。"
            case .save: return "请选择个人文件夹中的新 JSON 文件。"
            }
        }
    }

    // A fresh file, with owner-only permissions from its first byte. A failing
    // write removes only this new file; no existing application settings are replaced.
    func export(to file:URL) throws {
        let data = try document()
        guard file.isFileURL, file.pathExtension.lowercased() == "json" else { throw ProfileError.save }
        let directory = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let protected = [home+"/Library/Application Support/Claude",home+"/Library/Application Support/Claude-3p",
                         home+"/Library/Managed Preferences","/Library/Managed Preferences"]
        guard !protected.contains(where:{ directory.path == $0 || directory.path.hasPrefix($0+"/") }) else { throw ProfileError.save }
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

struct ClaudeDesktopSetupView:View {
    @State private var base = ""
    @State private var model = ""
    @State private var auth = ClaudeDesktopGatewayProfile.Auth.interactive
    @State private var key = ""
    @State private var status = ""
    private var profile:ClaudeDesktopGatewayProfile { .init(base:base,model:model,auth:auth,key:key) }

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text("为组织授权的 Claude 模型导出 Desktop 第三方推理配置。网关需支持 Anthropic Messages 的流式响应和工具调用，推理由网关的供应商计费。").font(.callout)
            TextField("HTTPS 网关基础地址（不含 /v1）",text:$base)
            HStack {
                Picker("验证方式",selection:$auth) { ForEach(ClaudeDesktopGatewayProfile.Auth.allCases,id:\.self) { Text($0.rawValue) } }
                TextField("Claude 模型 ID（可自动发现）",text:$model)
            }
            if auth == .interactive {
                Text("网页登录要求网关提供 OAuth 授权服务发现和登录，用户在 Desktop 中完成授权。").font(.caption)
            } else {
                SecureField("网关 API Key",text:$key)
                Text("导出的 JSON 包含明文网关密钥。请保存到私人目录，在导入后妥善处理文件。").font(.caption)
            }
            HStack {
                Button("导出 Desktop 配置…") { save() }.disabled((try? profile.document()) == nil)
                Link("官方导入说明",destination:URL(string:"https://claude.com/docs/third-party/claude-desktop/in-app-configuration")!)
                Link("网关要求",destination:URL(string:"https://claude.com/docs/third-party/claude-desktop/gateway")!)
                Link("使用与许可",destination:URL(string:"https://claude.com/docs/third-party/claude-desktop/legal")!)
            }
            Text("在 Claude Desktop 的 Developer → Configure Third-Party Inference 中，选择 Import configuration…，核对后 Apply Changes 并重启。设备受管理时请交给团队管理员。").font(.caption).foregroundStyle(.secondary)
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
        }.textFieldStyle(.roundedBorder).padding(.top,6)
        .onChange(of:auth) { _,_ in key = ""; status = "" }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Claude-Desktop-Gateway.json"
        panel.title = "导出 Claude Desktop 第三方配置"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do { try profile.export(to:file); key = ""; status = "已导出 " + file.lastPathComponent + "，可在 Claude Desktop 中导入。" }
        catch { status = error.localizedDescription }
    }
}
