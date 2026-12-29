import Observation
import UserNotifications

/// Hands the reminders (`TripReminders`) to iOS as local notifications: booked ahead where their time is known, so that they come even
/// when the app gets no time to run. What is booked is kept on the device: after the app was ended it can still be moved and taken back.
/// There is one for the app (`LiveServices`).
@Observable
final class ReminderCenter: NSObject {
    /// What a button of a notification asks for.
    enum Action: String { case start = "santiago.start", snooze = "santiago.snooze", replan = "santiago.replan" }
    /// A button of a notification, or a tap on it (nil).
    struct Answer {
        var kind: TripNotice.Kind
        var action: Action?
        /// Which trip the time to leave is about (`TripReminders.tripID`), and the journey to be found again.
        var trip: String?
        var journey: SharedJourney?
    }

    var rules: TripReminders {
        didSet {
            keep(oldValue)
        }
    }
    /// The reminder of tonight's last way home; also once it has come, until its ride leaves.
    private(set) var lastWay: LastWayReminder? { didSet { defaults.set(
        lastWay.flatMap { try? JSONEncoder().encode($0) },
        forKey: Self.lastWayKey
    ) } }
    /// Notifications are switched off for the app in the system's Settings.
    private(set) var isDenied = false
    @ObservationIgnored var acted: ((Answer) -> Void)?
    /// Notifications may be shown again: what was booked while they might not, iOS has not kept.
    @ObservationIgnored var allowed: (() -> Void)?
    /// An alarm for getting off was heard with the app on screen.
    @ObservationIgnored var heard: (() -> Void)?
    /// The notice at their stop has come with the app on screen.
    @ObservationIgnored var getsOff: (() -> Void)?

    @ObservationIgnored private let center: NoticeCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Double
    private static let leaveKey = "santiago.leave", snoozedKey = "santiago.snoozed", stopsKey = "santiago.stops",
                       offsKey = "santiago.offs",
                       lastWayKey = "santiago.lastway"

    /// - Parameter now: the clock the notices' times go by
    init(center: NoticeCenter = SystemNotices(), defaults: UserDefaults = .standard, now: @escaping () -> Double) {
        (self.center, self.defaults, self.now) = (center, defaults, now)
        func kept<V: Decodable>(_ key: String,
                                _: V.Type) -> V?
        {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(
                V.self,
                from: $0
            ) }
        }
        func ahead(_ key: String) -> TripReminders.Leave? {
            kept(key, TripReminders.Leave.self).flatMap { max(
                $0.at,
                $0.ends
            ) > now() ? $0 : nil }
        }
        rules = TripReminders(leave: ahead(Self.leaveKey), snoozed: ahead(Self.snoozedKey),
                              stops: kept(Self.stopsKey, [String: TripReminders.Stop].self) ?? [:],
                              offs: kept(Self.offsKey, GetOffNow.self) ?? GetOffNow())
        lastWay = kept(Self.lastWayKey, LastWayReminder.self).flatMap { $0.isOver(now: now()) ? nil : $0 }
        super.init()
        center.attach(self, categories: Self.categories)
        Task { await readPermission() }
    }

    /// Only what has changed: on a ride the time to get off moves again and again, and the rest stays.
    private func keep(_ was: TripReminders) {
        let leaves = rules.leave != was.leave, snoozes = rules.snoozed != was.snoozed, stops = rules.stops != was.stops,
            offs = rules.offs != was.offs
        guard leaves || snoozes || stops || offs else { return }
        // (the first time all of it: what was read and is over by now goes)
        let all = !hasKept
        hasKept = true
        if all || leaves { defaults.set(
            rules.leave.flatMap { try? JSONEncoder().encode($0) },
            forKey: Self.leaveKey
        ) }
        if all || snoozes { defaults.set(
            rules.snoozed.flatMap { try? JSONEncoder().encode($0) },
            forKey: Self.snoozedKey
        ) }
        if all || stops { defaults.set(
            rules.stops.isEmpty ? nil : try? JSONEncoder().encode(rules.stops),
            forKey: Self.stopsKey
        ) }
        if all || offs { defaults.set(
            rules.offs.rides.isEmpty ? nil : try? JSONEncoder().encode(rules.offs),
            forKey: Self.offsKey
        ) }
    }
    @ObservationIgnored private var hasKept = false

    // MARK: Permission

    func readPermission() async {
        let denied = await center.isDenied()
        if isDenied != denied { isDenied = denied; if !denied { allowed?() } }
    }

    /// Asks when it is first needed; whether notifications may be shown.
    @discardableResult
    func allow() async -> Bool {
        #if DEBUG
            if DebugScene.requested != nil { return true } // (the question would cover the scene)
        #endif
        let may = await center.authorize()
        let was = isDenied
        isDenied = !may
        if was, may { allowed?() }
        return may
    }

    // MARK: Booking

    func run(_ orders: [NoticeOrder]) {
        for o in orders {
            switch o {
            case .book(let n): center.add(request(n))
            case .cancel(let id): center.remove([id])
            }
        }
    }

    /// Alarms for getting off that are no longer known of, from before the app was ended, say: only this trip's may come.
    func removeStrays() async {
        let there = await center.pendingIDs()
            .filter { id in TripReminders.stopPrefixes.contains { id.hasPrefix($0) } },
            mine = rules.stopIDs.union(rules.offs.ids)
        let strays = there.filter { !mine.contains($0) }
        if !strays.isEmpty { center.remove(strays) }
    }

    private nonisolated static let tripKey = "trip", journeyKey = "journey"
    private func request(_ n: TripNotice, info: [String: Any]? = nil) -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        (c.title, c.body, c.sound, c.categoryIdentifier, c.threadIdentifier) = (
            n.title,
            n.body,
            .default,
            n.kind.rawValue,
            "santiago.trip"
        )
        if let info { c.userInfo = info } else if n.kind == .leave || n.kind == .off, let l = rules.leave {
            // (all of the journey goes with it: the app may be started for the answer)
            c.userInfo = [Self.tripKey: l.trip]
            if let j = l.journey.flatMap({ try? JSONEncoder().encode($0) }) { c.userInfo[Self.journeyKey] = j }
        }
        // (breaks through a Focus: each is of use now or not at all)
        c.interruptionLevel = .timeSensitive
        let wait = n.at.map { $0 - now() } ?? 0
        return UNNotificationRequest(
            identifier: n.id,
            content: c,
            trigger: wait >= 1 ? UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false) : nil
        )
    }

    /// The app's language was changed.
    func relabel() {
        center.name(Self.categories)
        if let l = lastWay, l.comes > now() { run([.book(l.notice)]) }
    }
    /// The words on the buttons as they are now: a change says that `relabel()` is due (a language's words may come one by one).
    static var words: [String] {
        categories.sorted { $0.identifier < $1.identifier }.flatMap { $0.actions.map(\.title) }
    }

    private static var categories: Set<UNNotificationCategory> {
        func button(_ a: Action, _ title: String, opens: Bool) -> UNNotificationAction {
            .init(
                identifier: a.rawValue,
                title: title,
                options: opens ? [.foreground] : []
            )
        }
        let replan = button(.replan, String(localized: "Find another way"), opens: true)
        func category(_ k: TripNotice.Kind, _ actions: [UNNotificationAction]) -> UNNotificationCategory {
            .init(
                identifier: k.rawValue,
                actions: actions,
                intentIdentifiers: []
            )
        }
        return [
            category(
                .leave,
                [
                    button(.start, String(localized: "Start"), opens: true),
                    button(.snooze, String(localized: "5 more minutes"), opens: false)
                ]
            ),
            category(.off, []),
            category(.stop, []),
            category(.change, [replan]),
            category(.missed, [replan]),
            category(.home, [])
        ]
    }

    // MARK: The last way home

    /// "Remind me" of it. False where notifications may not be shown.
    func remind(of l: LastWay) async -> Bool {
        guard await allow() else { return false }
        let r = LastWayReminder(way: l)
        lastWay = r
        run([.book(r.notice)])
        return true
    }
    /// It was asked for again.
    func heard(of l: LastWay) {
        guard let was = lastWay, case let (new, orders) = was.moved(to: l, now: now()), new != was else { return }
        lastWay = new
        run(orders)
    }
    /// Taken back, or they are home.
    func dropLastWay() {
        guard lastWay != nil else { return }
        lastWay = nil
        run([.cancel(LastWayReminder.id)])
    }

    // MARK: Time to leave

    /// The bell on a journey: sets the reminder, or takes it back. False where notifications may not be shown.
    /// - Parameter journey: it, to be found again
    func toggleLeave(_ t: JourneyTimeline, journey: SharedJourney?) async -> Bool {
        if !rules.isLeaveSet(t), !(await allow()) { return false }
        run(rules.toggleLeave(t, journey: journey, now: now()))
        return true
    }
    /// The live times of the journey on show have moved.
    func syncLeave(_ t: JourneyTimeline) {
        guard rules.leave != nil else { return }
        run(rules.syncLeave(t, now: now()))
    }

    /// Whether a notification says at once that a ride of `t` is off, so that nothing else has to.
    func saysOff(_ t: JourneyTimeline) -> Bool {
        !isDenied && rules.leave?.trouble == nil && rules.isLeaveMoving(now: now()) && rules
            .isLeave(of: t) && TripReminders.offNotice(t) != nil
    }

    /// What stands where a pin was set is known by now.
    func namePins(_ named: (JourneyEnd) -> JourneyEnd) {
        var new = rules
        new.namePins(named)
        if new != rules { rules = new }
    }
    func takeBack(_ l: TripReminders.Leave) {
        run(rules.dropLeave(ofTrip: l.trip))
    }
    /// To the journey it is about, as with a tap on its notification.
    func open(_ l: TripReminders.Leave) {
        acted?(Answer(kind: .leave, action: nil, trip: l.trip, journey: l.journey))
    }

    /// What the traveller answered to a notification. ("5 more minutes" is mostly pressed on a locked iPhone: iOS may put the app to sleep as soon as this is done.)
    /// - Parameter ago: so many seconds ago, where the app could not hear it at once
    func answer(_ content: UNNotificationContent, _ id: String, ago: Double = 0) async {
        if WatchLink.isShipped, WatchOpener.opened(content) { return }
        guard let kind = TripNotice.Kind(rawValue: content.categoryIdentifier) else { return }
        let info = content.userInfo, action = Action(rawValue: id), trip = info[Self.tripKey] as? String
        let journey = (info[Self.journeyKey] as? Data)
            .flatMap { try? JSONDecoder().decode(SharedJourney.self, from: $0) }
        if action == .snooze {
            let kept = info.reduce(into: [String: Any]()) { if let k = $1.key as? String { $0[k] = $1.value } }
            let again = rules.snooze(
                TripNotice(id: TripReminders.leaveID, kind: .leave, title: content.title, body: content.body),
                trip: trip ?? "",
                journey: journey,
                now: now() - ago
            )
            return await center.book(request(again, info: kept))
        }
        acted?(Answer(kind: kind, action: action, trip: trip, journey: journey))
    }

    /// How a notification shows with the app on screen. The trip's own card says what changes; the time to leave comes over it, that its
    /// trip cannot be made and the last way home as well, and so do both notices to get off, also where the app has buzzed itself: a phone on the table is not felt.
    func shown(_ id: String, _ category: String) -> UNNotificationPresentationOptions {
        switch TripNotice.Kind(rawValue: category) {
        case .leave, .off, .home: return [.banner, .sound, .list]
        // (one of a trip that is over by now says nothing any more)
        case .stop where rules.stopIDs.contains(id) || rules.offs.ids.contains(id):
            if id.hasPrefix(GetOffNow.prefix) { getsOff?() } else if rules.isHeardOnScreen(id) { heard?() }
            return [.banner, .sound, .list]
        default: return []
        }
    }
}

extension ReminderCenter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent n: UNNotification) async -> UNNotificationPresentationOptions
    {
        let id = n.request.identifier, category = n.request.content.categoryIdentifier
        return await MainActor.run { self.shown(id, category) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive r: UNNotificationResponse
    ) async {
        nonisolated(unsafe) let content = r.notification.request.content
        let id = r.actionIdentifier
        await answer(content, id)
    }
}
