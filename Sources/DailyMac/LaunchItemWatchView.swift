import AppKit
import SwiftUI

struct LaunchItemWatchView: View {
    @ObservedObject private var watch = LaunchItemWatch.shared
    @State private var showHistory = false
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle(isOn: Binding(get: { watch.enabled }, set: { watch.setEnabled($0) })) {
                Label("启动项变化监测", systemImage: "clock.badge.checkmark").font(.headline)
            }
            .toggleStyle(.switch)
            Text("栖光运行期间，每 5 分钟比对用户和共享启动项、系统守护进程的配置。关闭监测会清除记录。")
                .font(.caption).foregroundStyle(LumaTheme.secondary)
            if watch.enabled {
                HStack {
                    if watch.busy { ProgressView().controlSize(.small).accessibilityLabel("正在检查启动项") }
                    if let checked = watch.ledger.checked {
                        Text("上次检查 " + checked.formatted(date: .abbreviated, time: .shortened))
                    } else { Text("正在建立首次基线") }
                    Spacer()
                    Button("立即检查") { Task { await watch.refresh() } }.disabled(watch.busy)
                }
                .font(.callout)
                Toggle("变化时发送通知", isOn: Binding(get: { watch.alerts }, set: { value in
                    Task { await watch.setAlerts(value) }
                })).toggleStyle(.checkbox)
                if let note = watch.notificationNote { Text(note).font(.caption).foregroundStyle(LumaTheme.warm) }
                ForEach(watch.coverage, id: \.self) { Text($0).font(.caption).foregroundStyle(LumaTheme.warm) }
                if watch.ledger.history.isEmpty {
                    if watch.ledger.checked != nil {
                        Text("尚无已记录的变化").font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                } else {
                    DisclosureGroup("最近变化（" + String(watch.ledger.history.count) + "）", isExpanded: $showHistory) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(watch.ledger.history.prefix(showAll ? 50 : 5)) { event in
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(event.kind.rawValue + " · " + event.file.components(separatedBy: .controlCharacters).joined(separator: "�"))
                                            .lineLimit(1).truncationMode(.middle)
                                        Text(event.scope.title + " · " + event.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                                    }
                                    Spacer()
                                    if event.kind != .removed {
                                        Button("在 Finder 中查看") {
                                            NSWorkspace.shared.activateFileViewerSelecting([watch.location(of: event)])
                                        }.buttonStyle(.link)
                                    }
                                }
                            }
                            if watch.ledger.history.count > 5 {
                                Button(showAll ? "收起" : "显示全部") { showAll.toggle() }.buttonStyle(.link)
                            }
                        }.padding(.top, 6)
                    }
                }
            }
        }
    }
}
