import Combine
import Foundation

enum MaintenanceAction: String, CaseIterable, Identifiable {
    case info, spotlight, snapshots, destinations, exclusion, dns, verify
    var id: Self { self }
    var title: String {
        switch self {
        case .info: return "卷宗信息"
        case .spotlight: return "Spotlight 索引状态"
        case .snapshots: return "Time Machine 本地快照"
        case .destinations: return "Time Machine 备份目标"
        case .exclusion: return "检查文件是否纳入备份"
        case .dns: return "DNS 解析器配置"
        case .verify: return "验证文件系统"
        }
    }
    var icon: String {
        switch self {
        case .info: return "internaldrive"
        case .spotlight: return "magnifyingglass"
        case .snapshots: return "clock.arrow.circlepath"
        case .destinations: return "externaldrive"
        case .exclusion: return "doc.text.magnifyingglass"
        case .dns: return "network"
        case .verify: return "checkmark.shield"
        }
    }
    var executable: URL {
        switch self {
        case .info, .verify: return URL(fileURLWithPath: "/usr/sbin/diskutil")
        case .spotlight: return URL(fileURLWithPath: "/usr/bin/mdutil")
        case .dns: return URL(fileURLWithPath: "/usr/sbin/scutil")
        case .snapshots, .destinations, .exclusion: return URL(fileURLWithPath: "/usr/bin/tmutil")
        }
    }
    var needsVolume: Bool { [.info, .spotlight, .snapshots, .verify].contains(self) }

    func arguments(volume: URL?, item: URL? = nil) -> [String]? {
        switch self {
        case .destinations: return ["destinationinfo"]
        case .dns: return ["--dns"]
        case .exclusion:
            guard let item, item.isFileURL && item.path.hasPrefix("/") else { return nil }
            return ["isexcluded", item.path]
        case .info: return volume.map { ["info", $0.path] }
        case .spotlight: return volume.map { ["-s", $0.path] }
        case .snapshots: return volume.map { ["listlocalsnapshots", $0.path] }
        case .verify: return volume.map { ["verifyVolume", $0.path] }
        }
    }
}

@MainActor
final class MaintenanceDesk: ObservableObject {
    enum Status: Equatable { case idle, running, success, failed, cancelled }
    let volume: URL?
    let name: String
    @Published private(set) var action: MaintenanceAction?
    @Published private(set) var status: Status = .idle
    @Published private(set) var output = ""
    @Published private(set) var truncated = false
    private let runner = ToolProcess()
    private let resolve: (MaintenanceAction) -> URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         resolve: @escaping (MaintenanceAction) -> URL = { $0.executable }) {
        let values = try? home.resourceValues(forKeys: [.volumeURLKey, .volumeNameKey])
        self.volume = values?.volume
        self.name = values?.volumeName ?? values?.volume?.lastPathComponent ?? "未能读取卷宗"
        self.resolve = resolve
    }

    func run(_ next: MaintenanceAction, item: URL? = nil) {
        guard status != .running else { return }
        action = next
        truncated = false
        guard let args = next.arguments(volume: volume, item: item) else {
            status = .failed
            output = next == .exclusion ? "请选择一个本机文件或文件夹。" : "macOS 未返回用户目录所在卷宗的挂载点。"
            return
        }
        output = ""
        do {
            try runner.run(executable: resolve(next), arguments: args, output: { [weak self] text in
                self?.output = text
            }, completion: { [weak self] result in
                guard let self else { return }
                self.output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.truncated = result.truncated
                if result.cancelled {
                    self.status = .cancelled
                } else if result.code == 0 {
                    self.status = .success
                } else {
                    self.status = .failed
                    self.output = "命令退出码 \(result.code)\n" + self.output
                }
            })
            status = .running
        } catch {
            output = error.localizedDescription
            status = .failed
        }
    }

    func cancel() { if status == .running { runner.cancel() } }
}

enum AppleMaintenance: String, CaseIterable, Identifiable {
    case dns, spotlight, snapshots
    var id: Self { self }
    var title: String {
        switch self {
        case .dns: return "清空 DNS 缓存"
        case .spotlight: return "重建启动盘 Spotlight 索引"
        case .snapshots: return "精简本地备份快照"
        }
    }
    var detail: String {
        switch self {
        case .dns: return "刷新系统名称解析缓存并通知 mDNSResponder。后续查询将重新解析。"
        case .spotlight: return "系统会重新索引启动卷，索引重建期间搜索结果可能不完整。"
        case .snapshots: return "向 Time Machine 请求从启动卷本地快照回收约 1 GB。系统决定实际回收量，被回收的本地还原点将无法再用。"
        }
    }
    var command: String {
        switch self {
        case .dns: return "/usr/bin/sudo /usr/bin/dscacheutil -flushcache && /usr/bin/sudo /usr/bin/killall -HUP mDNSResponder"
        case .spotlight: return "/usr/bin/sudo /usr/bin/mdutil -E /"
        case .snapshots: return "/usr/bin/sudo /usr/bin/tmutil thinlocalsnapshots / 1000000000 1"
        }
    }
}
