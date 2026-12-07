import Foundation

enum CPAError: LocalizedError {
    case invalidConnection, invalidResponse, denied, redirect, status(Int), unavailable, session

    var errorDescription: String? {
        switch self {
        case .invalidConnection: return "请输入有效的本机端口和 CPA 客户端密钥。"
        case .invalidResponse: return "本机服务返回的模型清单无效或过大。"
        case .denied: return "CPA 拒绝了客户端密钥。请核对服务配置中的客户端 API Key。"
        case .redirect: return "本机服务返回了重定向，请核对本机监听端口。"
        case .status(let code): return "CPA 返回 HTTP \(code)。"
        case .unavailable: return "无法连接本机 CPA，请确认服务已启动并核对端口。"
        case .session: return "本次启动凭据已过期、已使用或无法访问。请在栖光中重新启动。"
        }
    }
}

private final class CPANoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct CPALocalAPI {
    let port: UInt16
    let key: String
    init(port:UInt16, key:String) throws {
        guard port > 0, !key.isEmpty, key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw CPAError.invalidConnection }
        self.port = port; self.key = key
    }
    static func validModel(_ id:String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 160 else { return false }
        return id.range(of:"^[A-Za-z0-9][A-Za-z0-9_./:-]*$",options:.regularExpression) == id.startIndex..<id.endIndex
    }

    func models() async throws -> [String] {
        let url = URL(string:"http://127.0.0.1:" + String(port) + "/v1/models")!
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = ["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,"ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration:config,delegate:CPANoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        do {
            let (bytes,response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw CPAError.invalidResponse }
            switch http.statusCode {
            case 200: break
            case 300..<400: throw CPAError.redirect
            case 401,403: throw CPAError.denied
            default: throw CPAError.status(http.statusCode)
            }
            let limit = 1_048_576
            guard http.expectedContentLength <= limit else { throw CPAError.invalidResponse }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw CPAError.invalidResponse }
                data.append(byte)
            }
            struct Listing: Decodable {
                struct Model: Decodable { let id:String }
                let data:[Model]
            }
            let listing = try JSONDecoder().decode(Listing.self,from:data)
            guard listing.data.count <= 5_000 else { throw CPAError.invalidResponse }
            return Array(Set(listing.data.map(\.id).filter(Self.validModel))).sorted()
        } catch let error as CPAError { throw error }
        catch is DecodingError { throw CPAError.invalidResponse }
        catch { throw CPAError.unavailable }
    }
}
