// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// What `TripReplay` asks of the app that is another call from one version to the next. Whoever goes through a trip with an older version writes this file anew, and leaves the rest as it is.
enum ReplayApp {
    static let version = "20"

    static func take(
        _ tracker: inout OwnTracker, _ fix: LiveFix, stands: ((String, Double) -> Double)?,
        shown: (String) -> (seq: Int, share: Double)?, dot: CLLocationCoordinate2D?
    ) {
        tracker.take(fix, stands: stands, shown: shown, dot: dot)
    }
    /// The phone's steps are listened to from here on (`OwnVehicle.look`).
    static func wantsSteps(_ tracker: OwnTracker, at now: Double) -> Bool {
        tracker.isNearExit(at: now)
    }
    static func step(_ tracker: inout OwnTracker, _ n: Int, up: Double?, at now: Double) {
        tracker.step(n, up: up, at: now)
    }
    /// Where they are in their vehicle.
    static func place(_ tracker: OwnTracker, _ now: Double) -> CLLocationCoordinate2D? {
        tracker.place(at: now)
    }
    static func plan(_ p: OwnPlan, length: Double) -> OwnTracker.Plan {
        .init(
            id: p.id,
            hops: p.hops,
            length: length,
            isLive: p.isLive,
            follows: p.follows,
            isSure: p.isSure,
            from: p.from,
            to: p.to
        )
    }
    /// The steps out of a recording.
    static func steps(_ e: RideLog.Event) -> (n: Int, up: Double?)? {
        if case .steps(let n, let up) = e { (n, up) }
        else { nil }
    }
    /// The rules hear how things stand, with what came (`TrackingStore.update`).
    static func tell(_ m: inout Traveller, _ tracker: OwnTracker, _ fixes: [LiveFix], isSeen: Bool) {
        m.f.host = .init(isSeen: isSeen, alight: true, own: tracker.number)
        m.heed(m.f.tell(fixes: fixes, now: m.now))
    }
    /// The Live Activity says "Get off now" with the notice.
    static func card(_ g: Guidance, _ f: TripFollower, now: Double) -> Guidance {
        var g = g
        g.isGetOff = TripReminders.isGetOff(f, g, now: now)
        return g
    }
    static func offs(_ r: inout TripReminders, _ m: inout Traveller) -> [NoticeOrder] {
        r.getOff(m.takeAlarms(), m.f, now: m.now)
    }
    /// A notice to get off is seen with the app in front, too (`ReminderCenter.shown`).
    static func isBanner(_ r: TripReminders, _ id: String) -> Bool {
        r.stopIDs.contains(id) || r.offs.contains(id)
    }
    /// It is the second one, at the stop itself.
    static func isNow(_ id: String) -> Bool {
        id.hasPrefix(TripReminders.offPrefix)
    }
    static let hasSecondNotice = true

    static func along(_ m: inout Traveller, _ metres: Double, step i: Int, now: Double, _ p: StationProgress,
                      in model: Station3D.Model)
    {
        m.heed(m.f.stationAlong(
            metres, step: i, now: now, isThere: p.isThere, isElsewhere: p.isElsewhere, level: level(p, model)
        ))
    }
    static func way(_ m: inout Traveller, _ way: StationProgress.Way, step i: Int, now: Double,
                    _ p: StationProgress, in model: Station3D.Model) -> Bool
    {
        let reply = m.f.stationWay(
            way, step: i, now: now, isThere: p.isThere, isElsewhere: p.isElsewhere, level: level(p, model)
        )
        m.heed(reply)
        return reply != nil
    }
    private static func level(_ p: StationProgress, _ model: Station3D.Model) -> Double? {
        p.floor.map(model.levels.number)
    }
    /// So near its end the walk is left to GPS and the clock (`TrackingStore.lookInside`).
    static func isTold(_ m: Double, of p: StationProgress) -> Bool {
        p.length - m > TripReplay.nearEnd || p.isThere
    }
}
