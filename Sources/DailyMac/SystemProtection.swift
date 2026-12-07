import AppKit
import CryptoKit
import Darwin
import Foundation
import SystemExtensions

// Selectors and scalar widths form the wire contract with SystemProtection/main.m.
@objc(LumaProtectionIPC)
protocol ProtectionIPC {
    @objc(statusWithReply:)
    func status(_ reply: @escaping (Int32, UInt64, UInt64, UInt64, UInt64) -> Void)
    @objc(addEvidence:digest:reply:)
    func addEvidence(_ file: FileHandle, digest: Data, reply: @escaping (Bool) -> Void)
    @objc(armSelfTest:digest:reply:)
    func armSelfTest(_ file: FileHandle, digest: Data, reply: @escaping (Bool) -> Void)
    @objc(takeCandidateWhileEnabled:reply:)
    func takeCandidate(_ enabled:Bool, reply:@escaping (Data, UInt64, Bool) -> Void)
    @objc(clearWithReply:)
    func clear(_ reply: @escaping (Bool) -> Void)
}

struct ProtectionExecObservation: Decodable {
    let path: String
    let device: Int32
    let inode: UInt64
    let size: Int64
    let mtime, mtimeNanos, ctime, ctimeNanos: Int

    func matches(_ evidence: ProtectionEvidence) -> Bool {
        let stamp = evidence.stamp
        // The descriptor was opened from the event path. APFS and Foundation may spell /private/var aliases differently.
        return stamp.device == device && stamp.inode == inode && stamp.size == size
            && stamp.mtime == mtime && stamp.modifiedNanos == mtimeNanos && stamp.changed == ctime && stamp.changedNanos == ctimeNanos
    }
}

struct ProtectionEvidence {
    let url: URL
    let file: FileHandle
    let stamp: CareStamp
    let digest: Data

    static func open(_ url: URL) throws -> Self {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_uid == getuid(), before.st_nlink == 1,
              before.st_mode & S_IFMT == S_IFREG, before.st_mode & 0o111 != 0, before.st_mode & 0o6000 == 0,
              before.st_size >= 4, before.st_size <= 128 * 1024 * 1024, before.st_flags & UInt32(SF_DATALESS) == 0
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        let nativeHeaders: Set<[UInt8]> = [[0xfe,0xed,0xfa,0xce], [0xce,0xfa,0xed,0xfe], [0xfe,0xed,0xfa,0xcf], [0xcf,0xfa,0xed,0xfe],
                                           [0xca,0xfe,0xba,0xbe], [0xbe,0xba,0xfe,0xca], [0xca,0xfe,0xba,0xbf], [0xbf,0xba,0xfe,0xca]]
        var hash = SHA256()
        var count: Int64 = 0
        while count < before.st_size {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: min(64*1024, Int(before.st_size-count))), !chunk.isEmpty,
                  count > 0 || nativeHeaders.contains(Array(chunk.prefix(4))) else { throw CocoaError(.fileReadCorruptFile) }
            hash.update(data: chunk)
            count += Int64(chunk.count)
        }
        let stamp = CareStamp(before)
        var after = stat()
        guard fstat(fd, &after) == 0, CareStamp(after) == stamp, CareStamp.read(url) == stamp else { throw CocoaError(.fileReadCorruptFile) }
        try file.seek(toOffset: 0)
        return .init(url: url, file: file, stamp: stamp, digest: Data(hash.finalize()))
    }

    var unchanged: Bool {
        var now = stat()
        return fstat(file.fileDescriptor, &now) == 0 && CareStamp(now) == stamp && CareStamp.read(url) == stamp
    }
}

@MainActor
final class SystemProtection: NSObject, ObservableObject, @preconcurrency OSSystemExtensionRequestDelegate {
    static let shared = SystemProtection()
    static let extensionID = "org.lumaworkbench.DailyMac.Endpoint"
    @Published private(set) var installation = ""
    @Published private(set) var service = ""
    @Published private(set) var active = false
    @Published private(set) var enabled = false
    @Published private(set) var operation = false
    @Published private(set) var ruleBusy = false
    @Published private(set) var notice = ""
    @Published private(set) var counters: (checked: UInt64, blocked: UInt64, rules: UInt64, missed: UInt64)?
    private var propertyRequest: OSSystemExtensionRequest?
    private var mutationRequest: OSSystemExtensionRequest?
    private var heartbeat = UUID()
    private var lookup: Task<Void,Never>?
    private var preparing: Task<Void,Never>?
    private let scanner = MalwareScanner()
    @Published private(set) var monitoring = false
    @Published private(set) var monitorChecked: UInt64 = 0
    @Published private(set) var monitorBlocked: UInt64 = 0
    @Published private(set) var monitorDropped: UInt64 = 0
    @Published private(set) var monitorState = ""
    private var monitorTask: Task<Void,Never>?
    private var monitorToken = UUID()
    private var polling = false
    private var scanIsAutomatic = false
    private var connections = [UUID: NSXPCConnection]()
    private var deadlines = [UUID: Task<Void,Never>]()

    private var team: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "LumaProtectionTeam") as? String
        guard let value, value.range(of: #"^[A-Z0-9]{10}$"#, options:.regularExpression) != nil else { return nil }
        return value
    }
    var embedded: Bool {
        guard team != nil else { return false }
        let url = Bundle.main.bundleURL.appending(path: "Contents/Library/SystemExtensions/" + Self.extensionID + ".systemextension/Contents/Info.plist")
        return FileManager.default.isReadableFile(atPath:url.path)
    }

    func refresh() {
        guard embedded else {
            installation = "此发行包未包含获 Apple 授权的 Endpoint Security 扩展。"
            service = ""; active = false; enabled = false; counters = nil
            return
        }
        guard propertyRequest == nil else { return }
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Self.extensionID, queue:.main)
        propertyRequest = request
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
        lookup?.cancel()
        lookup = Task { [weak self, weak request] in
            try? await Task.sleep(for:.seconds(6))
            guard !Task.isCancelled, let self, let request, self.propertyRequest === request else { return }
            self.propertyRequest = nil; self.enabled = false; self.active = false; self.counters = nil
            self.installation = "macOS 尚未返回扩展状态。"; self.service = ""
        }
    }

    func requestChange(activate: Bool) {
        guard embedded, !operation else { return }
        let request = activate ? OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier:Self.extensionID,queue:.main)
                               : OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier:Self.extensionID,queue:.main)
        mutationRequest = request; operation = true; notice = activate ? "已向 macOS 请求启用。" : "已向 macOS 请求停用。"
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        guard request === mutationRequest else { return }
        notice = "macOS 正在等待管理员批准系统扩展。"
    }
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension old: OSSystemExtensionProperties,
                 withExtension new: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        guard request === mutationRequest, old.bundleIdentifier == Self.extensionID, new.bundleIdentifier == Self.extensionID,
              let previous = Int(old.bundleVersion), let next = Int(new.bundleVersion), next >= previous else { return .cancel }
        return .replace
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === propertyRequest {
            propertyRequest = nil; lookup?.cancel(); heartbeat = UUID()
            installation = "macOS 状态查询失败：" + error.localizedDescription; enabled = false; active = false; counters = nil; service = ""
        } else if request === mutationRequest {
            mutationRequest = nil; operation = false; notice = error.localizedDescription; refresh()
        }
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard request === mutationRequest else { return }
        mutationRequest = nil; operation = false
        notice = result == .willCompleteAfterReboot ? "macOS 将在重新启动后完成更改。" : "macOS 已处理请求。"
        refresh()
    }
    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard request === propertyRequest else { return }
        propertyRequest = nil; lookup?.cancel()
        let current = properties.filter { $0.bundleIdentifier == Self.extensionID }
        let selected = current.first { $0.isEnabled && !$0.isUninstalling }
        enabled = selected != nil
        if !enabled { active = false; counters = nil; heartbeat = UUID(); service = "" }
        if enabled { installation = "已在 macOS 安装并启用"; ping() }
        else if current.contains(where: { $0.isAwaitingUserApproval }) { installation = "等待管理员在系统设置中批准" }
        else if current.contains(where: { $0.isUninstalling }) { installation = "正在停用或卸载" }
        else { installation = "尚未启用系统扩展" }
    }

    private func ping() {
        let nonce = UUID(); heartbeat = nonce
        connect { [weak self] proxy, finish in
            proxy.status { state, checked, blocked, rules, missed in
                Task { @MainActor in guard finish(), let self, self.heartbeat == nonce else { return }
                    self.active = state == 0
                    self.counters = self.active ? (checked,blocked,rules,missed) : nil
                    switch state {
                    case 0: self.service = "系统执行授权监听已连接"
                    case 3: self.service = "macOS 未授予扩展 Endpoint Security entitlement。"
                    case 4: self.service = "请在「隐私与安全性 → 完全磁盘访问权限」中授权此扩展，再刷新状态。"
                    default: self.service = "无法订阅执行事件（系统返回 " + String(state) + "）。"
                    }
                }
            }
        } fail: { [weak self] in
            guard let self, self.heartbeat == nonce else { return }
            self.active = false; self.counters = nil; self.service = "扩展尚未返回有效心跳。"
        }
    }

    private func connect(_ invoke: (ProtectionIPC, @escaping @MainActor () -> Bool) -> Void, fail: @escaping @MainActor () -> Void) {
        guard let team else { fail(); return }
        let id = UUID()
        let connection = NSXPCConnection(machServiceName:team + "." + Self.extensionID + ".xpc",options:.privileged)
        connection.setCodeSigningRequirement("anchor apple generic and identifier \"\(Self.extensionID)\" and certificate leaf[subject.OU] = \"\(team)\"")
        connection.remoteObjectInterface = NSXPCInterface(with:ProtectionIPC.self)
        connections[id] = connection
        let finish: @MainActor () -> Bool = { [weak self] in
            guard let self, let conn = self.connections.removeValue(forKey:id) else { return false }
            self.deadlines.removeValue(forKey:id)?.cancel()
            conn.invalidate(); return true
        }
        let failure: @MainActor () -> Void = {
            guard finish() else { return }; fail()
        }
        connection.interruptionHandler = { Task { @MainActor in failure() } }
        connection.invalidationHandler = { Task { @MainActor in failure() } }
        connection.resume()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in Task { @MainActor in failure() } }) as? ProtectionIPC else { failure(); return }
        deadlines[id] = Task { try? await Task.sleep(for:.seconds(8)); if !Task.isCancelled { failure() } }
        invoke(proxy, finish)
    }

    func restoreMonitoring() {
        if UserDefaults.standard.bool(forKey:"protection.endpoint.autoScan") && embedded && !monitoring {
            setMonitoring(true, restoring:true)
        }
    }

    func setMonitoring(_ desired:Bool, restoring:Bool = false) {
        guard desired != monitoring, embedded else { return }
        if desired {
            scanner.refresh()
            guard scanner.installation.ready || restoring else { monitorState = "持续检查需要本机 ClamAV 及签名库。"; return }
        }
        UserDefaults.standard.set(desired,forKey:"protection.endpoint.autoScan")
        monitoring = desired; monitorToken = UUID()
        monitorTask?.cancel(); monitorTask = nil; polling = false
        if desired {
            let token = monitorToken
            monitorState = "正在连接当前用户的执行事件流…"
            monitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, self.monitorToken == token else { return }
                    self.refresh()
                    if self.active && !self.ruleBusy && !self.polling {
                        self.scanner.refresh()
                        if self.scanner.installation.ready {
                            self.poll(token:token)
                        } else {
                            self.monitorState = "等待本机 ClamAV 和签名库就绪。"
                        }
                    }
                    do { try await Task.sleep(for:.seconds(8)) } catch { return }
                }
            }
        } else {
            if scanIsAutomatic { preparing?.cancel(); scanner.cancel() }
            monitorState = "后台检查已停止。"
            connect { proxy, finish in
                proxy.takeCandidate(false) { _,_,_ in Task { @MainActor in _ = finish() } }
            } fail: {}
        }
    }

    private func poll(token:UUID) {
        polling = true
        connect { [weak self] proxy, finish in
            proxy.takeCandidate(true) { data, dropped, subscribed in
                Task { @MainActor in
                    guard finish(), let self, token == self.monitorToken, self.monitoring else { return }
                    self.polling = false; self.monitorDropped = dropped
                    self.monitorState = subscribed ? "正在接收当前用户的执行事件。" : "等待扩展就绪或订阅名额。"
                    guard subscribed, !self.ruleBusy, !data.isEmpty, data.count < 12000,
                          let item = try? JSONDecoder().decode(ProtectionExecObservation.self,from:data),
                          item.path.hasPrefix("/") else { return }
                    self.scanAndBlock(URL(fileURLWithPath:item.path), observed:item)
                }
            }
        } fail:{ [weak self] in
            guard let self, token == self.monitorToken else { return }
            polling = false; monitorState = "暂时未能读取执行事件，将在下次检查时重试。"
        }
    }

    func scanAndBlock(_ url:URL, observed:ProtectionExecObservation? = nil) {
        guard active, !ruleBusy else { return }
        scanner.refresh()
        guard scanner.installation.ready else { notice = "需要可用的本机 ClamAV 及签名库。"; return }
        let automatic = observed != nil
        let token = monitorToken
        let stillRequested = { !automatic || (self.monitoring && self.monitorToken == token) }
        scanIsAutomatic = automatic; ruleBusy = true
        if !automatic { notice = "正在核对文件并扫描…" }
        let worker = Task.detached(priority:.utility) { try ProtectionEvidence.open(url) }
        preparing = Task { [weak self] in
            guard let self else { return }
            do {
                let evidence = try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                guard stillRequested(), observed?.matches(evidence) != false else { ruleBusy = false; return }
                scanner.start(target:url,input:evidence.file) { [weak self] report in
                    guard let self else { return }
                    guard stillRequested() else { self.ruleBusy = false; return }
                    if automatic && (report.outcome == .clean || report.outcome == .findings) { self.monitorChecked += 1 }
                    guard report.outcome == .findings && report.files == 1 && report.hits == 1 && evidence.unchanged else {
                        self.ruleBusy = false
                        if !automatic { self.notice = report.outcome == .clean ? "本次 ClamAV 检查未发现签名命中。" : "没有获得完整、可复核的单文件命中。" }
                        return
                    }
                    self.connect { proxy, finish in
                        proxy.addEvidence(evidence.file,digest:evidence.digest) { accepted in
                            Task { @MainActor in guard finish() else { return }; self.ruleBusy = false
                                if automatic && accepted { self.monitorBlocked += 1 }
                                self.notice = accepted ? "扩展已核对内容并加入本次运行的阻止列表。" : "扩展未能复核命中内容，或规则已达上限。"
                                self.refresh()
                            }
                        }
                    } fail: { self.ruleBusy = false; self.notice = "未收到规则回执，请刷新扩展计数。" }
                }
            } catch { ruleBusy = false; if !automatic { notice = "请选择当前用户拥有且可读取、未变化的本地 Mach-O 可执行文件（最多 128 MiB）。" } }
        }
    }

    /// Check an actual AUTH_EXEC decision using only a fresh copy of our signed, no-op helper.
    func verifyEnforcement() {
        guard embedded, active, !ruleBusy else { return }
        ruleBusy = true
        notice = "正在核对测试程序允许、阻止及恢复执行这三个步骤…"
        Task {
            defer { ruleBusy = false; refresh() }
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: folder) }
                let program = folder.appending(path: "LumaCheck")
                let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/LumaProtectionCheck")
                try fm.copyItem(at: helper, to: program)
                let evidence = try ProtectionEvidence.open(program)
                guard await Self.probe(program) == .allowed else { notice = "测试程序未能正常启动，无法验证拦截。"; return }
                let armed: Bool = await withCheckedContinuation { continuation in
                    connect { proxy, finish in
                        proxy.armSelfTest(evidence.file, digest: evidence.digest) { accepted in
                            Task { @MainActor in if finish() { continuation.resume(returning: accepted) } }
                        }
                    } fail: { continuation.resume(returning: false) }
                }
                guard armed, evidence.unchanged, await Self.probe(program) == .denied else {
                    notice = "没有观察到本次临时规则阻止执行。"
                    return
                }
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(500))
                    if await Self.probe(program) == .allowed {
                        notice = "实测通过。测试程序先正常退出，临时规则生效后被拒绝，规则到期后再次正常退出。"
                        return
                    }
                }
                notice = "已观察到阻止执行，尚未核实临时规则到期后的执行。"
            } catch { notice = "系统拦截自检未完成，请核对扩展和已签名的测试程序。" }
        }
    }

    private enum Probe { case allowed, denied, failed }
    private static func probe(_ url: URL) async -> Probe {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = url
            process.environment = [:]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationReason == .exit && process.terminationStatus == 0 ? .allowed : .failed
            } catch {
                var error: NSError? = error as NSError
                for _ in 0..<4 {
                    guard let current = error else { break }
                    if current.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(current.code) { return .denied }
                    if current.domain == NSCocoaErrorDomain && current.code == NSFileReadNoPermissionError { return .denied }
                    error = current.userInfo[NSUnderlyingErrorKey] as? NSError
                }
                return .failed
            }
        }.value
    }

    func clearRules() {
        guard active, !ruleBusy else { return }
        ruleBusy = true
        connect { [weak self] proxy, finish in
            proxy.clear { ok in Task { @MainActor in guard finish() else { return }; self?.ruleBusy = false; self?.notice = ok ? "已清除当前用户的阻止规则。" : "清除失败。"; self?.refresh() } }
        } fail:{ [weak self] in self?.ruleBusy = false; self?.notice = "未收到清除回执，请刷新计数。" }
    }
}
