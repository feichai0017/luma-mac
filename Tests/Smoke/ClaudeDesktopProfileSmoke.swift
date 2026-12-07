import Foundation

@main struct ClaudeDesktopProfileSmoke {
    static func main() async throws {
        let out = URL(fileURLWithPath:CommandLine.arguments[1])
        try ClaudeDesktopRestoreSmoke.verify(out)
        let key = "synthetic-gateway-key"
        for auth in ClaudeDesktopGatewayProfile.Auth.allCases {
            let model = auth == .interactive ? "" : "team/claude-sonnet"
            let profile = ClaudeDesktopGatewayProfile(base:"https://gateway.example.invalid/anthropic/",model:model,auth:auth,key:key)
            let file = out.appendingPathComponent("profile-" + (auth == .interactive ? "interactive" : auth == .bearer ? "bearer" : "header") + ".json")
            try profile.export(to:file)
            let metadata = try FileManager.default.attributesOfItem(atPath:file.path)
            precondition((metadata[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            let content = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! [String:Any]
            precondition(content["inferenceProvider"] as? String == "gateway" && content["inferenceGatewayBaseUrl"] as? String == "https://gateway.example.invalid/anthropic")
            if auth == .interactive {
                precondition(content["inferenceGatewayApiKey"] == nil && content["inferenceModels"] == nil)
            } else {
                precondition(content["inferenceGatewayApiKey"] as? String == key && content["inferenceModels"] != nil)
            }
            do { try profile.export(to:file); preconditionFailure("overwrote existing configuration") } catch ClaudeDesktopGatewayProfile.ProfileError.save {}
        }
        for bad in ["http://untrusted.example","https://user:pass@gateway.example","https://gateway.example/v1/","https://gateway.example?q=token","https://gateway.example#fragment"] {
            do { _ = try ClaudeDesktopGatewayProfile(base:bad,model:"",auth:.interactive,key:"").document(); preconditionFailure("invalid endpoint") } catch ClaudeDesktopGatewayProfile.ProfileError.endpoint {}
        }
        let ordered = ClaudeDesktopGatewayProfile(base:"https://gateway.example.invalid/route", models:[.init(name:"team/claude-a",label:"Claude A",supports1m:true,prefer1m:true),.init(name:"team/claude-b")],auth:.bearer,key:key)
        let json = try JSONSerialization.jsonObject(with:ordered.document()) as! [String:Any]
        let models = json["inferenceModels"] as! [[String:Any]]
        precondition(models.map { $0["name"] as! String } == ["team/claude-a","team/claude-b"] && models[0]["labelOverride"] as? String == "Claude A" && models[0]["prefer1m"] as? Bool == true && models[1]["supports1m"] == nil)
        for invalid in [[ClaudeDesktopGatewayProfile.Model(name:"duplicate"),.init(name:"duplicate")],[.init(name:"unserved",prefer1m:true)]] {
            let p = ClaudeDesktopGatewayProfile(base:ordered.base,models:invalid,auth:.interactive,key:"")
            precondition((try? p.document()) == nil)
        }
        let old = out.appendingPathComponent("old.json"),copy = out.appendingPathComponent("rollback.json")
        let original = Data(#"{"inferenceProvider":"gateway","unrecognizedPreserved":true,"inferenceGatewayApiKey":"fixture"}"#.utf8)
        try original.write(to:old);try ClaudeDesktopGatewayProfile.save(ClaudeDesktopGatewayProfile.backupData(at:old),to:copy)
        let readBack = try Data(contentsOf:copy);precondition(readBack == original)
        let link = out.appendingPathComponent("symlink.json");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:old);precondition((try? ClaudeDesktopGatewayProfile.backupData(at:link)) == nil)
        let protected = out.appendingPathComponent("unrelated.json");try Data(#"{"mcpServers":{}}"#.utf8).write(to:protected);precondition((try? ClaudeDesktopGatewayProfile.backupData(at:protected)) == nil)
        let config = URLSessionConfiguration.ephemeral;config.protocolClasses = [Fixture.self]
        for testMessages in [false,true] {
            let request = try ClaudeGatewayCheck.request(ordered,messages:testMessages)
            precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer " + key && request.url!.path.hasPrefix("/route/v1/"))
            if testMessages {
                let body = try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
                precondition(body["model"] as? String == "team/claude-a" && body["max_tokens"] as? Int == 32)
            }
            let result = try await ClaudeGatewayCheck.perform(request,configuration:config);precondition(!result.isEmpty)
        }
        let malformed = Fixture.events.replacingOccurrences(of:"tool_use",with:"text");do {try ClaudeGatewayCheck.verifyStream(Data(malformed.utf8));preconditionFailure("invalid tool event accepted")}catch ClaudeGatewayCheck.ProbeError.reply {}
        if CommandLine.arguments.count > 2 { try ClaudeDesktopGatewayProfile.verifyDesktop(URL(fileURLWithPath:CommandLine.arguments[2])) }
        print("PASS: three auth modes, ordered aliases and 1M flags, exact 0600 backup, collision and symlink rejection, native streamed tool and catalog round trips")
    }
}

private final class Fixture:URLProtocol {
    static let events = """
    data: {"type":"message_start"}

    data: {"type":"content_block_start","content_block":{"type":"tool_use","name":"luma_gateway_check"}}

    data: {"type":"message_stop"}
    """
    override class func canInit(with request:URLRequest) -> Bool { request.url?.host == "gateway.example.invalid" }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        let messages = request.httpMethod == "POST"
        let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":messages ? "text/event-stream" : "application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data((messages ? Self.events : #"{"data":[{"id":"team/claude-a"}]}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
