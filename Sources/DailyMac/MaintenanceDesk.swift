import Combine
import Foundation

enum MaintenanceAction: String, CaseIterable, Identifiable {
    case info, spotlight, snapshots, verify
    var id: Self { self }
    var title: String {
        switch self {
        case .info: return "卷宗信息"
        case .spotlight: return "Spotlight 索引状态"
        case .snapshots: return "Time Machine 本地快照"
        case .verify: return "验证文件系统"
        }
    }
    var icon: String {
        switch self {
        case .info: return "internaldrive"
        case .spotlight: return "magnifyingglass"
        case .snapshots: return "clock.arrow.circlepath"
        case .verify: return "checkmark.shield"
        }
    }
    var executable: URL {
        switch self {
        case .info, .verify: return URL(fileURLWithPath: "/usr/sbin/diskutil")
        case .spotlight: return URL(fileURLWithPath: "/usr/bin/mdutil")
        case .snapshots: return URL(fileURLWithPath: "/usr/bin/tmutil")
        }
    }
    func arguments(volume: URL) -> [String] {
        switch self {
        case .info: return ["info", volume.path]
        case .spotlight: return ["-s", volume.path]
        case .snapshots: return ["listlocalsnapshots", volume.path]
        case .verify: return ["verifyVolume", volume.path]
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

    func run(_ next: MaintenanceAction) {
        guard status != .running else { return }
        action = next
        truncated = false
        guard let volume else { status = .failed; output = "macOS 未返回用户目录所在卷宗的挂载点。"; return }
        output = ""
        do {
            try runner.run(executable: resolve(next), arguments: next.arguments(volume: volume), output: { [weak self] text in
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
