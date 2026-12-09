import Darwin
import Foundation
import CryptoKit

enum ProfileQuotaError: LocalizedError {
    case missingCLI, login, timeout, unavailable, unsafe, empty
    var errorDescription: String? {
        switch self {
        case .missingCLI: return "没有在常用安装路径找到官方客户端。"
        case .login: return "该独立档案尚未登录或登录已失效，请使用此档案的官方登录入口。"
        case .timeout: return "本次配额查询超时，保留上次记录。"
        case .unavailable: return "官方客户端未提供可用的配额响应。"
        case .unsafe: return "档案目录或文件无法安全访问。"
        case .empty: return "此档案还没有收到有效的配额窗口。"
        }
    }
}

enum QuotaProfile {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path:"Library/Application Support/Luma/QuotaProfiles")
    }
    static func directory(_ id:UUID,root:URL = root) throws -> URL {
        let folder = root.appending(path:id.uuidString.lowercased(),directoryHint:.isDirectory)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path else { throw ProfileQuotaError.unsafe }
        var statbuf = stat()
        guard lstat(folder.path,&statbuf) == 0, statbuf.st_uid == getuid(), statbuf.st_mode & S_IFMT == S_IFDIR,
              statbuf.st_mode & 0o077 == 0 else { throw ProfileQuotaError.unsafe }
        return folder
    }

    static func executable(_ name:String) throws -> URL {
        let fm = FileManager.default
        let paths = ["/opt/homebrew/bin","/usr/local/bin",fm.homeDirectoryForCurrentUser.appending(path:".local/bin").path,
                     "/Applications/Codex.app/Contents/Resources"]
        guard ["codex","claude"].contains(name), let path = paths.map({ URL(fileURLWithPath:$0).appending(path:name) }).first(where:{fm.isExecutableFile(atPath:$0.path)}) else { throw ProfileQuotaError.missingCLI }
        return path
    }
    static func claudeEnvironment(for folder:String) -> [String] {
        let isolated = ["ANTHROPIC_API_KEY","ANTHROPIC_AUTH_TOKEN","CLAUDE_CODE_OAUTH_TOKEN","ANTHROPIC_BASE_URL",
                        "ANTHROPIC_CUSTOM_HEADERS","CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR","CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR"]
        return ["/usr/bin/env"] + isolated.flatMap { ["-u",$0] }
            + ["CLAUDE_CODE_USE_BEDROCK=0","CLAUDE_CODE_USE_VERTEX=0","CLAUDE_CODE_USE_FOUNDRY=0","CLAUDE_CONFIG_DIR="+folder]
    }
    static let codexConfig = ["-c", "cli_auth_credentials_store=\"file\""]
    static func command(for profile:AccountProfile,login:Bool,app:String) throws -> String {
        let path = try directory(profile.id).path
        let isCodex = profile.source == .codexLive
        guard isCodex || profile.source == .claudeStatus else { throw AccountFailure.input }
        let cli = try executable(isCodex ? "codex":"claude").path
        func q(_ str:String) -> String { "'" + str.replacingOccurrences(of:"'",with:"'\\''") + "'" }
        var command: [String]
        if isCodex {
            command = ["/usr/bin/env","-u","OPENAI_API_KEY","-u","CODEX_API_KEY","-u","OPENAI_BASE_URL","CODEX_HOME="+path,cli] + codexConfig
            if login { command.append("login") }
        } else {
            command = claudeEnvironment(for:path) + [cli]
            if login { command += ["auth","login"] }
            else {
                let hook = q(app) + " quota claude-status " + profile.id.uuidString
                let data = try JSONSerialization.data(withJSONObject:["statusLine":["type":"command","command":hook]])
                command += ["--settings",String(decoding:data,as:UTF8.self)]
            }
        }
        return command.map(q).joined(separator:" ")
    }

    static func captureClaude(_ input:Data, at date:Date, folder:URL) throws -> AccountSnapshot {
        struct Status:Decodable {
            struct Window:Decodable { let used_percentage:Decimal?; let resets_at:Double? }
            let rate_limits:[String:Window]?
        }
        guard input.count <= 128*1024 else { throw AccountFailure.oversized }
        let row = try JSONDecoder().decode(Status.self,from:input)
        var metrics:[AccountMetric] = [], notes:[String] = []
        var expiry:Date?
        var complete = row.rate_limits?.keys.allSatisfy { ["five_hour", "seven_day"].contains($0) } == true
        for (key,title,minutes) in [("five_hour","5 小时",300),("seven_day","7 天",10_080)] {
            guard let window = row.rate_limits?[key] else { continue }
            guard var metric = LiveQuota.percentage(title+"已用",window.used_percentage) else { complete = false; continue }
            metric.window = .init(pool: "claude", position: key, minutes: minutes)
            if let reset = window.resets_at {
                let time = Date(timeIntervalSince1970:reset)
                guard time > date else { complete = false; continue }
                metric.resetsAt = time
                expiry = min(expiry ?? time,time)
                notes.append(title+"重置于 "+LiveQuota.dateLabel(time))
            }
            metrics.append(metric)
        }
        guard !metrics.isEmpty else { throw ProfileQuotaError.empty }
        let result = AccountSnapshot(updated:date,metrics:metrics,notes:notes+["Claude Code 状态栏事件 · 时间为本机收到事件的时间。"],completeQuotaWindows:complete)
        let data = try JSONEncoder().encode(ClaudeRecord(snapshot:result,expires:expiry))
        try data.write(to:folder.appending(path:"claude-quota.json"),options:.atomic)
        return result
    }
    private struct ClaudeRecord:Codable { let snapshot:AccountSnapshot; let expires:Date? }
    static func snapshot(_ profile:AccountProfile) async throws -> AccountSnapshot {
        let folder = try directory(profile.id)
        if profile.source == .claudeStatus {
            let url = folder.appending(path:"claude-quota.json")
            guard url.resolvingSymlinksInPath().path == url.path, let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size < 32768,
                  let row = try? JSONDecoder().decode(ClaudeRecord.self,from:Data(contentsOf:url)), row.expires.map({$0>Date()}) ?? true else { throw ProfileQuotaError.empty }
            return row.snapshot
        }
        let cli = try executable("codex")
        return try await Task.detached(priority:.utility) { try codex(cli:cli,folder:folder) }.value
    }

    static func codex(cli:URL,folder:URL,timeout:TimeInterval = 22, diagnostics: FileHandle = .nullDevice) throws -> AccountSnapshot {
        try withCodexAccount(cli:cli, folder:folder, timeout:timeout, diagnostics:diagnostics) { account, limits in
            guard account["type"] as? String == "chatgpt" else { throw ProfileQuotaError.login }
            return try codexLimits(limits(), now:Date(), identity:account["email"] as? String)
        }
    }

    static func codexLoginIdentity(cli: URL, folder: URL) throws -> String? {
        try withCodexAccount(cli:cli, folder:folder, timeout:12, diagnostics:.nullDevice) { account, _ in
            if account["type"] as? String == "apiKey" { return nil }
            guard account["type"] as? String == "chatgpt", let email = account["email"] as? String, !email.isEmpty, email.utf8.count < 256,
                  email.rangeOfCharacter(from:.controlCharacters) == nil else { throw ProfileQuotaError.login }
            return email
        }
    }

    static func withCodexAccount<T>(cli: URL, folder: URL, timeout: TimeInterval, diagnostics: FileHandle,
                                    nativeEnvironment: [String:String]? = nil, profileFileCredentials: Bool = false,
                                    _ body: ([String:Any], () throws -> [String:Any]) throws -> T) throws -> T {
        let proc = Process(), input = Pipe(), output = Pipe()
        proc.executableURL = cli
        proc.arguments = (nativeEnvironment == nil || profileFileCredentials ? codexConfig : []) + ["app-server","--listen","stdio://"]
        proc.standardInput = input; proc.standardOutput = output; proc.standardError = diagnostics
        proc.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment.filter { ["PATH","HOME","USER","LOGNAME","TMPDIR","LANG","LC_ALL","SSL_CERT_FILE","SSL_CERT_DIR"].contains($0.key) }
        env["CODEX_HOME"] = folder.path
        env["PATH"] = cli.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        proc.environment = nativeEnvironment ?? env
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw ProfileQuotaError.unavailable }
        try proc.run()
        defer {
            try? input.fileHandleForWriting.close()
            if proc.isRunning { proc.terminate() }
            try? output.fileHandleForReading.close()
        }
        var buffer = Data(), seen = 0
        let until = ProcessInfo.processInfo.systemUptime + timeout
        func send(_ obj:[String:Any]) throws {
            var bytes = try JSONSerialization.data(withJSONObject:obj); bytes.append(10)
            try input.fileHandleForWriting.write(contentsOf:bytes)
        }
        func receive(_ id:Int) throws -> [String:Any] {
            while until > ProcessInfo.processInfo.systemUptime {
                try Task.checkCancellation()
                if let cut = buffer.firstIndex(of:10) {
                    let line = Data(buffer[..<cut]); buffer.removeSubrange(...cut)
                    guard let obj = (try? JSONSerialization.jsonObject(with:line)) as? [String:Any],obj["id"] as? Int == id else { continue }
                    if obj["error"] != nil { throw ProfileQuotaError.unavailable }
                    guard let result = obj["result"] as? [String:Any] else { throw ProfileQuotaError.unavailable }
                    return result
                }
                let fd = output.fileHandleForReading.fileDescriptor
                var event = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
                let ready = poll(&event,1,200)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { throw ProfileQuotaError.unavailable }
                var bytes = [UInt8](repeating:0,count:8192)
                let n = Darwin.read(fd,&bytes,bytes.count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ProfileQuotaError.unavailable }
                seen += n
                guard seen <= 1024*1024 else { throw AccountFailure.oversized }
                buffer.append(contentsOf:bytes.prefix(n))
            }
            throw ProfileQuotaError.timeout
        }
        try send(["id":1,"method":"initialize","params":["clientInfo":["name":"luma","title":"Luma","version":"0.16.1"]]])
        _ = try receive(1)
        try send(["method":"initialized","params":[:]])
        try send(["id":2,"method":"account/read","params":["refreshToken":false]])
        guard let account = try receive(2)["account"] as? [String:Any] else { throw ProfileQuotaError.login }
        return try body(account) {
            try send(["id":3,"method":"account/rateLimits/read","params":[:]])
            return try receive(3)
        }
    }

    static func codexIdentityFingerprint(_ identity: String?) -> String? {
        guard let identity, !identity.isEmpty, identity.utf8.count <= 256 else { return nil }
        return SHA256.hash(data: Data(identity.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func codexLimits(_ response:[String:Any],now:Date,identity:String?) throws -> AccountSnapshot {
        var limits = response["rateLimitsByLimitId"] as? [String:[String:Any]] ?? [:]
        if let base = response["rateLimits"] as? [String:Any] {
            let key = base["limitId"] as? String ?? "codex"
            if limits[key] == nil { limits[key] = base }
        }
        var metrics:[AccountMetric] = [], notes:[String] = []
        var complete = limits.count <= 32
        for key in limits.keys.sorted().prefix(32) {
            guard let limit = limits[key] else { continue }
            var found = false
            for name in ["primary","secondary"] {
                guard let raw = limit[name], !(raw is NSNull) else { continue }
                guard let window = raw as? [String:Any], let percent = window["usedPercent"] as? Int else { complete = false; continue }
                found = true
                let mins = window["windowDurationMins"] as? Int
                let title = String(key.prefix(70)) + " · " + (mins.map { $0 % 1440 == 0 ? "\($0/1440) 天" : ($0 % 60 == 0 ? "\($0/60) 小时" : "\($0) 分钟") } ?? (name == "primary" ? "主窗口":"次窗口"))
                guard var metric = LiveQuota.percentage(title+"已用",Decimal(percent)) else { complete = false; continue }
                metric.window = .init(pool: key, position: name, minutes: mins)
                if let reset = window["resetsAt"] as? Double, reset.isFinite {
                    let time = Date(timeIntervalSince1970:reset)
                    notes.append(title+"重置于 "+LiveQuota.dateLabel(time))
                    metric.resetsAt = time
                }
                metrics.append(metric)
            }
            if !found { complete = false }
        }
        guard !metrics.isEmpty else { throw ProfileQuotaError.empty }
        if let identity { notes.insert("官方登录身份 · "+String(identity.prefix(150)),at:0) }
        return .init(updated:now,metrics:metrics,notes:notes,accountFingerprint:codexIdentityFingerprint(identity),completeQuotaWindows:complete)
    }
}
