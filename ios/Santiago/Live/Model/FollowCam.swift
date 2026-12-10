import CoreLocation
import Foundation

// Which way you face, and the map following you (src/app/heading.ts, src/app/follow-cam.ts, docs/journeys.md "Which way you face, and
// the map following you"). After Start, the camera keeps your blue dot in the free part of the map, looking ahead, tilted, and turned so
// that up on the screen is the way you face: on foot the compass (drawn towards the direction you walk), on a ride the way the track or
// road goes where you are, else the direction GPS says you go. It moves only when that changes enough to see.

/// The direction you go from the GPS fixes (src/app/heading.ts `noteFix`): measured over up to 30 s between fixes as accurate as 30 m,
/// at least 8 m apart; the phone's course from 1 m/s. It stays until a newer one, or until a fix says you stand (under 0.5 m/s).
nonisolated struct CourseTracker: Sendable {
    static let need = CourseNeed(withinMs: 30_000, maxAcc: 30, minM: 8, courseMinV: 1)
    /// The GPS direction counts from a fix taken this recently.
    static let freshMs = 20_000.0

    private(set) var course: LiveCourse?
    /// The fix the next direction is measured from: the one the last direction was found at, or where a fix said you stand (as
    /// accurate as `need.maxAcc`: a rough fix is no place to measure from), or a newer one once it is `withinMs` old.
    private var anchor: LiveFix?

    init() {}

    mutating func reset() { self = CourseTracker() }

    /// Every GPS fix: where you are, and which way you go.
    mutating func note(_ fix: LiveFix) {
        if let c = course, fix.time < c.at { return }
        let good = fix.accuracy <= Self.need.maxAcc ? fix : nil
        if let v = fix.speed, v.isFinite, v < 0.5 { course = nil; anchor = good; return } // standing
        let k = Course.of(anchor.map { [$0, fix] } ?? [fix], need: Self.need)
        if let k { course = k; anchor = good }
        else if let good, anchor == nil || good.time - anchor!.time > Self.need.withinMs || good.time <= anchor!.time { anchor = good }
    }

    /// The direction you go, if a fix said it lately.
    func fresh(now: Double) -> LiveCourse? { course.flatMap { now - $0.at < Self.freshMs ? $0 : nil } }

    /// Which way you are going (deg), as the GPS fixes say it, for a walk asked again from the fix taken at `fixAt`: only a direction
    /// measured from fixes, at most 10 s before it and sure to 45° (none while you stand still: it is forgotten).
    func walkCourse(fixAt: Double) -> Double? {
        guard let k = course, fixAt - k.at <= 10_000, k.at <= fixAt + 1000, k.spread <= 45 else { return nil }
        return k.degrees
    }
}

nonisolated enum FollowCam {
    /// Where the phone faces (deg, true north) and half the angle it may be off.
    struct Heading: Equatable, Sendable { var deg: Double; var spread: Double }

    static let zoomWalkDistance = 380.0 // metres from the ground the camera looks from, on foot
    static let zoomRideDistance = 2200.0 // …on a ride
    static let pitch = 45.0 // tilted: the way ahead fills the screen

    /// Which way to turn the map while following a trip. On a ride, the way the GPS fixes go (the phone's compass says where it points,
    /// not where the vehicle goes). On foot, the compass, drawn towards the direction you walk as much as each is sure; when the two
    /// disagree by more than 60°, you are looking elsewhere than you go, and the map turns with the phone, as a navigation app does.
    /// nil: neither says.
    static func heading(onRide: Bool, course k: LiveCourse?, compass c: Heading?) -> Heading? {
        let course = k.map { Heading(deg: $0.degrees, spread: $0.spread) }
        if onRide { return course }
        guard let c, let course else { return c ?? course }
        let d = LiveGeo.angDiff(course.deg, c.deg)
        if abs(d) > 60 { return c }
        let wc = 1 / (c.spread * c.spread), wk = 1 / (course.spread * course.spread)
        return Heading(deg: LiveGeo.norm(c.deg + d * wk / (wc + wk)), spread: min(c.spread, course.spread))
    }

    /// The bearing to turn to and how far the direction must have changed before the map turns: on a ride the way the line goes where
    /// you are (steadier than the fixes); on foot the compass, calmer the less sure it is; else the way the line goes.
    static func target(onRide: Bool, lineBearing: Double?, heading h: Heading?) -> (deg: Double, deadband: Double)? {
        if onRide, let b = lineBearing { return (b, 5) }
        if let h { return (h.deg, max(6, h.spread / 3)) }
        if let b = lineBearing { return (b, 5) }
        return nil
    }

    /// The map turns only once the direction has clearly changed.
    static func shouldTurn(current: Double, target: Double, deadband: Double) -> Bool { LiveGeo.turn(target, current) >= deadband }

    /// Which way the trip's line goes at km along it (deg; looking 25 m on, so a bend of the path or track does not swing it), nil
    /// where the line is too short to say.
    static func lineBearing(_ line: LiveLine, atKm km: Double) -> Double? {
        guard let a = line.point(atKm: km), let b = line.point(atKm: km + 0.025), LiveGeo.distKm(a, b) > 0.008 else { return nil }
        return LiveGeo.bearing(a, b)
    }

    /// Whether the camera has anything to do: the point it looks at moved by more than a few pixels (about 0.4 % of the camera's
    /// distance, 4 px at the zoom), or the map is to turn, or the distance changed. A fix that only jitters moves nothing.
    static func shouldMove(from last: CLLocationCoordinate2D?, to centre: CLLocationCoordinate2D, distance: Double, lastDistance: Double?, turns: Bool) -> Bool {
        guard let last, let lastDistance else { return true }
        return turns || abs(distance - lastDistance) > 1 || LiveGeo.distM(last, centre) > distance * 0.004
    }

    /// The distance of the camera for the pace (on foot or on a ride) and how close you have pinched it.
    static func distance(onRide: Bool, bias: Double = 1) -> Double { min(8000, max(120, (onRide ? zoomRideDistance : zoomWalkDistance) * bias)) }
}
