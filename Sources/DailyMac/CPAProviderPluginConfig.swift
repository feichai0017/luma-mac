import Foundation

struct CPAPluginIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum CPAProviderPluginConfig {
    static let registry = "https://raw.githubusercontent.com/router-for-me/CLIProxyAPI-Plugins-Store/main/registry.json"

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$"#, options: .regularExpression) == id.startIndex..<id.endIndex && !id.isEmpty
    }

    private static func url(_ root: URL) -> URL { root.appendingPathComponent("provider-plugin-configs.json") }

    private static func read(_ root: URL) throws -> [String: Any] {
        let file = url(root)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let props = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard props.isRegularFile == true, props.isSymbolicLink == false, let size = props.fileSize, size < 4 << 20,
              let map = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              map.count <= 256, map.allSatisfy({ key, value in
                  (value as? [String: Any]).map { validManifest($0, id: key) } == true
              }) else { throw CPAPluginIssue("托管插件记录无法核对。") }
        return map
    }

    static func validManifest(_ manifest: [String: Any], id: String) -> Bool {
        validID(id) && manifest["id"] as? String == id && manifest["source-id"] as? String == "official" && manifest["source-url"] as? String == registry
    }

    static func save(_ manifest: [String: Any]?, id: String, root: URL) throws {
        var map = try read(root)
        if let manifest {
            guard validManifest(manifest, id: id) else { throw CPAPluginIssue("该插件的安装来源无法核对。") }
            map[id] = manifest
        } else { map.removeValue(forKey: id) }
        let data = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
        guard map.count <= 256, data.count < 4 << 20 else { throw CPAPluginIssue("托管插件记录过大。") }
        try data.write(to: url(root), options: .atomic)
    }

    // JSON flow mappings are valid YAML. Only the verified plugin manifests enter
    // this template. Listener settings, credentials and other top-level keys are generated afresh.
    static func section(in root: URL) throws -> String {
        let manifests = try read(root)
        let configs = manifests.mapValues { ["enabled": true, "store": $0] as [String: Any] }
        let plugins: [String: Any] = ["enabled": true, "dir": root.appendingPathComponent("provider-plugins").path, "configs": configs]
        let data = try JSONSerialization.data(withJSONObject: plugins, options: [.sortedKeys, .withoutEscapingSlashes])
        return "\nplugins: " + String(decoding: data, as: UTF8.self) + "\n"
    }
}
