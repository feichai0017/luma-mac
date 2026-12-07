import AppKit
import SwiftUI

struct ScreenCleaningView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("屏幕清洁模式", systemImage: "display").font(.title2.bold())
            Text("让连接的屏幕显示纯黑背景以便擦拭，栖光会忽略进入窗口的普通按键。按 Esc 或点右下角的退出键即可返回，90 秒后自动结束。系统快捷键仍由 macOS 处理。")
                .foregroundStyle(LumaTheme.secondary)
            Button("开始 90 秒清洁") { ScreenCleaning.shared.start() }.buttonStyle(LumaButton(primary: true))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private final class ScreenCleaning {
    static let shared = ScreenCleaning()
    private var windows: [NSWindow] = []
    private var monitor: Any?
    private var timer: Timer?
    private var resignObserver: NSObjectProtocol?
    private weak var previous: NSWindow?
    private class Cover: NSWindow { override var canBecomeKey: Bool { true } }

    func start() {
        guard windows.isEmpty else { return }
        previous = NSApp.keyWindow
        for screen in NSScreen.screens {
            let cover = Cover(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            cover.isReleasedWhenClosed = false
            cover.level = .screenSaver
            cover.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            cover.backgroundColor = .black
            cover.contentView = NSHostingView(rootView: ZStack(alignment: .bottomTrailing) {
                Color.black
                Button("退出清洁（Esc）") { ScreenCleaning.shared.finish() }
                    .buttonStyle(.plain).foregroundStyle(Color.gray).padding(26)
            })
            cover.setFrame(screen.frame, display: true)
            cover.orderFrontRegardless()
            windows.append(cover)
        }
        windows.first?.makeKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            if event.type == .keyDown && event.keyCode == 53 { self?.finish() }
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finish() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finish() }
        }
    }
    func finish() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        timer?.invalidate(); timer = nil
        for window in windows { window.close() }
        windows.removeAll()
        if NSApp.isActive { previous?.makeKeyAndOrderFront(nil) }
    }
}
