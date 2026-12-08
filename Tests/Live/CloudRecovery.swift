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
        let probe = UUID(), name = CloudTrashClient.probeName(probe)
        print("测试文件", name)
        let item = try await client.createRecoveryProbe(probe)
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
