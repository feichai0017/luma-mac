import CryptoKit
import Darwin
import Foundation

struct MaintenanceRuleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Version one is a flat YAML mapping. The parser intentionally accepts only the
/// scalar syntax this format needs; unknown syntax is rejected, never interpreted.
struct MaintenanceRule: Equatable, Identifiable {
    enum Mode: String { case inspect, review }

    let id: String
    let product: String
    let path: String
    let mode: Mode
    let minimumAgeHours: Int
    let source: String?
    let revision: String?
    let digest: String
    let rendererCache: Bool
    static let byteLimit = 16_384
    static let example = """
    version: 1
    id: codex-renderer-shaders
    product: codex
    path: Library/Application Support/Codex/DawnGraphiteCache
    mode: review
    minimumAgeHours: 72
    """

    var artifactRule: AgentArtifactRule { .init(path, .cache, recyclable: mode == .review) }

    init(document: String) throws {
        let input = Data(document.utf8)
        guard !input.isEmpty, input.count <= Self.byteLimit else { throw MaintenanceRuleError("规则文件需为非空 UTF-8 文本，最大 16 KiB。") }
        let fields = try Self.fields(document)
        guard fields["version"] == "1" else { throw MaintenanceRuleError("version 必须为 1。") }
        guard let id = fields["id"], id.range(of: #"^[a-z][a-z0-9-]{0,63}$"#, options: .regularExpression) != nil else {
            throw MaintenanceRuleError("id 需以小写字母开头，最多 64 个小写字母、数字或连字符。")
        }
        guard let product = fields["product"], let owner = AgentProductRule.all.first(where: { $0.id == product }) else {
            throw MaintenanceRuleError("product 需使用栖光支持的 Agent ID。")
        }
        guard let path = fields["path"], let renderer = Self.checkPath(path, owner: owner) else {
            throw MaintenanceRuleError("path 需位于该 Agent 的专属缓存范围，不支持通配符、上级路径或已内置的目录。")
        }
        guard let mode = fields["mode"].flatMap(Mode.init(rawValue:)) else { throw MaintenanceRuleError("mode 需为 inspect 或 review。") }
        let ageText = fields["minimumAgeHours"] ?? "24"
        guard ageText.allSatisfy({ $0.isASCII && $0.isNumber }), let age = Int(ageText), (24...8760).contains(age) else {
            throw MaintenanceRuleError("minimumAgeHours 需为 24 至 8760 的整数。")
        }
        if let source = fields["source"] {
            guard source.utf8.count <= 350, let url = URLComponents(string: source), url.scheme == "https",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                throw MaintenanceRuleError("source 需为不含凭据、查询串或片段的 HTTPS 来源地址。")
            }
        }
        if let revision = fields["revision"] {
            guard fields["source"] != nil, [40, 64].contains(revision.count), revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw MaintenanceRuleError("revision 需配合 source 使用，并填写完整的小写提交哈希。")
            }
        }
        self.id = id; self.product = product; self.path = path; self.mode = mode
        self.minimumAgeHours = age; self.rendererCache = renderer
        self.source = fields["source"]; self.revision = fields["revision"]
        self.digest = SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }

    static func readDocument(at url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw MaintenanceRuleError("无法打开所选 YAML 文件。") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, (1...Int64(byteLimit)).contains(st.st_size),
              let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: byteLimit + 1),
              data.count <= byteLimit, let value = String(data: data, encoding: .utf8) else {
            throw MaintenanceRuleError("请选择不超过 16 KiB 的 UTF-8 规则文件。")
        }
        return value
    }

    private static func fields(_ document: String) throws -> [String: String] {
        let known = Set(["version", "id", "product", "path", "mode", "minimumAgeHours", "source", "revision"])
        var result: [String: String] = [:]
        let normalized = document.replacingOccurrences(of: "\r\n", with: "\n")
        for (index, line) in normalized.components(separatedBy: "\n").enumerated() {
            func invalid() -> MaintenanceRuleError { MaintenanceRuleError("第 \(index + 1) 行需使用字段名和单行值；不支持重复字段或嵌套。") }
            guard line.utf8.count <= 1024, !line.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw invalid() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard line.first != " ", let split = line.firstIndex(of: ":") else { throw invalid() }
            let key = String(line[..<split])
            let raw = line[line.index(after: split)...]
            guard raw.first == " ", known.contains(key), result[key] == nil else { throw invalid() }
            var value = raw.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") {
                guard let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) else { throw invalid() }
                value = decoded
            } else {
                if let comment = value.range(of: " #") { value = String(value[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces) }
                guard let first = value.first, !"-?:,[]{}#&*!|>'%@`".contains(first), !value.contains(": ") else { throw invalid() }
            }
            guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw invalid() }
            result[key] = value
        }
        return result
    }

    // Explicit generated renderer caches are rebuildable by Chromium. A custom
    // subdirectory of Library/Caches additionally needs the producer's CACHEDIR.TAG
    // before it can be offered for recovery. The rule author cannot opt out.
    private static func checkPath(_ path: String, owner: AgentProductRule) -> Bool? {
        guard path.utf8.count <= 360 else { return nil }
        let parts = path.components(separatedBy: "/")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@._- ")
        guard parts.count <= 12, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".")
            && $0 == $0.trimmingCharacters(in: .whitespaces) && $0.utf8.count <= 100 && $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }
        let rendererLeaves = ["DawnGraphiteCache", "DawnWebGPUCache", "GrShaderCache", "ShaderCache"]
        if rendererLeaves.contains(parts.last ?? ""), owner.home.contains(where: { rule in
            rule.recyclable && rule.path.hasSuffix("/GPUCache") && String(rule.path.dropLast("/GPUCache".count)) == parts.dropLast().joined(separator: "/")
        }) { return true }
        guard parts.count >= 4, Array(parts.prefix(3)) == ["Library", "Caches", owner.id] else { return nil }
        return false
    }

    func evidence(in home: URL) -> Bool {
        if rendererCache { return true }
        let dir = AgentArtifactFiles.openDir(home, components: path.split(separator: "/"))
        guard dir >= 0 else { return false }
        defer { close(dir) }
        let fd = openat(dir, "CACHEDIR.TAG", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var node = stat()
        let expected = Array("Signature: 8a477f597d28d172789f06886806bc55".utf8)
        guard fstat(fd, &node) == 0, node.st_mode & S_IFMT == S_IFREG, node.st_uid == getuid(),
              node.st_nlink == 1, node.st_flags & 0x40000000 == 0 else { return false }
        var data = [UInt8](repeating: 0, count: expected.count)
        return read(fd, &data, data.count) == data.count && data == expected
    }
}
