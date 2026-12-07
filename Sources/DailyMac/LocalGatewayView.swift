import SwiftUI
import AppKit

@MainActor final class LocalGatewayModel: ObservableObject {
    static let shared = LocalGatewayModel()
    @Published var provider = LocalGatewayProvider.openAI
    @Published private(set) var port: UInt16?
    @Published private(set) var starting = false
    @Published private(set) var requests = 0
    @Published private(set) var failures = 0
    @Published private(set) var bytes = 0
    struct Counts { var success = 0; var failure = 0 }
    @Published private(set) var modelCounts: [String: Counts] = [:]
    @Published private(set) var issue: String?
    private var server: LocalGatewayServer?
    private var localKey = ""
    private var generation = UUID()
    private var copiedKeyChange: Int?

    var baseURL: String? { port.map { "http://127.0.0.1:\($0)" + (provider == .anthropic ? "" : "/v1") } }

    func start(key: String) {
        guard server == nil else { return }
        let id = UUID()
        generation = id
        do {
            let bearer = try LocalGatewayHeader.localKey()
            let new = try LocalGatewayServer(provider: provider, upstreamKey: key, localKey: bearer) { [weak self] event in
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    switch event {
                    case .ready(let value): self.starting = false; self.port = value
                    case .finished(let status, let bytes, let model):
                        self.requests += 1
                        self.bytes += bytes
                        if status >= 400 { self.failures += 1 }
                        if let model {
                            if status >= 400 { self.modelCounts[model, default: Counts()].failure += 1 }
                            else { self.modelCounts[model, default: Counts()].success += 1 }
                        }
                    case .failed:
                        self.stop()
                        self.issue = "本机监听失败，请重新启动网关。"
                    }
                }
            }
            self.server = new
            localKey = bearer
            requests = 0; failures = 0; bytes = 0
            modelCounts = [:]
            issue = nil
            starting = true
            new.start()
        } catch { issue = "启动失败，请检查密钥与本机网络权限。" }
    }

    func stop() {
        generation = UUID()
        server?.stop()
        server = nil
        localKey = ""
        starting = false
        port = nil
        if let change = copiedKeyChange, NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
        copiedKeyChange = nil
    }

    func copyKey() {
        guard port != nil else { return }
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(localKey, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        guard board.writeObjects([item]) else { return }
        let change = board.changeCount
        copiedKeyChange = change
        Task {
            try? await Task.sleep(for: .seconds(60))
            if board.changeCount == change { board.clearContents() }
        }
    }
}

struct LocalGatewayView: View {
    @ObservedObject private var model = LocalGatewayModel.shared
    @State private var key = ""
    @State private var copied = false
    @State private var copyTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("本机模型网关", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                Spacer()
                if model.port != nil {
                    Label("运行中", systemImage: "circle.fill").font(.caption.bold()).foregroundStyle(LumaTheme.mint)
                }
            }
            if let base = model.baseURL {
                Text(base).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Text("上游 " + model.provider.host + "  ·  " + model.provider.paths.joined(separator: "、"))
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                HStack {
                    Button("复制地址") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        board.setString(base, forType: .string)
                    }
                    Button(copied ? "已复制本地令牌" : "复制本地令牌") {
                        model.copyKey()
                        copied = true
                        copyTask?.cancel()
                        copyTask = Task {
                            do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
                        }
                    }
                    Spacer()
                    Button("停止网关") { model.stop(); copied = false }
                }
                Text("将地址填入客户端的 Base URL。本地令牌用于 Bearer 认证" + (model.provider == .anthropic ? "（ANTHROPIC_AUTH_TOKEN）" : "") + "，复制后 60 秒清除。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                Divider()
                HStack(spacing: 20) {
                    Label("\(model.requests) 次请求", systemImage: "arrow.left.arrow.right")
                    Text("\(model.failures) 次失败")
                    Text(lumaBytes(Int64(model.bytes)) + " 响应")
                }.font(.caption).monospacedDigit()
                if !model.modelCounts.isEmpty {
                    DisclosureGroup("按模型查看") {
                        ForEach(model.modelCounts.keys.sorted(), id: \.self) { name in
                            if let counts = model.modelCounts[name] {
                                HStack {
                                    Text(name); Spacer()
                                    Text("\(counts.success + counts.failure) 次 · \(counts.success) 成功 · \(counts.failure) 失败")
                                }.font(.caption).monospacedDigit()
                            }
                        }
                    }.font(.caption)
                }
            } else if model.starting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在监听本机端口…")
                    Spacer()
                    Button("取消") { model.stop() }
                }
            } else {
                Text(model.provider == .ollama ? "将请求发给本机 Ollama 的 11434 端口；可用模型和执行位置由 Ollama 配置决定。" : "用自有 API 密钥为本机 Agent 转发模型请求。上游会按账户计费，密钥仅在本次运行期间使用。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                Picker("官方上游", selection: $model.provider) {
                    ForEach(LocalGatewayProvider.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 350)
                Text(model.provider.host + "  ·  " + model.provider.paths.joined(separator: "、"))
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                HStack {
                    if model.provider != .ollama {
                        SecureField("上游 API 密钥", text: $key).textFieldStyle(.roundedBorder)
                    }
                    Button("启动网关") {
                        model.start(key: model.provider == .ollama ? "" : key.trimmingCharacters(in: .whitespacesAndNewlines))
                        key = ""
                    }.disabled(model.provider != .ollama && !LocalGatewayHeader.acceptsKey(key.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            if let issue = model.issue { Text(issue).font(.callout).foregroundStyle(LumaTheme.warm) }
        }.padding(18)
            .background(RoundedRectangle(cornerRadius: 18).fill(LumaTheme.panel))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(LumaTheme.line))
            .onChange(of: model.provider) { _, _ in key = "" }
            .onDisappear { key = ""; copyTask?.cancel(); copied = false }
    }
}
