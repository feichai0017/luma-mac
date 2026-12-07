import Darwin
import Foundation
import Network

// This smoke executable links the production client specs without a Terminal automation prompt.
enum SessionTerminal {
    static func shellQuoted(_ text:String) -> String { "'" + text.replacingOccurrences(of:"'",with:"'\\''") + "'" }
}

private final class CPAFixtureServer {
    var listener:NWListener!
    private var reported = false
    let queue = DispatchQueue(label:"CPA.HTTP.fixture")
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener = try NWListener(using:parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue:self.queue)
            self.receive(connection,Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                guard !self.reported else { return }
                switch state {
                case .ready:
                    self.reported = true
                    continuation.resume(returning:self.listener.port!.rawValue)
                case .failed(let err):
                    self.reported = true
                    continuation.resume(throwing:err)
                default: break
                }
            }
            listener.start(queue:queue)
        }
    }
    func receive(_ c:NWConnection,_ previous:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:8192) { bytes,_,eof,error in
            var data = previous; if let bytes { data.append(bytes) }
            let text = String(decoding:data,as:UTF8.self)
            guard text.contains("\r\n\r\n") else {
                if !eof && error == nil && data.count < 16384 { self.receive(c,data) } else { c.cancel() }
                return
            }
            precondition(text.hasPrefix("GET /v1/models HTTP/1.1\r\n"),"redirect followed or unexpected HTTP request")
            let status:String, body:String, headers:String
            if text.lowercased().contains("\r\nauthorization: bearer fixture-good\r\n") {
                status = "200 OK"; headers = ""
                body = #"{"data":[{"id":"team/model"},{"id":"a"},{"id":"a"},{"id":"x;bad"}]}"#
            } else if text.lowercased().contains("\r\nauthorization: bearer fixture-redirect\r\n") {
                status = "307 Temporary Redirect"; headers = "Location: http://127.0.0.1:\(self.listener.port!.rawValue)/trap\r\n"; body = ""
            } else if text.lowercased().contains("\r\nauthorization: bearer fixture-badbody\r\n") {
                status = "200 OK"; headers = ""; body = "{}"
            } else {
                status = "401 Unauthorized"; headers = ""; body = ""
            }
            let response = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Type: application/json\r\n\(headers)Content-Length: \(body.utf8.count)\r\n\r\n" + body
            c.send(content:Data(response.utf8),completion:.contentProcessed { _ in c.cancel() })
        }
    }
}

@main struct CPASmoke {
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if let status = CPAClientLauncher.run(args) { exit(status) }
        if args.first == "--child-spec", let client = ConnectClient.allCases.first(where:{ $0.executable == args.last }) {
            let spec = GatewayClientSpec(client:client,port:8317,model:"chosen/model",key:"fixture-ephemeral-key")!
            exit(try CPAClientLauncher.start(spec))
        }
        let server = CPAFixtureServer()
        let port = try await server.start()
        defer { server.listener.cancel() }
        let ids = try await CPALocalAPI(port:port,key:"fixture-good").models()
        precondition(ids == ["a","team/model"])
        do { _ = try await CPALocalAPI(port:port,key:"fixture-redirect").models(); preconditionFailure("redirect") } catch CPAError.redirect {}
        do { _ = try await CPALocalAPI(port:port,key:"fixture-denied").models(); preconditionFailure("401") } catch CPAError.denied {}
        do { _ = try await CPALocalAPI(port:port,key:"fixture-badbody").models(); preconditionFailure("invalid body") } catch CPAError.invalidResponse {}
        for bad in ["", "a\r\nb",String(repeating:"a",count:4097)] {
            do { _ = try CPALocalAPI(port:port,key:bad); preconditionFailure("invalid key") } catch CPAError.invalidConnection {}
        }
        print("PASS real loopback /v1/models, bearer, safe model IDs, denied, invalid JSON schema and redirect refusal")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        let script = #"""
        #!/bin/sh
        set -eu
        case "$*" in *fixture-ephemeral-key*) exit 40 ;; esac
        [ "$LUMA_GATEWAY_KEY" = fixture-ephemeral-key ]
        case "$NO_PROXY" in *127.0.0.1*) ;; *) exit 41 ;; esac
        case "${0##*/}" in
          codex)
            case "$*" in *'base_url="http://127.0.0.1:8317/v1"'*'env_key="LUMA_GATEWAY_KEY"'*'wire_api="responses"'*) ;; *) exit 42 ;; esac
            ;;
          claude)
            [ "$ANTHROPIC_BASE_URL" = http://127.0.0.1:8317 ]
            [ "$ANTHROPIC_API_KEY" = fixture-ephemeral-key ]
            [ "$ANTHROPIC_MODEL" = chosen/model ]
            [ -z "${ANTHROPIC_AUTH_TOKEN-}" ]
            ;;
          opencode)
            case "$OPENCODE_CONFIG_CONTENT" in *'{env:LUMA_GATEWAY_KEY}'*) ;; *) exit 43 ;; esac
            [ "$*" = '--model luma/chosen/model' ]
            ;;
          *) exit 44 ;;
        esac
        """#
        for client in ConnectClient.allCases {
            let executable = folder.appendingPathComponent(client.executable)
            try script.write(to:executable,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
            let ticket = CPALaunchTicket(client:client,model:"chosen/model",port:8317,key:"fixture-ephemeral-key")
            var expired = ticket; expired.expires = Date(timeIntervalSince1970:0); precondition(expired.spec == nil)
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            let checkVault = ProcessInfo.processInfo.environment["LUMA_TEST_CPA_KEYCHAIN"] == "1"
            let ticketID = checkVault ? try CPATickets.put(ticket) : nil
            defer { if let ticketID { CPATickets.discard(ticketID) } }
            child.arguments = ticketID.map { ["cpa","launch",$0.uuidString] } ?? ["--child-spec",client.executable]
            var env = ProcessInfo.processInfo.environment; env["PATH"] = folder.path + ":/usr/bin:/bin"
            env["ANTHROPIC_AUTH_TOKEN"] = "fixture-prior-account"
            child.environment = env
            try child.run(); child.waitUntilExit()
            precondition(child.terminationStatus == 0,"client fixture " + client.rawValue + ": " + String(child.terminationStatus))
            if let id = ticketID {
                do { _ = try CPATickets.take(id); preconditionFailure("ticket replay") } catch CPAError.session {}
            }
        }
        print("PASS Codex, Claude Code and OpenCode process exec with per-session environment, selected model and secret-free argv")
        if ProcessInfo.processInfo.environment["LUMA_TEST_CPA_KEYCHAIN"] == "1" { print("PASS device-local Keychain single-use tickets across all three real child processes") }
    }
}
