import SwiftUI
import WidgetKit

/// Puts the live features' stores into the environment and keeps the vehicles in step with the camera, Settings and the app's
/// state. One line in SantiagoApp: `.liveStores(live)`. It makes nothing itself: SwiftUI builds it anew with every change of a setting.
struct LiveStores: ViewModifier {
    let live: LiveServices

    func body(content: Content) -> some View {
        content
            .environment(live.vehicles)
            .environment(live.tracking)
            .environment(live.onboard)
            .environment(live.reminders)
            // (a tap on the Live Activity)
            .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in live.openTracking() }
            .background { LiveObservers(live: live) }
    }
}

/// Isolated observer view so map region and live-time updates do not re-evaluate `RootView`.
private struct LiveObservers: View {
    let live: LiveServices
    @Environment(\.scenePhase) private var scenePhase

    private var app: AppModel { live.app }
    private var vehicles: LiveVehiclesStore { live.vehicles }
    private var tracking: TrackingStore { live.tracking }
    private var reminders: ReminderCenter { live.reminders }

    /// What decides whether the vehicles are asked for again: where the map is, and whether Settings has them on.
    private struct Wanted: Equatable {
        var region: RegionKey?
        var on: Bool
    }

    private var wanted: Wanted {
        Wanted(region: app.map.region.map { RegionKey($0) }, on: app.settings.settings.liveVehicles)
    }

    var body: some View {
        Color.clear
            .onChange(of: wanted) { _, _ in vehicles.update() }
            // (.inactive is a call, a pulled-down centre or the app switcher: the vehicles go on; only the background stops them)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    vehicles.setActive(true)
                    tracking.setHidden(false)
                    Task { await reminders.readPermission() } // (they may come from the system's Settings)
                } else if phase == .background { vehicles.setActive(false); tracking.setHidden(true) }
            }
            // the time to leave moves with the live times, and goes with the trip it is about; that of a followed one is the tracking's
            .onChange(of: leaveTimes) { _, _ in if !tracking.isTracking, let t = leaveTrip { reminders.syncLeave(t) } }
            .onChange(of: app.journeys.plannedTo?.name) { _, to in if !tracking.isTracking { reminders.planned(to: to) } }
            // (another time: the vehicles, the trip followed and the vehicle you are on were of the old one)
            .onChange(of: app.clockEra) { _, _ in
                tracking.stop()
                tracking.forget()
                live.onboard.reset()
                vehicles.stop()
                vehicles.update()
            }
            .task {
                #if DEBUG
                (LiveScenes.tracking, LiveScenes.vehicles, LiveScenes.onboard) = (tracking, vehicles, live.onboard)
                #endif
                live.appeared()
            }
    }

    private struct LeaveTimes: Equatable { var leave: Double?; var ride: Double? }
    private var leaveTrip: JourneyTimeline? { app.journeys.all.lazy.compactMap { app.journeys.timelines[$0.id] }.first { reminders.rules.isLeaveSet($0) } }
    private var leaveTimes: LeaveTimes? {
        guard reminders.rules.leave != nil else { return nil }
        return leaveTrip.map { LeaveTimes(leave: TripReminders.leaveTime($0), ride: $0.steps.first { $0.kind == .ride }?.t0) }
    }
}

extension View {
    /// The live vehicles and live tracking stores (see `LiveStores`).
    func liveStores(_ live: LiveServices) -> some View { modifier(LiveStores(live: live)) }
}
