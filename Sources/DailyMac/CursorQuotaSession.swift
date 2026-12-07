import WebKit
import CryptoKit

/// Load the fixed JSON document using the profile's existing WebKit login.
@MainActor final class CursorQuotaSession: NSObject, WKNavigationDelegate {
    private enum Document: String {
        case identity = "https://cursor.com/api/auth/me"
        case usage = "https://cursor.com/api/usage-summary"
    }
    private let endpoint: URL
    private let web: WKWebView
    private var pending: CheckedContinuation<Data, Error>?
    private var timeout: Task<Void, Never>?

    private init(profile: UUID, document: Document) {
        endpoint = URL(string: document.rawValue)!
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile)
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    static func read(_ id: UUID, expected: String?, now: Date) async throws -> AccountSnapshot {
        func identity() async throws -> String {
            let data = try await CursorQuotaSession(profile: id, document: .identity).readDocument()
            return try fingerprint(data, profile: id)
        }
        let before = try await identity()
        if let expected, before != expected { throw AccountFailure.wrongIdentity }
        let data = try await CursorQuotaSession(profile: id, document: .usage).readDocument()
        guard try await identity() == before else { throw AccountFailure.wrongIdentity }
        var result = try ProviderUsage.decode(.cursorWeb, data: data, now: now)
        result.accountFingerprint = before
        return result
    }
    nonisolated static func fingerprint(_ data: Data, profile: UUID) throws -> String {
        guard let user = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = [user["sub"], user["id"], user["email"]].compactMap({ $0 as? String }).first(where: { !$0.isEmpty && $0.utf8.count <= 512 }) else {
            throw AccountFailure.unauthorized
        }
        return SHA256.hash(data: Data((profile.uuidString + "|" + id).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func readDocument() async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                timeout = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 18_000_000_000)
                    if !Task.isCancelled { self?.finish(.failure(AccountFailure.connection)) }
                }
                web.load(URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        timeout?.cancel()
        timeout = nil
        web.stopLoading()
        continuation.resume(with: result)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let ok = action.targetFrame?.isMainFrame == true && action.request.url == endpoint
        decisionHandler(ok ? .allow : .cancel)
        if !ok { finish(.failure(AccountFailure.unauthorized)) }
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard navigation.isForMainFrame, let reply = navigation.response as? HTTPURLResponse, reply.url == endpoint,
              reply.statusCode == 200, reply.mimeType == "application/json", reply.expectedContentLength <= 512 * 1024 else {
            decisionHandler(.cancel)
            let status = (navigation.response as? HTTPURLResponse)?.statusCode
            finish(.failure(status == 429 ? AccountFailure.limited : (status == 401 || status == 403 ? .unauthorized : .response)))
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard pending != nil, webView.url == endpoint else { return }
        webView.evaluateJavaScript("const s = document.body.textContent; s.length <= 524288 ? s : null", in: nil, in: .defaultClient) { [weak self] result in
            guard case let .success(value) = result, let text = value as? String, text.utf8.count <= 512 * 1024 else {
                self?.finish(.failure(AccountFailure.response))
                return
            }
            self?.finish(.success(Data(text.utf8)))
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(AccountFailure.connection)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(AccountFailure.connection)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(AccountFailure.connection)) }
}
