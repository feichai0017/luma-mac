import AppKit
import SwiftUI

struct GatewayPeerTunnelView: View {
    @State private var host = ""
    @State private var user = ""
    @State private var apiPort = "8766"
    @State private var sshPort = "22"
    @State private var message = ""

    var body: some View {
        DisclosureGroup("使用另一台 Mac 的网关") {
            VStack(alignment: .leading, spacing: 9) {
                Text("在客户端 Mac 建立 SSH 转发，可访问另一台 Mac 上的栖光或 CPA 网关。远端需已启用远程登录、运行网关，并已用 SSH 核对过主机指纹。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                HStack {
                    TextField("远端主机名或 IPv4", text: $host)
                    TextField("远端用户名", text: $user)
                }
                HStack {
                    Text("网关端口"); TextField("8766", text: $apiPort).frame(width: 65)
                    Text("SSH 端口"); TextField("22", text: $sshPort).frame(width: 60)
                }
                if let tunnel = GatewayPeerTunnel(host: host, user: user, apiPort: UInt16(apiPort), sshPort: UInt16(sshPort)) {
                    Text(tunnel.command).font(.caption.monospaced()).textSelection(.enabled)
                    Button("在终端建立连接") {
                        Task {
                            message = await SessionTerminal.launch(command: tunnel.command)
                                ? "在终端确认 SSH 登录。连接期间使用 127.0.0.1:" + apiPort + " 和远端的客户端令牌；按 Control-C 断开。"
                                : "终端未接受命令，可复制上方命令运行。"
                        }
                    }
                }
                if !message.isEmpty { Text(message).font(.caption) }
            }.textFieldStyle(.roundedBorder).padding(.top, 6)
        }
    }
}
