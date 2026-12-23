import Foundation

/// The live features' stores, made once as the app starts, also when iOS starts it in the background for a button of the Live Activity or
/// a notification: nothing here may wait for a screen. (`LiveStores` puts them into the environment.)
final class LiveServices {
    let app: AppModel
    let vehicles: LiveVehiclesStore
    let tracking: TrackingStore
    let onboard: OnboardStore
    let reminders: ReminderCenter

    init(app: AppModel, notices: NoticeCenter = SystemNotices(), defaults: UserDefaults? = nil) {
        self.app = app
        let clock = EngineClock(), defaults = defaults ?? Self.ownDefaults
        vehicles = LiveVehiclesStore(app: app, clock: clock)
        reminders = ReminderCenter(center: notices, defaults: defaults, now: { clock.now() })
        tracking = TrackingStore(app: app, live: vehicles, reminders: reminders, clock: clock, defaults: defaults)
        onboard = OnboardStore(app: app)
        reminders.acted = { [weak self] in self?.acted($0) }
        TripActivityActions.end = { [tracking] in
            if tracking.isTracking { tracking.stop() } else {
                tracking.forget()
                await TripActivity.endOrphans()
            }
        }
        TripActivityActions.next = { [tracking] in if tracking.isTracking { tracking.lookAhead() } else { await TripActivity.markOrphans() } }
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
        guard tracking.isTracking else { return tracking.resume() }
        guard let id = tracking.journeyID, app.path.last != .tracking(id) else { return }
        app.open(.tracking(id))
    }

    /// A notification was tapped, or one of its buttons: to the journey it is about.
    private func acted(_ a: ReminderCenter.Answer) {
        (app.showSettings, app.showAR) = (false, false)
        guard a.kind == .leave else {
            // (the app was ended meanwhile: they want it back)
            guard tracking.isTracking else { return tracking.resume(findsAnotherWay: a.action == .replan) }
            openTracking()
            if a.action == .replan { tracking.replan() }
            return
        }
        if let t = tracking.trip, TripReminders.tripID(t) == a.trip { return openTracking() }
        if let j = app.journeys.all.first(where: { j in app.journeys.timelines[j.id].map(TripReminders.tripID) == a.trip }) {
            app.path = [.journeys, .journeyDetail(j.id)]
            show(j, isStarted: a.action == .start)
        } else if let journey = a.journey {
            Task { if case .found(let j) = await app.journeys.reopen(journey) { show(j, isStarted: a.action == .start) } }
        } else if app.journeys.plannedTo != nil || app.journeys.copy != nil { app.path = [.journeys] }
    }
    private func show(_ j: Journey, isStarted: Bool) {
        if isStarted { app.open(.tracking(j.id)) } else if app.detent == .peek { app.detent = .half }
    }
}
