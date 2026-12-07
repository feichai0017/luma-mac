import Foundation

struct SystemRelease {
    let version: String
    let page: URL
    static let owner = "feichai0017/luma-mac"
    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 256*1024, let release = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              release["draft"] as? Bool == false, release["prerelease"] as? Bool == false,
              let tag = release["tag_name"] as? String, tag.first == "v", NumericBuild(String(tag.dropFirst())) != nil,
              let page = URL(string:"https://github.com/" + owner + "/releases/tag/" + tag), release["html_url"] as? String == page.absoluteString else { throw VendorFeedError.format }
        return Self(version:String(tag.dropFirst()),page:page)
    }
    static func latest() async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil; config.httpCookieStorage = nil; config.urlCache = nil; config.timeoutIntervalForResource = 15
        let session = URLSession(configuration:config); defer { session.invalidateAndCancel() }
        let url = URL(string:"https://api.github.com/repos/" + owner + "/releases/latest")!
        let (bytes,response) = try await session.bytes(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url else { throw VendorFeedError.transport }
        var data = Data()
        for try await byte in bytes { guard data.count < 256*1024 else { throw VendorFeedError.format }; data.append(byte) }
        return try parse(data)
    }
}
