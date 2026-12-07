import Foundation

struct CPAManagedService {
    let process: Process
    let api: CPALocalAPI
    let config: URL
    let managementKey: String
    let binary: URL

    static func launch(store: CPAReleaseStore, port: UInt16, diagnostics: FileHandle = .nullDevice) throws -> Self {
        guard port >= 1024, let version = try store.load().current else { throw GatewayPoolError("请先安装 CPA 并选择有效的端口。") }
        let binary = try store.executable(version)
        let auth = store.root.appendingPathComponent("accounts",isDirectory:true)
        try FileManager.default.createDirectory(at:auth,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let key = try LocalGatewayHeader.localKey(), managementKey = try LocalGatewayHeader.localKey()
        let config = store.root.appendingPathComponent("managed.yaml")
        // YAML accepts JSON scalar quoting, including backslashes and non-ASCII home paths.
        let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes
        let path = String(decoding:try encoder.encode(auth.path),as:UTF8.self)
        let text = """
        config-version: 8
        server:
          host: "127.0.0.1"
          port: \(port)
        management:
          allow-remote: false
          secret-key: "\(managementKey)"
          disable-control-panel: true
        access:
          api-keys: ["\(key)"]
        oauth:
          auth-dir: \(path)
        observability:
          logging:
            request-log: false
          usage:
            usage-statistics-enabled: true
            redis-usage-queue-retention-seconds: 3600
        """
        try Data(text.utf8).write(to:config,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:config.path)
        let process = Process()
        process.executableURL = binary; process.arguments = ["-config",config.path,"-local-model"]
        process.currentDirectoryURL = store.root
        process.environment = ["HOME":store.root.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","TMPDIR":NSTemporaryDirectory()]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = diagnostics; process.standardError = diagnostics
        try process.run()
        return .init(process:process,api:try CPALocalAPI(port:port,key:key),config:config,managementKey:managementKey,binary:binary)
    }
    func waitUntilReady() async throws {
        // Confirm that this exact child owns the listener before sending its local client key.
        for _ in 0..<40 {
            guard process.isRunning else { throw GatewayPoolError("CPA 启动后已退出（状态 \(process.terminationStatus)），请检查端口与配置。") }
            if ownsListener {
                _ = try await api.models()
                return
            }
            try await Task.sleep(for:.milliseconds(150))
        }
        throw GatewayPoolError("CPA 未在指定端口就绪。")
    }
    private var ownsListener: Bool {
        let lsof = Process(), output = Pipe()
        lsof.executableURL = URL(fileURLWithPath:"/usr/sbin/lsof")
        lsof.arguments = ["-nP","-a","-p",String(process.processIdentifier),"-iTCP:" + String(api.port),"-sTCP:LISTEN","-Fn"]
        lsof.standardOutput = output; lsof.standardError = FileHandle.nullDevice
        do { try lsof.run() } catch { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        lsof.waitUntilExit()
        return lsof.terminationStatus == 0 && String(decoding:data,as:UTF8.self).split(whereSeparator:\.isNewline).contains("n127.0.0.1:" + String(api.port))
    }
    func stop() {
        if process.isRunning { process.terminate() }
    }
}
