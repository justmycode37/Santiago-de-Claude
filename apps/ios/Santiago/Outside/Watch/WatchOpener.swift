import UIKit
import UserNotifications

/// "Open on iPhone", asked for on the watch. An app cannot come to the front by itself: in front already it goes there at once, else a notification waits for the tap.
final class WatchOpener {
    private nonisolated static let id = "santiago.watch.open", key = "watch.link"
    private let notices: NoticeCenter
    private let router: AppRouter
    private let isInFront: () -> Bool
    private let mayNotify: () async -> Bool
    /// Where notifications are off: opened when they come to the app themselves in the next minutes.
    private var later: (link: OutsideLink, until: ContinuousClock.Instant)?
    private var coming: Task<Void, Never>?

    init(
        notices: NoticeCenter = SystemNotices(),
        router: AppRouter = .shared,
        isInFront: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
        mayNotify: @escaping () async -> Bool = {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            return status == .authorized || status == .provisional
        }
    ) {
        (self.notices, self.router, self.isInFront, self.mayNotify) = (notices, router, isInFront, mayNotify)
    }

    func open(_ link: OutsideLink, named name: String?) async {
        notices.remove([Self.id])
        later = nil
        if isInFront() { return router.open(.go(link)) }
        guard await mayNotify() else { return waits(link) }
        let content = Self.content(link, name)
        // (locked, it lies on the Lock Screen without a sound: with one it would go to the watch, where they have just tapped)
        content.interruptionLevel = UIApplication.shared.isProtectedDataAvailable ? .active : .passive
        await notices.book(UNNotificationRequest(identifier: Self.id, content: content, trigger: nil))
    }

    private func waits(_ link: OutsideLink) {
        later = (link, .now + .seconds(OutsideStore.waitsS))
        coming = coming ?? Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification)
                .map({ _ in })
            {
                self?.cameToFront()
            }
        }
    }
    func cameToFront() {
        guard let wanted = later else { return }
        later = nil
        if wanted.until > .now { router.open(.go(wanted.link)) }
    }

    // MARK: Its notification

    static func content(_ link: OutsideLink, _ name: String?) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = name ?? "Santiago"
        c.body = String(localized: "From your Apple Watch. Tap to open it here.")
        c.userInfo = [key: link.hash]
        return c
    }
    /// A notification was tapped (`ReminderCenter.answer`). - Returns: whether it was this one
    static func opened(_ content: UNNotificationContent, router: AppRouter = .shared) -> Bool {
        guard let link = (content.userInfo[key] as? String).flatMap(OutsideLink.init(hash:)) else { return false }
        router.open(.go(link))
        return true
    }
}
