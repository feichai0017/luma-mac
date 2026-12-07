import AppKit
import SwiftUI

struct VendorUpdatesView: View {
    @State private var apps: [VendorApp] = []
    @State private var loaded = false
    @State private var approval: VendorApp?
    @State private var searching = false
    @State private var running: String?
    @State private var results: [String:String] = [:]
    @State private var lastChecks: [String:Date] = [:]

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Label("原厂应用更新",systemImage:"arrow.triangle.2.circlepath").font(.headline)
            Text("读取“应用程序”目录中已声明 HTTPS Sparkle 更新源的应用。选择检查后读取发布源，首次检查未登记的地址前可核对完整网址。")
                .font(.subheadline).foregroundStyle(LumaTheme.secondary)
            Button(loaded ? "重新查找本机应用" : "查找本机应用") {
                searching = true
                Task {
                    apps = await Task.detached(priority:.utility) { VendorApp.installed() }.value
                    results = [:]; loaded = true; searching = false
                }
            }.buttonStyle(LumaButton()).disabled(running != nil || searching)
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
                    Text(results[app.id] ?? (app.allowedFeed?.host.map { "登记的发布源 · " + $0 } ?? "可在原厂应用内检查更新"))
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                    Divider()
                }
            }
        }.alert(item:$approval) { app in
            Alert(title:Text("检查 " + app.title + " 声明的更新源？"),
                  message:Text(app.declaredFeed + "\n本次只读取版本信息。"),
                  primaryButton:.default(Text("读取发布源")) { check(app,confirmed:app.reviewableFeed) },
                  secondaryButton:.cancel(Text("取消")))
        }
    }

    private func check(_ app: VendorApp, confirmed: URL? = nil) {
        guard running == nil, let host = (app.allowedFeed ?? confirmed)?.host else { return }
        if let time = lastChecks[host], Date().timeIntervalSince(time) < 60 {
            if results[app.id] == nil { results[app.id] = "此来源刚检查过，请稍后再试。" }
            return
        }
        lastChecks[host] = Date()
        running = app.id
        Task { @MainActor in
            defer { running = nil }
            do {
                if let release = try await VendorFeedClient.check(app,confirmed:confirmed) {
                    results[app.id] = "可更新到 " + release.title + "（构建 " + release.build + "）。请打开应用完成原厂更新。"
                } else {
                    results[app.id] = "此次未发现可确认的更高兼容构建，可在原厂应用内复核。"
                }
            } catch {
                results[app.id] = (error as? VendorFeedError)?.localizedDescription ?? VendorFeedError.transport.localizedDescription
            }
        }
    }
}
