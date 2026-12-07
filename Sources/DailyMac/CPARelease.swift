import CryptoKit
import Foundation

struct CPARelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let digest: String?
        let size: Int?
        let browser_download_url: URL
    }
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    static let repository = "router-for-me/CLIProxyAPI"
    #if arch(arm64)
    static let arch = "aarch64"
    #else
    static let arch = "amd64"
    #endif

    static func validTag(_ tag: String) -> Bool {
        tag.range(of:#"^v8\.[0-9]{1,5}\.[0-9]{1,5}$"#,options:.regularExpression) != nil
    }

    func asset(_ name: String, limit: Int) throws -> Asset {
        guard !draft, !prerelease, Self.validTag(tag_name),
              let asset = assets.first(where:{ $0.name == name }),
              let digest = asset.digest, digest.range(of:#"^sha256:[0-9a-f]{64}$"#,options:.regularExpression) != nil,
              asset.size.map({ $0 > 0 && $0 <= limit }) ?? true,
              asset.browser_download_url.absoluteString == "https://github.com/" + Self.repository + "/releases/download/" + tag_name + "/" + name else {
            throw GatewayPoolError("官方发行记录缺少兼容的文件、大小或 SHA-256。")
        }
        return asset
    }
    var archiveName: String { "CLIProxyAPI_" + tag_name.dropFirst() + "_darwin_" + Self.arch + ".tar.gz" }
    static func hash(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    func verify(archive: Data, checksums: Data) throws {
        let package = try asset(archiveName,limit:128 << 20)
        let list = try asset("checksums.txt",limit:1 << 20)
        let sum = Self.hash(archive)
        guard package.size.map({ $0 == archive.count }) ?? true, list.size.map({ $0 == checksums.count }) ?? true,
              "sha256:" + sum == package.digest, "sha256:" + Self.hash(checksums) == list.digest,
              let manifest = String(data:checksums,encoding:.utf8),
              manifest.split(whereSeparator:\.isNewline).contains(where:{ line in
                  let fields = line.split(whereSeparator:\.isWhitespace)
                  return fields.count == 2 && fields[0] == sum && fields[1] == archiveName
              }) else { throw GatewayPoolError("发行包的大小或 SHA-256 与官方校验清单不符。") }
    }
}

private struct CPAReleaseHTTPError: LocalizedError {
    let name: String
    let status: Int
    var errorDescription: String? { "GitHub 无法提供 \(name)（HTTP \(status)）。" }
}

private final class CPAReleaseTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int
    init(limit: Int) { self.limit = limit }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(url.host ?? "") else {
            completionHandler(nil); return
        }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if max(totalBytesWritten,totalBytesExpectedToWrite) > limit { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCredentialStorage = nil; cfg.httpCookieStorage = nil; cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForResource = 180
        let session = URLSession(configuration:cfg)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue("Luma-Mac",forHTTPHeaderField:"User-Agent")
        let (file,response) = try await session.download(for:request,delegate:CPAReleaseTransfer(limit:limit))
        defer { try? FileManager.default.removeItem(at:file) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CPAReleaseHTTPError(name:url.lastPathComponent,status:status) }
        guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= limit else {
            throw GatewayPoolError("GitHub 返回的文件超出大小限制。")
        }
        return try Data(contentsOf:file,options:.mappedIfSafe)
    }
}

struct CPAInstalled: Codable, Equatable {
    let tag: String
    let digest: String
}
struct CPAInstallation: Codable {
    var current: CPAInstalled?
    var previous: CPAInstalled?
}

struct CPAReleaseStore {
    let root: URL
    static let standard = CPAReleaseStore(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Luma/CPA"))
    var stateURL: URL { root.appendingPathComponent("versions.json") }
    func load() throws -> CPAInstallation {
        if !FileManager.default.fileExists(atPath:stateURL.path) { return CPAInstallation() }
        return try JSONDecoder().decode(CPAInstallation.self,from:Data(contentsOf:stateURL))
    }
    private func binaryURL(_ version: CPAInstalled) throws -> URL {
        guard CPARelease.validTag(version.tag), version.digest.range(of:#"^[0-9a-f]{64}$"#,options:.regularExpression) != nil else { throw GatewayPoolError("无效的本地版本记录。") }
        return root.appendingPathComponent(version.tag + "-" + version.digest + "/cli-proxy-api")
    }
    func executable(_ version: CPAInstalled) throws -> URL {
        let url = try binaryURL(version)
        let props = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard props.isSymbolicLink == false, props.isRegularFile == true, let size = props.fileSize, size <= 256 << 20,
              CPARelease.hash(try Data(contentsOf:url,options:.mappedIfSafe)) == version.digest else { throw GatewayPoolError("本地 CPA 程序未通过完整性校验。") }
        return url
    }
    private func save(_ state: CPAInstallation) throws { try JSONEncoder().encode(state).write(to:stateURL,options:.atomic) }
    static func latest() async throws -> CPARelease {
        let url = URL(string:"https://api.github.com/repos/" + CPARelease.repository + "/releases/latest")!
        let release: CPARelease
        do { release = try JSONDecoder().decode(CPARelease.self,from:try await CPAReleaseTransfer.fetch(url,limit:2 << 20)) }
        catch let issue as CPAReleaseHTTPError where [403,429].contains(issue.status) {
            // The public REST API rate-limits anonymous IPs. The canonical release page
            // publishes the same GitHub-computed asset digests without an API token.
            let root = "https://github.com/" + CPARelease.repository + "/releases/"
            let html = String(decoding:try await CPAReleaseTransfer.fetch(URL(string:root+"latest")!,limit:2 << 20),as:UTF8.self)
            let prefix = "src=\"" + root + "expanded_assets/"
            guard let start = html.range(of:prefix)?.upperBound, let end = html[start...].firstIndex(of:"\"") else {
                throw GatewayPoolError("GitHub 官方网页未列出可验证的最新版。")
            }
            let tag = String(html[start..<end])
            guard CPARelease.validTag(tag) else { throw GatewayPoolError("最新的 CPA 发行版本与本机托管器不兼容。") }
            let page = String(decoding:try await CPAReleaseTransfer.fetch(URL(string:root+"expanded_assets/"+tag)!,limit:2 << 20),as:UTF8.self)
            let rows = page.components(separatedBy:"</li>")
            let names = ["checksums.txt", "CLIProxyAPI_" + tag.dropFirst() + "_darwin_" + CPARelease.arch + ".tar.gz"]
            let assets: [CPARelease.Asset] = try names.map { name in
                let path = "/" + CPARelease.repository + "/releases/download/" + tag + "/" + name
                guard let row = rows.first(where:{ $0.contains("href=\"" + path + "\"") }),
                      let digest = row.range(of:#"sha256:[a-f0-9]{64}"#,options:.regularExpression) else {
                    throw GatewayPoolError("GitHub 官方资产清单缺少文件或 SHA-256。")
                }
                return .init(name:name,digest:String(row[digest]),size:nil,browser_download_url:URL(string:"https://github.com"+path)!)
            }
            release = CPARelease(tag_name:tag,draft:false,prerelease:false,assets:assets)
        }
        _ = try release.asset(release.archiveName,limit:128 << 20)
        return release
    }
    func install(_ release: CPARelease) async throws {
        let archive = try release.asset(release.archiveName,limit:128 << 20)
        let sums = try release.asset("checksums.txt",limit:1 << 20)
        async let package = CPAReleaseTransfer.fetch(archive.browser_download_url,limit:archive.size ?? 128 << 20)
        async let manifest = CPAReleaseTransfer.fetch(sums.browser_download_url,limit:sums.size ?? 1 << 20)
        try await stage(release,archive:package,checksums:manifest)
    }

    func stage(_ release: CPARelease, archive: Data, checksums: Data) throws {
        try release.verify(archive:archive,checksums:checksums)
        let fm = FileManager.default
        let staging = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try fm.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:staging) }
        let tar = staging.appendingPathComponent("official.tar.gz"), binary = staging.appendingPathComponent("cli-proxy-api")
        try archive.write(to:tar)
        // Only copy the expected member's bytes. The archive cannot create paths or symlinks.
        guard fm.createFile(atPath:binary.path,contents:nil,attributes:[.posixPermissions:0o700]) else { throw GatewayPoolError("无法创建临时程序。") }
        let output = try FileHandle(forWritingTo:binary)
        defer { try? output.close() }
        let proc = Process(), pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath:"/usr/bin/tar"); proc.arguments = ["-xOzf",tar.path,"cli-proxy-api"]
        proc.standardOutput = pipe; proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { if proc.isRunning { proc.terminate() }; proc.waitUntilExit() }
        var count = 0
        while let data = try pipe.fileHandleForReading.read(upToCount:128 << 10), !data.isEmpty {
            count += data.count
            guard count <= 256 << 20 else { throw GatewayPoolError("CPA 解包超出大小限制。") }
            try output.write(contentsOf:data)
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, count > 8 else { throw GatewayPoolError("发行包缺少 CPA 程序。") }
        let contents = try Data(contentsOf:binary,options:.mappedIfSafe)
        #if arch(arm64)
        let cpu: UInt8 = 12
        #else
        let cpu: UInt8 = 7
        #endif
        guard contents.starts(with:[0xcf,0xfa,0xed,0xfe,cpu,0,0,1]) else { throw GatewayPoolError("发行包与这台 Mac 的架构不符。") }
        let version = CPAInstalled(tag:release.tag_name,digest:CPARelease.hash(contents))
        let destination = try binaryURL(version)
        var state = try load()
        if !fm.fileExists(atPath:destination.path) {
            try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try fm.moveItem(at:binary,to:destination)
        }
        _ = try executable(version)
        guard version != state.current else { return }
        let obsolete = state.previous
        state.previous = state.current; state.current = version
        try save(state)
        if let obsolete, obsolete != state.current, obsolete != state.previous, let url = try? binaryURL(obsolete) {
            try? fm.removeItem(at:url.deletingLastPathComponent())
        }
    }
    func rollback() throws {
        var state = try load()
        guard let previous = state.previous else { throw GatewayPoolError("暂无可回滚的版本。") }
        _ = try executable(previous)
        state.previous = state.current; state.current = previous; try save(state)
    }
}
