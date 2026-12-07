import Foundation
import Darwin

private actor GatewayRecorder {
    var calls = 0
    func called() { calls += 1 }
}

private final class FixtureUpstreamProtocol: URLProtocol, @unchecked Sendable {
    static let chunk = Data(repeating: 97, count: 32 * 1024)
    private var producer: Task<Void,Never>?
    private let lock = NSLock()
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path
        if path == "/timeout" { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        let mime = path == "/binary" ? "image/png" : "text/event-stream"
        var headers = ["Content-Type": mime]
        if path == "/huge" { headers["Content-Length"] = String(LocalGatewayServer.responseCap + 1) }
        if path == "/redirect" { headers["Location"] = "https://fixture.invalid/never-follow" }
        let response = HTTPURLResponse(url: url, statusCode: path == "/redirect" ? 307 : 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if path == "/hanging" { return }
        if path != "/stream" { client?.urlProtocolDidFinishLoading(self); return }
        let task = Task { [weak self] in
            for _ in 0..<64 {
                do { try await Task.sleep(for: .milliseconds(2)) } catch { return }
                guard let self, !self.isStopped() else { return }
                self.client?.urlProtocol(self, didLoad: Self.chunk)
            }
            guard let self, !self.isStopped() else { return }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        lock.lock()
        producer = task
        if stopped { task.cancel() }
        lock.unlock()
    }
    private func isStopped() -> Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    override func stopLoading() {
        lock.lock()
        stopped = true
        producer?.cancel()
        lock.unlock()
    }
}

@main struct LocalGatewaySmoke {
    static func main() async throws {
        alarm(40)
        try headers()
        try await transport()
        try await roundTrip()
        alarm(0)
        print("Local gateway fixtures passed: restricted routes, fixed upstream, bearer auth, loopback HTTP, synthetic SSE, stream bounds, cancellation and model stats")
    }

    static let body = Data(#"{"model":"test","stream":true}"#.utf8)
    static func headers() throws {
        precondition(LocalGatewayHeader.modelCategory(in: Data(#"{"model":"gpt-5"}"#.utf8)) == "gpt-5")
        precondition(LocalGatewayHeader.modelCategory(in: Data(#"{"model":"sk-fake-credential"}"#.utf8)) == "其他模型")
        let key = try LocalGatewayHeader.localKey()
        let key2 = try LocalGatewayHeader.localKey()
        let hugeHeader = Data(repeating: 65, count: LocalGatewayHeader.headerCap + 1)
        do {
            _ = try LocalGatewayHeader.parse(hugeHeader, provider: .openAI, port: 8081, localKey: key)
            preconditionFailure()
        } catch let failure as LocalGatewayError { precondition(failure.status == 431) }
        precondition(key != key2 && key.count == 69)
        let wire = "POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1:8081\r\nAuthorization: Bearer " + key + "\r\nContent-Type: application/json\r\nContent-Length: " + String(body.count)
        let first = try LocalGatewayHeader.parse(Data(wire.utf8), provider: .openAI, port: 8081, localKey: key)
        let outgoing = try first.upstream(provider: .openAI, key: "fixture-upstream", body: body)
        precondition(outgoing.url?.absoluteString == "https://api.openai.com/v1/responses")
        precondition(outgoing.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-upstream" && outgoing.httpBody == body)
        for (old, replacement, status) in [("POST", "GET", 405), ("responses", "responses?host=other", 404), ("127.0.0.1", "example.com", 403),
                                          (key, key2, 401), ("Content-Type:", "Origin: https://example.com\r\nContent-Type:", 403),
                                          ("Content-Type:", "Transfer-Encoding: chunked\r\nContent-Type:", 400),
                                          ("Content-Type:", "Sec-Fetch-Site: cross-site\r\nContent-Type:", 403),
                                          ("Content-Type:", "Expect: 100-continue\r\nContent-Type:", 400),
                                          ("Content-Type:", "Content-Encoding: gzip\r\nContent-Type:", 400),
                                          ("Content-Length:", "Content-Length: 7\r\nContent-Length:", 400),
                                          ("Content-Length:", "Length:", 411), ("application/json", "text/html", 415),
                                          ("Content-Length: \(body.count)", "Content-Length: 5000000", 413)] {
            do {
                _ = try LocalGatewayHeader.parse(Data(wire.replacingOccurrences(of: old, with: replacement).utf8),
                                                 provider: .openAI, port: 8081, localKey: key)
                preconditionFailure()
            } catch let error as LocalGatewayError { precondition(error.status == status) }
        }
        let other = wire.replacingOccurrences(of: "/v1/responses", with: "/v1/messages")
        let second = try LocalGatewayHeader.parse(Data(other.utf8), provider: .anthropic, port: 8081, localKey: key)
        let anthropic = try second.upstream(provider: .anthropic, key: "fixture-anthropic", body: body)
        precondition(anthropic.url?.host == "api.anthropic.com" && anthropic.value(forHTTPHeaderField: "x-api-key") == "fixture-anthropic")
        precondition(anthropic.value(forHTTPHeaderField: "Authorization") == nil && anthropic.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        do { _ = try second.upstream(provider: .openAI, key: "unused", body: body); preconditionFailure() } catch {}
        let chat = wire.replacingOccurrences(of: "/v1/responses", with: "/v1/chat/completions")
        for provider in [LocalGatewayProvider.deepseek, .ollama] {
            let header = try LocalGatewayHeader.parse(Data(chat.utf8), provider: provider, port: 8081, localKey: key)
            let upstream = try header.upstream(provider: provider, key: "fixture-ignored-locally", body: body)
            if provider == .deepseek {
                precondition(upstream.url?.absoluteString == "https://api.deepseek.com/chat/completions")
                precondition(upstream.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-ignored-locally")
            } else {
                precondition(upstream.url?.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")
                precondition(upstream.value(forHTTPHeaderField: "Authorization") == nil)
            }
            do { _ = try LocalGatewayHeader.parse(Data(wire.utf8), provider: provider, port: 8081, localKey: key); preconditionFailure() } catch {}
        }
    }

    static func transport() async throws {
        let forwarder = LocalGatewayForwarder(configuration: {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FixtureUpstreamProtocol.self]
            return config
        })
        func fixture(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://fixture.invalid/" + path)!) }
        var bytes = 0
        var statuses = 0
        try await forwarder.perform(fixture("stream"), { status, mime in
            precondition(status == 200 && mime == "text/event-stream"); statuses += 1
        }, { chunk in
            precondition(chunk.allSatisfy { $0 == 97 })
            bytes += chunk.count
            try await Task.sleep(for: .milliseconds(5))
        })
        precondition(bytes == 2 * 1024 * 1024 && statuses == 1)
        for path in ["huge", "binary", "redirect", "timeout"] {
            do {
                try await forwarder.perform(fixture(path), { _, _ in preconditionFailure() }, { _ in preconditionFailure() })
                preconditionFailure()
            } catch { }
        }
        let ready = AsyncStream.makeStream(of: Int.self)
        let stopped = Task {
            try await forwarder.perform(fixture("hanging"), { status, _ in ready.continuation.yield(status) }, { _ in preconditionFailure() })
        }
        for await code in ready.stream { precondition(code == 200); break }
        stopped.cancel()
        do { try await stopped.value; preconditionFailure() } catch {}
        ready.continuation.finish()
    }

    static func roundTrip() async throws {
        let ready = AsyncStream.makeStream(of: LocalGatewayServer.Event.self)
        let recorder = GatewayRecorder()
        let first = Data("data: fixture-one\n\n".utf8)
        let second = Data("data: {\"response\":{\"model\":\"gpt-4.1\",\"usage\":{\"input_tokens\":5,\"output_tokens\":7}}}\n\n".utf8)
        let receipts = AsyncStream.makeStream(of:GatewayReceipt.self)
        let identity = UUID()
        let routes = GatewayRoutes([.responses:.init(identity:identity,provider:.openAI,key:"upstream-fixture",model:nil)])
        let gateway = try LocalGatewayServer(routes:routes, localKey: "local-fixture", port:0,
                                             forwarder: .init(perform: { request, begin, write in
            await recorder.called()
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer upstream-fixture")
            precondition(request.httpBody == body && request.url?.absoluteString == "https://api.openai.com/v1/responses")
            try await begin(200, "text/event-stream")
            try await write(first)
            try await Task.sleep(nanoseconds: 20_000_000)
            try await write(second)
        }), observe:{ receipts.continuation.yield($0) }, report: { ready.continuation.yield($0) })
        gateway.start()
        defer { gateway.stop(); ready.continuation.finish() }
        var events = ready.stream.makeAsyncIterator()
        guard case .ready(let port) = await events.next() else { throw LocalGatewayError(503) }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/responses")!, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        let client = URLSession(configuration: config)
        defer { client.invalidateAndCancel() }
        let (_, rejected) = try await client.data(for: request)
        precondition((rejected as? HTTPURLResponse)?.statusCode == 401)
        guard case .finished(status: 401, bytes: 0, model: nil, identity:nil) = await events.next() else { throw LocalGatewayError(502) }
        request.setValue("Bearer local-fixture", forHTTPHeaderField: "Authorization")
        let (payload, response) = try await client.data(for: request)
        precondition((response as? HTTPURLResponse)?.statusCode == 200 && response.mimeType == "text/event-stream")
        precondition(payload == first + second)
        let calls = await recorder.calls
        precondition(calls == 1)
        guard case .finished(let status, let bytes, let model, let actual) = await events.next() else { throw LocalGatewayError(502) }
        precondition(status == 200 && bytes == first.count + second.count && model == "其他模型" && actual == identity)
        var records = receipts.stream.makeAsyncIterator()
        let row = await records.next()
        precondition(row?.identity == identity && row?.input == 5 && row?.output == 7 && row?.model == "gpt-4.1")
    }
}
