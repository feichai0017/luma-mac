import Foundation

struct VendorApp: Identifiable {
    let location: URL
    let identifier: String
    let title: String
    let build: String
    let displayVersion: String
    let declaredFeed: String
    var id: String { location.path }
    var allowedFeed: URL? {
        guard let registered = Self.feeds[identifier], registered == declaredFeed else { return nil }
        return URL(string: registered)
    }

    // Other apps require an explicit, one-time confirmation of their declared HTTPS address.
    var reviewableFeed: URL? {
        guard declaredFeed.utf8.count <= 1500, declaredFeed.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              let parts = URLComponents(string:declaredFeed), parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.port == nil || parts.port == 443, let host = parts.host?.lowercased(),
              host.range(of:"^[a-z0-9-]+(?:\\.[a-z0-9-]+)*\\.[a-z]{2,63}$",options:.regularExpression) != nil,
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.hasSuffix(".internal") else { return nil }
        return parts.url
    }

    static let feeds = [
        "company.thebrowser.dia": "https://releases.diabrowser.com/BoostBrowser-updates.xml",
        "com.tweety.MediaMate": "https://raw.githubusercontent.com/Wouter01/MediaMate-Releases/sparkle/appcast.xml"
    ]

    static func installed(in roots: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    ]) -> [Self] {
        var seen = Set<String>()
        var apps: [Self] = []
        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles) else { continue }
            for url in entries.prefix(2000) where url.pathExtension.lowercased() == "app" {
                guard (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false,
                      seen.insert(url.standardizedFileURL.path).inserted,
                      let app = read(url) else { continue }
                apps.append(app)
            }
        }
        return apps.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func read(_ url: URL) -> Self? {
        let file = url.appendingPathComponent("Contents/Info.plist")
        guard file.resolvingSymlinksInPath().standardizedFileURL == file.standardizedFileURL,
              let size = try? file.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey]), size.isRegularFile == true,
              let bytes = size.fileSize, bytes <= 4*1024*1024, let data = try? Data(contentsOf:file),
              let plist = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              let id = plist["CFBundleIdentifier"] as? String, let feed = plist["SUFeedURL"] as? String,
              let components = URLComponents(string: feed), components.scheme?.lowercased() == "https",
              components.host != nil else { return nil }
        return Self(location:url, identifier:id, title:url.deletingPathExtension().lastPathComponent,
                    build:plist["CFBundleVersion"] as? String ?? "", displayVersion:plist["CFBundleShortVersionString"] as? String ?? "", declaredFeed:feed)
    }
}

struct NumericBuild: Comparable {
    let components: [Int]
    init?(_ raw: String) {
        guard !raw.isEmpty, raw.utf8.count <= 96 else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...12).contains(parts.count) else { return nil }
        var numbers = [Int]()
        for value in parts {
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(value) else { return nil }
            numbers.append(n)
        }
        while numbers.last == 0, numbers.count > 1 { numbers.removeLast() }
        self.components = numbers
    }
    static func < (left: Self, right: Self) -> Bool { left.components.lexicographicallyPrecedes(right.components) }
}

struct VendorRelease {
    let build: String
    let title: String
}
enum VendorFeedError: LocalizedError {
    case unknown, transport, format
    var errorDescription: String? {
        switch self {
        case .unknown: return "此来源或版本格式需在原厂应用内检查。"
        case .transport: return "未能读取登记的 HTTPS 更新源，请在原厂应用内检查。"
        case .format: return "未能可靠解析更新源，请在原厂应用内检查。"
        }
    }
}

final class VendorAppcast: NSObject, XMLParserDelegate {
    private static let namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    private static let fields: Set<String> = ["sparkle:version","sparkle:shortVersionString","sparkle:minimumSystemVersion","sparkle:maximumSystemVersion","sparkle:minimumUpdateVersion","sparkle:hardwareRequirements","sparkle:channel"]
    private var path = [String]()
    private var current = [String:String]()
    private var textValue = ""
    private var hasFullArchive = false
    private var accepted = [[String:String]]()
    private var hasFeed = false

    static func newest(in data: Data, installed: String, os: String, architecture: String) throws -> VendorRelease? {
        guard let base = NumericBuild(installed), let system = NumericBuild(os) else { throw VendorFeedError.unknown }
        guard !data.isEmpty, data.count <= 1_048_576, let xml = String(data:data,encoding:.utf8), !xml.contains("\0"),
              xml.range(of:"<!DOCTYPE",options:.caseInsensitive) == nil, xml.range(of:"<!ENTITY",options:.caseInsensitive) == nil else { throw VendorFeedError.format }
        // Restrict the declared encoding too, so the XML reader interprets the
        // same characters inspected above before it sees any declaration.
        let document = xml.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
        guard document.first == "<" else { throw VendorFeedError.format }
        if document.hasPrefix("<?xml"), let end = document.range(of:"?>") {
            let declaration = String(document[..<end.lowerBound])
            if declaration.range(of:"encoding",options:.caseInsensitive) != nil,
               declaration.range(of: #"\bencoding\s*=\s*["']utf-8["']"#,options:[.regularExpression,.caseInsensitive]) == nil {
                throw VendorFeedError.format
            }
        }
        let incoming = VendorAppcast(), parser = XMLParser(data:data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = incoming
        guard parser.parse(), incoming.hasFeed else { throw VendorFeedError.format }
        var best: (NumericBuild,VendorRelease)?
        for item in incoming.accepted {
            guard let raw = item["sparkle:version"], let candidate = NumericBuild(raw), candidate > base,
                  best.map({candidate > $0.0}) ?? true, item["sparkle:channel",default:""].isEmpty else { continue }
            func satisfies(_ field: String, value: NumericBuild, minimum: Bool) -> Bool {
                guard let text = item[field] else { return true }
                guard let limit = NumericBuild(text) else { return false }
                return minimum ? value >= limit : value <= limit
            }
            guard satisfies("sparkle:minimumSystemVersion",value:system,minimum:true),
                  satisfies("sparkle:maximumSystemVersion",value:system,minimum:false),
                  satisfies("sparkle:minimumUpdateVersion",value:base,minimum:true) else { continue }
            if let hardware = item["sparkle:hardwareRequirements"], hardware != architecture { continue }
            let display = item["sparkle:shortVersionString"] ?? raw
            guard NumericBuild(display) != nil else { continue }
            best = (candidate,VendorRelease(build:raw,title:display))
        }
        return best?.1
    }

    func parser(_ parser: XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes attrs:[String:String]) {
        path.append(elementName)
        if path.count > 32 { parser.abortParsing(); return }
        if path == ["rss"] && attrs["xmlns:sparkle"] == Self.namespace { hasFeed = true }
        if let declared = attrs["xmlns:sparkle"], declared != Self.namespace { parser.abortParsing(); return }
        guard path.starts(with: ["rss","channel","item"]) else { return }
        if path.count == 3 {
            if accepted.count >= 2000 { parser.abortParsing(); return }
            current = [:]; hasFullArchive = false
        } else if path.count == 4 {
            textValue = ""
            if elementName == "enclosure" {
                guard attrs["sparkle:deltaFrom"] == nil, ["macos","macosx"].contains(attrs["sparkle:os",default:"macos"].lowercased()),
                      let href = attrs["url"], URLComponents(string:href)?.scheme?.lowercased() == "https" else { return }
                if hasFullArchive { parser.abortParsing(); return }
                hasFullArchive = true
                for key in Self.fields where current[key] == nil { current[key] = attrs[key] }
                // Unsupported architecture selectors require the vendor's updater.
                if attrs["sparkle:arch"] != nil || attrs["sparkle:architectures"] != nil { current["sparkle:hardwareRequirements"] = "unsupported-selector" }
            }
        }
    }

    func parser(_ parser:XMLParser,foundCharacters string:String) {
        if path.count == 4, let field = path.last, Self.fields.contains(field), textValue.count <= 160 { textValue += String(string.prefix(161)) }
    }
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
        defer { _ = path.popLast() }
        guard path.starts(with:["rss","channel","item"]) else { return }
        if path.count == 4, Self.fields.contains(elementName) {
            current[elementName] = textValue.trimmingCharacters(in:.whitespacesAndNewlines)
        } else if path.count == 3, hasFullArchive { accepted.append(current) }
    }
}

private final class NoVendorRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum VendorFeedClient {
    static func check(_ app: VendorApp, confirmed: URL? = nil) async throws -> VendorRelease? {
        guard let current = VendorApp.read(app.location), current.identifier == app.identifier, current.build == app.build,
              current.declaredFeed == app.declaredFeed,
              let url = current.allowedFeed ?? (confirmed == current.reviewableFeed ? confirmed : nil) else { throw VendorFeedError.unknown }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil; config.httpCookieStorage = nil; config.urlCache = nil
        config.httpShouldSetCookies = false; config.timeoutIntervalForRequest = 8; config.timeoutIntervalForResource = 12
        let session = URLSession(configuration:config,delegate:NoVendorRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(from:url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              response.expectedContentLength <= 1_048_576 else { throw VendorFeedError.transport }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_048_576 else { throw VendorFeedError.format }
            data.append(byte)
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return try VendorAppcast.newest(in:data,installed:app.build,os:"\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",architecture:arch)
    }
}
