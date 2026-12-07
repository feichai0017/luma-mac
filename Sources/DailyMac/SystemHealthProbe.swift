import AppKit
import ApplicationServices

struct HealthIssue: Identifiable {
    let id: String
    let text: String
    let icon: String
}

enum SystemHealthProbe {
    struct PowerSample { let percentage: Int; let at: TimeInterval }
    static func fastDischarge(since first: PowerSample, now last: PowerSample) -> Bool {
        let seconds = last.at - first.at
        let loss = first.percentage - last.percentage
        return (300...1800).contains(seconds) && loss >= 4 && Double(loss) * 3600 / seconds >= 20
    }

    static func pressureLevel() -> Int32? {
        var state: Int32 = 0
        var size = MemoryLayout.size(ofValue: state)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &state, &size, nil, 0) == 0,
              [1, 2, 4].contains(state) else { return nil }
        return state
    }

    struct Device { let name: String; let component: String; let percentage: Int }
    static func devices(_ data: Data) -> [Device]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String:Any], let adapters = object["SPBluetoothDataType"] as? [[String:Any]] else { return nil }
        let components = ["device_batteryLevelMain":"电池", "device_batteryLevelLeft":"左耳", "device_batteryLevelRight":"右耳", "device_batteryLevelCase":"充电盒", "device_batteryLevelCombined":"电池", "device_batteryLevelSingle":"电池"]
        var result = [Device]()
        for adapter in adapters {
            for record in adapter["device_connected"] as? [[String:Any]] ?? [] {
                for (name, raw) in record {
                    guard let values = raw as? [String:Any] else { continue }
                    for (key, component) in components.sorted(by: { $0.key < $1.key }) {
                        guard let level = values[key], let number = Int(String(describing:level).trimmingCharacters(in:.whitespaces).trimmingCharacters(in:CharacterSet(charactersIn:"%"))), (0...100).contains(number) else { continue }
                        if !result.contains(where: { $0.name == name && $0.component == component }) { result.append(.init(name:name,component:component,percentage:number)) }
                    }
                }
            }
        }
        return result.sorted { ($0.name,$0.component) < ($1.name,$1.component) }
    }

    static func responsiveness(_ pids: [(pid_t,String)]) async -> [HealthIssue] {
        guard AXIsProcessTrusted(), !pids.isEmpty else { return [] }
        func unavailable(_ pid: pid_t) -> Bool {
            let app = AXUIElementCreateApplication(pid)
            guard AXUIElementSetMessagingTimeout(app, 0.4) == .success else { return false }
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(app,kAXRoleAttribute as CFString,&role) == .cannotComplete
        }
        let waiting = pids.filter { unavailable($0.0) }
        guard !waiting.isEmpty else { return [] }
        try? await Task.sleep(for:.milliseconds(700))
        return waiting.compactMap { pid,name in
            guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier:pid), !app.isTerminated, unavailable(pid) else { return nil }
            return HealthIssue(id:"app-\(pid)",text:"\(name) 连续两次未响应辅助功能查询",icon:"hourglass")
        }
    }
}
