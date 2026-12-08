import AppKit
import IOKit.ps
import ServiceManagement

private struct CPUTicks {
    let user, system, idle, nice: UInt32

    static func current() -> Self? {
        var info = host_cpu_load_info()
        let count = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size
        var length = mach_msg_type_number_t(count)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &length)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return Self(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    func utilization(since last: Self) -> Double? {
        let busy = UInt64(user &- last.user) + UInt64(system &- last.system) + UInt64(nice &- last.nice)
        let total = busy + UInt64(idle &- last.idle)
        return total == 0 ? nil : Double(busy) / Double(total)
    }
}

@MainActor
final class MenuTelemetry: ObservableObject {
    @Published private(set) var disk = DiskSnapshot()
    @Published private(set) var cpu: Double?
    @Published private(set) var memoryBytes: Int64?
    @Published private(set) var battery: Int?
    @Published private(set) var networkRates: (down: Int64, up: Int64)?
    @Published private(set) var volumes: [MenuVolume] = []
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var loginError: String?
    @Published private(set) var changingLogin = false
    struct LoadSample: Identifiable {
        let id: TimeInterval
        let cpu: Double?
        let memory: Double?
    }
    @Published private(set) var loadSamples: [LoadSample] = []
    let physicalMemory = Int64(ProcessInfo.processInfo.physicalMemory)
    private var previousTicks: CPUTicks?
    private var previousNetwork: MenuNetworkReading?
    private var polling: Task<Void, Never>?
    @Published private(set) var todayUsage: UsageDailyBucket?
    @Published private(set) var partialSources = Set<UsageAnalyticsSource>()
    @Published private(set) var usageFailed = false
    private var usageTask: Task<Void, Never>?
    private var usageUpdatedAt: Date?
    private var usageZone: String?
    private let ledger: UsageLedger

    init(ledger: UsageLedger = .shared) { self.ledger = ledger }

    func opened() {
        closed()
        refresh()
        loginStatus = SMAppService.mainApp.status
        refreshUsageIfNeeded()
        polling = Task { [weak self] in
            var interval = 0.5
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard let self else { return }
                refresh()
                refreshUsageIfNeeded()
                interval = 5
            }
        }
    }

    func closed() {
        usageTask?.cancel()
        usageTask = nil
        polling?.cancel()
        polling = nil
        loadSamples.removeAll(keepingCapacity: true)
        previousTicks = nil
        previousNetwork = nil
        cpu = nil
        networkRates = nil
    }

    private func refreshUsageIfNeeded() {
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let zone = calendar.timeZone.identifier
        if usageZone != zone || todayUsage.map({ !calendar.isDate($0.date, inSameDayAs: now) }) == true {
            todayUsage = nil
            usageUpdatedAt = nil
        }
        let retryInterval: TimeInterval = usageFailed ? 60 : 300
        guard usageTask == nil, usageUpdatedAt.map({ now.timeIntervalSince($0) >= retryInterval }) ?? true else { return }
        usageZone = zone
        usageTask = Task(priority: .utility) {
            do {
                let report = try await ledger.month(containing: now, now: now, calendar: calendar)
                try Task.checkCancellation()
                todayUsage = report.daily.last
                partialSources = Set(report.coverage.filter { $0.limited || $0.unverifiedEvents > 0 }.map(\.source))
                usageFailed = false
            } catch {
                guard !Task.isCancelled else { return }
                usageFailed = true
                todayUsage = nil
            }
            usageUpdatedAt = now
            usageTask = nil
        }
    }

    private func refresh() {
        let current = CPUTicks.current()
        cpu = previousTicks.flatMap { last in current?.utilization(since: last) }
        previousTicks = current
        disk = DiskSnapshot.read(at: FileManager.default.homeDirectoryForCurrentUser)
        memoryBytes = Self.memoryInUse()
        let time = ProcessInfo.processInfo.systemUptime
        loadSamples.removeAll { $0.id < time - 60 }
        loadSamples.append(LoadSample(id: time, cpu: cpu,
            memory: memoryBytes.map { Double($0) / Double(max(1, physicalMemory)) }))
        battery = Self.internalBattery()?.percentage
        let network = MenuNetworkReading.read()
        networkRates = previousNetwork.flatMap { previous in network?.rates(since: previous) }
        previousNetwork = network
        volumes = MenuVolume.mounted()
    }

    private static func memoryInUse() -> Int64? {
        var stats = vm_statistics64()
        let count = MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size
        var length = mach_msg_type_number_t(count)
        var pageSize = vm_size_t()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics64(host, HOST_VM_INFO64, $0, &length)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let pages = Int64(stats.active_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return pages * Int64(pageSize)
    }

    static func internalBattery() -> (percentage:Int, discharging:Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for item in list {
            guard let source = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = source[kIOPSCurrentCapacityKey] as? Int,
                  let capacity = source[kIOPSMaxCapacityKey] as? Int, capacity > 0 else { continue }
            let percentage = min(100, max(0, Int((100.0 * Double(current) / Double(capacity)).rounded())))
            return (percentage, source[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return nil
    }

    func showLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func setLogin(enabled: Bool) {
        guard !changingLogin else { return }
        let service = SMAppService.mainApp
        loginError = nil
        changingLogin = true
        Task {
            defer {
                loginStatus = service.status
                changingLogin = false
            }
            do {
                let status = service.status
                if enabled && status == .requiresApproval { showLoginSettings() }
                else if enabled && status != .enabled { try service.register() }
                else if !enabled && (status == .enabled || status == .requiresApproval) { try await service.unregister() }
            } catch {
                loginError = "登录项设置失败：" + error.localizedDescription
            }
        }
    }
}
