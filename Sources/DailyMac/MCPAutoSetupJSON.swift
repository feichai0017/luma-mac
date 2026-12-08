import Foundation

/// Changes one object member in place. Foundation validates the document, while byte
/// ranges let us preserve user formatting, JSONC comments and unrelated numeric values.
struct MCPAutoSetupJSON {
    private let bytes: [UInt8]
    private let jsonc: Bool

    init(_ data: Data, jsonc: Bool) throws {
        self.bytes = Array(data)
        self.jsonc = jsonc
        _ = try Self.object(data, jsonc: jsonc)
    }

    private static func object(_ data: Data, jsonc: Bool) throws -> NSDictionary {
        guard let dictionary = try JSONSerialization.jsonObject(with: data, options: jsonc ? [.json5Allowed] : []) as? NSDictionary else {
            throw CatalogFailure("配置的顶层需要是 JSON 对象。")
        }
        return dictionary
    }

    private struct Member {
        let name: String
        let start: Int
        let value: Range<Int>
        let comma: Int?
    }

    private func skipTrivia(_ p: inout Int) {
        while p < bytes.count {
            if [9,10,13,32].contains(bytes[p]) { p += 1; continue }
            guard jsonc, p + 1 < bytes.count, bytes[p] == 47 else { return }
            if bytes[p+1] == 47 {
                p += 2
                while p < bytes.count, bytes[p] != 10 && bytes[p] != 13 { p += 1 }
            } else if bytes[p+1] == 42 {
                p += 2
                while p + 1 < bytes.count && !(bytes[p] == 42 && bytes[p+1] == 47) { p += 1 }
                p = min(bytes.count, p + 2)
            } else { return }
        }
    }

    private func stringEnd(_ p: inout Int) throws {
        guard p < bytes.count, bytes[p] == 34 else { throw CatalogFailure("需要带双引号的 JSON 配置键。") }
        p += 1
        while p < bytes.count {
            let b = bytes[p]; p += 1
            if b == 34 { return }
            if b == 92 { p += 1 }
        }
        throw CatalogFailure("配置中的字符串没有结束。")
    }

    private func valueEnd(_ p: inout Int) throws {
        guard p < bytes.count else { throw CatalogFailure("配置缺少字段值。") }
        if bytes[p] == 34 { try stringEnd(&p); return }
        if bytes[p] == 123 || bytes[p] == 91 {
            var depth = 0
            repeat {
                skipTrivia(&p)
                guard p < bytes.count else { throw CatalogFailure("配置对象未结束。") }
                switch bytes[p] {
                case 34: try stringEnd(&p); continue
                case 39: throw CatalogFailure("仅支持标准 JSON 字符串及 JSONC 注释。")
                case 123,91: depth += 1
                case 125,93: depth -= 1
                default: break
                }
                p += 1
            } while depth > 0
        } else {
            let start = p
            while p < bytes.count && ![9,10,13,32,44,47,93,125].contains(bytes[p]) { p += 1 }
            guard p > start else { throw CatalogFailure("无法解析配置值。") }
        }
    }

    private func members(at opening: Int) throws -> [Member] {
        guard opening < bytes.count, bytes[opening] == 123 else { throw CatalogFailure("MCP 配置段已有其他格式。") }
        var p = opening + 1, result = [Member](), names = Set<String>()
        while p < bytes.count {
            skipTrivia(&p)
            if p < bytes.count, bytes[p] == 125 { return result }
            let start = p
            try stringEnd(&p)
            let name = try JSONDecoder().decode(String.self, from: Data(bytes[start..<p]))
            guard names.insert(name).inserted else { throw CatalogFailure("配置包含重复的键，需先在客户端核对。") }
            skipTrivia(&p)
            guard p < bytes.count, bytes[p] == 58 else { throw CatalogFailure("配置字段未分隔。") }
            p += 1; skipTrivia(&p)
            let lower = p
            try valueEnd(&p)
            let upper = p
            skipTrivia(&p)
            let comma: Int? = p < bytes.count && bytes[p] == 44 ? p : nil
            result.append(.init(name: name, start: start, value: lower..<upper, comma: comma))
            if comma != nil { p += 1 }
        }
        throw CatalogFailure("配置对象无法读取。")
    }

    struct Edit {
        let managed: Bool
        let conflict: Bool
        let replacement: Data?
    }

    func edit(path: [String], entry: [String: Any], remove: Bool) throws -> Edit {
        var opening = 0
        skipTrivia(&opening)
        for (i, key) in path.enumerated() {
            let rows = try members(at: opening)
            guard let index = rows.firstIndex(where: { $0.name == key }) else {
                guard !remove else { return .init(managed: false, conflict: false, replacement: nil) }
                var leaf: Any = entry
                for name in path[(i + 1)...].reversed() { leaf = [name: leaf] }
                let fragment = try JSONSerialization.data(withJSONObject: [key: leaf], options: [.sortedKeys,.withoutEscapingSlashes])
                var output = bytes
                // Prepend to avoid disturbing trailing commas or comments on previously last members.
                let addition = Array(fragment.dropFirst().dropLast()) + (rows.isEmpty ? [] : [44])
                output.insert(contentsOf: addition, at: opening + 1)
                let data = Data(output)
                _ = try Self.object(data, jsonc: jsonc)
                return .init(managed: false, conflict: false, replacement: data)
            }
            let row = rows[index]
            if i + 1 < path.count { opening = row.value.lowerBound; continue }
            guard let existing = try? Self.object(Data(bytes[row.value]), jsonc: jsonc), existing.isEqual(to: entry) else {
                return .init(managed: false, conflict: true, replacement: nil)
            }
            guard remove else { return .init(managed: true, conflict: false, replacement: nil) }
            var output = bytes
            // Remove only our key and a comma. Comments between entries stay where the user put them.
            if let comma = row.comma { output.remove(at: comma) }
            output.removeSubrange(row.start..<row.value.upperBound)
            if row.comma == nil, index > 0, let preceding = rows[index-1].comma { output.remove(at: preceding) }
            let data = Data(output)
            _ = try Self.object(data, jsonc: jsonc)
            return .init(managed: true, conflict: false, replacement: data)
        }
        throw CatalogFailure("找不到 MCP 配置键。")
    }
}
