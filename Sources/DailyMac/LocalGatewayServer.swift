import Foundation
import Network

private enum GatewayUpstreamEvent {
    case response(Int, String)
    case chunk(Data)
}

private final class GatewayUpstreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let events = AsyncThrowingStream<GatewayUpstreamEvent, Error>.makeStream(bufferingPolicy: .bufferingOldest(2))
    private let acknowledged = DispatchSemaphore(value: 0)

    func releaseChunk() { acknowledged.signal() }
    func abort() {
        events.continuation.finish(throwing: CancellationError())
        releaseChunk()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive raw: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let reply = raw as? HTTPURLResponse, !(300..<400).contains(reply.statusCode),
              (200...599).contains(reply.statusCode), let mime = reply.mimeType?.lowercased(),
              ["application/json", "text/event-stream"].contains(mime),
              reply.expectedContentLength <= LocalGatewayServer.responseCap else {
            events.continuation.finish(throwing: LocalGatewayError(502))
            completionHandler(.cancel)
            return
        }
        events.continuation.yield(.response(reply.statusCode, mime))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        // Pause the upstream socket and hold this request's private serial delegate until the
        // downstream write completes. At most one slice is in flight, even for data already queued
        // by URLSession when suspension took effect. Cancellation releases the same waiter.
        guard data.count <= LocalGatewayServer.responseCap else {
            events.continuation.finish(throwing: LocalGatewayError(502))
            dataTask.cancel()
            return
        }
        dataTask.suspend()
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(data.endIndex, offset + 128 * 1024)
            guard case .enqueued = events.continuation.yield(.chunk(Data(data[offset..<end]))) else {
                dataTask.cancel()
                return
            }
            acknowledged.wait()
            offset = end
        }
        dataTask.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { events.continuation.finish(throwing: error) }
        else { events.continuation.finish() }
    }
}

struct LocalGatewayForwarder {
    typealias Begin = (Int, String) async throws -> Void
    typealias Write = (Data) async throws -> Void
    typealias Forward = (URLRequest, Begin, Write) async throws -> Void
    var perform: Forward

    init(perform: @escaping Forward) { self.perform = perform }

    init(configuration: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        perform = { request, begin, write in
            let config = configuration()
            if request.url?.host == "127.0.0.1" { config.connectionProxyDictionary = [:] }
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForResource = 1200
            let delegate = GatewayUpstreamDelegate()
            let delegateQueue = OperationQueue()
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.qualityOfService = .utility
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: delegateQueue)
            let task = session.dataTask(with: request)
            defer { delegate.abort(); session.invalidateAndCancel() }
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                task.resume()
                for try await event in delegate.events.stream {
                    try Task.checkCancellation()
                    switch event {
                    case let .response(status, mime): try await begin(status, mime)
                    case let .chunk(data):
                        defer { delegate.releaseChunk() }
                        try await write(data)
                    }
                }
                try Task.checkCancellation()
            } onCancel: {
                delegate.abort()
                session.invalidateAndCancel()
            }
        }
    }
}

// Listener lifecycle, connection ownership and mutable credential state are confined to queue.
final class LocalGatewayServer: @unchecked Sendable {
    enum Event {
        case ready(UInt16)
        case finished(status: Int, bytes: Int, model: String?, identity: UUID?)
        case failed(portInUse: Bool)
    }

    static let responseCap = 64 * 1024 * 1024
    private let queue = DispatchQueue(label: "org.luma-mac.gateway.listener", qos: .utility)
    private let listener: NWListener
    private let routes: GatewayRoutes
    private let localKey: String
    private let forwarder: LocalGatewayForwarder
    private var connections: [UUID: (NWConnection, Task<Void, Never>, Task<Void, Never>)] = [:]
    private var started = false
    private var closed = false
    private let observe: (GatewayReceipt) -> Void
    private let report: (Event) -> Void

    init(routes: GatewayRoutes, localKey: String, port: UInt16,
         forwarder: LocalGatewayForwarder = .init(), observe: @escaping (GatewayReceipt) -> Void = { _ in }, report: @escaping (Event) -> Void) throws {
        guard LocalGatewayHeader.acceptsKey(localKey) else { throw LocalGatewayError(401) }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1", port:NWEndpoint.Port(rawValue:port)!)
        params.requiredInterfaceType = .loopback
        self.listener = try NWListener(using:params)
        self.routes = routes
        self.localKey = localKey
        self.forwarder = forwarder
        self.report = report
        self.observe = observe
    }

    func start() { queue.async { self.beginListening() } }

    private func beginListening() {
        guard !started, !closed else { return }
        started = true
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = self.listener.port { self.report(.ready(port.rawValue)) }
            case .waiting(.posix(.EADDRINUSE)):
                self.report(.failed(portInUse:true))
                self.close()
            case .failed(let error):
                self.report(.failed(portInUse:error == .posix(.EADDRINUSE)))
                self.close()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.closed, let port = self.listener.port?.rawValue, self.connections.count < 8 else {
                connection.cancel()
                return
            }
            let id = UUID()
            connection.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.connections[id]?.1.cancel() }
            }
            connection.start(queue: self.queue)
            let task = Task { [weak self, routes, localKey, forwarder, observe] in
                let result = await Self.serve(connection, routes, port, localKey, forwarder, observe)
                connection.cancel()
                self?.queue.async { [weak self] in
                    guard let self, let previous = self.connections.removeValue(forKey: id) else { return }
                    previous.2.cancel()
                    self.report(.finished(status: result.status, bytes: result.bytes, model: result.model, identity: result.identity))
                }
            }
            let deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1200)) } catch { return }
                self?.queue.async { [weak self] in
                    guard let current = self?.connections[id] else { return }
                    current.1.cancel()
                    current.0.cancel()
                }
            }
            self.connections[id] = (connection, task, deadline)
        }
        listener.start(queue: queue)
    }

    func stop() { queue.async { self.close() } }

    private func close() {
        guard !closed else { return }
        closed = true
        listener.cancel()
        for (connection, task, deadline) in connections.values {
            deadline.cancel()
            task.cancel()
            connection.cancel()
        }
        connections.removeAll()
        routes.replace([:])
    }

    private static func serve(_ conn: NWConnection, _ routes: GatewayRoutes, _ port: UInt16,
                              _ localKey: String, _ forwarder: LocalGatewayForwarder, _ observe: (GatewayReceipt) -> Void) async -> (status: Int, bytes: Int, model: String?, identity: UUID?) {
        // Limit unauthenticated/partial clients to a brief request-read window.
        let deadline = Task {
            try await Task.sleep(nanoseconds: 15_000_000_000)
            conn.cancel()
        }
        defer { deadline.cancel() }
        var status = 502
        var responseStarted = false
        var byteCount = 0
        var model: String?
        var identity: UUID?
        var meter: GatewayMeter?
        var complete = false
        do {
            var buffer = Data()
            while buffer.range(of: LocalGatewayHeader.separator) == nil {
                if buffer.count > LocalGatewayHeader.headerCap { throw LocalGatewayError(431) }
                buffer.append(try await receive(conn))
            }
            guard let boundary = buffer.range(of: LocalGatewayHeader.separator) else { throw LocalGatewayError(400) }
            let header = try LocalGatewayHeader.parse(Data(buffer[..<boundary.lowerBound]), port: port, localKey: localKey)
            let route = try routes.resolve(header.path)
            identity = route.identity
            var body = Data(buffer[boundary.upperBound...])
            while body.count < header.length { body.append(try await receive(conn)) }
            let request = try header.upstream(provider: route.provider, key: route.key, body: body, modelOverride:route.model,streamUsage:route.streamUsage,custom:route.endpoint)
            model = LocalGatewayHeader.modelCategory(in:request.httpBody ?? body)
            if let track = GatewayTrack(path:header.path), header.path == track.path {
                struct PricingOptions: Decodable { let service_tier: String? }
                let tier = (try? JSONDecoder().decode(PricingOptions.self,from:body))?.service_tier
                let original = route.model == nil ? model ?? "其他模型" : LocalGatewayHeader.modelCategory(in:body)
                meter = GatewayMeter(route:route,track:track,requested:original,forwarded:model,requestedTier:tier)
            }
            deadline.cancel()
            try Task.checkCancellation()
            try await forwarder.perform(request, { code, mime in
                meter?.begin(mime:mime)
                let head = "HTTP/1.1 \(code) Upstream\r\nContent-Type: \(mime)\r\nCache-Control: no-store\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n"
                try await send(Data(head.utf8), conn)
                status = code
                responseStarted = true
            }, { chunk in
                guard !chunk.isEmpty else { return }
                guard byteCount <= responseCap - chunk.count else { throw LocalGatewayError(502) }
                meter?.feed(chunk)
                var framed = Data((String(chunk.count, radix: 16) + "\r\n").utf8)
                framed.append(chunk)
                framed.append(contentsOf: [13, 10])
                try await send(framed, conn)
                byteCount += chunk.count
            })
            complete = true
            try await send(Data("0\r\n\r\n".utf8), conn)
        } catch {
            if (error as? URLError)?.code == .timedOut { status = 504 }
            else if error is CancellationError { status = 499 }
            else { status = (error as? LocalGatewayError)?.status ?? 502 }
            if !responseStarted && !Task.isCancelled {
                let failure = LocalGatewayError(status)
                let body = Data(("{\"error\":{\"message\":\"" + failure.message + "\"}}").utf8)
                let head = "HTTP/1.1 \(status) Error\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: \(body.count)\r\n\r\n"
                try? await send(Data(head.utf8) + body, conn)
            }
        }
        if let receipt = meter?.finish(status:status,complete:complete) { observe(receipt) }
        return (status, byteCount, model, identity)
    }

    private static func receive(_ conn: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { data, _, _, error in
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error as Error? ?? LocalGatewayError(400)) }
            }
        }
    }

    private static func send(_ data: Data, _ conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { issue in
                if let issue { continuation.resume(throwing: issue) } else { continuation.resume() }
            })
        }
    }
}
