import AppKit
import SwiftUI
import WebKit

struct QuotaSummaryGrid: View {
    @ObservedObject var book: AccountBook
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
    static func erase(_ id:UUID, completion:@escaping @MainActor @Sendable (Error?) -> Void) {
        WKWebsiteDataStore.remove(forIdentifier:id) { error in
            Task { @MainActor in completion(error) }
        }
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
        do {
            let cmd = try QuotaProfile.command(for:profile,login:login,app:Bundle.main.executableURL!.path)
            Task { feedback = await SessionTerminal.launch(command:cmd) ? "已交给终端。" : "终端未接受命令。" }
        } catch { feedback = error.localizedDescription }
    }
}
#endif
