import Observation
import UIKit
import UserNotifications

/// Hands the reminders (`TripReminders`) to iOS as local notifications: booked ahead where their time is known, so that they come even
/// when the app gets no time to run. The time to leave is kept on the device until it has passed.
@Observable
final class ReminderCenter: NSObject {
    /// What a button of a notification asks for.
    enum Action: String { case start = "santiago.start", snooze = "santiago.snooze", replan = "santiago.replan" }

    var rules: TripReminders { didSet { if rules.leave != oldValue.leave { keep() } } }
    /// Notifications are switched off for the app in the system's Settings.
    private(set) var isDenied = false
    /// A button of a notification, or a tap on it (nil), while the app may just have been started for it; `trip`: which one the time to
    /// leave is about (`TripReminders.tripID`).
    @ObservationIgnored var acted: ((_ kind: TripNotice.Kind, _ action: Action?, _ trip: String?) -> Void)? { didSet { if let waiting, let acted { self.waiting = nil; acted(waiting.0, waiting.1, waiting.2) } } }
    @ObservationIgnored private var waiting: (TripNotice.Kind, Action?, String?)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Double
    private static let leaveKey = "santiago.leave"
    private var center: UNUserNotificationCenter { .current() }

    /// - Parameter now: the clock the notices' times go by
    init(defaults: UserDefaults = .standard, now: @escaping () -> Double) {
        (self.defaults, self.now) = (defaults, now)
        let kept = defaults.data(forKey: Self.leaveKey).flatMap { try? JSONDecoder().decode(TripReminders.Leave.self, from: $0) }
        rules = TripReminders(leave: kept.flatMap { $0.at > now() ? $0 : nil })
        super.init()
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        Task { await readPermission() }
    }

    private func keep() { defaults.set(rules.leave.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.leaveKey) }

    // MARK: Permission

    func readPermission() async { isDenied = await center.notificationSettings().authorizationStatus == .denied }

    /// Asks when it is first needed; whether notifications may be shown.
    @discardableResult
    func allow() async -> Bool {
        #if DEBUG
        if DebugScene.requested != nil { return true } // (the question would cover the scene)
        #endif
        let may = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        isDenied = !may
        return may
    }

    // MARK: Booking

    func run(_ orders: [NoticeOrder]) {
        for o in orders {
            switch o {
            case .book(let n): book(n)
            case .cancel(let id):
                center.removePendingNotificationRequests(withIdentifiers: [id])
                center.removeDeliveredNotifications(withIdentifiers: [id])
            }
        }
    }

    private static let tripKey = "trip"
    private func book(_ n: TripNotice, trip: String? = nil) {
        let c = UNMutableNotificationContent()
        (c.title, c.body, c.sound, c.categoryIdentifier, c.threadIdentifier) = (n.title, n.body, .default, n.kind.rawValue, "santiago.trip")
        if n.kind == .leave, let trip = trip ?? rules.leave?.trip { c.userInfo = [Self.tripKey: trip] }
        // (breaks through a Focus: each is of use now or not at all)
        c.interruptionLevel = .timeSensitive
        let wait = n.at.map { $0 - now() } ?? 0
        center.add(UNNotificationRequest(identifier: n.id, content: c, trigger: wait >= 1 ? UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false) : nil))
    }

    private static var categories: Set<UNNotificationCategory> {
        func button(_ a: Action, _ title: String, opens: Bool) -> UNNotificationAction { .init(identifier: a.rawValue, title: title, options: opens ? [.foreground] : []) }
        let replan = button(.replan, String(localized: "Find another way"), opens: true)
        func category(_ k: TripNotice.Kind, _ actions: [UNNotificationAction]) -> UNNotificationCategory { .init(identifier: k.rawValue, actions: actions, intentIdentifiers: []) }
        return [category(.leave, [button(.start, String(localized: "Start"), opens: true), button(.snooze, String(localized: "5 more minutes"), opens: false)]),
                category(.stop, []), category(.change, [replan]), category(.missed, [replan])]
    }

    // MARK: Time to leave

    /// The bell on a journey: sets the reminder, or takes it back. False where notifications may not be shown.
    func toggleLeave(_ t: JourneyTimeline) async -> Bool {
        if !rules.isLeaveSet(t), !(await allow()) { return false }
        run(rules.toggleLeave(t, now: now()))
        return true
    }
    /// The live times of the journey on show have moved.
    func syncLeave(_ t: JourneyTimeline) {
        guard rules.leave != nil else { return }
        run(rules.syncLeave(t, now: now()))
    }

    /// A trip to somewhere else was planned, or the journeys were closed (nil).
    func planned(to destination: String?) { run(destination.map { rules.planned(to: $0) } ?? rules.cancelLeave()) }

    fileprivate func answer(_ kind: TripNotice.Kind, _ action: Action?, title: String, body: String, trip: String?) {
        if action == .snooze { return book(TripNotice(id: TripReminders.leaveID, kind: .leave, title: title, body: body, at: now() + 300), trip: trip) }
        if let acted { acted(kind, action, trip) } else { waiting = (kind, action, trip) }
    }
}

extension ReminderCenter: UNUserNotificationCenterDelegate {
    /// With the app on screen the trip's own card says what changes; only the time to leave is shown over it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        n.request.content.categoryIdentifier == TripNotice.Kind.leave.rawValue ? [.banner, .sound, .list] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let c = r.notification.request.content, id = r.actionIdentifier, (title, body, trip) = (c.title, c.body, c.userInfo["trip"] as? String)
        guard let kind = TripNotice.Kind(rawValue: c.categoryIdentifier) else { return }
        await MainActor.run { self.answer(kind, Action(rawValue: id), title: title, body: body, trip: trip) }
    }
}
