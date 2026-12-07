import Foundation
import Darwin

private final class MemorySecrets: GatewaySecrets {
    var contents: [UUID:String] = [:]
    var locked = false
    func read(_ id:UUID, interactive:Bool) throws -> String? {
        if locked { throw GatewayPoolError("locked fixture") }
        return contents[id]
    }
    func insert(_ secret:String,id:UUID) throws {
        guard contents[id] == nil else { throw GatewayPoolError("duplicate fixture") }
        contents[id] = secret
    }
    func remove(_ id:UUID) throws { contents.removeValue(forKey:id) }
}

private actor FixtureCalls {
    var entered = AsyncStream.makeStream(of:Void.self)
    var proceed = AsyncStream.makeStream(of:Void.self)
    var calls:[String] = []
    func forward(_ request:URLRequest, begin:LocalGatewayForwarder.Begin, write:LocalGatewayForwarder.Write) async throws {
        let url = request.url!
        let body = try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
        let auth = request.value(forHTTPHeaderField:"Authorization") ?? request.value(forHTTPHeaderField:"x-api-key") ?? ""
        let label = (body["probe"] as! String) + "|" + auth + "|" + url.absoluteString + "|" + (body["model"] as! String)
        calls.append(label)
        if url.host == "api.anthropic.com" {
            precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
            precondition(request.value(forHTTPHeaderField:"anthropic-beta") == "example-beta")
        } else { precondition(request.value(forHTTPHeaderField:"x-api-key") == nil) }
        if body["probe"] as? String == "limited" { try await begin(429,"application/json"); try await write(Data("rate limited".utf8)); return }
        try await begin(200,"text/event-stream")
        try await write(Data("data: started\n\n".utf8))
        if body["probe"] as? String == "overlap" {
            entered.continuation.yield(())
            for await _ in proceed.stream { break }
        }
        try await write(Data("data: done\n\n".utf8))
    }
    func waitEntered() async { for await _ in entered.stream { break } }
    func finishOverlap() { proceed.continuation.yield(()) }
}

@main struct GatewayPoolSmoke {
    @MainActor static func main() async throws {
        alarm(45)
        let suite = "luma-pool-fixture-" + UUID().uuidString
        let vault = MemorySecrets()
        let isolated = UserDefaults(suiteName:suite)!
        defer { isolated.removePersistentDomain(forName:suite) }
        let pool = GatewayPool(defaults:isolated,vault:vault)
        let old = try pool.add(name:"工作 OpenAI",provider:.openAI,secret:"fixture-A")
        let a = try pool.add(name:"工作 Claude",provider:.anthropic,secret:"fixture-Claude-A")
        let new = try pool.add(name:"个人 OpenAI",provider:.openAI,secret:"fixture-B")
        let b = try pool.add(name:"个人 Claude",provider:.anthropic,secret:"fixture-Claude-B")
        let or = try pool.add(name:"个人 OpenRouter",provider:.openRouter,secret:"fixture-OR")
        func choice(_ identity:GatewayIdentity,_ model:String? = nil) -> GatewayChoice { .init(identity:identity.id,model:model) }
        var template = GatewayProviderTemplate(name: "Shared", identity: old.id, model: "default-1")
        try pool.saveTemplate(template)
        let inherited = GatewayTemplateLink(template: template.id)
        let overrides = GatewayTemplateLink(template: template.id, accountOverride: a.id, modelOverride: "claude-fixed")
        let distributed: [GatewayTrack:GatewayTemplateLink] = [.responses: inherited, .chat: inherited, .messages: overrides]
        try pool.distribute(template.id, to: template.id, links: distributed)
        let firstDistribution = pool.state
        try pool.distribute(template.id, to: template.id, links: distributed) { _ in fatalError("repeated distribute resolved new credentials") }
        precondition(pool.state == firstDistribution && pool.state.plans.count == 1)
        guard let served = pool.state.activePlan else { fatalError("Template failed to create routes") }
        let initialRoutes = try pool.snapshot(served, interactive: false)
        precondition(initialRoutes[.responses]?.key == "fixture-A" && initialRoutes[.messages]?.model == "claude-fixed")
        template.identity = new.id; template.model = "default-2"
        do {
            try pool.saveTemplate(template) { _ in throw GatewayPoolError("fixture locked") }
            fatalError("partial live edit")
        } catch {}
        precondition(pool.state == firstDistribution)
        try pool.saveTemplate(template)
        let refreshed = GatewayPool(defaults: isolated, vault: vault)
        let after = try refreshed.snapshot(refreshed.state.activePlan!, interactive: false)
        precondition(after[.responses]?.key == "fixture-B" && after[.chat]?.model == "default-2" && after[.messages]?.key == "fixture-Claude-A")
        do { try pool.distribute(template.id, to: template.id, links: [.messages: inherited]); fatalError("incompatible distribution accepted") } catch {}
        try pool.unlinkTemplate(template.id, plan: template.id, track: .chat)
        template.model = "v3"
        try pool.saveTemplate(template)
        precondition(pool.state.activePlan?.routes[.chat]?.model == "default-2" && pool.state.activePlan?.routes[.responses]?.model == "v3")
        var independent = pool.state.activePlan!
        independent.routes[.responses] = choice(new, "manual")
        try pool.save(independent)
        precondition(pool.state.activePlan?.links?[.responses] == nil && pool.state.activePlan?.links?[.messages] != nil)
        let retainedRoutes = pool.state.activePlan?.routes
        try pool.removeTemplate(template.id)
        precondition(pool.state.templates.isEmpty && pool.state.activePlan?.links?.isEmpty == true && pool.state.activePlan?.routes == retainedRoutes)
        try pool.removePlan(template.id)
        print("PASS shared upstream template across 3 clients; idempotence, account/model overrides, atomic updates, incompatible protocols, unlink and removal")
        let customEndpoint = GatewayCustomEndpoint(base: "https://fixture.invalid/supplier/v1", tracks: Set(GatewayTrack.allCases))
        for bad in ["http://fixture.invalid/v1", "https://name:secret@fixture.invalid/v1", "https://fixture.invalid/v1?key=private", "https://fixture.invalid/../v1"] {
            do { try GatewayCustomEndpoint(base: bad, tracks: [.chat]).validate(); fatalError("unacceptable endpoint") } catch {}
        }
        let separate = try pool.add(name: "Custom fixture", provider: .custom, secret: "fixture-separate", endpoint: customEndpoint)
        let price = GatewayTariff(provider: nil, model: "fixture-x", input: 2, cached: 1, output: 4, cacheWrite: 3)
        var customTemplate = GatewayProviderTemplate(name: "Shared endpoint", identity: separate.id, model: "fixture-x",
                                                    library: [.init(id: "fixture-x", rate: price)])
        try pool.saveTemplate(customTemplate)
        let choices = Dictionary(uniqueKeysWithValues: GatewayTrack.allCases.map { ($0, GatewayTemplateLink(template: customTemplate.id)) })
        try pool.distribute(customTemplate.id, to: customTemplate.id, links: choices)
        let templateRoutes = try pool.snapshot(pool.state.activePlan!, interactive: false)
        for (track, route) in templateRoutes {
            let body = Data(#"{"model":"fixture"}"#.utf8)
            let header = LocalGatewayHeader(length: body.count, path: track.path, beta: nil, betaQuery: false)
            let request = try header.upstream(provider: route.provider, key: route.key, body: body, modelOverride: route.model, custom: route.endpoint)
            precondition(request.url?.absoluteString == "https://fixture.invalid/supplier" + track.path)
            precondition(request.value(forHTTPHeaderField: track == .messages ? "x-api-key" : "Authorization") == (track == .messages ? "fixture-separate" : "Bearer fixture-separate"))
            precondition(route.rates.first?.input == 2 && route.rates.first?.provider == .custom)
        }
        var bearerEndpoint = customEndpoint
        bearerEndpoint.bearerForMessages = true
        let header = LocalGatewayHeader(length: 2, path: GatewayTrack.messages.path, beta: nil, betaQuery: false)
        let tokenAuth = try header.upstream(provider: .custom, key: "fixture-token", body: Data("{}".utf8), custom: bearerEndpoint)
        precondition(tokenAuth.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token" && tokenAuth.value(forHTTPHeaderField: "x-api-key") == nil)
        customTemplate.library = [.init(id: "fixture-x", rate: nil)]
        var switchedPrices = false
        try pool.saveTemplate(customTemplate) { next in
            switchedPrices = true
            let future = try pool.snapshot(next.activePlan!, interactive: false, configuration: next)
            precondition(future.values.allSatisfy { $0.rates.isEmpty })
        }
        precondition(switchedPrices && templateRoutes[.messages]?.rates.first?.input == 2)
        try pool.removeTemplate(customTemplate.id)
        try pool.removePlan(customTemplate.id)
        try pool.removeIdentity(separate.id)
        print("PASS custom endpoint path and protocol, dedicated credentials, model library and live template pricing updates")
        let work = GatewayPlan(id:UUID(),name:"工作",routes:[.responses:choice(old,"gpt-work"),.messages:choice(a),.chat:choice(old)])
        let personal = GatewayPlan(id:UUID(),name:"个人",routes:[.responses:choice(new,"gpt-home"),.messages:choice(b,"claude-home"),.chat:choice(or,"test/fixture")])
        try pool.save(work); try pool.save(personal)
        do { try pool.removeIdentity(old.id); preconditionFailure() } catch {}
        do { try pool.save(.init(id:UUID(),name:"invalid",routes:[.messages:choice(old)])); preconditionFailure() } catch {}
        do { try pool.settings(port:11434,resume:true); preconditionFailure() } catch {}
        let key = try pool.localToken(interactive:true)
        precondition(!String(describing:isolated.dictionaryRepresentation()).contains("fixture-A"))
        // Keys do not leave the injected vault when reloading preferences.
        let persisted = GatewayPool(defaults:isolated,vault:vault)
        let sameKey = try persisted.localToken(interactive:false)
        precondition(sameKey == key && persisted.state.plans.count == 2)
        let downstream = URLSessionConfiguration.ephemeral
        downstream.connectionProxyDictionary = [:]
        let client = URLSession(configuration:downstream)
        defer { client.invalidateAndCancel() }
        func send(_ port:UInt16,_ path:String,_ probe:String,_ auth:String = "",_ messages:Bool = false) async throws -> (Data,Int) {
            var req = URLRequest(url:URL(string:"http://127.0.0.1:\(port)" + path)!,timeoutInterval:8)
            req.httpMethod = "POST"; req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.setValue(messages ? (auth.isEmpty ? key : auth) : "Bearer " + (auth.isEmpty ? key : auth),forHTTPHeaderField:messages ? "x-api-key" : "Authorization")
            if messages { req.setValue("example-beta",forHTTPHeaderField:"anthropic-beta") }
            req.httpBody = try JSONSerialization.data(withJSONObject:["model":"luma","probe":probe])
            let (data,response) = try await client.data(for:req)
            return (data,(response as! HTTPURLResponse).statusCode)
        }
        let calls = FixtureCalls()
        func start(_ routes:GatewayRoutes,_ port:UInt16) throws -> (LocalGatewayServer,AsyncStream<LocalGatewayServer.Event>) {
            let events = AsyncStream.makeStream(of:LocalGatewayServer.Event.self)
            let srv = try LocalGatewayServer(routes:routes,localKey:key,port:port,forwarder:.init(perform:{ req,begin,write in
                try await calls.forward(req,begin:begin,write:write)
            }),report:{events.continuation.yield($0)})
            srv.start(); return (srv,events.stream)
        }
        let routes = GatewayRoutes(try pool.snapshot(work,interactive:true))
        let (srv,events) = try start(routes,0)
        defer { srv.stop() }
        var it = events.makeAsyncIterator()
        guard case .ready(let port) = await it.next() else { fatalError("first listener unavailable") }
        try pool.settings(port:port,resume:true)
        let (conflict,failures) = try start(GatewayRoutes(),port)
        defer { conflict.stop() }
        var conflicts = failures.makeAsyncIterator()
        guard case .failed(portInUse:true) = await conflicts.next() else { fatalError("wrong conflict diagnostic") }
        let denied = try await send(port,"/v1/messages","bad","incorrect",true)
        precondition(denied.1 == 401)
        let inFlight = Task { try await send(port,"/v1/responses","overlap") }
        await calls.waitEntered()
        let oldClaude = try await send(port,"/v1/messages?beta=true","message-A","",true)
        let oldChat = try await send(port,"/v1/chat/completions","chat-A")
        precondition(oldClaude.1 == 200 && oldChat.1 == 200)
        vault.locked = true
        do { let unresolved = try pool.snapshot(personal,interactive:false); routes.replace(unresolved); preconditionFailure() } catch {}
        let heldRoute = try routes.resolve("/v1/responses")
        precondition(heldRoute.identity == old.id)
        vault.locked = false
        let replacement = try pool.snapshot(personal,interactive:true)
        try pool.activate(personal.id); routes.replace(replacement)
        let codex = try await send(port,"/v1/responses","codex-B")
        let claude = try await send(port,"/v1/messages?beta=true","claude-B","",true)
        let oc = try await send(port,"/v1/chat/completions","opencode-B")
        let limited = try await send(port,"/v1/chat/completions","limited")
        precondition(codex.1 == 200 && claude.1 == 200 && oc.1 == 200 && limited.1 == 429)
        await calls.finishOverlap()
        let completed = try await inFlight.value
        precondition(completed.1 == 200 && String(decoding:completed.0,as:UTF8.self) == "data: started\n\ndata: done\n\n")
        let seen = await calls.calls
        precondition(seen == [
            "overlap|Bearer fixture-A|https://api.openai.com/v1/responses|gpt-work",
            "message-A|fixture-Claude-A|https://api.anthropic.com/v1/messages?beta=true|luma",
            "chat-A|Bearer fixture-A|https://api.openai.com/v1/chat/completions|luma",
            "codex-B|Bearer fixture-B|https://api.openai.com/v1/responses|gpt-home",
            "claude-B|fixture-Claude-B|https://api.anthropic.com/v1/messages?beta=true|claude-home",
            "opencode-B|Bearer fixture-OR|https://openrouter.ai/api/v1/chat/completions|test/fixture",
            "limited|Bearer fixture-OR|https://openrouter.ai/api/v1/chat/completions|test/fixture"])
        let sparse = GatewayPlan(id:UUID(),name:"仅 Claude",routes:[.messages:choice(b)])
        routes.replace(try pool.snapshot(sparse,interactive:true))
        let unavailable = try await send(port,"/v1/responses","missing")
        precondition(unavailable.1 == 503)
        srv.stop()
        // Stop allows asynchronous cancellation of the listener before a fresh instance binds.
        try await Task.sleep(for:.milliseconds(200))
        let reload = GatewayPool(defaults:isolated,vault:vault)
        precondition(reload.state.resume && reload.state.port == port && reload.state.activePlan == personal)
        let restartRoutes = GatewayRoutes(try reload.snapshot(personal,interactive:false))
        let (restart,restarted) = try start(restartRoutes,reload.state.port)
        defer { restart.stop() }
        var rb = restarted.makeAsyncIterator()
        guard case .ready(let after) = await rb.next() else { fatalError("restart bind") }
        let retained = try await send(after,"/v1/responses","restart")
        precondition(after == port && retained.1 == 200)
        let oauth = try GatewayPKCE()
        precondition(oauth.authorization.host == "openrouter.ai" && !oauth.authorization.absoluteString.contains(oauth.verifier))
        let exchanged = try await oauth.exchange("one-time",transport:{ request in
            precondition(request.url?.absoluteString == "https://openrouter.ai/api/v1/auth/keys" && request.httpMethod == "POST")
            let object = try JSONDecoder().decode([String:String].self,from:request.httpBody!)
            precondition(object["code_verifier"] == oauth.verifier && object["code_challenge_method"] == "S256" && object["code"] == "one-time")
            return (Data(#"{"key":"synthetic-api-key"}"#.utf8),200)
        })
        precondition(exchanged == "synthetic-api-key")
        do { _ = try await oauth.exchange("old",transport:{_ in preconditionFailure()},now:oauth.expires); preconditionFailure() } catch {}
        alarm(0)
        print("PASS three unchanged client URLs and credentials, atomic two-plan hot switch, in-flight SSE, provider-specific keys, no retry on 429, missing-route 503, stable restart/port collision, PKCE exchange")
    }
}
