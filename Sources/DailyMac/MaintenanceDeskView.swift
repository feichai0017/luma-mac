import SwiftUI

struct MaintenanceDeskView: View {
    @StateObject private var desk = MaintenanceDesk()
    @State private var confirming = false
    private let columns = [GridItem(.adaptive(minimum: 202), spacing: 10)]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("磁盘维护", systemImage: "internaldrive").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text(desk.name).font(.headline)
                Text(desk.volume?.path ?? "挂载点不可用").font(.caption.monospaced())
                    .foregroundStyle(LumaTheme.secondary).textSelection(.enabled)
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(LumaTheme.lavender.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(MaintenanceAction.allCases) { action in
                    Button {
                        switch action {
                        case .verify: confirming = true
                        case .exclusion:
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.prompt = "检查备份范围"
                            if panel.runModal() == .OK, let item = panel.url { desk.run(.exclusion, item: item) }
                        default: desk.run(action)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: action.icon).frame(width: 19).foregroundStyle(LumaTheme.mint)
                            Text(action.title).font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "play.fill").font(.caption2).foregroundStyle(LumaTheme.secondary)
                        }.padding(12).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(desk.status == .running || (action.needsVolume && desk.volume == nil))
                }
            }
            if let action = desk.action {
                HStack(spacing: 8) {
                    if desk.status == .running { ProgressView().controlSize(.small) }
                    Text("\(action.title) · \(statusText)").font(.subheadline.weight(.semibold))
                    Spacer()
                    if desk.status == .running {
                        Button("停止命令") { desk.cancel() }.buttonStyle(LumaButton())
                    }
                }
                if desk.status == .cancelled && action == .verify {
                    Text("已停止跟踪此命令。已提交给系统的底层卷检查可能继续。").font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if !desk.output.isEmpty {
                    if desk.truncated { Text("显示输出末尾的 64 KB").font(.caption).foregroundStyle(LumaTheme.secondary) }
                    ScrollView([.horizontal, .vertical]) {
                        Text(desk.output).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 175)
                        .padding(10).background(LumaTheme.base, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .alert("开始验证文件系统？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("开始验证") { desk.run(.verify) }
            } message: {
                Text("diskutil 将检查卷宗和底层文件系统结构。大型卷宗可能需要几分钟，期间磁盘访问可能变慢。")
            }
            .onDisappear { desk.cancel() }
    }

    private var statusText: String {
        switch desk.status {
        case .idle: return "等待"
        case .running: return "正在执行"
        case .success: return "已完成"
        case .failed: return "未能完成"
        case .cancelled: return "命令已停止"
        }
    }
}
