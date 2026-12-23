import SwiftUI
import WidgetKit

/// Puts the live features' stores into the environment and keeps the vehicles in step with the camera, Settings and the app's
/// state. One line in SantiagoApp: `.liveStores(app)`.
struct LiveStores: ViewModifier {
    let app: AppModel
    @State private var vehicles: LiveVehiclesStore
    @State private var tracking: TrackingStore
    @State private var onboard: OnboardStore
    @State private var reminders: ReminderCenter
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel) {
        self.app = app
        let clock = EngineClock()
        let vehicles = LiveVehiclesStore(app: app, clock: clock)
        _vehicles = State(initialValue: vehicles)
        let reminders = ReminderCenter(now: { clock.now() })
        _reminders = State(initialValue: reminders)
        _tracking = State(initialValue: TrackingStore(app: app, live: vehicles, reminders: reminders, clock: clock))
        _onboard = State(initialValue: OnboardStore(app: app))
    }

    /// What decides whether the vehicles are asked for again: where the map is, and whether Settings has them on.
    private struct Wanted: Equatable {
        var region: RegionKey?
        var on: Bool
    }

    private var wanted: Wanted {
        Wanted(region: app.map.region.map { RegionKey($0) }, on: app.settings.settings.liveVehicles)
    }

    func body(content: Content) -> some View {
        content
            .environment(vehicles)
            .environment(tracking)
            .environment(onboard)
            .environment(reminders)
            .onChange(of: wanted) { _, _ in vehicles.update() }
            // (.inactive is a call, a pulled-down centre or the app switcher: the vehicles go on; only the background stops them)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { vehicles.setActive(true); tracking.setHidden(false) } else if phase == .background { vehicles.setActive(false); tracking.setHidden(true) }
            }
            // (a tap on the Live Activity)
            .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in openTracking() }
            // the time to leave moves with the live times, and goes with the trip it is about
            .onChange(of: leaveTimes) { _, _ in if let t = leaveTrip { reminders.syncLeave(t) } }
            .onChange(of: app.journeys.plannedTo?.name) { _, to in reminders.planned(to: to) }
            // (another time: the vehicles, the trip followed and the vehicle you are on were of the old one)
            .onChange(of: app.clockEra) { _, _ in
                tracking.stop()
                onboard.reset()
                vehicles.stop()
                vehicles.update()
            }
            .task {
                #if DEBUG
                (LiveScenes.tracking, LiveScenes.vehicles, LiveScenes.onboard) = (tracking, vehicles, onboard)
                #endif
                vehicles.update()
                TripActivityActions.end = { [tracking] in tracking.isTracking ? tracking.stop() : TripActivity.endOrphans() }
                TripActivityActions.next = { [tracking] in tracking.lookAhead() }
                if !tracking.isTracking { TripActivity.endOrphans() }
                reminders.acted = { kind, action, trip in acted(kind, action, trip) }
            }
    }

    private func openTracking() {
        guard let id = tracking.journeyID, app.path.last != .tracking(id) else { return }
        app.open(.tracking(id))
    }

    private struct LeaveTimes: Equatable { var leave: Double?; var ride: Double? }
    private var leaveTrip: JourneyTimeline? { app.journeys.all.lazy.compactMap { app.journeys.timelines[$0.id] }.first { reminders.rules.isLeaveSet($0) } }
    private var leaveTimes: LeaveTimes? {
        guard reminders.rules.leave != nil else { return nil }
        return leaveTrip.map { LeaveTimes(leave: TripReminders.leaveTime($0), ride: $0.steps.first { $0.kind == .ride }?.t0) }
    }

    /// A notification was tapped, or one of its buttons: to the journey it is about.
    private func acted(_ kind: TripNotice.Kind, _ action: ReminderCenter.Action?, _ trip: String?) {
        (app.showSettings, app.showAR) = (false, false)
        if kind == .leave {
            let j = app.journeys.all.first { j in app.journeys.timelines[j.id].map(TripReminders.tripID) == trip }
            guard let j else { if app.journeys.plannedTo != nil || app.journeys.copy != nil { app.path = [.journeys] }; return }
            app.path = [.journeys, .journeyDetail(j.id)]
            if action == .start { app.open(.tracking(j.id)) } else if app.detent == .peek { app.detent = .half }
            return
        }
        openTracking()
        if action == .replan { tracking.replan() }
    }
}

extension View {
    /// The live vehicles and live tracking stores (see `LiveStores`).
    func liveStores(_ app: AppModel) -> some View { modifier(LiveStores(app: app)) }
}
