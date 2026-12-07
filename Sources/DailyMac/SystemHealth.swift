import AppKit
import ApplicationServices
import UserNotifications

@MainActor final class MacHealthMonitor: ObservableObject {
    static let shared = MacHealthMonitor()
    @Published private(set) var issues: [HealthIssue] = []
    @Published private(set) var detail = [String]()
    @Published private(set) var date: Date?
    @Published private(set) var checking = false
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey:"luma.health.enabled")
    @Published private(set) var alerts = UserDefaults.standard.bool(forKey:"luma.health.alerts")
    @Published var message: String?
    private var timer: Task<Void,Never>?
    private let bluetooth = ToolProcess()
    private var baseline: SystemHealthProbe.PowerSample?
    private var previous = Set<String>()
    func restore() { if enabled { schedule() } }
    func setEnabled(_ value: Bool) {
        enabled = value; UserDefaults.standard.set(value,forKey:"luma.health.enabled")
        timer?.cancel(); timer = nil
        if value { schedule() }
    }
    private func schedule() {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(for:.seconds(300)) } catch { return }
            }
        }
    }
    func setAlerts(_ value: Bool) async {
        if value {
            guard Bundle.main.bundleURL.pathExtension == "app" else { message = "请在完整应用中启用通知。"; return }
            do { alerts = try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]); if !alerts { message = "请在系统设置的“通知”中允许栖光通知。" } }
            catch { alerts = false; message = error.localizedDescription }
        } else { alerts = false }
        previous = []; UserDefaults.standard.set(alerts,forKey:"luma.health.alerts")
    }
    private func batteryDevices() async -> [SystemHealthProbe.Device]? {
        await withCheckedContinuation { continuation in
            do {
                try bluetooth.run(executable:URL(fileURLWithPath:"/usr/sbin/system_profiler"),arguments:["SPBluetoothDataType","-json","-timeout","6"],prefixLimit:2*1024*1024,discardErrors:true) { result in
                    guard result.code == 0, !result.truncated, !result.cancelled else { continuation.resume(returning:nil); return }
                    continuation.resume(returning:SystemHealthProbe.devices(Data(result.output.utf8)))
                }
            } catch { continuation.resume(returning:nil) }
        }
    }
    func refresh() async {
        guard !checking else { return }; checking = true
        defer { checking = false }
        var next = [HealthIssue](), notes = [String]()
        let disk = DiskSnapshot.read(at:FileManager.default.homeDirectoryForCurrentUser)
        if disk.totalBytes > 0 {
            notes.append("启动卷可用 \(lumaBytes(disk.availableBytes))")
            if disk.availableBytes < 10_000_000_000 && Double(disk.availableBytes)/Double(disk.totalBytes) < 0.1 {
                next.append(.init(id:"storage",text:"启动卷空间偏低，还可使用 \(lumaBytes(disk.availableBytes))",icon:"internaldrive"))
            }
        } else { notes.append("启动卷容量不可用") }
        for volume in MenuVolume.mounted() where volume.totalBytes > 0 && volume.availableBytes < 10_000_000_000 && Double(volume.availableBytes) / Double(volume.totalBytes) < 0.05 {
            next.append(.init(id: "volume-" + volume.id, text: volume.name + " 仅剩 " + lumaBytes(volume.availableBytes), icon: "externaldrive"))
        }
        if let level = SystemHealthProbe.pressureLevel() {
            notes.append("系统内存压力 · " + (level == 1 ? "正常" : level == 2 ? "较高" : "严重"))
            if level != 1 { next.append(.init(id: "memory", text: "系统报告内存压力升高", icon: "memorychip")) }
        }
        if let power = MenuTelemetry.internalBattery() {
            let sample = SystemHealthProbe.PowerSample(percentage: power.percentage, at: Date().timeIntervalSince1970)
            if power.discharging {
                if let baseline, SystemHealthProbe.fastDischarge(since: baseline, now: sample) {
                    let minutes = Int((sample.at - baseline.at) / 60)
                    next.append(.init(id: "discharge", text: "过去 " + String(minutes) + " 分钟电量下降 " + String(baseline.percentage - sample.percentage) + "%", icon: "battery.25percent"))
                }
                if baseline == nil || sample.at - (baseline?.at ?? 0) >= 900 || sample.percentage > (baseline?.percentage ?? 0) { baseline = sample }
            } else { baseline = nil }
            notes.append("Mac 电池 \(power.percentage)% · " + (power.discharging ? "电池供电" : "接入电源"))
            if power.discharging && power.percentage <= 15 {
                next.append(.init(id:"power",text:"Mac 电池剩余 \(power.percentage)%",icon:"battery.25percent"))
            }
        }
        else { baseline = nil }
        let thermal = ProcessInfo.processInfo.thermalState
        notes.append("系统散热压力 · " + ([.nominal:"正常", .fair:"轻微", .serious:"较高", .critical:"极高"][thermal] ?? "未知"))
        if thermal == .critical || thermal == .serious { next.append(.init(id:"thermal",text:"系统报告较高散热压力",icon:"thermometer.high")) }
        if let devices = await batteryDevices() {
            if devices.isEmpty { notes.append("蓝牙设备尚未报告电量") }
            for device in devices {
                let label = "\(device.name) · \(device.component) \(device.percentage)%"
                if device.percentage <= 20 { next.append(.init(id:"bluetooth-\(device.name)-\(device.component)",text:label,icon:"battery.25percent")) }
                else { notes.append(label) }
            }
        } else { notes.append("蓝牙设备信息不可用") }
        if AXIsProcessTrusted() {
            let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }.prefix(40)
            let targets = apps.map { ($0.processIdentifier,$0.localizedName ?? "应用") }
            next += await Task.detached(priority:.utility) { await SystemHealthProbe.responsiveness(targets) }.value
            notes.append("已检查 \(targets.count) 个前台应用的响应")
        } else { notes.append("应用响应检测需要辅助功能权限") }
        issues = next; detail = notes; date = Date()
        let active = Set(next.map(\.id)), new = next.filter { !previous.contains($0.id) }; previous = active
        guard enabled, alerts, !new.isEmpty, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent(); content.title = "Mac 健康提醒"; content.body = new.prefix(3).map(\.text).joined(separator:"\n")
        do { try await UNUserNotificationCenter.current().add(.init(identifier:"luma.mac-health",content:content,trigger:nil)) } catch { message = error.localizedDescription }
    }
}
