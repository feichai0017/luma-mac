import AppKit
import SwiftUI

@MainActor private final class VendorSessions: ObservableObject {
    static let shared = VendorSessions()
    @Published var jobs = [String:ToolProcess]()
    @Published var messages = [String:String]()
}

struct VendorUpdatesView: View {
    @State private var apps: [VendorApp] = []
    @State private var loaded = false
    @State private var available: [String:VendorRelease] = [:]
    @State private var pending: VendorApp?
    @ObservedObject private var sessions = VendorSessions.shared
    @State private var approval: VendorApp?
    @State private var searching = false
    @State private var running: String?
    @State private var results: [String:String] = [:]
    @State private var lastChecks: [String:Date] = [:]

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            SystemReleaseView()
            SystemDiagnosticsView(kind: .updates)
            SystemDiagnosticsView(kind: .appStore)
            Label("原厂应用更新",systemImage:"arrow.triangle.2.circlepath").font(.headline)
            Text("读取“应用程序”目录中已声明 HTTPS Sparkle 更新源的应用。选择检查后读取发布源，首次检查未登记的地址前可核对完整网址。")
                .font(.subheadline).foregroundStyle(LumaTheme.secondary)
            Button(loaded ? "重新查找本机应用" : "查找本机应用") {
                searching = true
                Task {
                    apps = await Task.detached(priority:.utility) { VendorApp.installed() }.value
                    results = [:]; available = [:]; loaded = true; searching = false
                }
            }.buttonStyle(LumaButton()).disabled(running != nil || searching || !sessions.jobs.isEmpty)
            if apps.isEmpty && loaded {
                Text("在系统和当前用户的“应用程序”目录里未识别到 Sparkle 更新源。").font(.caption)
            }
            ForEach(apps) { app in
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        VStack(alignment:.leading) {
                            Text(app.title).font(.subheadline.bold())
                            Text(app.displayVersion.isEmpty ? "构建 " + app.build : app.displayVersion + "  ·  构建 " + app.build)
                                .font(.caption).foregroundStyle(LumaTheme.secondary)
                        }
                        Spacer()
                        if app.allowedFeed != nil {
                            Button(running == app.id ? "检查中…" : "检查") { check(app) }.disabled(running != nil)
                        } else if app.reviewableFeed != nil {
                            Button("核对发布源…") { approval = app }.disabled(running != nil)
                        }
                        if app.allowedFeed != nil || app.reviewableFeed != nil {
                            Button((sessions.jobs[app.id] != nil) ? "更新器已启动…" : (available[app.id] == nil ? "原厂更新向导…" : "更新…")) { pending = app }.disabled((sessions.jobs[app.id] != nil))
                        }
                        Button("打开应用") {
                            guard let current = VendorApp.read(app.location), current.identifier == app.identifier else {
                                results[app.id] = "本地应用发生变化，请重新查找。"; return
                            }
                            NSWorkspace.shared.openApplication(at:app.location,configuration:.init()) { _, error in
                                if let error {
                                    DispatchQueue.main.async { results[app.id] = "未能打开：" + error.localizedDescription }
                                }
                            }
                        }
                    }
                    Text(sessions.messages[app.id] ?? results[app.id] ?? (app.allowedFeed?.host.map { "登记的发布源 · " + $0 } ?? "可在原厂应用内检查更新"))
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                    Divider()
                }
            }
        }.confirmationDialog("通过原厂更新源检查并安装？",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { app in
            Button("打开签名更新器") { install(app) }
            Button("取消",role:.cancel) { }
        } message: { app in
            Text(app.title + " · " + app.declaredFeed + "\nSparkle 会重新核对原厂版本，显示下载和安装确认。保存该应用中的工作后再确认替换。")
        }.alert(item:$approval) { app in
            Alert(title:Text("检查 " + app.title + " 声明的更新源？"),
                  message:Text(app.declaredFeed + "\n本次只读取版本信息。"),
                  primaryButton:.default(Text("读取发布源")) { check(app,confirmed:app.reviewableFeed) },
                  secondaryButton:.cancel(Text("取消")))
        }
    }

    private func install(_ app: VendorApp) {
        guard sessions.jobs[app.id] == nil, (app.allowedFeed ?? app.reviewableFeed) != nil, let current = VendorApp.read(app.location),
              current.identifier == app.identifier, current.build == app.build, current.declaredFeed == app.declaredFeed else {
            sessions.messages[app.id] = "本地应用已变化，请重新查找。"; return
        }
        let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LumaVendorUpdater.app/Contents/MacOS/LumaVendorUpdater")
        guard FileManager.default.isExecutableFile(atPath:exe.path) else { sessions.messages[app.id] = "此构建未包含 Sparkle 更新器，请打开原厂应用。"; return }
        let job = ToolProcess(); sessions.jobs[app.id] = job
        do {
            try job.run(executable:exe,arguments:["--update",app.location.path,app.identifier,app.build,app.declaredFeed],discardErrors:true) { result in
                sessions.jobs[app.id] = nil
                let installed = VendorApp.read(app.location)
                if let installed, installed.build != app.build {
                    if let index = apps.firstIndex(where:{ $0.id == app.id }) { apps[index] = installed }
                    available[app.id] = nil; sessions.messages[app.id] = "现已安装构建 " + installed.build
                } else if result.code == 3 { sessions.messages[app.id] = "应用未通过 Developer ID / Ed25519 公钥或发布源核验。请打开应用使用原厂更新。" }
                else { sessions.messages[app.id] = result.code == 0 ? "更新会话已结束，当前构建 " + app.build : "更新器未能完成。可在原厂应用内检查更新。" }
            }
        } catch { sessions.jobs[app.id] = nil; sessions.messages[app.id] = error.localizedDescription }
    }

    private func check(_ app: VendorApp, confirmed: URL? = nil) {
        guard running == nil, let host = (app.allowedFeed ?? confirmed)?.host else { return }
        if let time = lastChecks[host], Date().timeIntervalSince(time) < 60 {
            if results[app.id] == nil { results[app.id] = "此来源刚检查过，请稍后再试。" }
            return
        }
        sessions.messages[app.id] = nil
        lastChecks[host] = Date()
        running = app.id
        Task { @MainActor in
            defer { running = nil }
            do {
                if let release = try await VendorFeedClient.check(app,confirmed:confirmed) {
                    available[app.id] = release
                    results[app.id] = "可更新到 " + release.title + "（构建 " + release.build + "）。"
                } else {
                    available[app.id] = nil
                    results[app.id] = "此次未发现可确认的更高兼容构建，可在原厂应用内复核。"
                }
            } catch {
                results[app.id] = (error as? VendorFeedError)?.localizedDescription ?? VendorFeedError.transport.localizedDescription
            }
        }
    }
}
