import Foundation
import Combine
import UserNotifications

enum AccountNotification {
    static func request() async -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional { return true }
        guard settings.authorizationStatus == .notDetermined else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) == true
    }

    static func submit(_ profile: AccountProfile) {
        guard let message = profile.warning, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = profile.provider.title + " · " + profile.name
        content.body = message
        let request = UNNotificationRequest(identifier: "luma-quota-" + profile.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

/// Keeps only the next due wake-up. Accounts are opted in separately and persisted backoff
/// survives application restarts. A wake from sleep processes each overdue account once.
@MainActor final class AccountMonitor {
    static let shared = AccountMonitor(book: .shared)
    private let book: AccountBook
    private var observation: AnyCancellable?
    private var wake: Task<Void, Never>?
    private var sweeping = false
    private var eventObserver:NSObjectProtocol?

    init(book: AccountBook) { self.book = book }
    func start() {
        guard observation == nil else { return }
        #if !LUMA_STORE
        eventObserver = DistributedNotificationCenter.default().addObserver(forName:.init("org.lumaworkbench.quotaEvent"),object:nil,queue:.main) { [weak self] note in
            guard let raw = note.object as? String, let id = UUID(uuidString:raw) else { return }
            Task { @MainActor in
                guard let self, self.book.state.profiles.contains(where:{ $0.id == id && $0.source == .claudeStatus }) else { return }
                await self.book.refresh(id,background:true)
            }
        }
        #endif
        observation = book.$state.sink { [weak self] state in self?.schedule(state) }
    }

    private func schedule(_ state: AccountBookState) {
        guard !sweeping else { return }
        wake?.cancel()
        wake = nil
        guard let earliest = state.profiles.filter({ $0.source != .manual && $0.refreshMinutes != nil })
            .compactMap(\.nextRefresh).min() else { return }
        // A wall-clock target also becomes due if the Mac sleeps across the scheduled time.
        let delay = max(1, earliest.timeIntervalSinceNow)
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), clock: .continuous) } catch { return }
            await self?.runDue(at: Date())
        }
    }

    func runDue(at date: Date) async {
        guard !sweeping else { return }
        sweeping = true
        let ids = book.state.profiles.filter {
            $0.source != .manual && $0.refreshMinutes != nil && ($0.nextRefresh ?? .distantFuture) <= date
        }.map(\.id)
        for id in ids {
            // An account can be disabled, removed, or manually refreshed while an earlier request runs.
            guard let current = book.state.profiles.first(where: { $0.id == id }),
                  current.refreshMinutes != nil, (current.nextRefresh ?? .distantFuture) <= date else { continue }
            await book.refresh(id, background: true)
        }
        sweeping = false
        if observation != nil { schedule(book.state) }
    }
}
