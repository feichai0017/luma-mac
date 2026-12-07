import AppKit
import Combine

/// Each pinned account reflects the latest saved observation, including its time in the menu.
@MainActor final class AccountStatusItems: NSObject {
    private var items: [UUID: NSStatusItem] = [:]
    private var observation: AnyCancellable?
    private let book: AccountBook
    private let openAccounts: () -> Void

    init(book: AccountBook, openAccounts: @escaping () -> Void) {
        self.book = book
        self.openAccounts = openAccounts
        super.init()
        observation = book.$state.sink { [weak self] state in self?.apply(state) }
    }

    private func apply(_ state: AccountBookState) {
        let profiles = state.profiles.filter { $0.pinnedToMenu == true }
        let keep = Set(profiles.map(\.id))
        for id in Array(items.keys) where !keep.contains(id) {
            if let item = items.removeValue(forKey: id) { NSStatusBar.system.removeStatusItem(item) }
        }
        for profile in profiles {
            let item = items[profile.id] ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            items[profile.id] = item
            let metric = profile.metricList.first { $0.kind == .percentage } ?? profile.metricList.first
            let shortName = String(profile.name.prefix(6))
            item.button?.title = shortName + " " + (metric?.display ?? "—")
            item.button?.toolTip = profile.name + " · " + profile.provider.title
            item.button?.setAccessibilityLabel(profile.name + "，" + (metric?.display ?? "暂无额度记录"))
            let menu = NSMenu()
            menu.addItem(withTitle: profile.name + " · " + profile.provider.title, action: nil, keyEquivalent: "")
            for metric in profile.metricList { menu.addItem(withTitle: metric.title + "  " + metric.display, action: nil, keyEquivalent: "") }
            if let date = profile.source == .manual ? profile.manualObserved : profile.snapshot?.updated {
                menu.addItem(withTitle: "记录于 " + lumaTime(date), action: nil, keyEquivalent: "")
            }
            if let warning = profile.warning { menu.addItem(withTitle: warning, action: nil, keyEquivalent: "") }
            menu.addItem(.separator())
            let open = menu.addItem(withTitle: "在栖光查看账号", action: #selector(show(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = profile.id
            item.menu = menu
        }
    }

    @objc private func show(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, (try? book.activate(id)) != nil else { return }
        openAccounts()
    }
}
