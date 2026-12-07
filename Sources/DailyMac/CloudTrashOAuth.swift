#if !LUMA_STORE
import AppKit
import CryptoKit
import Foundation
import Network
import Security

struct CloudTrashOAuthSettings {
    let provider: CloudTrashProvider, clientID: String, clientSecret: String
    var googleCodeAssist = false
    static let port: UInt16 = 53687
    static var redirect: String { "http://127.0.0.1:\(port)/luma-cloud-callback" }
    var exchangeEndpoint: URL {
        switch provider {
        case .google: return URL(string:"https://oauth2.googleapis.com/token")!
        case .microsoft: return URL(string:"https://login.microsoftonline.com/common/oauth2/v2.0/token")!
        case .dropbox: return URL(string:"https://api.dropboxapi.com/oauth2/token")!
        }
    }
    var registration: URL {
        switch provider {
        case .google: return URL(string:"https://console.cloud.google.com/auth/clients")!
        case .microsoft: return URL(string:"https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade")!
        case .dropbox: return URL(string:"https://www.dropbox.com/developers/apps")!
        }
    }
    private var scopes: String {
        switch provider {
        case .google: return googleCodeAssist ? "https://www.googleapis.com/auth/cloud-platform" : "https://www.googleapis.com/auth/drive"
        case .microsoft: return "https://graph.microsoft.com/Files.ReadWrite.All offline_access"
        case .dropbox: return "account_info.read files.metadata.read files.content.read files.content.write"
        }
    }
    static func random() throws -> String {
        var bytes = [UInt8](repeating:0,count:48)
        guard SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes) == errSecSuccess else { throw CloudTrashError.invalid }
        return base64(Data(bytes))
    }
    private static func base64(_ data:Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"=",with:"")
    }
    func authorizationURL(state:String, verifier:String) throws -> URL {
        guard !clientID.isEmpty, clientID.utf8.count < 512, clientSecret.utf8.count < 1024 else { throw CloudTrashError.invalid }
        let base: String
        switch provider {
        case .google: base = "https://accounts.google.com/o/oauth2/v2/auth"
        case .microsoft: base = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
        case .dropbox: base = "https://www.dropbox.com/oauth2/authorize"
        }
        var c = URLComponents(string:base)!
        var values = ["client_id":clientID,"redirect_uri":Self.redirect,"response_type":"code","state":state,"scope":scopes,
                      "code_challenge":Self.base64(Data(SHA256.hash(data:Data(verifier.utf8)))),"code_challenge_method":"S256"]
        if provider == .google { values["access_type"] = "offline"; values["prompt"] = googleCodeAssist ? "select_account consent" : "consent" }
        if provider == .dropbox { values["token_access_type"] = "offline" }
        c.queryItems = values.sorted { $0.key < $1.key }.map(URLQueryItem.init)
        guard let u = c.url else { throw CloudTrashError.invalid }; return u
    }
    func exchange(code:String? = nil, verifier:String? = nil, refresh:String? = nil,
                  send:CloudTrashClient.Send = CloudTrashClient.network) async throws -> CloudTrashCredential {
        var params = ["client_id":clientID]
        if provider == .google && !clientSecret.isEmpty { params["client_secret"] = clientSecret }
        if let refresh { params["grant_type"] = "refresh_token"; params["refresh_token"] = refresh }
        else if let code, let verifier {
            params["grant_type"] = "authorization_code"; params["code"] = code
            params["code_verifier"] = verifier; params["redirect_uri"] = Self.redirect
        } else { throw CloudTrashError.invalid }
        let allowed = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var req = URLRequest(url:exchangeEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        req.httpBody = Data(params.sorted { $0.key < $1.key }.map { key,value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")
        }.joined(separator:"&").utf8)
        let response = try await send(req)
        guard response.status == 200 else { throw CloudTrashError.response(response.status) }
        guard let obj = (try? JSONSerialization.jsonObject(with:response.data)) as? [String:Any],
              let token = obj["access_token"] as? String, !token.isEmpty, token.utf8.count <= 32768,
              (obj["token_type"] as? String)?.lowercased() == "bearer" else { throw CloudTrashError.invalid }
        let expires = CloudTrashClient.number(obj["expires_in"]).flatMap { (1...31_536_000).contains($0) ? Date().addingTimeInterval(Double($0)) : nil }
        return .init(token:token,refresh:obj["refresh_token"] as? String ?? refresh,expires:expires,clientID:clientID,
                     clientSecret:provider == .google && !clientSecret.isEmpty ? clientSecret : nil)
    }
}

final class CloudTrashOAuthFlow: @unchecked Sendable {
    typealias Browser = (URL) async -> Bool
    private let settings: CloudTrashOAuthSettings, state:String, verifier:String
    private let queue = DispatchQueue(label:"org.lumaworkbench.cloud-oauth")
    private var listener: NWListener?
    private var waiter: CheckedContinuation<String, Error>?
    private var incoming: [UUID:NWConnection] = [:]
    private var cancelled = false
    init(settings:CloudTrashOAuthSettings) throws {
        self.settings = settings
        state = try CloudTrashOAuthSettings.random(); verifier = try CloudTrashOAuthSettings.random()
    }
    func cancel() {
        queue.async { self.cancelled = true; self.finish(.failure(CancellationError())) }
    }
    func authorize(openBrowser:@escaping Browser = { u in await MainActor.run { NSWorkspace.shared.open(u) } },
                   send: @escaping CloudTrashClient.Send = CloudTrashClient.network) async throws -> CloudTrashCredential {
        let login = try settings.authorizationURL(state:state,verifier:verifier)
        let code: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !self.cancelled, self.waiter == nil, self.listener == nil else { continuation.resume(throwing:CancellationError()); return }
                    self.waiter = continuation
                    do {
                        let params = NWParameters.tcp
                        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.init(rawValue:CloudTrashOAuthSettings.port)!)
                        let server = try NWListener(using:params)
                        self.listener = server
                        server.stateUpdateHandler = { state in
                            switch state {
                            case .ready: Task { if !(await openBrowser(login)) { self.queue.async { self.finish(.failure(CloudTrashError.invalid)) } } }
                            case .failed: self.finish(.failure(CloudTrashError.invalid))
                            default: break
                            }
                        }
                        server.newConnectionHandler = { self.accept($0) }
                        server.start(queue:self.queue)
                        self.queue.asyncAfter(deadline:.now()+180) { [weak self] in self?.finish(.failure(CloudTrashError.invalid)) }
                    } catch { self.finish(.failure(error)) }
                }
            }
        } onCancel: { self.cancel() }
        try Task.checkCancellation()
        let credential = try await settings.exchange(code:code,verifier:verifier,send:send)
        guard !queue.sync(execute:{cancelled}) else { throw CancellationError() }
        return credential
    }
    private func finish(_ result:Result<String,Error>) {
        listener?.cancel(); listener = nil
        for conn in incoming.values { conn.cancel() }; incoming.removeAll()
        let continuation = waiter; waiter = nil
        continuation?.resume(with:result)
    }
    private func accept(_ conn:NWConnection) {
        let id = UUID()
        guard waiter != nil, incoming.count < 8 else { conn.cancel(); return }
        incoming[id] = conn; conn.start(queue:queue)
        queue.asyncAfter(deadline:.now()+5) { [weak self] in self?.incoming.removeValue(forKey:id)?.cancel() }
        func receive(_ prefix:Data) {
            conn.receive(minimumIncompleteLength:1,maximumLength:8192-prefix.count) { data,_,done,error in
                guard self.incoming[id] != nil else { return }
                var head=prefix
                if let data { head.append(data) }
                if let end = head.range(of:Data("\r\n\r\n".utf8)),let text = String(data:head[..<end.lowerBound],encoding:.utf8) {
                    let lines = text.components(separatedBy:"\r\n")
                    let words = lines[0].split(separator:" ")
                    let hasHost = lines.dropFirst().contains { $0.lowercased() == "host: 127.0.0.1:\(CloudTrashOAuthSettings.port)" }
                    var result:Result<String,Error>?
                    if hasHost, words.count == 3, words[0] == "GET", words[1].hasPrefix("/luma-cloud-callback?"),
                       let parts = URLComponents(string:String(words[1])), parts.path == "/luma-cloud-callback",
                       let pairs = parts.queryItems, pairs.filter({$0.name == "state"}).map(\.value) == [self.state] {
                        let codes = pairs.filter {$0.name == "code"}.compactMap(\.value)
                        if codes.count == 1, !codes[0].isEmpty, codes[0].utf8.count <= 4096 {
                            result = .success(codes[0])
                        } else { result = .failure(CloudTrashError.invalid) }
                    }
                    let message = result == nil ? "Invalid request." : "Return to Luma to see the result."
                    let line = result == nil ? "400 Bad Request" : "200 OK"
                    let reply = "HTTP/1.1 \(line)\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(message.utf8.count)\r\n\r\n" + message
                    self.incoming[id] = nil
                    conn.send(content:Data(reply.utf8),completion:.contentProcessed { _ in conn.cancel() })
                    if let result { self.finish(result) }
                } else if head.count >= 8192 || done || error != nil { self.incoming[id] = nil; conn.cancel() }
                else { receive(head) }
            }
        }
        receive(Data())
    }
}
#endif
