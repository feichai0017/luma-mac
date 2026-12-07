import SwiftUI

struct AppPreferenceResetView: View {
    let app: CareInstalledApp
    @State private var backup = false
    @State private var busy = false
    @State private var prompt: Action?
    @State private var status = ""
    private enum Action: String, Identifiable {
        case reset = "备份并重置偏好", restore = "还原原有偏好", discard = "丢弃恢复点"
        var id: Self { self }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("应用偏好").font(.callout.bold()); Spacer()
                if backup {
                    Button(Action.restore.rawValue) { prompt = .restore }
                    Button(Action.discard.rawValue) { prompt = .discard }
                } else {
                    Button(Action.reset.rawValue) { prompt = .reset }
                }
            }.buttonStyle(.link).disabled(busy)
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
        }.task(id: app.id) { backup = AppPreferenceReset.local.hasBackup(app) }
        .alert(item: $prompt) { action in
            let detail: String
            switch action {
            case .reset: detail = "请先退出应用。栖光会将普通用户偏好备份到本机私有目录，再重置该偏好域。备份可能包含应用存入偏好的账户信息。"
            case .restore: detail = "从本机恢复点还原偏好。若应用已改写同名设置，栖光将停止操作。"
            case .discard: detail = "将永久删除该应用的这份偏好备份。"
            }
            return Alert(title: Text(action.rawValue + " · " + app.name), message: Text(detail),
                         primaryButton: .destructive(Text(action.rawValue)) { execute(action) }, secondaryButton: .cancel(Text("取消")))
        }
    }

    private func execute(_ action: Action) {
        busy = true
        Task {
            let item = app
            let result = await Task.detached(priority: .utility) {
                let store = AppPreferenceReset.local
                do {
                    switch action { case .reset: try store.reset(item); case .restore: try store.restore(item); case .discard: try store.discard(item) }
                    return ("已完成" + action.rawValue, store.hasBackup(item))
                } catch { return (error.localizedDescription, store.hasBackup(item)) }
            }.value
            status = result.0; backup = result.1; busy = false
        }
    }
}
