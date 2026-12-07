import CryptoKit
import Darwin
import Foundation

enum AgentRemoteSkills {
    struct Blob: Hashable {
        let path: String
        let sha: String
        let size: Int
        let executable: Bool
    }
    struct Skill: Hashable, Identifiable {
        let name: String
        let revision: String
        let files: [Blob]
        var repository = "anthropics/skills"
        var folder: String? = nil
        var id: String { repository + "/" + revision + "/" + name }
        var total: Int { files.reduce(0) { $0 + $1.size } }
    }
    struct Download {
        let skill: Skill
        let content: [String: Data]
        var review: String {
            let files = skill.files.map { ($0.executable ? "可执行文件　" : "") + $0.path + "　" + String($0.size) + " B" }
            let body = content["SKILL.md"].map { String(decoding: $0.prefix(3500), as: UTF8.self) } ?? ""
            return skill.repository + " · " + skill.revision + "\n" + files.joined(separator: "\n") + "\n\n" + body
        }
    }

    private static let api = "https://api.github.com/repos/anthropics/skills/git/"
    private static func fetch(_ url: URL, accept: String, limit: Int) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Luma-Skill-Catalog", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let status = response as? HTTPURLResponse, status.statusCode == 200 else { throw CatalogFailure((url.host ?? "目录") + " 请求未成功（HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0) + "）。") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw CatalogFailure("技能文件超过大小限制。") }
            data.append(byte)
        }
        return data
    }
    struct Directory { let skills: [Skill]; let cached: Bool }
    static func catalog(snapshot: URL? = nil) async throws -> Directory {
        do {
            let raw = try await fetch(URL(string: "https://api.github.com/repos/anthropics/skills/commits/main")!,
                                      accept: "application/vnd.github.sha", limit: 256)
            let commit = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard digest(commit) else { throw CatalogFailure("无法识别技能目录版本。") }
            let tree = try await fetch(URL(string: api + "trees/" + commit + "?recursive=1")!, accept: "application/vnd.github+json", limit: 4 * 1024 * 1024)
            return Directory(skills: try parse(tree: tree, commit: commit), cached: false)
        } catch is CancellationError { throw CancellationError() }
        catch {
            var resource = snapshot ?? Bundle.main.url(forResource: "SkillCatalog", withExtension: "json")
            #if SWIFT_PACKAGE
            if resource == nil { resource = Bundle.module.url(forResource: "SkillCatalog", withExtension: "json") }
            #endif
            guard let resource else { throw error }
            let tree = try Data(contentsOf: resource)
            guard let saved = try JSONSerialization.jsonObject(with: tree) as? [String: Any],
                  let commit = saved["commit"] as? String, digest(commit) else { throw error }
            return Directory(skills: try parse(tree: tree, commit: commit), cached: true)
        }
    }
    struct SearchHit: Identifiable, Hashable {
        let id: String
        let title: String
        let source: String
        let slug: String
        var page: URL? {
            guard !id.isEmpty, id.utf8.count <= 300,
                  id.split(separator: "/").allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
            return URL(string: "https://skills.sh")?.appendingPathComponent(id)
        }
        var github: Bool {
            AgentRemoteSkills.githubRepository(source) && AgentToolCatalog.validName(slug) && id == source + "/" + slug
        }
    }

    private static func githubRepository(_ source: String) -> Bool {
        let parts = source.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].utf8.count <= 39, parts[1].utf8.count <= 100 else { return false }
        return parts.enumerated().allSatisfy { i, part in
            !part.isEmpty && part != "." && part != ".." && !part.hasPrefix(".") && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || (i == 1 && ($0 == 95 || $0 == 46))
            }
        }
    }

    static func searchCommunity(_ query: String) async throws -> [SearchHit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...128).contains(term.count) else { throw CatalogFailure("请输入 2 到 128 个字符。") }
        var url = URLComponents(string: "https://skills.sh/api/search")!
        url.queryItems = [URLQueryItem(name: "q", value: term)]
        let data = try await fetch(url.url!, accept: "application/json", limit: 1024 * 1024)
        return try searchHits(data)
    }
    static func searchHits(_ data: Data) throws -> [SearchHit] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["skills"] as? [[String: Any]] else { throw CatalogFailure("无法识别 Skills.sh 搜索结果。") }
        var seen = Set<String>()
        return items.prefix(50).compactMap { item in
            guard let id = item["id"] as? String, let name = item["name"] as? String, let source = item["source"] as? String,
                  !id.isEmpty, id.count <= 300, !name.isEmpty, name.count <= 160, source.count <= 160,
                  ![id, name, source].contains(where: { $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
                  seen.insert(id).inserted else { return nil }
            return SearchHit(id: id, title: name, source: source, slug: String(id.split(separator: "/").last ?? ""))
        }
    }

    static var githubCLI: URL? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }
    // Invoked only from the explicit "use signed-in gh" action. The helper receives
    // fixed GET routes at github.com and never receives any skill or package command.
    private static func authenticatedMetadata(_ path: String, mediaType: String, limit: Int) throws -> Data {
        guard let cli = githubCLI else { throw CatalogFailure("未发现 GitHub CLI。") }
        let process = Process(), pipe = Pipe()
        process.executableURL = cli
        process.arguments = ["api", "--hostname", "github.com", "--method", "GET", "-H", "Accept: " + mediaType, path]
        process.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
                               "GH_HOST":"github.com","GH_PROMPT_DISABLED":"1","GH_NO_UPDATE_NOTIFIER":"1","GH_PAGER":"cat"]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
        defer { timeout.cancel(); try? pipe.fileHandleForReading.close(); if process.isRunning { process.terminate() } }
        var result = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard result.count + chunk.count <= limit else { throw CatalogFailure("GitHub 元数据超过大小上限。") }
            result.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CatalogFailure("GitHub CLI 未返回公开仓库数据，请核对 gh 登录状态或稍后重试。") }
        return result
    }
    static func resolve(_ hit: SearchHit, authenticated: Bool = false) async throws -> Skill {
        guard hit.github else { throw CatalogFailure("可在 Skills.sh 核对这一来源。") }
        let api = URL(string: "https://api.github.com")!, repo = "repos/" + hit.source
        func metadata(_ path: String, accept: String, limit: Int) async throws -> Data {
            if authenticated {
                return try await Task.detached(priority: .utility) { try authenticatedMetadata(path, mediaType: accept, limit: limit) }.value
            }
            guard let url = URL(string: "/" + path, relativeTo: api)?.absoluteURL else { throw CatalogFailure("仓库路径无效。") }
            return try await fetch(url, accept: accept, limit: limit)
        }
        let raw = try await metadata(repo + "/commits/HEAD", accept: "application/vnd.github.sha", limit: 256)
        let commit = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard digest(commit) else { throw CatalogFailure("无法确认 GitHub 提交。") }
        let tree = try await metadata(repo + "/git/trees/" + commit + "?recursive=1", accept: "application/vnd.github+json", limit: 4 * 1024 * 1024)
        return try communitySkill(tree: tree, commit: commit, hit: hit)
    }

    static func communitySkill(tree: Data, commit: String, hit: SearchHit) throws -> Skill {
        guard hit.github, digest(commit), let obj = try JSONSerialization.jsonObject(with: tree) as? [String: Any],
              obj["truncated"] as? Bool == false, let rows = obj["tree"] as? [[String: Any]] else { throw CatalogFailure("GitHub 文件树不完整。") }
        let folders: [[String]] = rows.compactMap { row in
            guard row["mode"] as? String == "100644" || row["mode"] as? String == "100755", let path = row["path"] as? String else { return nil }
            let components = path.components(separatedBy: "/")
            guard components.last == "SKILL.md", components.count == 1 || components.dropLast().last == hit.slug else { return nil }
            return Array(components.dropLast())
        }
        let named = folders.filter { !$0.isEmpty }
        let candidates = named.isEmpty ? folders : named
        guard candidates.count == 1, let path = candidates.first, path.count <= 12,
              path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains(":") && !$0.contains("\\") }) else {
            throw CatalogFailure("无法唯一定位技能目录，可在 Skills.sh 核对来源。")
        }
        let root = path.joined(separator: "/"), prefix = root.isEmpty ? "" : root + "/"
        // Reuse the same bounded blob, file mode and component validation as the curated catalog.
        let subset: [[String: Any]] = rows.compactMap { row in
            guard let full = row["path"] as? String, full.hasPrefix(prefix), full.count > prefix.count else { return nil }
            var result = row
            result["path"] = "skills/" + hit.slug + "/" + String(full.dropFirst(prefix.count))
            return result
        }
        let normalized = try JSONSerialization.data(withJSONObject: ["sha":commit, "truncated":false, "tree":subset])
        guard var skill = try parse(tree: normalized, commit: commit).first else { throw CatalogFailure("来源包超出可核验范围，请打开原始目录查看。") }
        skill.repository = hit.source; skill.folder = root
        return skill
    }
    private static func digest(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func parse(tree: Data, commit: String? = nil) throws -> [Skill] {
        guard let obj = try JSONSerialization.jsonObject(with: tree) as? [String: Any], let revision = obj["sha"] as? String, digest(revision),
              obj["truncated"] as? Bool == false, let rows = obj["tree"] as? [[String: Any]] else { throw CatalogFailure("技能目录不完整。") }
        var groups: [String: [Blob]] = [:], excluded = Set<String>()
        for row in rows {
            guard let path = row["path"] as? String else { continue }
            let parts = path.components(separatedBy: "/")
            guard parts.count >= 3, parts[0] == "skills", AgentToolCatalog.validName(parts[1]), row["type"] as? String != "tree" else { continue }
            let name = parts[1], relative = parts.dropFirst(2)
            guard (row["type"] as? String) == "blob", let mode = row["mode"] as? String, ["100644", "100755"].contains(mode),
                  let hash = row["sha"] as? String, digest(hash), let size = row["size"] as? Int, (0...2_097_152).contains(size),
                  relative.count <= 12, relative.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count < 200 && !$0.contains("\\") && !$0.contains(":") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }) else {
                excluded.insert(name); continue
            }
            groups[name, default: []].append(Blob(path: relative.joined(separator: "/"), sha: hash, size: size, executable: mode == "100755"))
        }
        return groups.compactMap { name, files in
            let keys = Set(files.map { $0.path.precomposedStringWithCanonicalMapping.lowercased() })
            guard !excluded.contains(name), files.contains(where: { $0.path == "SKILL.md" }), files.count <= 160,
                  keys.count == files.count, files.reduce(0, { $0 + $1.size }) <= 8 * 1024 * 1024 else { return nil }
            return Skill(name: name, revision: commit ?? revision, files: files.sorted { $0.path < $1.path })
        }.sorted { $0.name < $1.name }
    }
    static func download(_ skill: Skill) async throws -> Download {
        var content: [String: Data] = [:]
        for blob in skill.files {
            try Task.checkCancellation()
            var url = URL(string: "https://raw.githubusercontent.com")!.appendingPathComponent(skill.repository).appendingPathComponent(skill.revision)
            let folder = skill.folder ?? ("skills/" + skill.name)
            if !folder.isEmpty { url.appendPathComponent(folder) }
            url.appendPathComponent(blob.path)
            let bytes = try await fetch(url, accept: "application/octet-stream", limit: blob.size + 1)
            guard matches(bytes, blob) else { throw CatalogFailure("Git blob 内容核验失败。") }
            content[blob.path] = bytes
        }
        if skill.folder != nil {
            guard let data = content["SKILL.md"], let text = String(data: data, encoding: .utf8),
                  let name = declaredName(text), name == skill.name else { throw CatalogFailure("SKILL.md 声明的名称与 Skills.sh 条目不一致。") }
        }
        return Download(skill: skill, content: content)
    }
    static func declaredName(_ markdown: String) -> String? {
        let lines = markdown.components(separatedBy: .newlines)
        guard lines.first == "---", let end = lines.indices.dropFirst().prefix(200).first(where: { lines[$0] == "---" }) else { return nil }
        let names = lines[1..<end].filter { $0.hasPrefix("name:") }
        guard names.count == 1 else { return nil }
        var value = String(names[0].dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.first == value.last, value.first == "'" || value.first == "\"" {
            value.removeFirst(); value.removeLast()
        }
        return value
    }
    static func matches(_ data: Data, _ blob: Blob) -> Bool {
        guard data.count == blob.size else { return false }
        var hash = Insecure.SHA1()
        hash.update(data: Data(("blob " + String(data.count) + "\0").utf8))
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == blob.sha
    }

    static func cached(_ skill: Skill, library: URL) -> URL {
        library.appending(path: skill.revision).appending(path: skill.name)
    }
    static func save(_ download: Download, library: URL) throws -> URL {
        let fm = FileManager.default, destination = cached(download.skill, library: library), parent = destination.deletingLastPathComponent()
        guard digest(download.skill.revision), AgentToolCatalog.validName(download.skill.name) else { throw CatalogFailure("技能标识无效。") }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard parent.resolvingSymlinksInPath().path == parent.standardizedFileURL.path else { throw CatalogFailure("技能存储目录包含链接。") }
        let temp = parent.appending(path: "." + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        for entry in download.skill.files {
            guard let bytes = download.content[entry.path], matches(bytes, entry) else { throw CatalogFailure("技能文件核验失败。") }
            let path = temp.appending(path: entry.path)
            guard path.standardizedFileURL.path.hasPrefix(temp.path + "/") else { throw CatalogFailure("技能文件路径无效。") }
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: path, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: entry.executable ? 0o700 : 0o600], ofItemAtPath: path.path)
        }
        _ = try AgentToolCatalog.skillPreview(temp)
        if renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
        guard errno == EEXIST, destination.resolvingSymlinksInPath().path == destination.path else { throw CatalogFailure("无法保存已核验技能。") }
        // Reuse only a complete unmodified immutable revision, including its file set.
        guard let entries = fm.enumerator(at: destination, includingPropertiesForKeys: [.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey]) else { throw CatalogFailure("无法核验已有技能包。") }
        var expected = Dictionary(uniqueKeysWithValues: download.skill.files.map { ($0.path, $0) })
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CatalogFailure("已有技能包包含符号链接。") }
            if values.isDirectory == true { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents.dropFirst(destination.standardizedFileURL.resolvingSymlinksInPath().pathComponents.count).joined(separator: "/")
            guard values.isRegularFile == true, let blob = expected.removeValue(forKey: path) else { throw CatalogFailure("已有技能包包含额外文件。") }
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard (attrs[.size] as? NSNumber)?.intValue == blob.size, matches(try Data(contentsOf: url), blob) else { throw CatalogFailure("已有技能包的文件已变更。") }
        }
        guard expected.isEmpty else { throw CatalogFailure("已有技能包缺少文件。") }
        return destination
    }
}
