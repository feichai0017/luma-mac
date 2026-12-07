import AppKit
import Darwin
import Foundation
import SwiftUI

extension ConnectClient {
    var track: GatewayTrack {
        switch self { case .codex:return .responses; case .claude:return .messages; case .opencode:return .chat }
    }
}

enum GatewayClientLauncher {
    @MainActor static func run(_ args:[String]) -> Int32? {
        guard args.first == "gateway" else { return nil }
        guard args.count == 5, args[1] == "launch", args[3] == "--model",
              let client = ConnectClient.allCases.first(where:{ $0.executable == args[2] }) else {
            return fail("Usage: Luma gateway launch codex|claude|opencode --model MODEL",code:2)
        }
        do {
            let pool = GatewayPool(defaults:.standard,vault:GatewayKeychain())
            guard let plan = pool.state.activePlan, plan.routes[client.track] != nil else { throw GatewayPoolError("当前路由方案没有为此客户端指定账号。") }
            // No new key is created when launching a client. Only the host starts
            // listeners and creates a shared local token after the user chooses Start.
            let key = try pool.localToken(interactive:false)
            guard let spec = GatewayClientSpec(client:client,port:pool.state.port,model:args[4],key:key) else { throw GatewayPoolError("模型 ID 格式无效。") }
            for variable in spec.unset { unsetenv(variable) }
            for (variable,value) in spec.environment {
                guard setenv(variable,value,1) == 0 else { throw GatewayPoolError("无法设置客户端环境。") }
            }
            var pointers = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
            defer { pointers.forEach { free($0) } }
            guard pointers.dropLast().allSatisfy({$0 != nil}) else { throw GatewayPoolError("无法准备客户端进程。") }
            let _ = pointers.withUnsafeMutableBufferPointer { execvp(spec.executable,$0.baseAddress!) }
            return fail("无法启动 " + spec.executable + "，请确认其已安装在终端 PATH 中。",code:127)
        } catch { return fail(error.localizedDescription,code:1) }
    }
    private static func fail(_ text:String,code:Int32) -> Int32 {
        FileHandle.standardError.write(Data((text+"\n").utf8))
        return code
    }
}

struct GatewayQuickStartView:View {
    @ObservedObject private var gateway = LocalGatewayModel.shared
    @State private var client:ConnectClient = .codex
    @State private var model = ""
    @State private var feedback = ""
    private var choice:GatewayChoice? { gateway.state.activePlan?.routes[client.track] }
    private var modelID:String { choice?.model != nil ? "luma" : model.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var command:String? {
        guard choice != nil, gateway.port != nil, GatewayClientSpec(client:client,port:gateway.configuredPort,model:modelID,key:"format-only") != nil,
              let binary = Bundle.main.executableURL?.path else { return nil }
        return SessionTerminal.shellQuoted(binary) + " gateway launch " + client.executable + " --model " + SessionTerminal.shellQuoted(modelID)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("连接已安装的客户端",systemImage:"terminal").font(.headline)
                Spacer()
                Picker("客户端",selection:$client) { ForEach(ConnectClient.allCases,id:\.self) { Text($0.rawValue) } }.labelsHidden().frame(width:145)
            }
            if let choice {
                if let mapped = choice.model { Text("客户端别名 luma → 当前上游模型 " + mapped).font(.caption.monospaced()) }
                else { TextField("客户端要使用的实际模型 ID",text:$model).textFieldStyle(.roundedBorder) }
                HStack {
                    Text(gateway.baseURL + (client == .claude ? "" : "/v1")).font(.caption.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button("复制启动命令") { if let command { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command,forType:.string); feedback = "已复制，不含密钥。" } }.disabled(command == nil)
                    Button("在终端启动") {
                        if let command { Task { feedback = await SessionTerminal.launch(command:command) ? "已将启动命令交给终端。" : "终端未接受命令。" } }
                    }.buttonStyle(LumaButton(primary:true)).disabled(command == nil)
                }
                Text("栖光会在新进程内从钥匙串注入本地令牌。此后可直接切换方案。").font(.caption).foregroundStyle(.secondary)
            } else { Text("先在当前方案中为 " + client.rawValue + " 选择账号。").font(.caption).foregroundStyle(.secondary) }
            if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(.secondary) }
        }.padding(14).background(LumaTheme.base,in:RoundedRectangle(cornerRadius:12))
        .onChange(of:client) { _,_ in model = ""; feedback = "" }
    }
}
