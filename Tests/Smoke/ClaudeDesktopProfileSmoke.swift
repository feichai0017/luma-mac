import Foundation

@main struct ClaudeDesktopProfileSmoke {
    static func main() throws {
        let out = URL(fileURLWithPath:CommandLine.arguments[1])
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
        print("PASS real Desktop config exports for interactive, bearer and x-api-key modes, selection, URL checks and 0600 exclusive write")
    }
}
