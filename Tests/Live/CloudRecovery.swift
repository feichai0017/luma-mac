import Foundation

/// Opt-in acceptance against a disposable account. Only a newly created unique marker can enter the recovery path.
@main struct LiveCloudRecovery {
    static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data(("验收未通过。若已创建测试文件，可按输出的名称在云盘核对。 " + ((error as? CloudTrashError)?.localizedDescription ?? "请求失败。") + "\n").utf8)); exit(1) }
    }
    static func run() async throws {
        guard CommandLine.arguments.count == 2,
              let provider = ["google": CloudTrashProvider.google, "onedrive": .microsoft, "dropbox": .dropbox][CommandLine.arguments[1]],
              let credential = readLine(), !credential.isEmpty, credential.utf8.count <= 32768 else { throw CloudTrashError.invalid }
        let client = CloudTrashClient(provider: provider, token: credential)
        let owner = try await client.identity()
        guard owner.supportsRestore else { throw CloudTrashError.unsupported }
        let name = "luma-recovery-check-" + UUID().uuidString.lowercased() + ".txt"
        print("测试文件", name)
        let id: String
        switch provider {
        case .google:
            let url = try client.url(["drive", "v3", "files"], query: [.init(name: "fields", value: "id,name")])
            let (created, _) = try await client.call("POST", url, body: ["name": name, "mimeType": "text/plain"])
            guard created["name"] as? String == name, let fileID = created["id"] as? String else { throw CloudTrashError.invalid }
            id = fileID
        case .dropbox, .microsoft:
            let endpoint = provider == .dropbox ? "https://content.dropboxapi.com/2/files/upload"
                : "https://graph.microsoft.com/v1.0/me/drive/root:/" + name + ":/content?%40microsoft.graph.conflictBehavior=fail"
            var req = URLRequest(url: URL(string: endpoint)!)
            req.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data()
            if provider == .dropbox {
                req.httpMethod = "POST"
                let args: [String: Any] = ["path": "/" + name, "mode": "add", "autorename": false, "strict_conflict": true]
                req.setValue(String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self), forHTTPHeaderField: "Dropbox-API-Arg")
            } else {
                req.httpMethod = "PUT"
                req.setValue("*", forHTTPHeaderField: "If-None-Match")
            }
            let reply = try await client.send(req)
            guard reply.status == (provider == .dropbox ? 200 : 201),
                  let created = try JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
                  created["name"] as? String == name, let fileID = created["id"] as? String else { throw CloudTrashError.uncertain }
            id = fileID
        }
        let (item, _) = try await client.metadata(id)
        guard item.id == id, item.name == name, item.bytes == 0, item.mayTrash, !item.folder, !item.trashed else { throw CloudTrashError.changed }
        try await client.checkIdentity(owner)
        try await client.trash(item)
        var receipt = CloudTrashReceipt(owner: owner, item: item, phase: .trashed)
        guard try await client.reconcile(receipt) == .trashed else { throw CloudTrashError.uncertain }
        try await client.checkIdentity(owner)
        let restored = try await client.restore(receipt) { receipt.stagedID = $0 }
        let (checked, _) = try await client.metadata(restored)
        guard checked.name == name, checked.parent == item.parent, !checked.trashed, checked.bytes == 0 else { throw CloudTrashError.uncertain }
        print("PASS", provider.rawValue, owner.driveType, ProcessInfo.processInfo.operatingSystemVersionString, "已核实回收与恢复。测试文件保留在原位。")
    }
}
