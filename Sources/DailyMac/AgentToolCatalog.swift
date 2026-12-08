import Darwin
import Foundation

struct CatalogFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CatalogServer: Identifiable, Hashable {
    let title: String
    let endpoint: String
    var id: String { title + " " + endpoint }
}

enum AgentToolCatalog {
    static func servers(search: String) async throws -> [CatalogServer] {
        var url = URLComponents(string: "https://registry.modelcontextprotocol.io/v0.1/servers")!
        url.queryItems = [URLQueryItem(name: "version", value: "latest"), URLQueryItem(name: "limit", value: "50"),
                          URLQueryItem(name: "search", value: String(search.prefix(128)))]
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw CatalogFailure("MCP Registry 暂时不可用。") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw CatalogFailure("目录响应超过大小上限。") }
            data.append(byte)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["servers"] as? [[String: Any]] else { throw CatalogFailure("无法识别服务目录格式。") }
        var seen = Set<CatalogServer>()
        for item in items {
            guard let server = item["server"] as? [String: Any], let title = server["name"] as? String,
                  let remotes = server["remotes"] as? [[String: Any]] else { continue }
            for remote in remotes where remote["type"] as? String == "streamable-http" {
                if let endpoint = remote["url"] as? String, validEndpoint(endpoint), !endpoint.contains("{") {
                    seen.insert(CatalogServer(title: title, endpoint: endpoint))
                }
            }
        }
        return seen.sorted { ($0.title, $0.endpoint) < ($1.title, $1.endpoint) }
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64 && name.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        } && name.first != "-" && name.last != "-"
    }
    static func validEndpoint(_ string: String) -> Bool {
        guard string.utf8.count <= 2048, let value = URLComponents(string: string),
              value.scheme == "https", value.host?.isEmpty == false, value.user == nil, value.password == nil,
              value.fragment == nil, value.query == nil, !string.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains) else { return false }
        return true
    }

    static func skillDir(_ client: ConnectClient) -> String {
        switch client { case .codex: return ".agents/skills"; case .claude: return ".claude/skills"; case .opencode: return ".opencode/skills" }
    }
    static func config(_ client: ConnectClient) -> String {
        switch client { case .codex: return ".codex/config.toml"; case .claude: return ".mcp.json"; case .opencode: return "opencode.json" }
    }
    static func existingSkills(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var result = Set<URL>()
        for path in [".agents/skills", ".claude/skills", ".config/opencode/skills", ".codex/skills"] {
            let directory = home.appending(path: path)
            let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in urls.prefix(500) where validName(url.lastPathComponent) {
                if let _ = try? skillPreview(url) { result.insert(url.resolvingSymlinksInPath()) }
            }
        }
        return result.sorted { $0.path < $1.path }
    }
    static func skillPreview(_ source: URL) throws -> String {
        let file = try regularFile(source.appending(path: "SKILL.md"), limit: 512 * 1024)
        guard let file, let markdown = String(data: file, encoding: .utf8), markdown.hasPrefix("---"),
              markdown.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().prefix(200).contains("---") else {
            throw CatalogFailure("所选目录需要带有 YAML 元数据的 SKILL.md。")
        }
        return String(markdown.prefix(2400))
    }

    struct Entry { let name: String; let value: String }

    static func entries(root: URL, client: ConnectClient, skills: Bool) throws -> [Entry] {
        let root = root.resolvingSymlinksInPath()
        if skills {
            guard let _ = try parent(root, skillDir(client) + "/entry", create: false) else { return [] }
            let urls = try FileManager.default.contentsOfDirectory(at: root.appending(path: skillDir(client)), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            return urls.prefix(500).compactMap { file in
                guard validName(file.lastPathComponent), let source = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path), source.hasPrefix("/") else { return nil }
                return Entry(name: file.lastPathComponent, value: source)
            }.sorted { $0.name < $1.name }
        }
        let path = config(client)
        guard let _ = try parent(root, path, create: false), let data = try regularFile(root.appending(path: path)) else { return [] }
        if client == .codex {
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            return lines.indices.compactMap { index in
                let prefix = "# Luma MCP start "
                guard lines[index].hasPrefix(prefix), index + 3 < lines.count else { return nil }
                let name = String(lines[index].dropFirst(prefix.count))
                guard validName(name), lines[index+1] == "[mcp_servers." + name + "]",
                      lines[index+2].hasPrefix("url = "), lines[index+3] == "# Luma MCP end " + name,
                      let url = try? JSONDecoder().decode(String.self, from: Data(lines[index+2].dropFirst(6).utf8)), validEndpoint(url) else { return nil }
                return Entry(name: name, value: url)
            }
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object[client == .claude ? "mcpServers" : "mcp"] as? [String: Any] else { return [] }
        return entries.compactMap { name, item in
            guard validName(name), let entry = item as? [String: String], let url = entry["url"], validEndpoint(url),
                  entry == ["type": client == .claude ? "http" : "remote", "url": url] else { return nil }
            return Entry(name: name, value: url)
        }.sorted { $0.name < $1.name }
    }

    struct Change {
        let root: URL
        let path: String
        let original: Data?
        let replacement: Data?
        let source: URL?
        let review: String
        let remove: Bool
        let skillContents: String?
    }

    static func remoteChange(root: URL, client: ConnectClient, source: URL, payload: Data) throws -> Change {
        let name = source.lastPathComponent, root = root.resolvingSymlinksInPath().standardizedFileURL
        guard validName(name), let text = String(data: payload, encoding: .utf8), text.hasPrefix("---") else { throw CatalogFailure("无法核验远程技能说明。") }
        let path = skillDir(client) + "/" + name, target = root.appending(path: path)
        _ = try parent(root, path, create: false)
        guard try statAt(target) == nil else { throw CatalogFailure("该项目下已存在同名技能。") }
        return Change(root: root, path: path, original: nil, replacement: nil, source: source,
                      review: "下载到本机技能库并建立项目链接\n" + target.path + "\n→ " + source.path,
                      remove: false, skillContents: String(text.prefix(2400)))
    }

    static func prepare(root: URL, client: ConnectClient, name: String, endpoint: String, skill: URL?, remove: Bool) throws -> Change {
        guard validName(name) else { throw CatalogFailure("名称可用小写字母、数字和连字符，最长 64 字符。") }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let path = skill == nil ? config(client) : skillDir(client) + "/" + name
        _ = try parent(base, path, create: false)
        let file = base.appending(path: path)
        if let skill {
            let source = skill.resolvingSymlinksInPath().standardizedFileURL
            guard source.lastPathComponent == name, !source.path.hasPrefix(file.path + "/"), source.path != file.path else {
                throw CatalogFailure("技能名须与来源目录名一致，来源和目标须为不同目录。")
            }
            let contents = try skillPreview(source)
            let link = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)
            let kind = try statAt(file)?.st_mode
            guard remove ? link == source.path : kind == nil else { throw CatalogFailure("目标已存在、不是所选来源的链接，或已被移除。") }
            return Change(root: base, path: path, original: nil, replacement: nil, source: source,
                          review: (remove ? "解除技能链接" : "建立技能链接") + "\n\(file.path)\n→ \(source.path)\n\n" + contents,
                          remove: remove, skillContents: contents)
        }
        guard validEndpoint(endpoint) else { throw CatalogFailure("请输入无用户名、密码和查询参数的 HTTPS 服务地址。") }
        if client == .opencode, try statAt(base.appending(path: "opencode.jsonc")) != nil {
            throw CatalogFailure("项目使用 opencode.jsonc，请在该文件中核对配置。")
        }
        let original = try regularFile(file)
        let replacement: Data
        let snippet: String
        if client == .codex {
            guard let text = String(data: original ?? Data(), encoding: .utf8) else { throw CatalogFailure("Codex 配置编码无法识别。") }
            let begin = "# Luma MCP start " + name
            let block = begin + "\n[mcp_servers." + name + "]\nurl = " + AgentClientConfig.quoted(endpoint) + "\n# Luma MCP end " + name + "\n"
            snippet = block
            if remove {
                guard text.components(separatedBy: block).count == 2,
                      let range = text.range(of: block), range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)] == "\n" else {
                    throw CatalogFailure("未找到完全匹配的栖光登记块。")
                }
                let rest = text[range.upperBound...].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty && !$0.hasPrefix("#") }
                guard rest == nil || rest!.hasPrefix("[") else { throw CatalogFailure("登记块后含同一服务的手工配置，请在客户端核对。") }
                var updated = text
                updated.removeSubrange(range)
                replacement = Data(updated.utf8)
            } else {
                guard !text.contains(begin + "\n") else { throw CatalogFailure("该服务已登记。") }
                replacement = Data((text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + block).utf8)
            }
            try validateCodex(replacement)
        } else {
            var document: [String: Any] = [:]
            if let original {
                guard let parsed = try JSONSerialization.jsonObject(with: original) as? [String: Any] else { throw CatalogFailure("无法解析项目 JSON。") }
                document = parsed
            }
            let key = client == .claude ? "mcpServers" : "mcp"
            guard document[key] == nil || document[key] is [String: Any] else { throw CatalogFailure("项目配置的 MCP 段格式不兼容。") }
            var servers = document[key] as? [String: Any] ?? [:]
            let entry = ["type": client == .claude ? "http" : "remote", "url": endpoint]
            if remove {
                guard servers[name] as? [String: String] == entry else { throw CatalogFailure("现有配置与所选端点不同，无法撤销。") }
                servers.removeValue(forKey: name)
            } else {
                guard servers[name] == nil else { throw CatalogFailure("客户端中已存在同名服务。") }
                servers[name] = entry
            }
            document[key] = servers
            replacement = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            snippet = AgentClientConfig.json([key: [name: entry]])
        }
        return Change(root: base, path: path, original: original, replacement: replacement, source: nil,
                      review: (remove ? "移除 MCP 服务" : "登记 MCP 服务") + "\n" + file.path + "\n\n" + snippet,
                      remove: remove, skillContents: nil)
    }

    // Validate using the installed client's TOML parser in an isolated, private home.
    // Listing MCP entries parses configuration and does not start any server.
    private static func validateCodex(_ data: Data) throws {
        let candidates = ["/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let cli = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { throw CatalogFailure("需要本机 Codex CLI 核验 TOML。") }
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp.appending(path: "config.toml"))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cli)
        proc.arguments = ["mcp", "list", "--json"]
        proc.currentDirectoryURL = temp
        proc.environment = ["HOME": temp.path, "CODEX_HOME": temp.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
        proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
        try proc.run(); proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw CatalogFailure("Codex 未接受合并后的 TOML，可能已存在同名服务。") }
    }

    private static func statAt(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    private static func regularFile(_ url: URL, limit: Int = 2_000_000) throws -> Data? {
        try regularFile(at: AT_FDCWD, name: url.path, limit: limit)
    }
    private static func regularFile(at directory: Int32, name: String, limit: Int = 2_000_000) throws -> Data? {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw CatalogFailure("无法读取配置状态。")
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { throw CatalogFailure("目标须为大小在上限内的普通文件。") }
        let fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CatalogFailure("无法读取目标文件。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var acquired = stat()
        guard fstat(fd, &acquired) == 0, acquired.st_dev == info.st_dev, acquired.st_ino == info.st_ino else { throw CatalogFailure("读取期间文件已变化。") }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, Int64(data.count) == acquired.st_size else { throw CatalogFailure("文件过大或已变化。") }
        return data
    }

    private static func parent(_ root: URL, _ relative: String, create: Bool) throws -> FileHandle? {
        let fd = open(root.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard fd >= 0 else { throw CatalogFailure("无法打开所选项目。") }
        var current = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        for part in relative.split(separator: "/").dropLast().map(String.init) {
            if create, mkdirat(current.fileDescriptor, part, 0o700) != 0, errno != EEXIST { throw CatalogFailure("无法创建目标目录。") }
            let next = openat(current.fileDescriptor, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if !create && next < 0 && errno == ENOENT { return nil }
            guard next >= 0 else { throw CatalogFailure("目标目录已变动或包含符号链接。") }
            current = FileHandle(fileDescriptor: next, closeOnDealloc: true)
        }
        return current
    }

    static func configSnapshot(root: URL, relativePath: String) throws -> Data? {
        guard let directory = try parent(root, relativePath, create: false) else { return nil }
        return try withExtendedLifetime(directory) {
            try regularFile(at: directory.fileDescriptor, name: (relativePath as NSString).lastPathComponent)
        }
    }

    static func apply(_ change: Change) throws {
        guard let directory = try parent(change.root, change.path, create: !change.remove) else { throw CatalogFailure("目标目录不存在。") }
        let fd = directory.fileDescriptor, filename = (change.path as NSString).lastPathComponent
        guard flock(fd, LOCK_EX) == 0 else { throw CatalogFailure("无法锁定配置目录。") }
        defer { _ = flock(fd, LOCK_UN); withExtendedLifetime(directory) {} }
        if let source = change.source {
            guard try skillPreview(source) == change.skillContents else { throw CatalogFailure("技能说明已经变化，请重新审阅。") }
            if change.remove {
                var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
                let count = readlinkat(fd, filename, &buffer, buffer.count)
                guard count > 0, String(bytes: buffer.prefix(count), encoding: .utf8) == source.path,
                      unlinkat(fd, filename, 0) == 0 else { throw CatalogFailure("链接已变化，请重新审阅。") }
            } else if symlinkat(source.path, fd, filename) != 0 { throw CatalogFailure("目标已存在或无法写入。") }
            return
        }
        guard let replacement = change.replacement, try regularFile(at: fd, name: filename) == change.original else { throw CatalogFailure("配置在预览后已变化，请重新审阅。") }
        let name = ".luma-" + UUID().uuidString
        var info = stat()
        let mode: mode_t = fstatat(fd, filename, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info.st_mode : 0o600
        let temporary = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode & 0o777)
        guard temporary >= 0 else { throw CatalogFailure("无法暂存客户端配置。") }
        defer { unlinkat(fd, name, 0) }
        let handle = FileHandle(fileDescriptor: temporary, closeOnDealloc: true)
        try handle.write(contentsOf: replacement)
        try handle.synchronize(); try handle.close()
        guard try regularFile(at: fd, name: filename) == change.original else { throw CatalogFailure("配置在提交前已变化，请重新审阅。") }
        let flags = change.original == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(fd, name, fd, filename, flags) == 0 else { throw CatalogFailure("无法保存配置，请重新读取。") }
    }
}
