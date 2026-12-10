import AppKit
import SwiftUI
import WebKit

struct QuotaSummaryGrid: View {
    @ObservedObject var book: AccountBook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:190),spacing:8)],spacing:8) {
            ForEach(book.state.profiles) { profile in
                Button {
                    try? book.activate(profile.id)
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        HStack { Text(profile.name).font(.headline); Spacer()
                            if book.refreshing.contains(profile.id) { ProgressView().controlSize(.mini) }
                            else if book.errors[profile.id] != nil { Image(systemName:"exclamationmark.circle").foregroundStyle(.orange) }
                        }
                        Text(profile.provider.title).font(.caption).foregroundStyle(.secondary)
                        if let metric = profile.metricList.first {
                            Text(metric.title+"  "+metric.display).font(.subheadline.monospacedDigit())
                                .contentTransition(reduceMotion ? .identity : .numericText())
                            if metric.kind == .percentage {
                                let amount = NSDecimalNumber(decimal: metric.value).doubleValue
                                ProgressView(value: max(0, min(100, amount)), total: 100)
                                    .tint(profile.warning == nil ? LumaTheme.mint : LumaTheme.warm)
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: amount)
                                    .accessibilityHidden(true)
                            }
                        } else { Text("尚无记录").font(.subheadline).foregroundStyle(.secondary) }
                        if let date = profile.snapshot?.updated ?? profile.manualObserved { Text(lumaTime(date)).font(.caption2).foregroundStyle(.secondary) }
                    }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                        .background(.white.opacity(book.active?.id == profile.id ? 0.10 : 0.045),in:RoundedRectangle(cornerRadius:12))
                }.buttonStyle(.plain)
            }
        }
    }
}

@MainActor final class QuotaBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let web:WKWebView
    @Published var origin = ""
    @Published var notice = ""
    let url: URL
    init(profile:AccountProfile) {
        url = profile.provider.dashboard
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier:profile.id)
        let preferences = WKPreferences()
        preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences = preferences
        web = WKWebView(frame:.zero,configuration:config)
        super.init()
        web.navigationDelegate = self
        web.load(URLRequest(url:url))
    }
    static func erase(_ id: UUID) async throws {
        try await WKWebsiteDataStore.remove(forIdentifier: id)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler:@escaping (WKNavigationActionPolicy) -> Void) {
        guard let dest = action.request.url, dest.scheme?.lowercased() == "https", dest.host != nil, dest.user == nil, dest.password == nil else {
            decisionHandler(.cancel); return
        }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { webView.load(action.request) }
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,didCommit navigation:WKNavigation!) { origin = webView.url?.host ?? ""; notice = "" }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
        if (error as NSError).code != NSURLErrorCancelled { notice = "网页未能加载，可重试或前往系统浏览器。" }
    }
}
private struct QuotaWeb: NSViewRepresentable {
    let web:WKWebView
    func makeNSView(context:Context) -> WKWebView { web }
    func updateNSView(_ view:WKWebView,context:Context) {}
}
struct AccountPortal:View {
    let profile:AccountProfile
    @StateObject private var browser:QuotaBrowser
    @Environment(\.dismiss) private var dismiss
    init(profile:AccountProfile) {
        self.profile = profile
        _browser = StateObject(wrappedValue:QuotaBrowser(profile:profile))
    }
    var body: some View {
        VStack(spacing:8) {
            HStack {
                VStack(alignment:.leading) { Text(profile.name+" · "+profile.provider.title).font(.headline); Text(browser.origin.isEmpty ? profile.provider.dashboard.host ?? "" : browser.origin).font(.caption.monospaced()).textSelection(.enabled) }
                Spacer()
                Button("重新加载") { browser.web.reload() }
                Button("系统浏览器") { NSWorkspace.shared.open(profile.provider.dashboard) }.help("使用系统浏览器自身的登录状态")
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.horizontal,.top],14)
            Text(browser.notice.isEmpty ? "每个档案拥有独立的网页登录。额度以供应商页面为准；系统浏览器使用自己的会话。" : browser.notice).font(.caption).foregroundStyle(.secondary)
            QuotaWeb(web:browser.web)
        }.frame(minWidth:650,idealWidth:800,minHeight:440,idealHeight:570)
    }
}

#if !LUMA_STORE
struct QuotaProfileControls:View {
    let profile:AccountProfile
    @State private var feedback = ""
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Button("登录此档案") { launch(true) }
                Button(profile.source == .claudeStatus ? "启动并接收配额" : "使用此账号启动 Codex") { launch(false) }
                Button("显示档案目录") {
                    do { NSWorkspace.shared.open(try QuotaProfile.directory(profile.id)) }
                    catch { feedback = error.localizedDescription }
                }
            }
            if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func launch(_ login:Bool) {
        let account = profile, app = Bundle.main.executableURL!.path
        Task {
            do {
                let cmd = try await Task.detached(priority: .userInitiated) {
                    try QuotaProfile.command(for: account, login: login, app: app)
                }.value
                feedback = await SessionTerminal.launch(command:cmd) ? "已交给终端。" : "终端未接受命令。"
            } catch { feedback = error.localizedDescription }
        }
    }
}
#endif

#if !LUMA_STORE
private struct GoogleQuotaLoginForm: View {
    @Binding var credential: String
    @Environment(\.dismiss) private var dismiss
    @State private var client = ""
    @State private var secret = ""
    @State private var error = ""
    @State private var flow: CloudTrashOAuthFlow?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接 Google 账号").font(.title2.bold())
            Text("使用你注册的 Google 桌面 OAuth 客户端。Google 会显示 cloud-platform 授权范围，栖光用它读取所选产品的配额。授权可在 Google 账号中撤销。").font(.callout)
            TextField("桌面客户端 ID", text: $client)
            SecureField("桌面客户端密钥（如需要）", text: $secret)
            HStack {
                Link("Google 客户端设置", destination: URL(string: "https://console.cloud.google.com/auth/clients")!)
                Spacer()
                Button("取消") { flow?.cancel(); dismiss() }
                Button(flow == nil ? "前往 Google 登录" : "等待浏览器授权") {
                    Task {
                        do {
                            let settings = CloudTrashOAuthSettings(provider: .google, clientID: client, clientSecret: secret, googleCodeAssist: true)
                            let request = try CloudTrashOAuthFlow(settings: settings)
                            flow = request
                            defer { flow = nil }
                            let result = try await request.authorize()
                            guard let refresh = result.refresh, let expiry = result.expires else { throw AccountFailure.unauthorized }
                            credential = try GoogleQuotaGrant(clientID: client, clientSecret: result.clientSecret, access: result.token, refresh: refresh, expires: expiry).encoded()
                            dismiss()
                        } catch { self.error = "授权未完成，请核对桌面客户端配置和账号权限。" }
                    }
                }.disabled(flow != nil || client.isEmpty)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }.padding(24).frame(width: 440).onDisappear { flow?.cancel(); secret = "" }
    }
}

struct GoogleQuotaLoginButton: View {
    @Binding var credential: String
    @State private var open = false
    var body: some View {
        Button((try? GoogleQuotaGrant.unpack(credential)) == nil ? "用 Google 登录并自动续期…" : "已授权 · 重新登录…") { open = true }
            .sheet(isPresented: $open) { GoogleQuotaLoginForm(credential: $credential) }
    }
}
#endif
