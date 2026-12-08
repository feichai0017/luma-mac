import Foundation

enum CloudTrashProvider: String, CaseIterable, Codable, Identifiable {
    case google = "Google Drive", microsoft = "OneDrive", dropbox = "Dropbox"
    var id: Self { self }
    var host: String {
        switch self { case .google: return "www.googleapis.com"; case .microsoft: return "graph.microsoft.com"; case .dropbox: return "api.dropboxapi.com" }
    }
    var scopes: String {
        switch self {
        case .google: return "Google Drive 的 drive.file（授权给应用的文件）或 drive。"
        case .microsoft: return "Microsoft Graph 的委托 Files.ReadWrite；个人版应用内恢复需要 Files.ReadWrite.All。"
        case .dropbox: return "Dropbox 的 account_info.read、files.metadata.read、files.content.read、files.content.write。"
        }
    }
}

struct CloudTrashIdentity: Codable, Equatable {
    let provider: CloudTrashProvider, key: String, title: String, driveType: String
    let trashURL: URL
    var stableID: String { provider.rawValue + ":" + key }
    var supportsRestore: Bool { provider != .microsoft || driveType == "personal" }
}

struct CloudTrashEntry: Codable, Equatable, Identifiable {
    let id, name, parent, revision: String
    let bytes: Int64?, folder: Bool, trashed: Bool
    var path: String = ""
    var hash: String = ""
    var mayTrash = true
}

struct CloudTrashPage {
    let rows: [CloudTrashEntry], cursor: String?
    let allNames: [String]
}

enum CloudTrashError: LocalizedError {
    case invalid, changed, collision, wrongAccount, notFound, unsupported, uncertain, response(Int), journal
    var errorDescription: String? {
        switch self {
        case .invalid: return "服务返回的数据不完整，已停止操作。"
        case .changed: return "文件已变化或无权操作，请刷新后重新核对。"
        case .collision: return "原位置已有同名对象。请先处理冲突再恢复。"
        case .wrongAccount: return "当前授权与操作记录所属云盘不同。"
        case .notFound: return "未找到该对象，可能已移动、过期或权限有变。"
        case .unsupported: return "此账户需要使用服务商回收站完成恢复。"
        case .uncertain: return "远端结果待核实，请刷新或打开服务商回收站。"
        case .response(let code):
            if code == 401 || code == 403 { return "云盘未接受授权（HTTP \(code)），请检查权限或重新连接。" }
            if code == 429 { return "服务暂时限流，请稍后再核对状态。" }
            return "云盘响应 HTTP \(code)，请核对远端状态。"
        case .journal: return "操作记录未能安全保存，已停止后续写入。"
        }
    }
}

struct CloudTrashResponse {
    let status: Int, data: Data
    var etag: String? = nil
}

private final class CloudTrashRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct CloudTrashClient {
    typealias Object = [String: Any]
    typealias Send = (URLRequest) async throws -> CloudTrashResponse
    let provider: CloudTrashProvider, token: String
    let send: Send
    init(provider: CloudTrashProvider, token: String, send: @escaping Send = CloudTrashClient.network) {
        self.provider = provider; self.token = token; self.send = send
    }

    static func network(_ req: URLRequest) async throws -> CloudTrashResponse {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.urlCache = nil; c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 15; c.timeoutIntervalForResource = 35
        let session = URLSession(configuration:c,delegate:CloudTrashRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,r) = try await session.bytes(for:req)
        guard let reply = r as? HTTPURLResponse, reply.url == req.url, reply.expectedContentLength <= 2_000_000 else { throw CloudTrashError.invalid }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw CloudTrashError.invalid }
            data.append(byte)
        }
        return .init(status:reply.statusCode,data:data,etag:reply.value(forHTTPHeaderField:"ETag"))
    }

    func url(_ segments: [String], query: [URLQueryItem] = []) throws -> URL {
        var c = URLComponents()
        c.scheme = "https"; c.host = provider.host
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        guard segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && $0.utf8.count <= 1024 }) else { throw CloudTrashError.invalid }
        c.percentEncodedPath = "/" + segments.map { $0.addingPercentEncoding(withAllowedCharacters:allowed)! }.joined(separator:"/")
        c.queryItems = query.isEmpty ? nil : query
        guard let result = c.url else { throw CloudTrashError.invalid }; return result
    }

    func call(_ method: String, _ endpoint: URL, body: Object? = nil, nullBody: Bool = false, match: String? = nil) async throws -> (Object, String?) {
        guard let c = URLComponents(url:endpoint,resolvingAgainstBaseURL:false), c.scheme == "https", c.host == provider.host,
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil else { throw CloudTrashError.invalid }
        var request = URLRequest(url:endpoint)
        request.httpMethod = method
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        if let match { request.setValue(match,forHTTPHeaderField:"If-Match") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject:body) }
        if nullBody { request.httpBody = Data("null".utf8) }
        if request.httpBody != nil { request.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        let r = try await send(request)
        let result = (try? JSONSerialization.jsonObject(with:r.data)) as? Object
        if r.status == 404 { throw CloudTrashError.notFound }
        if r.status == 412 { throw CloudTrashError.changed }
        if provider == .dropbox, r.status == 409, let error = result?["error"] as? Object {
            let tag = error[".tag"] as? String ?? ""
            let inner = (error[tag] as? Object)?[".tag"] as? String
            if ["path","path_lookup","from_lookup"].contains(tag), inner == "not_found" { throw CloudTrashError.notFound }
            if ["path","path_write","to"].contains(tag), inner == "conflict" { throw CloudTrashError.collision }
        }
        guard (200..<300).contains(r.status) else { throw CloudTrashError.response(r.status) }
        if method == "DELETE" && r.status != 204 { throw CloudTrashError.uncertain }
        if r.status == 204 || r.data.isEmpty { return ([:],r.etag) }
        guard let result else { throw CloudTrashError.invalid }
        return (result,r.etag)
    }

    private let googleFields = "id,name,mimeType,size,version,parents,trashed,explicitlyTrashed,capabilities(canTrash,canUntrash)"
    private let graphFields = "id,name,size,eTag,parentReference,file,folder,deleted,remoteItem,package"
    static func number(_ x: Any?) -> Int64? {
        if let n = x as? NSNumber { return n.int64Value }
        return (x as? String).flatMap(Int64.init)
    }
    func identity() async throws -> CloudTrashIdentity {
        switch provider {
        case .google:
            let (result,_) = try await call("GET",url(["drive","v3","about"],query:[.init(name:"fields",value:"user(permissionId,displayName,emailAddress)")]))
            guard let u = result["user"] as? Object, let id = u["permissionId"] as? String, !id.isEmpty else { throw CloudTrashError.invalid }
            return .init(provider:provider,key:id,title:u["emailAddress"] as? String ?? u["displayName"] as? String ?? id,driveType:"",trashURL:URL(string:"https://drive.google.com/drive/trash")!)
        case .microsoft:
            let (result,_) = try await call("GET",url(["v1.0","me","drive"],query:[.init(name:"$select",value:"id,name,driveType,webUrl,owner")]))
            guard let id = result["id"] as? String, let type = result["driveType"] as? String, !id.isEmpty else { throw CloudTrashError.invalid }
            var link = URL(string:"https://onedrive.live.com/?id=recyclebin")!
            if type != "personal" {
                guard let web = result["webUrl"] as? String, var c = URLComponents(string:web), c.scheme == "https", c.user == nil, c.password == nil,
                      c.port == nil, let host = c.host, host.hasSuffix(".sharepoint.com") else { throw CloudTrashError.invalid }
                let parts = c.path.split(separator:"/")
                if parts.count >= 2 && ["personal","sites","teams"].contains(String(parts[0])) {
                    c.path = "/" + parts.prefix(2).joined(separator:"/") + "/_layouts/15/RecycleBin.aspx"
                } else { c.path = "/_layouts/15/RecycleBin.aspx" }
                c.query = nil; c.fragment = nil; guard let u = c.url else { throw CloudTrashError.invalid }; link = u
            }
            let owner = (result["owner"] as? Object)?["user"] as? Object
            return .init(provider:provider,key:id,title:owner?["displayName"] as? String ?? result["name"] as? String ?? id,driveType:type,trashURL:link)
        case .dropbox:
            let (r,_) = try await call("POST",url(["2","users","get_current_account"]),nullBody:true)
            guard let id = r["account_id"] as? String, !id.isEmpty else { throw CloudTrashError.invalid }
            return .init(provider:provider,key:id,title:r["email"] as? String ?? id,driveType:"",trashURL:URL(string:"https://www.dropbox.com/deleted_files")!)
        }
    }

    func entry(_ obj: Object) -> CloudTrashEntry? {
        guard let id = obj["id"] as? String, !id.isEmpty, let name = obj["name"] as? String, !name.isEmpty else { return nil }
        let size = Self.number(obj["size"])
        switch provider {
        case .google:
            guard let version = Self.number(obj["version"]), let parents = obj["parents"] as? [String], let p = parents.first, let mime = obj["mimeType"] as? String else { return nil }
            let folder = mime == "application/vnd.google-apps.folder"
            let cap = obj["capabilities"] as? Object
            let trashed = obj["trashed"] as? Bool == true
            return .init(id:id,name:name,parent:p,revision:String(version),bytes:size,folder:folder,trashed:trashed,
                         mayTrash:!folder && mime != "application/vnd.google-apps.shortcut" && (trashed ? (cap?["canUntrash"] as? Bool == true && obj["explicitlyTrashed"] as? Bool == true) : cap?["canTrash"] as? Bool == true))
        case .microsoft:
            guard obj["remoteItem"] == nil, obj["package"] == nil, let parent = (obj["parentReference"] as? Object)?["id"] as? String else { return nil }
            let folder = obj["folder"] != nil
            guard folder || obj["file"] != nil else { return nil }
            return .init(id:id,name:name,parent:parent,revision:obj["eTag"] as? String ?? "",bytes:size,folder:folder,trashed:obj["deleted"] != nil,
                         mayTrash:!folder && obj["eTag"] as? String != nil)
        case .dropbox:
            guard let tag = obj[".tag"] as? String, ["file","folder"].contains(tag), let path = obj["path_display"] as? String else { return nil }
            return .init(id:id,name:name,parent:(path as NSString).deletingLastPathComponent,revision:obj["rev"] as? String ?? "",bytes:size,folder:tag == "folder",
                         trashed:false,path:path,hash:obj["content_hash"] as? String ?? "",mayTrash:tag == "file" && obj["rev"] as? String != nil && obj["content_hash"] as? String != nil)
        }
    }

    func list(parent: String?, cursor: String? = nil, trash: Bool = false) async throws -> CloudTrashPage {
        let obj: Object
        switch provider {
        case .google:
            let parent = parent ?? "root"
            guard !parent.contains("'"), !parent.contains("\\") else { throw CloudTrashError.invalid }
            var query: [URLQueryItem] = [.init(name:"q",value:trash ? "trashed = true" : "'\(parent)' in parents and trashed = false"),.init(name:"pageSize",value:"100"),.init(name:"fields",value:"nextPageToken,files("+googleFields+")")]
            if let cursor { query.append(.init(name:"pageToken",value:cursor)) }
            (obj,_) = try await call("GET",url(["drive","v3","files"],query:query))
            guard let files = obj["files"] as? [Object] else { throw CloudTrashError.invalid }
            return .init(rows:files.compactMap(entry),cursor:obj["nextPageToken"] as? String,allNames:files.compactMap { $0["name"] as? String })
        case .microsoft:
            guard !trash else { throw CloudTrashError.unsupported }
            let path = ["v1.0","me","drive"] + (parent.map { ["items",$0] } ?? ["root"]) + ["children"]
            let base = try url(path,query:[.init(name:"$top",value:"100"),.init(name:"$select",value:graphFields)])
            var endpoint = base
            if let cursor {
                guard let next = URL(string:cursor), next.path == base.path else { throw CloudTrashError.invalid }
                endpoint = next
            }
            (obj,_) = try await call("GET",endpoint)
            guard let files = obj["value"] as? [Object] else { throw CloudTrashError.invalid }
            return .init(rows:files.compactMap(entry),cursor:obj["@odata.nextLink"] as? String,allNames:files.compactMap { $0["name"] as? String })
        case .dropbox:
            guard !trash else { throw CloudTrashError.unsupported }
            if let cursor { (obj,_) = try await call("POST",url(["2","files","list_folder","continue"]),body:["cursor":cursor]) }
            else { (obj,_) = try await call("POST",url(["2","files","list_folder"]),body:["path":parent ?? "","recursive":false,"limit":100]) }
            guard let files = obj["entries"] as? [Object] else { throw CloudTrashError.invalid }
            return .init(rows:files.compactMap(entry),cursor:obj["has_more"] as? Bool == true ? obj["cursor"] as? String : nil,allNames:files.compactMap { $0["name"] as? String })
        }
    }

    func metadata(_ id: String) async throws -> (CloudTrashEntry,String?) {
        let obj: Object, tag: String?
        switch provider {
        case .google:
            (obj,tag) = try await call("GET",url(["drive","v3","files",id],query:[.init(name:"fields",value:googleFields)]))
        case .microsoft:
            (obj,tag) = try await call("GET",url(["v1.0","me","drive","items",id],query:[.init(name:"$select",value:graphFields)]))
        case .dropbox:
            (obj,tag) = try await call("POST",url(["2","files","get_metadata"]),body:["path":id,"include_deleted":false])
        }
        guard let item = entry(obj) else { throw CloudTrashError.invalid }; return (item,tag)
    }

    func trash(_ item: CloudTrashEntry) async throws {
        guard !item.folder, !item.trashed, item.mayTrash, !item.revision.isEmpty else { throw CloudTrashError.changed }
        let (fresh,tag) = try await metadata(item.id)
        guard fresh == item else { throw CloudTrashError.changed }
        switch provider {
        case .google:
            guard let tag, !tag.isEmpty else { throw CloudTrashError.uncertain }
            let (r,_) = try await call("PATCH",url(["drive","v3","files",item.id],query:[.init(name:"fields",value:"id,trashed")]),body:["trashed":true],match:tag)
            guard r["id"] as? String == item.id, r["trashed"] as? Bool == true else { throw CloudTrashError.uncertain }
        case .microsoft:
            _ = try await call("DELETE",url(["v1.0","me","drive","items",item.id]),match:item.revision)
        case .dropbox:
            let (r,_) = try await call("POST",url(["2","files","delete_v2"]),body:["path":item.id,"parent_rev":item.revision])
            guard let removed = r["metadata"] as? Object, removed["id"] as? String == item.id else { throw CloudTrashError.uncertain }
        }
    }
}

extension CloudTrashClient {
    static func probeName(_ id: UUID) -> String { "luma-recovery-check-" + id.uuidString.lowercased() + ".txt" }

    func createRecoveryProbe(_ probe: UUID) async throws -> CloudTrashEntry {
        let name = Self.probeName(probe)
        let id: String
        switch provider {
        case .google:
            let url = try url(["drive", "v3", "files"], query: [.init(name: "fields", value: "id,name")])
            let (created, _) = try await call("POST", url, body: ["name": name, "mimeType": "text/plain"])
            guard created["name"] as? String == name, let fileID = created["id"] as? String else { throw CloudTrashError.invalid }
            id = fileID
        case .dropbox, .microsoft:
            let endpoint = provider == .dropbox ? "https://content.dropboxapi.com/2/files/upload"
                : "https://graph.microsoft.com/v1.0/me/drive/root:/" + name + ":/content?%40microsoft.graph.conflictBehavior=fail"
            var req = URLRequest(url: URL(string: endpoint)!)
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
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
            let reply = try await send(req)
            guard reply.status == (provider == .dropbox ? 200 : 201),
                  let created = try JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
                  created["name"] as? String == name, let fileID = created["id"] as? String else { throw CloudTrashError.uncertain }
            id = fileID
        }
        let (item, _) = try await metadata(id)
        guard item.id == id, item.name == name, item.bytes == 0, item.mayTrash, !item.folder, !item.trashed else { throw CloudTrashError.changed }
        return item
    }
}
