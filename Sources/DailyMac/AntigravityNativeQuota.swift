import Foundation

/// A snapshot belongs to the current CLI. The usage response has no account identity.
enum AntigravityNativeQuota {
    struct Bucket: Identifiable, Equatable {
        let group, name, key: String
        let remainingFraction: Double
        let reset: Date?
        var id: [String] { [group, key] }
    }

    struct Sample {
        let buckets: [Bucket]
        let skipped: Int
    }

    enum Issue: LocalizedError {
        case missing, unsupported, apiKey, unavailable, changed
        var errorDescription: String? {
            switch self {
            case .missing: return "未找到本机 agy 命令。"
            case .unsupported: return "需要提供 usage 子命令的 Antigravity CLI 1.5.22 或更高版本。"
            case .apiKey: return "Gemini API Key 模式的额度请在 Google AI Studio 查看。"
            case .unavailable: return "客户端未返回可用额度。请在 Antigravity 中确认登录和连接状态。"
            case .changed: return "客户端返回的额度格式暂未识别。"
            }
        }
    }

    static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Sample {
        // Do not silently fall through to a different Keychain session when the client is in API key mode.
        guard environment["GEMINI_API_KEY"]?.isEmpty != false else { throw Issue.apiKey }
        let paths = DefaultClientSwitch(home: home, environment: environment, forDiscovery: true)
        let bins = paths.cliDirectories()
        guard let cli = paths.executable(named: "agy", in: bins) else { throw Issue.missing }
        var env = environment.filter { ["USER","LOGNAME","TMPDIR","LANG","LC_ALL","HTTP_PROXY","HTTPS_PROXY","NO_PROXY","AGY_ADC_AUTH","GOOGLE_CLOUD_QUOTA_PROJECT","GOOGLE_CLOUD_LOCATION","GOOGLE_APPLICATION_CREDENTIALS"].contains($0.key) }
        env["HOME"] = home.path
        env["PATH"] = (bins.map(\.path) + ["/usr/bin","/bin"]).joined(separator: ":")
        env["BROWSER"] = "/usr/bin/false"
        return try query(cli: cli, home: home, env: env)
    }

    static func query(cli: URL, home: URL, env: [String: String]) throws -> Sample {
        let data: Data
        do {
            // Older agy versions can interpret an unknown subcommand as a prompt.
            let version = try DefaultClientSwitch.inspect(cli, ["--version"], env: env, cwd: home, seconds: 6)
            let parts = String(decoding: version, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
            guard parts.count == 3, parts[0] == "1", let minor = Int(parts[1]), let patch = Int(parts[2]),
                  minor > 5 || (minor == 5 && patch >= 22) else { throw Issue.unsupported }
            data = try DefaultClientSwitch.inspect(cli, ["usage", "--json"], env: env, cwd: home, seconds: 12)
        } catch let issue as Issue { throw issue }
        catch { throw Issue.unavailable }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Sample {
        struct Envelope: Decodable {
            struct Command: Decodable {
                struct Payload: Decodable {
                    struct Group: Decodable {
                        struct Row: Decodable {
                            var id, name, reset_time: String?
                            var remaining_fraction: Double?
                            var enabled: Bool?
                        }
                        var name: String?
                        var buckets: [Row]?
                    }
                    let groups: [Group]
                }
                let name: String?
                let data: Payload?
            }
            let status: String
            var command: Command?
        }
        guard data.count <= 524_288, let response = try? JSONDecoder().decode(Envelope.self, from: data) else { throw Issue.changed }
        guard response.status == "SUCCESS" else { throw Issue.unavailable }
        guard let command = response.command, command.name == "usage", let groups = command.data?.groups, groups.count <= 64 else { throw Issue.changed }
        func label(_ text: String?) -> String? {
            guard let text, !text.isEmpty, text.utf8.count <= 160, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return text
        }
        var rows: [Bucket] = [], seen = Set<[String]>(), skipped = 0
        for group in groups {
            guard let name = label(group.name), let buckets = group.buckets, buckets.count <= 128 else { skipped += 1; continue }
            for bucket in buckets where bucket.enabled != false {
                guard let id = label(bucket.id), let title = label(bucket.name),
                      let fraction = bucket.remaining_fraction, fraction.isFinite, (0...1).contains(fraction) else { skipped += 1; continue }
                guard seen.insert([name, id]).inserted else { continue }
                rows.append(Bucket(group: name, name: title, key: id, remainingFraction: fraction,
                                   reset: try? LiveQuota.date(bucket.reset_time)))
            }
        }
        guard !rows.isEmpty else { throw skipped > 0 ? Issue.changed : Issue.unavailable }
        return Sample(buckets: rows, skipped: skipped)
    }
}
