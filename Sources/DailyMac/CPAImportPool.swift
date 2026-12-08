import Foundation

extension CPAImport {
    /// Read only the v8 credential index from the running service Luma launched.
    /// User-selected exports are installed in its private, hot-reloaded auth-dir.
    static func index(_ service: CPAManagedService) async throws -> [Existing] {
        guard await Task.detached(priority: .utility, operation: { service.process.isRunning && service.ownsListener }).value else {
            throw Failure("请先启动栖光托管的 CPA。")
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable":0, "HTTPSEnable":0, "SOCKSEnable":0,
                                            "ProxyAutoConfigEnable":0, "ProxyAutoDiscoveryEnable":0]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: CPANoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "http://127.0.0.1:\(service.api.port)/v8/management/credentials")!
        var request = URLRequest(url: url)
        request.setValue("Bearer " + service.managementKey, forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await session.bytes(for: request)
        guard let status = response as? HTTPURLResponse, status.statusCode == 200, status.url == url,
              status.expectedContentLength <= 4 << 20 else { throw Failure("托管服务未提供 v8 账号清单。") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4 << 20 else { throw Failure("现有账号清单过大。") }
            data.append(byte)
        }
        struct Listing: Decodable { let files: [Existing] }
        let list = try JSONDecoder().decode(Listing.self, from: data)
        return list.files
    }
}
