import UserNotifications

/// What the reminders need of iOS's notifications. Handed in, so that the tests can look at what is booked.
protocol NoticeCenter: AnyObject {
    /// The answers go to `delegate`. Once: there is one for the whole app.
    func attach(_ delegate: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>)
    /// The buttons again, in another language.
    func name(_ categories: Set<UNNotificationCategory>)
    func isDenied() async -> Bool
    func authorize() async -> Bool
    func add(_ request: UNNotificationRequest)
    /// The same, done once iOS has it: for an app that may be put to sleep right after.
    func book(_ request: UNNotificationRequest) async
    /// Takes them back, those that have come too.
    func remove(_ ids: [String])
    func pendingIDs() async -> [String]
}

final class SystemNotices: NoticeCenter {
    private var center: UNUserNotificationCenter { .current() }

    func attach(_ delegate: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) {
        center.delegate = delegate
        name(categories)
    }
    func name(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }
    func isDenied() async -> Bool {
        await center.notificationSettings().authorizationStatus == .denied
    }
    func authorize() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }
    func add(_ request: UNNotificationRequest) {
        center.add(request)
    }
    func book(_ request: UNNotificationRequest) async {
        try? await center.add(request)
    }
    func remove(_ ids: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
    func pendingIDs() async -> [String] {
        await center.pendingNotificationRequests().map(\.identifier)
    }
}
