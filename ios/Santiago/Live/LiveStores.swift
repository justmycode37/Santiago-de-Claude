import SwiftUI
import WidgetKit

/// Puts the live features' stores into the environment and keeps the vehicles in step with the camera, Settings and the app's
/// state. One line in SantiagoApp: `.liveStores(live)`. It makes nothing itself: SwiftUI builds it anew with every change of a setting.
struct LiveStores: ViewModifier {
    let live: LiveServices
    @Environment(\.scenePhase) private var scenePhase

    private var app: AppModel { live.app }
    private var vehicles: LiveVehiclesStore { live.vehicles }
    private var tracking: TrackingStore { live.tracking }
    private var reminders: ReminderCenter { live.reminders }

    /// What decides whether the vehicles are asked for again: where the map is and whether it is seen, and whether Settings has them on.
    private struct Wanted: Equatable {
        var region: RegionKey?
        var on: Bool
        var isSeen: Bool
    }

    private var wanted: Wanted {
        Wanted(region: app.map.region.map { RegionKey($0) }, on: app.settings.settings.liveVehicles, isSeen: !app.map.isAsleep)
    }

    func body(content: Content) -> some View {
        content
            .environment(vehicles)
            .environment(tracking)
            .environment(live.onboard)
            .environment(reminders)
            .onChange(of: wanted) { _, _ in vehicles.update() }
            // (.inactive is a call, a pulled-down centre or the app switcher: the vehicles go on; only the background stops them)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    vehicles.setActive(true)
                    tracking.setHidden(false)
                    tracking.lookBack() // (what was left off may be over by now)
                    Task { await reminders.readPermission() } // (they may come from the system's Settings)
                } else if phase == .background { vehicles.setActive(false); tracking.setHidden(true) }
            }
            // (a tap on the Live Activity)
            .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in live.openTracking() }
            // the time to leave moves with the live times; that of a followed trip is the tracking's. (Closing its page, or planning another trip,
            // leaves it: Now shows it, `LeaveReminders`.)
            .onChange(of: leaveNotice) { _, _ in syncLeave() }
            // (they come wherever in the app the traveller is, with the app in front)
            .task(id: scenePhase == .active ? awaited : nil) {
                if let id = awaited { await app.journeys.keepAwaited(id) { reminders.rules.isLeaveMoving(now: AppClock.now.timeIntervalSince1970) } }
            }
            .onChange(of: tracking.isTracking) { _, on in if !on { live.hasEnded() } }
            .onChange(of: ReminderCenter.words) { _, _ in
                tracking.relabel()
                syncLeave()
            }
            // (the phone's clock is off, or right again: the widgets go by it too)
            .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in
                if OutsideStore.shared.tell(clockError: AppClock.shared.phoneError) { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.departures) }
            }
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
                (LiveScenes.tracking, LiveScenes.vehicles, LiveScenes.onboard, LiveScenes.reminders) = (tracking, vehicles, live.onboard, reminders)
                #endif
                live.appeared()
            }
    }

    private var leaveTrip: JourneyTimeline? { app.journeys.allOpen.lazy.compactMap { app.journeys.timelines[$0.id] }.first { reminders.rules.isLeave(of: $0) } }
    /// What the reminder says by the live times, and when: that its trip cannot be made, or the time to leave.
    private var leaveNotice: TripNotice? {
        reminders.rules.leave == nil ? nil : leaveTrip.flatMap { TripReminders.offNotice($0)?.notice ?? TripReminders.leaveNotice($0, now: 0) }
    }
    /// The journey whose times it needs: a followed one has them from the tracking.
    private var awaited: String? { reminders.rules.leave == nil ? nil : leaveTrip.map(\.journey.id).flatMap { tracking.follows($0) ? nil : $0 } }
    private func syncLeave() { if let t = leaveTrip, !tracking.follows(t.journey.id) { reminders.syncLeave(t) } }
}

extension View {
    /// The live vehicles and live tracking stores (see `LiveStores`).
    func liveStores(_ live: LiveServices) -> some View { modifier(LiveStores(live: live)) }
}
