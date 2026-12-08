import CryptoKit
import Darwin
import Foundation

private typealias Object = [String:Any]
private final class CloudWire {
    let provider: CloudTrashProvider
    let secret = "fixture-access"
    var steps: [(URLRequest,Object) throws -> CloudTrashResponse] = []
    var writes = 0
    init(_ p:CloudTrashProvider) { provider = p }
    func step(_ method:String, _ path:String, _ object:Object = [:], status:Int = 200, etag:String? = nil,
              check: @escaping (URLRequest,Object)->Void = { _,_ in }) {
        steps.append { r,b in
            precondition(r.httpMethod == method && r.url?.path == path, "unexpected \(r.httpMethod ?? "") \(r.url?.path ?? "") vs \(method) \(path)")
            check(r,b)
            return .init(status:status,data:status == 204 ? Data() : try JSONSerialization.data(withJSONObject:object),etag:etag)
        }
    }
    func send(_ r:URLRequest) async throws -> CloudTrashResponse {
        precondition(r.url?.host == provider.host && r.value(forHTTPHeaderField:"Authorization") == "Bearer "+secret)
        precondition(!steps.isEmpty,"unexpected extra API request")
        let body = r.httpBody.flatMap { try? JSONSerialization.jsonObject(with:$0,options:.fragmentsAllowed) as? Object } ?? [:]
        if r.httpMethod == "DELETE" || r.httpMethod == "PATCH" || ["delete_v2","move_v2","restore"].contains(r.url!.lastPathComponent) { writes += 1 }
        return try steps.removeFirst()(r,body)
    }
    var api: CloudTrashClient { .init(provider:provider,token:secret,send:send) }
    func done() { precondition(steps.isEmpty) }
}

@main struct CloudTrashSmoke {
    @MainActor static func main() async throws {
        let directory = URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
        let google = CloudWire(.google), me: Object = ["user":["permissionId":"owner","emailAddress":"test@example.invalid"]]
        let idPath = "/drive/v3/about", listPath = "/drive/v3/files", filePath = listPath+"/a"
        func sample(_ id:String="a",_ version:String="1",_ trashed:Bool=false) -> Object {
            ["id":id,"name":"demo.iso","version":version,"mimeType":"application/octet-stream","size":"18","parents":["folder"],"trashed":trashed,
             "explicitlyTrashed":trashed,"capabilities":["canTrash":true,"canUntrash":true]]
        }
        let journal = CloudTrashJournal(url:directory.appending(path:"history/receipts.json"))
        let prefs = UserDefaults(suiteName:"Luma.Cloud.Test."+UUID().uuidString)!
        let store = CloudTrashStore(journal:journal,defaults:prefs,factory:{ _,_ in google.api })
        google.step("GET",idPath,me); google.step("GET",listPath,["files":[sample(),sample("b")],"nextPageToken":"p2"])
        try await store.connect(.google,token:google.secret,remember:false)
        let chosen = store.entries[0]
        precondition(store.hasMore && store.entries.count == 2 && store.accountRecords.isEmpty)
        google.step("GET",listPath,["files":[sample("b"),sample("c")]]) { req,_ in precondition(req.url!.absoluteString.contains("p2")) }
        try await store.browse(more:true); precondition(store.entries.count == 3)
        google.step("GET",idPath,me); google.step("GET",filePath,sample(),etag:"tag1")
        google.step("PATCH",filePath,["id":"a","trashed":true]) { req,b in
            precondition(req.value(forHTTPHeaderField:"If-Match") == "tag1" && b["trashed"] as? Bool == true)
        }
        try await store.move([chosen])
        let receipt = store.accountRecords[0]
        precondition(receipt.phase == .trashed && store.entries.count == 2 && google.writes == 1)
        let restarted = CloudTrashStore(journal:journal,defaults:prefs,factory:{ _,_ in google.api })
        google.step("GET",idPath,me); google.step("GET",listPath,["files":[]])
        try await restarted.connect(.google,token:google.secret,remember:false)
        google.step("GET",idPath,me); google.step("GET",listPath,["files":[sample("other")]])
        do { try await restarted.recover(receipt); preconditionFailure("same-name collision accepted") } catch CloudTrashError.collision {}
        precondition(google.writes == 1)
        google.step("GET",idPath,me); google.step("GET",listPath,["files":[]])
        google.step("GET",filePath,sample("a","2",true),etag:"tag2")
        google.step("PATCH",filePath,["id":"a","trashed":false]) { req,b in
            precondition(req.value(forHTTPHeaderField:"If-Match") == "tag2" && b["trashed"] as? Bool == false)
        }
        try await restarted.recover(restarted.accountRecords[0]); precondition(restarted.accountRecords[0].phase == .restored)
        let wrong: Object = ["user":["permissionId":"second","displayName":"second"]]
        google.step("GET",idPath,wrong)
        do { try await restarted.reconcile(restarted.accountRecords[0]); preconditionFailure("wrong account") } catch CloudTrashError.wrongAccount {}
        google.step("GET",filePath,sample())
        do { try await google.api.trash(chosen); preconditionFailure("Missing ETag allowed") } catch CloudTrashError.uncertain {}
        google.step("GET",filePath,sample("a","9"))
        do { try await google.api.trash(chosen); preconditionFailure("stale preview") } catch CloudTrashError.changed {}
        google.step("GET",listPath,["files":[sample("lost")]])
        try await restarted.browse()
        google.step("GET",idPath,me); google.step("GET",listPath+"/lost",sample("lost"), etag:"lost1")
        google.steps.append { req,_ in precondition(req.httpMethod == "PATCH"); throw URLError(.networkConnectionLost) }
        do { try await restarted.move(restarted.entries); preconditionFailure("expected reply loss") } catch {}
        let pending = restarted.accountRecords[0]
        precondition(pending.phase == .trashPending)
        let writesBefore = google.writes
        google.step("GET",idPath,me); google.step("GET",listPath+"/lost",sample("lost","2",true))
        try await restarted.reconcile(pending)
        precondition(restarted.accountRecords[0].phase == .trashed && google.writes == writesBefore)
        google.step("GET",idPath,status:401)
        do { _ = try await google.api.identity(); preconditionFailure("unauthorized") } catch CloudTrashError.response(401) {}
        let locked = try journal.lease()
        do { _ = try journal.lease(); preconditionFailure("double lease") } catch CloudTrashError.journal {}
        close(locked)
        let probe = UUID(), probeName = CloudTrashClient.probeName(probe)
        let probePath = listPath + "/probe"
        func checkFile(_ revision: String, _ trashed: Bool) -> Object {
            var file = sample("probe", revision, trashed)
            file["size"] = "0"; file["name"] = probeName
            return file
        }
        google.step("GET", idPath, me)
        google.step("POST", listPath, ["id":"probe", "name":probeName]) { _, body in
            precondition(body["name"] as? String == probeName)
        }
        google.step("GET", probePath, checkFile("1", false))
        google.step("GET", idPath, me)
        google.step("GET", probePath, checkFile("1", false), etag:"p1")
        google.step("PATCH", probePath, ["id":"probe","trashed":true])
        google.step("GET", probePath, checkFile("2", true))
        google.step("GET", idPath, me)
        google.step("GET", listPath, ["files":[]])
        google.step("GET", probePath, checkFile("2", true), etag:"p2")
        google.step("PATCH", probePath, ["id":"probe","trashed":false])
        google.step("GET", probePath, checkFile("3", false))
        try await restarted.verifyRecovery(probe: probe, expected: restarted.owner!)
        precondition(restarted.accountRecords.first?.phase == .restored && restarted.feedback.contains(probeName))
        google.step("GET", idPath, me)
        google.step("POST", listPath, ["id":"collision","name":"another-file"])
        do {
            try await restarted.verifyRecovery(probe: UUID(), expected: restarted.owner!)
            preconditionFailure("Unrelated file accepted for recovery check")
        } catch CloudTrashError.invalid {}
        google.done()
        let persisted = try String(contentsOf:journal.url,encoding:.utf8)
        precondition(!persisted.contains(google.secret))
        print("PASS Google identity, two-page listing, explicit batch, guarded trash/restore, conflict, restart and wrong account")

        let graph = CloudWire(.microsoft), graphBase = "/v1.0/me/drive", graphItem = graphBase+"/items/ms-a"
        let drive: Object = ["id":"drive-id","name":"Work","driveType":"personal"]
        let file: Object = ["id":"ms-a","name":"demo.iso","size":18,"eTag":"ms-v1","parentReference":["id":"parent"],"file":["mimeType":"application/octet-stream"]]
        graph.step("GET",graphBase,drive)
        let identity = try await graph.api.identity(); let ms = graph.api.entry(file)!
        graph.step("GET",graphItem,file); graph.step("DELETE",graphItem,status:204){r,_ in precondition(r.value(forHTTPHeaderField:"If-Match") == "ms-v1")}
        try await graph.api.trash(ms)
        let msReceipt = CloudTrashReceipt(owner:identity,item:ms,phase:.trashed)
        graph.step("GET",graphBase+"/items/parent/children",["value":[]]); graph.step("GET",graphItem,status:404)
        graph.step("POST",graphItem+"/restore",file){ _,b in precondition(b["name"] as? String == "demo.iso") }
        let restored = try await graph.api.restore(msReceipt,staged:{_ in}); precondition(restored == ms.id)
        graph.step("GET",graphItem,file); graph.step("DELETE",graphItem,status:412)
        do { try await graph.api.trash(ms); preconditionFailure("eTag ignored") } catch CloudTrashError.changed {}
        do { _ = try await graph.api.list(parent:nil,cursor:"https://invalid.example/v1.0/me/drive/root/children?$skiptoken=1"); preconditionFailure("unsafe continuation") } catch CloudTrashError.invalid {}
        graph.step("GET",graphBase,["id":"b","driveType":"business","webUrl":"https://example-my.sharepoint.com/personal/test/Documents"])
        let work = try await graph.api.identity()
        precondition(!work.supportsRestore && work.trashURL.absoluteString == "https://example-my.sharepoint.com/personal/test/_layouts/15/RecycleBin.aspx")
        do { _ = try await graph.api.restore(.init(owner:work,item:ms,phase:.trashed),staged:{ _ in }); preconditionFailure() } catch CloudTrashError.unsupported {}
        graph.done(); print("PASS OneDrive conditional recycle, personal restore, tenant recovery link and hostile paging origin")

        let drop = CloudWire(.dropbox), prefix = "/2/files/", dpID = "id:demo", revision = "abcd012345"
        func dbfile(_ path:String,_ id:String = "id:demo") -> Object {
            [".tag":"file","id":id,"name":(path as NSString).lastPathComponent,"size":18,"rev":revision,"path_display":path,"content_hash":"fixture-hash"]
        }
        let notFound: Object = ["error":[".tag":"path","path":[".tag":"not_found"]]]
        drop.step("POST","/2/users/get_current_account",["account_id":"db-owner","email":"test@example.invalid"])
        let dropOwner = try await drop.api.identity(); let db = drop.api.entry(dbfile("/folder/demo.iso"))!
        drop.step("POST",prefix+"get_metadata",dbfile(db.path))
        drop.step("POST",prefix+"delete_v2",["metadata":dbfile(db.path)]) { _,b in precondition(b["path"] as? String == dpID && b["parent_rev"] as? String == revision) }
        try await drop.api.trash(db)
        var dReceipt = CloudTrashReceipt(owner:dropOwner,item:db,phase:.restorePending)
        let temporary = dReceipt.stagingPath
        drop.step("POST",prefix+"get_metadata",notFound,status:409); drop.step("POST",prefix+"get_metadata",notFound,status:409)
        drop.step("POST",prefix+"get_metadata",["id":dpID,"rev":revision,"content_hash":"fixture-hash"]) { _,b in precondition(b["path"] as? String == "rev:"+revision) }
        drop.step("POST",prefix+"restore",dbfile(temporary,"id:staged")) { _,b in precondition(b["path"] as? String == temporary && b["rev"] as? String == revision) }
        drop.step("POST",prefix+"move_v2",["error":[".tag":"to","to":[".tag":"conflict"]]],status:409) { _,b in precondition(b["autorename"] as? Bool == false) }
        do { _ = try await drop.api.restore(dReceipt) { dReceipt.stagedID = $0 }; preconditionFailure() } catch CloudTrashError.collision {}
        precondition(dReceipt.stagedID == "id:staged")
        drop.step("POST",prefix+"get_metadata",notFound,status:409); drop.step("POST",prefix+"get_metadata",dbfile(temporary,"id:staged"))
        drop.step("POST",prefix+"move_v2",["metadata":dbfile(db.path,"id:staged")])
        let final = try await drop.api.restore(dReceipt,staged:{_ in preconditionFailure()})
        precondition(final == "id:staged")
        drop.done(); print("PASS Dropbox revision-conditional trash, native revision recovery, concurrent destination conflict and restart from saved staging ID")

        let settings = CloudTrashOAuthSettings(provider:.google,clientID:"fixture-client",clientSecret:"test-only")
        let verifier = try CloudTrashOAuthSettings.random(), state = try CloudTrashOAuthSettings.random()
        let auth = try settings.authorizationURL(state:state,verifier:verifier)
        let authParts = URLComponents(url:auth,resolvingAgainstBaseURL:false)!.queryItems!
        precondition(authParts.first { $0.name == "code_challenge_method" }?.value == "S256")
        precondition(!auth.absoluteString.contains("test-only") && !auth.absoluteString.contains(verifier))
        let credentials = try await settings.exchange(code:"a&b",verifier:verifier) { req in
            precondition(req.url?.host == "oauth2.googleapis.com")
            let body = String(decoding:req.httpBody!,as:UTF8.self)
            precondition(body.contains("code=a%26b") && body.contains("code_verifier="+verifier))
            return .init(status:200,data:Data(#"{"access_token":"fixture","token_type":"Bearer","expires_in":3600,"refresh_token":"rotating"}"#.utf8))
        }
        precondition(credentials.expires != nil && credentials.refresh == "rotating")
        let renew = try await settings.exchange(refresh:"rotating") { req in
            precondition(String(decoding:req.httpBody!,as:UTF8.self).contains("grant_type=refresh_token"))
            return .init(status:200,data:Data(#"{"access_token":"new","token_type":"Bearer"}"#.utf8))
        }
        precondition(renew.refresh == "rotating" && renew.token == "new")
        print("PASS OAuth PKCE request, form escaping, refresh credential rotation, token isolation")
        if ProcessInfo.processInfo.environment["LUMA_TEST_CLOUD_OAUTH_LOOPBACK"] == "1" {
            let flow = try CloudTrashOAuthFlow(settings:settings)
            var sentChallenge = ""
            let c = try await flow.authorize(openBrowser:{ u in
                let params = URLComponents(url:u,resolvingAgainstBaseURL:false)!.queryItems!
                sentChallenge = params.first { $0.name == "code_challenge" }!.value!
                let goodState = params.first { $0.name == "state" }!.value!
                do {
                    for (candidate,expectedStatus) in [("wrong",400),(goodState,200)] {
                        let back = URL(string:CloudTrashOAuthSettings.redirect+"?code=fixture-code&state="+candidate)!
                        let (_,r) = try await URLSession.shared.data(from:back)
                        precondition((r as! HTTPURLResponse).statusCode == expectedStatus)
                    }
                } catch { return false }
                return true
            },send:{ req in
                let fields = URLComponents(string:"?" + String(decoding:req.httpBody!,as:UTF8.self))!.queryItems!
                let v = fields.first {$0.name == "code_verifier"}!.value!
                let hash = Data(SHA256.hash(data:Data(v.utf8))).base64EncodedString().replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"=",with:"")
                precondition(sentChallenge == hash)
                return .init(status:200,data:Data(#"{"access_token":"offline","token_type":"Bearer"}"#.utf8))
            })
            precondition(c.token == "offline")
            print("PASS native loopback callback rejects wrong state, returns to the app, exchanges the matching PKCE verifier")
        }
    }
}
