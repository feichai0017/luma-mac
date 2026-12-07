import CryptoKit
import Foundation
import Security

/// OpenRouter's documented headless PKCE flow issues a per-user inference key.
/// The verifier lives in this short-lived value, never in a URL or preferences.
struct GatewayPKCE {
    let verifier: String
    let expires: Date
    init(now: Date = Date()) throws {
        var raw = [UInt8](repeating:0,count:32)
        guard SecRandomCopyBytes(kSecRandomDefault,raw.count,&raw) == errSecSuccess else { throw GatewayPoolError("无法生成授权挑战。") }
        verifier = Self.base64url(Data(raw))
        expires = now.addingTimeInterval(600)
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
    }
    var authorization: URL {
        var parts = URLComponents(string:"https://openrouter.ai/auth")!
        let digest = SHA256.hash(data:Data(verifier.utf8))
        parts.queryItems = [.init(name:"code_challenge",value:Self.base64url(Data(digest))),.init(name:"code_challenge_method",value:"S256"),.init(name:"key_label",value:"Luma")]
        return parts.url!
    }
    func exchange(_ code: String, transport: (URLRequest) async throws -> (Data,Int), now: Date = Date()) async throws -> String {
        guard now < expires else { throw GatewayPoolError("授权码已到期，请重新授权。") }
        guard code.utf8.count <= 2048, !code.isEmpty, code.utf8.allSatisfy({ (33...126).contains($0) }) else { throw GatewayPoolError("请输入官方页面显示的一次性授权码。") }
        var req = URLRequest(url:URL(string:"https://openrouter.ai/api/v1/auth/keys")!)
        req.httpMethod = "POST"; req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject:["code":code,"code_challenge_method":"S256","code_verifier":verifier])
        let (body,status) = try await transport(req)
        guard (200..<300).contains(status), body.count <= 65536,
              let result = try? JSONDecoder().decode(Authorized.self,from:body), LocalGatewayHeader.acceptsKey(result.key) else {
            throw GatewayPoolError("OpenRouter 未颁发密钥，请核对授权码或重新授权。")
        }
        return result.key
    }
    private struct Authorized: Decodable { let key: String }
}
