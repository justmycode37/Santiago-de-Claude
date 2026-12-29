import Foundation

/// The live features' stores, made once as the app starts, also when iOS starts it in the background for a button of the Live Activity or
/// a notification: nothing here may wait for a screen. (`LiveStores` puts them into the environment.)
final class LiveServices {
    let app: AppModel
    let vehicles: LiveVehiclesStore
    let tracking: TrackingStore
    let onboard: OnboardStore
    let reminders: ReminderCenter
    /// To the last way home, from its notification (`LastWayStore`).
    var openLastWay: (() -> Void)?

    init(app: AppModel, notices: NoticeCenter = SystemNotices(), defaults: UserDefaults? = nil) {
        self.app = app
        let clock = EngineClock(), defaults = defaults ?? Self.ownDefaults
        vehicles = LiveVehiclesStore(app: app, clock: clock)
        reminders = ReminderCenter(center: notices, defaults: defaults, now: { clock.now() })
        tracking = TrackingStore(app: app, live: vehicles, reminders: reminders, clock: clock, defaults: defaults)
        onboard = OnboardStore(app: app) { [tracking] in tracking.isTracking }
        app.journeys.isOffNotified = { [reminders] in reminders.saysOff($0) }
        reminders.acted = { [weak self] in self?.acted($0) }
        TripActivityActions.end = { [tracking] in
            if tracking.isTracking { tracking.stop() } else {
                tracking.forget()
                await TripActivity.endOrphans()
            }
        }
        TripActivityActions.findWay = { [weak self] in self?.findAnotherWay() }
        TripActivityActions
            .next = { [tracking] in
                if tracking.isTracking { tracking.lookAhead() } else { await TripActivity.markOrphans() }
            }
    }

    private static var ownDefaults: UserDefaults {
        #if DEBUG
            // (a scene leaves nothing behind for the next one)
            if DebugScene.requested != nil, let own = UserDefaults(suiteName: "santiago.scene") {
                own.removePersistentDomain(forName: "santiago.scene")
                return own
            }
        #endif
        return .standard
    }

    /// The first screen is up.
    func appeared() {
        vehicles.update()
        guard !tracking.isTracking else { return }
        tracking.lookBack()
        Task { await TripActivity.endOrphans() }
    }

    /// To the followed journey, from its Live Activity, say. The app was ended meanwhile: they want it back.
    func openTracking() {
        makeRoom()
        guard tracking.isTracking else { return tracking.resume() }
        guard let id = tracking.journeyID else { return }
        app.showGuide(id)
    }
    /// "Find another way" on a notification or the Live Activity. The app was ended meanwhile: they want the journey back, and then another way.
    func findAnotherWay() {
        makeRoom()
        guard tracking.isTracking else { return tracking.resume(findsAnotherWay: true) }
        openTracking()
        tracking.replan()
    }
    /// What lies over the page goes, the search too: what they have tapped is to be seen.
    private func makeRoom() {
        app.uncover()
        app.searching = false
    }

    /// Nothing is followed any more. It may have ended while another page is on show: its guide does not wait on the map then. A trip whose
    /// page was left meanwhile was only kept for this: it is over too, with its way on the map and the precise position.
    func hasEnded() {
        app.paths[.map].removeAll { if case .tracking = $0 { true } else { false } }
        if !app.paths.everywhere.contains(where: \.isTrip) { app.journeys.close() }
    }

    /// A notification was tapped, or one of its buttons: to the journey it is about.
    private func acted(_ a: ReminderCenter.Answer) {
        makeRoom()
        if a.kind == .home { openLastWay?(); return }
        guard a.kind == .leave || a.kind == .off else {
            return a.action == .replan ? findAnotherWay() : openTracking()
        }
        // (the notification has its trip as it was called when it was booked)
        let set = reminders.rules.reminder(ofTrip: a.trip), journey = set?.journey ?? a.journey
        if let t = tracking.trip, TripReminders.isTrip(a.trip, journey, t) { return openTracking() }
        if let j = app.journeys.allOpen.first(where: { j in app.journeys.timelines[j.id].map { TripReminders.isTrip(
            a.trip,
            journey,
            $0
        ) } == true }) {
            app.path = [.journeys, .journeyDetail(j.id)]
            show(j, isStarted: a.action == .start)
        } else if let journey {
            // (the planner has a cancelled ride no more: the reminder has the journey itself, with what was heard of it)
            Task { if case .found(let j) = await app.journeys.reopen(journey, orShow: set?.kept) { show(
                j,
                isStarted: a.action == .start
            ) } }
        } else if app.journeys.plannedTo != nil || app.journeys.copy != nil { app.path = [.journeys] }
    }
    private func show(_ j: Journey, isStarted: Bool) {
        if isStarted { tracking.open(j) } else if app.detent == .peek { app.detent = .half }
    }
}
