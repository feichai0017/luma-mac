import Combine
import Darwin
import Foundation
import Security

/// Receipts contain operation state and location only. Credentials live separately in Keychain.
struct CloudTrashJournal {
    let url: URL
    init(url: URL = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appending(path:"Luma/CloudRecovery/receipts.json")) { self.url = url }
    // Covers the full network operation across multiple running copies of Luma.
    // The separate short-held journal lock still allows atomic checkpoint saves.
    func lease() throws -> Int32 {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard dir.resolvingSymlinksInPath().standardizedFileURL.path == dir.standardizedFileURL.path else { throw CloudTrashError.journal }
        let fd = open(dir.appending(path:".operation").path,O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw CloudTrashError.journal }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { close(fd); throw CloudTrashError.journal }
        return fd
    }
    func read() throws -> [CloudTrashReceipt] {
        if !FileManager.default.fileExists(atPath:url.path) { return [] }
        let attr = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard attr.isRegularFile == true, attr.isSymbolicLink == false, (attr.fileSize ?? Int.max) < 8_000_000 else { throw CloudTrashError.journal }
        return try JSONDecoder().decode([CloudTrashReceipt].self,from:Data(contentsOf:url))
    }
    func record(_ row: CloudTrashReceipt, replacing prior: CloudTrashReceipt?) throws -> [CloudTrashReceipt] {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard dir.resolvingSymlinksInPath().standardizedFileURL.path == dir.standardizedFileURL.path else { throw CloudTrashError.journal }
        let lock = open(dir.appending(path:".lock").path,O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard lock >= 0 else { throw CloudTrashError.journal }
        defer { close(lock) }
        guard flock(lock,LOCK_EX | LOCK_NB) == 0 else { throw CloudTrashError.journal }
        defer { flock(lock,LOCK_UN) }
        var records = try read()
        guard records.first(where:{ $0.id == row.id }) == prior else { throw CloudTrashError.journal }
        if let i = records.firstIndex(where:{ $0.id == row.id }) { records[i] = row }
        else {
            guard !records.contains(where:{ $0.owner.stableID == row.owner.stableID && $0.item.id == row.item.id && [.restorePending,.trashPending].contains($0.phase) }) else { throw CloudTrashError.uncertain }
            records.insert(row,at:0)
        }
        let data = try JSONEncoder().encode(records)
        guard dir.resolvingSymlinksInPath().standardizedFileURL.path == dir.standardizedFileURL.path, data.count < 8_000_000 else { throw CloudTrashError.journal }
        try data.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        return records
    }
}

struct CloudTrashCredential: Codable {
    let token: String
    var refresh: String?
    var expires: Date?
    var clientID: String?
    var clientSecret: String?
}

struct CloudTrashTokenStore {
    private func query(_ owner: CloudTrashIdentity) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"org.lumaworkbench.cloud-recovery",
         kSecAttrAccount as String:owner.provider.rawValue + ":" + owner.key,kSecAttrSynchronizable as String:false]
    }
    func save(_ credential: CloudTrashCredential, owner: CloudTrashIdentity) throws {
        let attrs: [String:Any] = [kSecValueData as String:try JSONEncoder().encode(credential),kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let q = query(owner)
        let status = SecItemUpdate(q as CFDictionary,attrs as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(q.merging(attrs) { _,v in v } as CFDictionary,nil) == errSecSuccess else { throw CloudTrashError.invalid }
        } else if status != errSecSuccess { throw CloudTrashError.invalid }
    }
    func read(_ owner: CloudTrashIdentity) throws -> CloudTrashCredential {
        var q = query(owner); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var data: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&data) == errSecSuccess, let bytes = data as? Data else { throw CloudTrashError.invalid }
        return try JSONDecoder().decode(CloudTrashCredential.self,from:bytes)
    }
    func remove(_ owner: CloudTrashIdentity) throws {
        let code = SecItemDelete(query(owner) as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw CloudTrashError.invalid }
    }
}

@MainActor final class CloudTrashStore: ObservableObject {
    static let shared = CloudTrashStore()
    @Published private(set) var saved: [CloudTrashIdentity] = []
    @Published private(set) var owner: CloudTrashIdentity?
    @Published private(set) var entries: [CloudTrashEntry] = []
    @Published private(set) var folders: [CloudTrashEntry] = []
    @Published private(set) var records: [CloudTrashReceipt] = []
    @Published private(set) var hasMore = false
    @Published private(set) var browsingTrash = false
    @Published private(set) var busy = false
    @Published private(set) var feedback = ""
    private var cursor: String?
    private var client: CloudTrashClient?
    private let journal: CloudTrashJournal, vault = CloudTrashTokenStore()
    private var loadedJournal = false
    private let defaults: UserDefaults
    private let clientFactory: (CloudTrashProvider,String) -> CloudTrashClient
    private let savedKey = "cloudRecovery.accounts.v1"
    init(journal:CloudTrashJournal = .init(),defaults:UserDefaults = .standard,
         factory:@escaping (CloudTrashProvider,String)->CloudTrashClient = { CloudTrashClient(provider:$0,token:$1) }) {
        self.journal = journal; self.defaults = defaults; clientFactory = factory
        saved = defaults.data(forKey:savedKey).flatMap { try? JSONDecoder().decode([CloudTrashIdentity].self,from:$0) } ?? []
    }
    func run(errorContext: String = "", _ action: @escaping () async throws -> Void) {
        guard !busy else { return }; busy = true; feedback = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch { feedback = errorContext + ((error as? CloudTrashError)?.localizedDescription ?? "操作未完成。请核对网络、授权或本机操作记录。") }
        }
    }
    func connect(_ provider: CloudTrashProvider, token: String, remember: Bool, expected: CloudTrashIdentity? = nil, credential: CloudTrashCredential? = nil) async throws {
        guard !token.isEmpty, token.utf8.count <= 32_768, !token.unicodeScalars.contains(where:CharacterSet.whitespacesAndNewlines.contains) else { throw CloudTrashError.invalid }
        let candidate = clientFactory(provider,token)
        let identity = try await candidate.identity()
        if let expected, identity.key != expected.key || provider != expected.provider { throw CloudTrashError.wrongAccount }
        if remember {
            try vault.save(credential ?? .init(token:token),owner:identity)
            saved.removeAll { $0.provider == provider && $0.key == identity.key }; saved.append(identity)
            defaults.set(try JSONEncoder().encode(saved),forKey:savedKey)
        }
        client = candidate; owner = identity
        entries = []; folders = []; hasMore = false; cursor = nil; browsingTrash = false
        do { records = try journal.read(); loadedJournal = true }
        catch { loadedJournal = false; records = []; throw CloudTrashError.journal }
        try await browse()
    }
    func reconnect(_ identity: CloudTrashIdentity) async throws {
        var credential = try vault.read(identity)
        #if !LUMA_STORE
        if let refresh = credential.refresh, let clientID = credential.clientID, (credential.expires ?? .distantPast).timeIntervalSinceNow < 60 {
            let config = CloudTrashOAuthSettings(provider:identity.provider,clientID:clientID,clientSecret:credential.clientSecret ?? "")
            credential = try await config.exchange(refresh:refresh)
            try await connect(identity.provider,token:credential.token,remember:true,expected:identity,credential:credential)
            return
        }
        #endif
        try await connect(identity.provider,token:credential.token,remember:false,expected:identity)
    }
    func disconnect() {
        client = nil; owner = nil; entries = []; folders = []; cursor = nil; hasMore = false; feedback = ""
    }
    func forget(_ identity: CloudTrashIdentity) throws {
        try vault.remove(identity); saved.removeAll { $0.provider == identity.provider && $0.key == identity.key }
        defaults.set(try JSONEncoder().encode(saved),forKey:savedKey)
    }

    func browse(into folder: CloudTrashEntry? = nil, up: Bool = false, more: Bool = false, trash: Bool? = nil) async throws {
        guard let client else { throw CloudTrashError.wrongAccount }
        var trail = folders
        if let folder { guard folder.folder && entries.contains(folder) else { throw CloudTrashError.changed }; trail.append(folder) }
        if up && !trail.isEmpty { trail.removeLast() }
        let targetTrash = trash ?? browsingTrash
        if let trash, trash != browsingTrash { trail = [] }
        if more && cursor == nil { return }
        let page = try await client.list(parent:trail.last?.id,cursor:more ? cursor : nil,trash:targetTrash)
        var list = more ? entries : [], seen = Set(list.map(\.id))
        list.append(contentsOf:page.rows.filter { seen.insert($0.id).inserted })
        entries = list; folders = trail; browsingTrash = targetTrash; cursor = page.cursor; hasMore = page.cursor != nil
    }
    private func save(_ record: CloudTrashReceipt) throws {
        guard loadedJournal else { throw CloudTrashError.journal }
        records = try journal.record(record,replacing:records.first { $0.id == record.id })
    }
    var accountRecords: [CloudTrashReceipt] { records.filter { $0.owner.key == owner?.key && $0.owner.provider == owner?.provider } }
    func move(_ chosen: [CloudTrashEntry]) async throws {
        guard let owner, let client, !chosen.isEmpty, chosen.count <= 100, Set(chosen.map(\.id)).count == chosen.count,
              chosen.allSatisfy({ entries.contains($0) && $0.mayTrash && !$0.folder && !$0.trashed }) else { throw CloudTrashError.changed }
        let lock = try journal.lease(); defer { close(lock) }
        try await client.checkIdentity(owner)
        var count = 0
        for item in chosen {
            _ = try await trashWithReceipt(item, client: client, owner: owner)
            entries.removeAll { $0.id == item.id }
            count += 1
        }
        feedback = "已将 \(count) 项移入云端回收站。"
    }
    private func trashWithReceipt(_ item: CloudTrashEntry, client: CloudTrashClient, owner: CloudTrashIdentity) async throws -> CloudTrashReceipt {
        if accountRecords.contains(where: { $0.item.id == item.id && [.trashPending, .restorePending].contains($0.phase) }) {
            throw CloudTrashError.uncertain
        }
        var record = CloudTrashReceipt(owner: owner, item: item, phase: .trashPending)
        try save(record)
        do {
            try await client.trash(item)
            record.phase = .trashed
            try save(record)
            return record
        } catch {
            record.detail = (error as? CloudTrashError)?.localizedDescription ?? CloudTrashError.uncertain.localizedDescription
            try save(record)
            throw error
        }
    }

    func verifyRecovery(probe: UUID, expected: CloudTrashIdentity) async throws {
        guard let owner, owner == expected, let client else { throw CloudTrashError.wrongAccount }
        guard owner.supportsRestore else { throw CloudTrashError.unsupported }
        guard loadedJournal else { throw CloudTrashError.journal }
        let lock = try journal.lease()
        defer { close(lock) }
        try await client.checkIdentity(owner)
        let item = try await client.createRecoveryProbe(probe)
        try await client.checkIdentity(owner)
        let record = try await trashWithReceipt(item, client: client, owner: owner)
        guard try await client.reconcile(record) == .trashed else { throw CloudTrashError.uncertain }
        try await client.checkIdentity(owner)
        try await restoreWithReceipt(record, client: client, verifyProbe: true)
        feedback = "已核实回收和恢复。测试文件留在原位：" + item.name
    }

    func recover(_ receipt: CloudTrashReceipt) async throws {
        guard let owner, let client, accountRecords.contains(receipt), [.trashed,.restorePending].contains(receipt.phase) else { throw CloudTrashError.changed }
        let lock = try journal.lease(); defer { close(lock) }
        try await client.checkIdentity(owner)
        try await restoreWithReceipt(receipt, client: client)
    }

    private func restoreWithReceipt(_ receipt: CloudTrashReceipt, client: CloudTrashClient, verifyProbe: Bool = false) async throws {
        var row = receipt
        row.phase = .restorePending; try save(row)
        do {
            let restoredID = try await client.restore(row) { id in row.stagedID = id; try self.save(row) }
            row.restoredID = restoredID
            if verifyProbe {
                let (verified, _) = try await client.metadata(restoredID)
                guard verified.id == restoredID, verified.name == row.item.name, verified.parent == row.item.parent,
                      verified.bytes == 0, !verified.folder, !verified.trashed else { throw CloudTrashError.uncertain }
            }
            row.phase = .restored; row.detail = ""; try save(row)
            entries.removeAll { $0.trashed && $0.id == row.item.id }; feedback = "已恢复文件。"
        } catch {
            row.detail = (error as? CloudTrashError)?.localizedDescription ?? CloudTrashError.uncertain.localizedDescription
            try save(row); throw error
        }
    }
    func recoverListed(_ entry: CloudTrashEntry) async throws {
        guard let owner, owner.provider == .google, browsingTrash, entry.trashed, entry.mayTrash, !entry.folder, entries.contains(entry) else { throw CloudTrashError.changed }
        if let prior = accountRecords.first(where:{ $0.item.id == entry.id && [.trashed,.restorePending].contains($0.phase) }) { try await recover(prior); return }
        let row = CloudTrashReceipt(owner:owner,item:entry,phase:.trashed); try save(row); try await recover(row)
    }
    func reconcile(_ receipt: CloudTrashReceipt) async throws {
        guard let client, let owner, accountRecords.contains(receipt) else { throw CloudTrashError.changed }
        let lock = try journal.lease(); defer { close(lock) }
        try await client.checkIdentity(owner)
        var row = receipt
        if row.stagedID != nil && row.phase == .restorePending {
            // Check the staged object first; retain its ID for a retry of the final move.
            let phase = try await client.reconcile(row)
            if phase == .restored { row.phase = .restored }
        } else { row.phase = try await client.reconcile(row) }
        row.detail = ""; try save(row); feedback = "已核对服务端状态。"
    }
}
