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

    /// What decides whether the vehicles are asked for again: where the map is, whether it is seen and has been drawn, and whether Settings has them on.
    private struct Wanted: Equatable {
        var region: RegionKey?
        var publicMap: Bool
        var on: Bool
        var isAsleep: Bool
        var isAway: Bool
        var hasDrawn: Bool
    }

    private var wanted: Wanted {
        Wanted(
            region: app.map.region.map { RegionKey($0) },
            publicMap: app.publicPlaceMap,
            on: app.settings.settings.liveVehicles,
            isAsleep: app.map.isAsleep,
            isAway: app.map.isAway,
            hasDrawn: app.map.hasDrawn
        )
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
            .onChange(of: leaveTrip.map(TripReminders.LeaveNews.init)) { _, _ in syncLeave() }
            .task(id: awaitedKey) { if let l = awaited, isMoving { await app.journeys.startAwaiting(l) } }
            // (they come wherever in the app the traveller is and whatever they have open, with the app in front)
            .task(id: scenePhase == .active ? awaitedKey : nil) {
                if let l = awaited { await app.journeys.keepAwaited(l) { isMoving } }
            }
            .onChange(of: reminders.rules.leave == nil) { _, isGone in if isGone { app.journeys.forgetAwaited() } }
            .onChange(of: tracking.isTracking) { _, on in if on { live.onboard.end() } else { live.hasEnded() } }
            .onChange(of: app.paths) { old, new in live.onboard.opened(new, since: old) }
            .onChange(of: ReminderCenter.words) { _, _ in
                tracking.relabel()
                syncLeave()
            }
            // (the phone's clock is off, or right again: the widgets go by it too)
            .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in
                if OutsideStore.shared.tell(clockError: AppClock.shared.phoneError) {
                    for kind in [OutsideKind.departures, OutsideKind.places, OutsideKind.nextTrip] {
                        WidgetCenter.shared.reloadTimelines(ofKind: kind)
                    }
                }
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
                    (LiveScenes.tracking, LiveScenes.vehicles, LiveScenes.onboard, LiveScenes.reminders) = (
                        tracking,
                        vehicles,
                        live.onboard,
                        reminders
                    )
                #endif
                live.appeared()
            }
    }

    /// The reminder whose journey is asked for: a followed one has its times from the tracking.
    private var awaited: TripReminders
        .Leave? { reminders.rules.leave.flatMap { l in tracking.trip.map(l.isOf) == true ? nil : l } }
    private var awaitedKey: [String]? {
        awaited.map { [$0.trip, $0.kept?.rides ?? "", $0.allowsPublicRefresh ? "public" : "private"] }
    }
    private var isMoving: Bool { reminders.rules.isLeaveMoving(now: AppClock.now.timeIntervalSince1970) }
    private var leaveTrip: JourneyTimeline? { awaited.flatMap { l in
        app.journeys.awaited.flatMap { $0.trip == l.trip && $0.isKnown ? $0.timeline : nil }
    } }
    private func syncLeave() {
        if let t = leaveTrip { reminders.syncLeave(t) }
    }
}

extension View {
    /// The live vehicles and live tracking stores (see `LiveStores`).
    func liveStores(_ live: LiveServices) -> some View {
        modifier(LiveStores(live: live))
    }
}
