import CoreFoundation
import Darwin
import Foundation

// The Swift Foundation overlay resolves file-reference URLs into path URLs.
// Dispatch the public NSFileManager selector with its original NSURL type so a
// filename replacement cannot redirect the move to a different file ID.
@objc private protocol AgentTrashByReference {
    @objc(trashItemAtURL:resultingItemURL:error:)
    func trashAgentReference(_ reference: NSURL, resultingItem: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws
}

struct AgentInventoryItem: Encodable, Identifiable {
    let id: String
    let name: String
    let installations: [String]
    let dataRoots: [String]
    var detected: Bool { !installations.isEmpty || !dataRoots.isEmpty }
    private enum CodingKeys: String, CodingKey { case id, name, installations, dataRoots, detected }
    func encode(to encoder: Encoder) throws {
        var keys = encoder.container(keyedBy:CodingKeys.self)
        try keys.encode(id,forKey:.id)
        try keys.encode(name,forKey:.name)
        try keys.encode(installations,forKey:.installations)
        try keys.encode(dataRoots,forKey:.dataRoots)
        try keys.encode(detected,forKey:.detected)
    }
}

enum AgentArtifactState: String, Codable {
    case selectable, protected, excluded, running, recent, incomplete, uncertain, empty, missingCacheEvidence, ruleAge
    var label: String {
        switch self {
        case .selectable: return "可移入废纸篓"
        case .protected: return "仅查看"
        case .excluded: return "按设置保留"
        case .running: return "应用正在运行"
        case .recent: return "24 小时内有写入"
        case .incomplete: return "部分统计"
        case .uncertain: return "保留待核对"
        case .missingCacheEvidence: return "缺少缓存标记"
        case .ruleAge: return "未满规则保留时长"
        case .empty: return "空缓存"
        }
    }
}

struct AgentArtifact: Encodable, Identifiable {
    let product: String
    let source: String
    let role: AgentArtifactRole
    let state: AgentArtifactState
    let relativePath: String
    let allocatedBytes: Int64
    let files: Int
    let complete: Bool
    let signature: String
    let largeFiles: [AgentArtifactFiles.LargeFile]
    var ruleID: String?
    var ruleGeneration: UUID?
    var id: String { "\(source)|\(product)|\(relativePath)" }
    enum CodingKeys: String, CodingKey {
        case product, source, role, state, relativePath, allocatedBytes, files, complete, largeFiles, ruleID
    }
}

struct AgentArtifactReceipt: Identifiable {
    let id: String
    let message: String
    let moved: Bool
}

struct AgentDesktopActivity {
    var active = Set<String>()
    var unknown = false

    static func current() -> Self {
        var result = Self()
        let apps = AgentProductRule.all.compactMap(\.app)
        let count = Int(proc_listallpids(nil, 0))
        guard count > 0, count < 500_000 else { result.unknown = true; return result }
        var ids = [pid_t](repeating: 0, count: count + 128)
        let found = Int(proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.size)))
        guard found > 0, found < ids.count else { result.unknown = true; return result }
        for pid in ids.prefix(found) where pid > 0 {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
                  info.pbi_uid == getuid() else { continue }
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else {
                if kill(pid, 0) == 0 { result.unknown = true }
                continue
            }
            let executable = String(cString: path)
            for app in apps where executable.contains("/" + app + "/Contents/") { result.active.insert(app) }
        }
        return result
    }
}

struct AgentArtifactScanner {
    let home: URL
    var workspace: URL?
    let retention: AgentRetentionSettings
    let customRules: MaintenanceRuleStore
    var includeSystem = true
    var activity: () -> AgentDesktopActivity = AgentDesktopActivity.current
    var now: () -> Date = Date.init
    var budgets: () -> AgentArtifactFiles.Budget = { .init() }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, workspace: URL? = nil,
         retention: AgentRetentionSettings = AgentRetentionSettings()) {
        self.customRules = MaintenanceRuleStore(home: home)
        self.retention = retention
        self.home = home
        self.workspace = workspace
    }

    func inventory() -> [AgentInventoryItem] {
        let fm = FileManager.default
        let custom = (try? customRules.list())?.filter(\.enabled) ?? []
        return AgentProductRule.all.map { product in
            var installs: [String] = []
            if let app = product.app {
                var places = [home.appendingPathComponent("Applications")]
                if includeSystem { places.append(URL(fileURLWithPath: "/Applications")) }
                for dir in places {
                    let item = dir.appendingPathComponent(app)
                    if let bundle = Bundle(url: item), bundle.executableURL != nil,
                       product.id != "harness" || bundle.bundleIdentifier == "com.deepseek.dsh" {
                        installs.append(display(item))
                    }
                }
            }
            var binaries = [product.binary].compactMap { $0 }
            if product.id == "antigravity" { binaries.append("agy") }
            if product.id == "minimax" { binaries.append("mmx") }
            var paths = binaries.map { home.appendingPathComponent(".local/bin/" + $0) }
            if includeSystem {
                paths += ["/opt/homebrew/bin/", "/usr/local/bin/"].flatMap { base in binaries.map { URL(fileURLWithPath: base + $0) } }
            }
            if product.id == "claude" { paths.append(home.appendingPathComponent(".claude/local/claude")) }
            if product.id == "opencode" { paths.append(home.appendingPathComponent(".opencode/bin/opencode")) }
            for path in paths {
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: path.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                      fm.isExecutableFile(atPath: path.path) else { continue }
                if product.id == "harness" {
                    let resolved = path.resolvingSymlinksInPath().path
                    guard resolved.hasSuffix("/@deepseek-ai/dsh/lib/bin.js") || resolved.hasSuffix("/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh") else { continue }
                }
                installs.append(display(path))
            }
            let dataRules = product.home + custom.filter { $0.rule.product == product.id }.map { $0.rule.artifactRule }
            let roots = dataRules.compactMap { rule -> String? in
                guard let info = AgentArtifactFiles.inspect(home, rule.path),
                      [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { return nil }
                return "~/" + rule.path
            }
            return AgentInventoryItem(id: product.id, name: product.name, installations: installs, dataRoots: roots)
        }
    }

    private func display(_ url: URL) -> String {
        let prefix = home.path + "/"
        return url.path.hasPrefix(prefix) ? "~/" + url.path.dropFirst(prefix.count) : url.path
    }

    func artifacts(product filter: String? = nil) -> [AgentArtifact] {
        var budget = budgets()
        let live = activity()
        let retained = retention.retainedProducts()
        let products = AgentProductRule.all.filter { filter == nil || $0.id == filter }
        let custom = (try? customRules.list())?.filter(\.enabled) ?? []
        var rows: [AgentArtifact] = []
        // Check the small, recoverable roots before large session/worktree inventories.
        for eligible in [true, false] {
            for product in products {
                for entry in custom where entry.rule.product == product.id && entry.rule.artifactRule.recyclable == eligible {
                    if let row = inspect(home, "home", entry.rule.artifactRule, product, live,
                                         retained: retained.contains(product.id), &budget, custom: entry) { rows.append(row) }
                }
                let locations: [(URL, String, [AgentArtifactRule])] = [(home, "home", product.home)] +
                    (workspace.map { [($0, "workspace", product.workspace)] } ?? [])
                for (base, source, rules) in locations {
                    for rule in rules where rule.recyclable == eligible {
                        if Task.isCancelled { return rows }
                        if let row = inspect(base, source, rule, product, live, retained: retained.contains(product.id), &budget) { rows.append(row) }
                    }
                }
            }
        }
        return rows.sorted { lhs, rhs in
            if lhs.state == .selectable && rhs.state != .selectable { return true }
            if rhs.state == .selectable && lhs.state != .selectable { return false }
            if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
            return lhs.id < rhs.id
        }
    }

    func preview(_ entry: MaintenanceRuleStore.Entry) -> AgentArtifact? {
        guard let owner = AgentProductRule.all.first(where: { $0.id == entry.rule.product }) else { return nil }
        var budget = budgets()
        return inspect(home, "home", entry.rule.artifactRule, owner, activity(),
                       retained: retention.retainedProducts().contains(owner.id), &budget, custom: entry)
    }

    private func inspect(_ base: URL, _ source: String, _ rule: AgentArtifactRule, _ product: AgentProductRule,
                         _ live: AgentDesktopActivity, retained: Bool, _ budget: inout AgentArtifactFiles.Budget,
                         custom: MaintenanceRuleStore.Entry? = nil, checkOpenFiles: Bool = false) -> AgentArtifact? {
        guard let snap = AgentArtifactFiles.snapshot(base: base, rule: rule,
                                                    includeLargeFiles: source == "workspace" && rule.role == .workspace, budget: &budget, checkOpenFiles: checkOpenFiles) else { return nil }
        let state: AgentArtifactState
        if !snap.complete { state = .incomplete }
        else if retained && rule.recyclable && source == "home" { state = .excluded }
        else if !rule.recyclable || source != "home" { state = .protected }
        else if !snap.safe || live.unknown { state = .uncertain }
        else if let app = product.app, live.active.contains(app) { state = .running }
        else if let custom, !custom.rule.evidence(in: base) { state = .missingCacheEvidence }
        else if snap.files == 0 || snap.bytes == 0 { state = .empty }
        else if now().timeIntervalSince1970 - Double(snap.newest) < 86_400 { state = .recent }
        else if let custom, now().timeIntervalSince1970 - Double(snap.newest) < Double(custom.rule.minimumAgeHours) * 3600 { state = .ruleAge }
        else { state = .selectable }
        return AgentArtifact(product: product.id, source: source, role: rule.role, state: state, relativePath: rule.path,
                             allocatedBytes: snap.bytes, files: snap.files, complete: snap.complete, signature: snap.signature + (custom?.generation.uuidString ?? ""),
                             largeFiles: snap.largeFiles, ruleID: custom?.id, ruleGeneration: custom?.generation)
    }

    static func trashReference(_ reference: NSURL) throws {
        _ = try trashDestination(reference)
    }

    static func trashDestination(_ reference: NSURL) throws -> URL? {
        var destination: NSURL?
        try (FileManager.default as AnyObject).trashAgentReference!(reference, resultingItem: &destination)
        guard let destination else { return nil }
        return CFURLCreateFilePathURL(nil, destination as CFURL, nil)?.takeRetainedValue() as URL?
    }

    static func recordMove(_ reference: NSURL, at target: URL, label: String, bytes: Int64,
                           journal: AgentCleanupJournal, beforeTrash: () throws -> Void = {}) throws -> String {
        let fm = FileManager.default
        var trash = try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: target, create: false)
        if trash == nil {
            // An external volume may not have its trash directory until the
            // first move. Remember its expected location for interrupted writes.
            var homeNode = stat(), sourceNode = stat()
            if stat(fm.homeDirectoryForCurrentUser.path, &homeNode) == 0, stat(target.path, &sourceNode) == 0 {
                if homeNode.st_dev == sourceNode.st_dev { trash = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash") }
                else if let volume = try? target.resourceValues(forKeys: [.volumeURLKey]).volume {
                    trash = volume.appendingPathComponent(".Trashes/" + String(getuid()))
                }
            }
        }
        return try journal.move(reference: reference, original: target, label: label, bytes: bytes, trashRoot: trash) { issued in
            try beforeTrash()
            return try trashDestination(issued)
        }
    }

    func recycle(_ selection: [AgentArtifact], journal: AgentCleanupJournal = .standard,
                 recycler: ((NSURL) throws -> Void)? = nil) -> [AgentArtifactReceipt] {
        var seen = Set<String>()
        return selection.compactMap { selected in
            guard seen.insert(selected.id).inserted else { return nil }
            func receipt(_ message: String, _ moved: Bool = false) -> AgentArtifactReceipt {
                .init(id: selected.id, message: message, moved: moved)
            }
            guard selected.state == .selectable, selected.source == "home",
                  let owner = AgentProductRule.all.first(where: { $0.id == selected.product }) else { return receipt("项目受保护") }
            var custom: MaintenanceRuleStore.Entry?
            if let ruleID = selected.ruleID {
                guard let entry = (try? customRules.list())?.first(where: {
                    $0.id == ruleID && $0.enabled && $0.generation == selected.ruleGeneration &&
                    $0.rule.product == owner.id && $0.rule.path == selected.relativePath && $0.rule.mode == .review
                }) else { return receipt("规则已停用或已变化，请重新检查") }
                custom = entry
            }
            guard let rule = custom?.rule.artifactRule ?? owner.home.first(where: { $0.recyclable && $0.path == selected.relativePath }) else {
                return receipt("项目受保护")
            }
            guard !retention.retainedProducts().contains(owner.id) else { return receipt("该 Agent 缓存已设为保留") }
            let target = home.appendingPathComponent(rule.path)
            guard let cfRef = CFURLCreateFileReferenceURL(nil, target as CFURL, nil)?.takeRetainedValue(),
                  (CFURLGetString(cfRef) as String).hasPrefix("file:///.file/id=") else { return receipt("无法确认文件身份") }
            func stillMatches(retained: Bool) -> Bool {
                var budget = budgets()
                guard let current = inspect(home, "home", rule, owner, activity(), retained: retained, &budget, custom: custom, checkOpenFiles: custom != nil),
                      current.state == .selectable, current.signature == selected.signature,
                      let resolved = CFURLCreateFilePathURL(nil, cfRef, nil)?.takeRetainedValue() else { return false }
                return (resolved as URL).standardizedFileURL.path == target.standardizedFileURL.path
            }
            guard stillMatches(retained: retention.retainedProducts().contains(owner.id)) else { return receipt("扫描后已变化，请重新检查") }
            var failure: NSError?
            var result = receipt("未取得文件访问权")
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forMoving, error: &failure) { _ in
                guard stillMatches(retained: retention.retainedProducts().contains(owner.id)) else { result = receipt("文件或应用状态已变化"); return }
                do {
                    let message = try retention.withMovePermission(for: owner.id) {
                        func move() throws -> String {
                            func recheck() throws {
                                if custom != nil && !stillMatches(retained: false) { throw MaintenanceRuleError("缓存已变化或正在使用，请重新检查。") }
                            }
                            if let recycler {
                                try recheck()
                                try recycler(cfRef as NSURL)
                                return "已移入废纸篓"
                            }
                            return try Self.recordMove(cfRef as NSURL, at: target, label: owner.name + " 缓存",
                                                       bytes: selected.allocatedBytes, journal: journal, beforeTrash: recheck)
                        }
                        if let custom { return try customRules.withActive(custom, move) }
                        return try move()
                    }
                    result = receipt(message, true)
                } catch { result = receipt(error.localizedDescription) }
            }
            return failure.map { receipt($0.localizedDescription) } ?? result
        }
    }
}

enum AgentArtifactsAPI {
    private struct Inventory: Encodable { let schemaVersion = 1; let inventory: [AgentInventoryItem] }
    private struct Artifacts: Encodable { let schemaVersion = 1; let artifacts: [AgentArtifact] }

    static func inventoryJSON() throws -> Data {
        try encode(Inventory(inventory: AgentArtifactScanner().inventory()))
    }

    static func artifactsJSON(product: String? = nil) throws -> Data {
        if let product, !AgentProductRule.all.contains(where: { $0.id == product }) {
            throw NSError(domain: "AgentArtifacts", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unknown product: \(product)"])
        }
        return try encode(Artifacts(artifacts: AgentArtifactScanner().artifacts(product: product)))
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

enum AgentArtifactsCLI {
    static func run(_ args: [String]) -> Int32? {
        guard args.first == "agent" else { return nil }
        let usage = "Usage: Luma agent inventory --json | Luma agent artifacts --json [--product ID]\n"
        let tail = Array(args.dropFirst())
        do {
            let data: Data
            if tail == ["inventory", "--json"] { data = try AgentArtifactsAPI.inventoryJSON() }
            else if tail == ["artifacts", "--json"] { data = try AgentArtifactsAPI.artifactsJSON() }
            else if tail.count == 4, tail[0...2].elementsEqual(["artifacts", "--json", "--product"]) {
                data = try AgentArtifactsAPI.artifactsJSON(product: tail[3])
            } else {
                FileHandle.standardError.write(Data(usage.utf8))
                return 2
            }
            FileHandle.standardOutput.write(data + Data([10]))
            return 0
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 2
        }
    }
}
