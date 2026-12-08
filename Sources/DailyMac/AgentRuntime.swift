import Darwin
import Foundation

struct AgentRuntimeReport: Encodable, Sendable {
    let processes: AgentProcessSample
    let timings: [AgentTimingSample]
}

struct AgentProcessSample: Encodable, Sendable {
    struct Row: Encodable, Identifiable, Sendable {
        let id: String
        let name: String
        var processCount = 0
        var residentBytes: Int64 = 0
    }

    let sampledAt: Date
    var agents: [Row] = []
    var sharedRuntimeProcesses = 0
    var otherProcesses = 0
    var unreadableProcesses = 0
    var limited = false
    var attributedProcesses: Int { agents.reduce(0) { $0 + $1.processCount } }
    var attributedResidentBytes: Int64 { agents.reduce(0) { $0 + $1.residentBytes } }
}

enum AgentRuntime {
    static func snapshot(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         environment: [String: String] = ProcessInfo.processInfo.environment) -> AgentRuntimeReport {
        AgentRuntimeReport(processes: processes(), timings: AgentRuntimeTiming.read(home: home, environment: environment))
    }

    private static let products = AgentProductRule.all + [
        .init("goose", "Goose", app: "Goose.app", bin: "goose", home: []),
        .init("crush", "Crush", bin: "crush", home: []),
        .init("qwen", "Qwen Code", bin: "qwen", home: [])
    ]
    private static let bundles = Dictionary(uniqueKeysWithValues: products.compactMap { product in
        product.app.map { ($0.lowercased(), product) }
    })
    private static let cli = Dictionary(uniqueKeysWithValues: products.compactMap { product in
        product.binary.map { ($0.lowercased(), product) }
    })
    private static let sharedHosts: Set<String> = ["node", "bun", "deno", "electron", "ruby", "python", "python3"]
    private static let ambiguousNames: Set<String> = ["dsh", "warp", "goose", "crush"]

    // Process ownership is inferred only from the running executable, never its arguments
    // or ancestor's identity. A terminal launched by an agent can host arbitrary work.
    static func attribute(path: String, residentBytes: Int64, rows: inout [String: AgentProcessSample.Row],
                          sample: inout AgentProcessSample) {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard let name = parts.last else { sample.unreadableProcesses += 1; return }
        var match: AgentProductRule?
        for i in parts.indices.dropFirst() where parts[i] == "contents" {
            if let product = bundles[parts[i - 1]] { match = product }
        }
        if match == nil, name == "agy" { match = cli["antigravity"] }
        if match == nil, name == "dsh", parts.contains("@deepseek-ai") { match = cli[name] }
        if match == nil, !ambiguousNames.contains(name) { match = cli[name] }
        // Claude Code's native updater runs a versioned binary rather than the "claude" symlink.
        if match == nil, parts.suffix(4).dropLast().elementsEqual(["share", "claude", "versions"]),
           name.first?.isNumber == true { match = cli["claude"] }
        guard let product = match else {
            if sharedHosts.contains(name) || name.range(of: #"^python3\.\d+$"#, options: .regularExpression) != nil {
                sample.sharedRuntimeProcesses += 1
            } else { sample.otherProcesses += 1 }
            return
        }
        rows[product.id, default: .init(id: product.id, name: product.name)].processCount += 1
        rows[product.id]?.residentBytes += residentBytes
    }

    static func processes() -> AgentProcessSample {
        var sample = AgentProcessSample(sampledAt: Date())
        let uid = geteuid()
        let stride = MemoryLayout<pid_t>.stride
        let estimate = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard estimate > 0, estimate <= 4_000_000 else { sample.limited = true; return sample }
        var pids = [pid_t](repeating: 0, count: Int(estimate) / stride + 128)
        let capacity = Int32(pids.count * stride)
        let used = proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, capacity)
        guard used > 0 else { sample.limited = true; return sample }
        sample.limited = used >= capacity
        var rows: [String: AgentProcessSample.Row] = [:]
        var bytes = [CChar](repeating: 0, count: 4096)
        var seen = Set<pid_t>()
        let infoSize = Int32(MemoryLayout<proc_taskallinfo>.size)
        for pid in pids.prefix(Int(used) / stride) where pid > 0 && seen.insert(pid).inserted {
            if Task.isCancelled { sample.limited = true; break }
            var info = proc_taskallinfo()
            let length = proc_pidpath(pid, &bytes, UInt32(bytes.count))
            guard length > 0, proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, infoSize) == infoSize,
                  info.pbsd.pbi_uid == uid, info.pbsd.pbi_pid == UInt32(pid) else {
                sample.unreadableProcesses += 1
                continue
            }
            attribute(path: String(cString: bytes), residentBytes: Int64(clamping: info.ptinfo.pti_resident_size),
                      rows: &rows, sample: &sample)
        }
        sample.agents = rows.values.sorted {
            $0.residentBytes == $1.residentBytes ? $0.id < $1.id : $0.residentBytes > $1.residentBytes
        }
        return sample
    }
}
