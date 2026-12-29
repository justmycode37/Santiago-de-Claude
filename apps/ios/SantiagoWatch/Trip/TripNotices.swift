import UserNotifications
import WatchKit

/// watchOS's notifications for a trip the watch tells of. What comes, and when, `WatchTrips` decides.
final class TripNotices: NSObject {
    /// A tap on one: to the trip.
    var opened: (() -> Void)?
    /// What comes now is only felt (`WatchTrips.isFelt`).
    var isFelt: () -> Bool = { false }
    /// watchOS may not show any. (As of the last look.)
    private(set) var isDenied = false
    private var center: UNUserNotificationCenter { .current() }

    func attach() {
        center.delegate = self
    }
    /// Asks at the first trip the watch is to tell of; after that watchOS answers by itself.
    func allow() async {
        #if DEBUG
            if ProcessInfo.processInfo
                .environment["SANTIAGO_SCENE"] != nil { return } // (the question would cover the scene)
        #endif
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    /// - Parameter now: by the timetable's clock
    func book(_ n: WatchNotice, now: Double) {
        let c = UNMutableNotificationContent()
        (c.title, c.body, c.sound, c.threadIdentifier) = (n.title, n.body, .default, "santiago.trip")
        // (breaks through a Focus: each is of use now or not at all)
        c.interruptionLevel = .timeSensitive
        let wait = n.wait(now)
        center.add(UNNotificationRequest(
            identifier: n.id,
            content: c,
            trigger: wait >= 1 ? UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false) : nil
        ))
    }
    /// Takes it back, also one that has come.
    func cancel(_ id: String) {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// What is booked is what is to come: watchOS takes nothing before it may show it, and nothing of an earlier trip is to be left.
    func check(_ ahead: () -> (all: [WatchNotice], now: Double)) async {
        isDenied = await center.notificationSettings().authorizationStatus == .denied
        let there = Set(await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(WatchTrips.prefix) })
        let (all, now) = ahead()
        for n in all where !there.contains(n.id) { book(n, now: now) }
        for id in there.subtracting(all.map(\.id)) { center.removePendingNotificationRequests(withIdentifiers: [id]) }
    }

    /// The same on the wrist, with the app on screen: the page says the rest.
    func feel(_ n: WatchNotice) {
        WKInterfaceDevice.current().play(n.kind == .trouble ? .failure : .notification)
    }
}

extension TripNotices: UNUserNotificationCenterDelegate {
    /// On the trip's page `TripStore` lets it be felt. On another page nothing would say what it is, and on a wrist that is down no haptic plays: there the notification comes.
    nonisolated func userNotificationCenter(_: UNUserNotificationCenter,
                                            willPresent _: UNNotification) async -> UNNotificationPresentationOptions
    {
        await MainActor.run { self.isFelt() ? [] : [.banner, .list, .sound] }
    }
    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, didReceive _: UNNotificationResponse) async {
        await MainActor.run { self.opened?() }
    }
}
