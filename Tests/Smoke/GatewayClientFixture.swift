import Foundation
import Darwin

@main struct Fixture {
    static func main() async throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let events = AsyncStream.makeStream(of:LocalGatewayServer.Event.self)
        let secret = try LocalGatewayHeader.localKey()
        let auth = "synthetic-provider-only"
        var routes:[GatewayTrack:GatewayRoute] = [:]
        for track in GatewayTrack.allCases {
            routes[track] = .init(identity:UUID(),provider:track == .messages ? .anthropic : .openAI,key:auth,model:"fixture-upstream")
        }
        let srv = try LocalGatewayServer(routes:GatewayRoutes(routes),localKey:secret,port:0,forwarder:.init(perform:{ req,begin,write in
            guard let url = req.url, let lane = GatewayTrack(path:url.path),
                (req.value(forHTTPHeaderField:"x-api-key") == auth || req.value(forHTTPHeaderField:"Authorization") == "Bearer " + auth),
                let data = req.httpBody, let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                obj["model"] as? String == "fixture-upstream" else { throw LocalGatewayError(400) }
            try Data(url.path.utf8).write(to:root.appending(path:"seen-" + lane.rawValue),options:.atomic)
            try await begin(400,"application/json")
            try await write(Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Luma fixture reached."}}"#.utf8))
        }),report:{ events.continuation.yield($0) })
        srv.start(); defer { srv.stop() }
        for await event in events.stream {
            switch event {
            case .ready(let port):
                for c in ConnectClient.allCases {
                    let spec = GatewayClientSpec(client:c,port:port,model:"luma",key:secret)!
                    let payload:[String:Any] = ["args":spec.arguments,"env":spec.environment,"unset":spec.unset]
                    try JSONSerialization.data(withJSONObject:payload).write(to:root.appending(path:c.executable+".json"),options:.atomic)
                }
            case .failed: throw LocalGatewayError(503)
            default: break
            }
        }
    }
}
