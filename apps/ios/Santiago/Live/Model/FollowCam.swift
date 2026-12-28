import CoreLocation
import Foundation

// Which way you face, and the map following you (apps/web/src/app/heading.ts, apps/web/src/app/follow-cam.ts, docs/journeys.md "Which way you face, and
// the map following you"). After Start, the camera keeps your blue dot in the free part of the map, looking ahead, tilted, and turned so
// that up on the screen is the way you face: on foot the compass (drawn towards the direction you walk), on a ride the way the track or
// road goes where you are, else the direction GPS says you go. It moves only when that changes enough to see.

/// The direction you go from the GPS fixes (apps/web/src/app/heading.ts `noteFix`): measured over up to 30 s between fixes as accurate as 30 m,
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

    mutating func reset() {
        self = CourseTracker()
    }

    /// Every GPS fix: where you are, and which way you go.
    mutating func note(_ fix: LiveFix) {
        if let c = course, fix.time < c.at { return }
        let good = fix.accuracy <= Self.need.maxAcc ? fix : nil
        if let v = fix.speed, v.isFinite, v < 0.5 { course = nil; anchor = good; return } // standing
        let k = Course.of(anchor.map { [$0, fix] } ?? [fix], need: Self.need)
        if let k { course = k; anchor = good }
        else if let good,
                anchor == nil || good.time - anchor!.time > Self.need.withinMs || good.time <= anchor!
                    .time { anchor = good }
    }

    /// The direction you go, if a fix said it lately.
    func fresh(now: Double) -> LiveCourse? {
        course.flatMap { now - $0.at < Self.freshMs ? $0 : nil }
    }

    /// Which way you are going (deg), as the GPS fixes say it, for a walk asked again from the fix taken at `fixAt`: only a direction
    /// measured from fixes, at most 10 s before it and sure to 45° (none while you stand still: it is forgotten).
    func walkCourse(fixAt: Double) -> Double? {
        guard let k = course, fixAt - k.at <= 10_000, k.at <= fixAt + 1000, k.spread <= 45 else { return nil }
        return k.degrees
    }
}

nonisolated enum FollowCam {
    /// Where the traveller is, and what they are on.
    struct Here {
        var position: CLLocationCoordinate2D
        var onRide = false
        /// Which way the trip goes there.
        var bearing: Double?
        /// The ride under way: from boarding to getting off (m), and its stops.
        var span: (metres: Double, stops: Int)?
        /// On foot: how far it is to the next bend of the way (m).
        var bend: Double?
        /// Nothing newer has come for a while: good enough to stay at, not to go to.
        var isOld = false
    }

    /// Where the phone faces (deg, true north) and half the angle it may be off.
    struct Heading: Equatable, Sendable { var deg: Double; var spread: Double }

    static let walkZoom = 17.6, rideZoom = 14.0
    static let pitch = 45.0 // tilted: the way ahead fills the screen
    /// Inside a station whose levels are shown: at least that close, and a little steeper, so that one sees over its walls.
    static let levelZoom = 18.2, levelPitch = 40.0
    /// How far down the free part of the map they are shown: most of it is what lies ahead.
    static let dotAt = 0.7
    /// How often it looks again whether to move, and how long a move takes; the first one is quicker.
    static let everyS = 0.25, easeS = 0.9, firstS = 0.7

    /// Whether the compass is sure enough to turn the map on foot, where the way itself says a direction too. (Not to and fro where it is
    /// just about sure enough.)
    static func trusts(spread: Double, before: Bool) -> Bool {
        spread <= (before ? 50 : 40)
    }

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
    static func shouldTurn(current: Double, target: Double,
                           deadband: Double) -> Bool
    {
        LiveGeo.turn(target, current) >= deadband
    }

    /// Which way the trip's line goes at km along it (deg; looking 25 m on, so a bend of the path or track does not swing it), nil
    /// where the line is too short to say.
    static func lineBearing(_ line: LiveLine, atKm km: Double) -> Double? {
        guard let a = line.point(atKm: km), let b = line.point(atKm: km + 0.025),
              LiveGeo.distKm(a, b) > 0.008 else { return nil }
        return LiveGeo.bearing(a, b)
    }

    /// How far along the line from km it is to its first bend (m), nil: it goes straight on for as far as one could see.
    static func bend(_ line: LiveLine, fromKm km: Double, within: Double = 400) -> Double? {
        guard let there = lineBearing(line, atKm: km) else { return nil }
        return stride(from: 10, through: within, by: 10)
            .first { m in lineBearing(line, atKm: km + m / 1000).map { LiveGeo.turn(
                $0,
                there
            ) >= 35 } == true }
            .map { $0 + 25 } // (`lineBearing` looks so far on)
    }

    /// How close on foot, for the next bend to be seen from where they are: a little further away than usual, not so far that the way is no longer
    /// one to walk by.
    /// - Parameter seen: how much of the way ahead `walkZoom` shows (m)
    static func walkZoom(bend: Double?, seen: Double) -> Double {
        guard let bend, seen > 0, bend > seen else { return walkZoom }
        let out = log2(bend / seen)
        return out <= 1 ? walkZoom - out : walkZoom
    }

    /// How much ground there is from a point `below` points under the middle of a map `height` points high to one `above` points over it (m).
    static func ahead(below: Double, above: Double, height: Double, zoom: Double, latitude: Double,
                      pitch: Double) -> Double
    {
        let away = height / MapZoom.viewPerDistance, tilt = pitch * LiveGeo.rad, m = MapZoom.metresPerPoint(
            zoom: zoom,
            latitude: latitude
        )
        func ground(_ y: Double) -> Double {
            m * y * away / max(1, away * cos(tilt) - y * sin(tilt))
        } // (up is ahead)
        return ground(above) - ground(-below)
    }

    /// How close: nearer on foot; on a short ride of up to four stops, as close as shows the whole of it. `spanM`: from boarding to getting off.
    static func zoom(onRide: Bool, spanM: Double? = nil, stops: Int = 0, width: Double) -> Double {
        guard onRide else { return walkZoom }
        guard let span = spanM, stops <= 4, span >= 50, span <= 1600 else { return rideZoom }
        return rideZoom + min(1, max(-0.55, log2(min(800, width * 2) / span)))
    }

    /// Where the camera is and looks.
    struct Aim: Sendable, Equatable {
        var center: CLLocationCoordinate2D, zoom: Double, bearing: Double, pitch: Double
        static func == (a: Aim,
                        b: Aim) -> Bool
        {
            a.center.isSame(as: b.center) && a.zoom == b.zoom && a.bearing == b.bearing && a
                .pitch == b.pitch
        }
    }

    /// Whether it has anything to do: 4 points off, or turned, nearer or tilted otherwise. A fix that only jitters moves nothing.
    static func shouldMove(from a: Aim?, to b: Aim) -> Bool {
        guard let a else { return true }
        return a.bearing != b.bearing || abs(a.zoom - b.zoom) > 0.05 || abs(a.pitch - b.pitch) > 0.5
            || LiveGeo.distM(a.center, b.center) > 4 * MapZoom.metresPerPoint(zoom: b.zoom, latitude: b.center.latitude)
    }

    /// What the camera looks at, for `p` to be `below` points under the middle of a map `height` points high.
    static func center(
        for p: CLLocationCoordinate2D,
        below: Double,
        height: Double,
        zoom: Double,
        bearing: Double,
        pitch: Double
    ) -> CLLocationCoordinate2D {
        // (tilted, a point of the screen stands for more ground the further up it is)
        let away = height / MapZoom.viewPerDistance, tilt = pitch * LiveGeo.rad, m = MapZoom.metresPerPoint(
            zoom: zoom,
            latitude: p.latitude
        )
        let ahead = m * below * away / max(1, away * cos(tilt) + below * sin(tilt))
        return LiveGeo.offset(p, east: ahead * sin(bearing * LiveGeo.rad), north: ahead * cos(bearing * LiveGeo.rad))
    }
}
