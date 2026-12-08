import Foundation

struct CloudTrashReceipt: Identifiable, Codable, Equatable {
    enum Phase: String, Codable { case trashPending, trashed, restorePending, restored, unchanged }
    let id: UUID
    let owner: CloudTrashIdentity
    let item: CloudTrashEntry
    let date: Date
    var phase: Phase
    var stagedID: String?
    var restoredID: String?
    var detail = ""

    init(owner: CloudTrashIdentity, item: CloudTrashEntry, phase: Phase) {
        id = UUID(); self.owner = owner; self.item = item; date = Date(); self.phase = phase
    }
    var stagingPath: String {
        (item.parent == "/" ? "" : item.parent) + "/.luma-recovery-" + id.uuidString.lowercased()
    }
}

extension CloudTrashClient {
    func checkIdentity(_ expected: CloudTrashIdentity) async throws {
        let actual = try await identity()
        guard expected.provider == provider, actual.key == expected.key else { throw CloudTrashError.wrongAccount }
    }

    private func optionalMetadata(_ id: String) async throws -> CloudTrashEntry? {
        do { return try await metadata(id).0 }
        catch CloudTrashError.notFound { return nil }
    }

    func reconcile(_ receipt: CloudTrashReceipt) async throws -> CloudTrashReceipt.Phase {
        let item = receipt.item
        if let live = try await optionalMetadata(item.id) {
            guard live.id == item.id else { throw CloudTrashError.uncertain }
            if live.trashed { return .trashed }
            if receipt.phase == .restorePending || receipt.phase == .restored {
                guard live.name == item.name && live.parent == item.parent else { throw CloudTrashError.uncertain }
                if provider == .dropbox && live.hash != item.hash { throw CloudTrashError.uncertain }
                return .restored
            }
            return .unchanged
        }
        if provider == .dropbox {
            if let atPath = try await optionalMetadata(item.path), atPath.id == receipt.stagedID || atPath.id == receipt.restoredID,
               atPath.hash == item.hash { return .restored }
            let (revs,_) = try await call("POST",url(["2","files","list_revisions"]),body:["path":item.id,"mode":"id","limit":100])
            if revs["is_deleted"] as? Bool == true, revs["server_deleted"] as? String != nil, let entries = revs["entries"] as? [Object],
               entries.contains(where:{ $0["id"] as? String == item.id && $0["rev"] as? String == item.revision }) { return .trashed }
        }
        // A Graph 404 may also mean loss of access. Only a previously acknowledged
        // move to the recycle bin is sufficient evidence to offer restoration.
        if provider == .microsoft, receipt.phase == .trashed { return .trashed }
        throw CloudTrashError.uncertain
    }

    private func checkDestination(_ item: CloudTrashEntry) async throws {
        if provider == .dropbox {
            guard try await optionalMetadata(item.path) == nil else { throw CloudTrashError.collision }
            return
        }
        var cursor: String?
        var visited = Set<String>()
        // Fail closed if a very large directory cannot be completely checked.
        for _ in 0..<32 {
            let page = try await list(parent:item.parent,cursor:cursor)
            if page.allNames.contains(where:{ $0.caseInsensitiveCompare(item.name) == .orderedSame }) {
                throw CloudTrashError.collision
            }
            guard let next = page.cursor else { return }
            guard visited.insert(next).inserted else { throw CloudTrashError.invalid }
            cursor = next
        }
        throw CloudTrashError.uncertain
    }

    func restore(_ receipt: CloudTrashReceipt, staged: (String) throws -> Void) async throws -> String {
        let item = receipt.item
        guard receipt.owner.supportsRestore, !item.folder else { throw CloudTrashError.unsupported }
        try await checkDestination(item)
        switch provider {
        case .google:
            let (fresh,tag) = try await metadata(item.id)
            guard fresh.id == item.id, fresh.trashed, fresh.mayTrash, fresh.name == item.name, fresh.parent == item.parent else { throw CloudTrashError.changed }
            guard let tag, !tag.isEmpty else { throw CloudTrashError.uncertain }
            let (r,_) = try await call("PATCH",url(["drive","v3","files",item.id],query:[.init(name:"fields",value:"id,trashed")]),body:["trashed":false],match:tag)
            guard r["id"] as? String == item.id, r["trashed"] as? Bool == false else { throw CloudTrashError.uncertain }; return item.id
        case .microsoft:
            guard try await optionalMetadata(item.id) == nil else { throw CloudTrashError.changed }
            let (r,_) = try await call("POST",url(["v1.0","me","drive","items",item.id,"restore"]),body:["name":item.name,"parentReference":["id":item.parent]])
            guard r["id"] as? String == item.id, r["deleted"] == nil else { throw CloudTrashError.uncertain }; return item.id
        case .dropbox:
            // Restore into a private unpredictable sibling first. move_v2 with
            // autorename disabled cannot replace a file created at the original name.
            let stagePath = receipt.stagingPath
            let stageID: String
            if let saved = receipt.stagedID {
                guard let prior = try await optionalMetadata(saved), prior.path == stagePath, prior.hash == item.hash else { throw CloudTrashError.uncertain }
                stageID = saved
            } else {
                if let leftover = try await optionalMetadata(stagePath) {
                    // If a prior app exited after the service reply but before the checkpoint,
                    // an unchanged original ID and content hash safely identify that object.
                    guard leftover.id == item.id, leftover.hash == item.hash, leftover.path == stagePath else { throw CloudTrashError.uncertain }
                    try staged(leftover.id)
                    return try await finishDropboxRestore(stageID:leftover.id,item:item)
                }
                let (rev,_) = try await call("POST",url(["2","files","get_metadata"]),body:["path":"rev:" + item.revision])
                guard rev["id"] as? String == item.id, rev["rev"] as? String == item.revision, !item.hash.isEmpty, rev["content_hash"] as? String == item.hash else { throw CloudTrashError.changed }
                let (r,_) = try await call("POST",url(["2","files","restore"]),body:["path":stagePath,"rev":item.revision])
                guard let id = r["id"] as? String, r["path_display"] as? String == stagePath, r["content_hash"] as? String == item.hash else { throw CloudTrashError.uncertain }
                stageID = id
                try staged(id)
            }
            return try await finishDropboxRestore(stageID:stageID,item:item)

        }
    }
    private func finishDropboxRestore(stageID:String,item:CloudTrashEntry) async throws -> String {
        let (moved,_) = try await call("POST",url(["2","files","move_v2"]),body:["from_path":stageID,"to_path":item.path,"autorename":false,"allow_ownership_transfer":false])
        guard let m = moved["metadata"] as? Object, m["id"] as? String == stageID, m["content_hash"] as? String == item.hash,
              (m["path_display"] as? String)?.caseInsensitiveCompare(item.path) == .orderedSame else { throw CloudTrashError.uncertain }
        return stageID
    }

}
