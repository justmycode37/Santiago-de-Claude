import CoreLocation
import Foundation

/// The journey the introduction plays: a walk across Hirschengraben to tram platform B, one stop on tram 9 to Bern, Bahnhof,
/// and a walk to the station's main entrance (src/onboarding.ts). A fixed script: no timetable request, the same at any time
/// of day. The points are in the metres of Bern's station model (x east, y north, around 7.4391 °E 46.9488 °N), as the web
/// app has them; `Frame` turns them into positions.
nonisolated enum DemoRoute {
    typealias XY = (x: Double, y: Double)

    /// The station model's origin and its metres a degree (src/geo.ts `stationFrame`).
    static let origin = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
    static let metresPerDegreeLongitude = 111_320.0
    static let metresPerDegreeLatitude = 110_540.0

    static func coordinate(_ p: XY) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + p.y / metresPerDegreeLatitude,
                               longitude: origin.longitude + p.x / (metresPerDegreeLongitude * cos(origin.latitude * .pi / 180)))
    }

    // The two walks as the station router finds them in stations3d/bern.js, and the tram track past platform B.
    static let walk1Points: [XY] = [(-68.8, -200.8), (-78.4, -198.5), (-85.7, -204.2), (-93, -202.3), (-94.1, -202.8), (-98.6, -207.9), (-99.9, -210.4)]
    static let walk3Points: [XY] = [(120.3, -126.7), (118.7, -120.3), (117.6, -116.1), (116.8, -113.1), (116.6, -112.4), (116.4, -108.7), (103.6, -104.1),
                                    (100, -93.2), (94.9, -84.9), (94.9, -83.1), (94.3, -81.3), (93.3, -80.1), (86, -66), (79.4, -53.1), (75.8, -38.9)]
    static let trackPoints: [XY] = [(-124.94, -292.28), (-101.92, -209.02), (-98.92, -201.22), (-96.81, -197.73), (-93.51, -193.85), (-88.1, -189.5),
                                    (-81.77, -185.81), (-68.47, -179.57), (-60.85, -176.88), (-51.79, -174.12), (-32.43, -169.1), (6.48, -159.55),
                                    (45.36, -150.04), (61.27, -145.76), (75.1, -141.14), (141.57, -117.85), (181.2, -104.6)]

    static let walk1 = Line(walk1Points)
    static let walk3 = Line(walk3Points)
    static let track = Line(trackPoints)
    /// Where the tram's front stops at Hirschengraben B (just past the end of the walk) and at Bern, Bahnhof B (just before the
    /// walk crosses the track).
    static let sHirschengraben = track.nearest(to: (-102.4, -207.2))
    static let sBahnhof = track.nearest(to: (113, -127.9))
    /// You at the tram's first door.
    static let rideStart = sHirschengraben - 9
    static let rideEnd = sBahnhof - 9

    /// A line measured along its length (metres).
    struct Line {
        let points: [XY]
        let cumulative: [Double]
        var total: Double { cumulative.last ?? 0 }

        init(_ points: [XY]) {
            self.points = points
            var c = [0.0]
            for i in 1..<points.count { c.append(c[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
            cumulative = c
        }

        /// The point at `s` metres (clamped to the line).
        func at(_ s: Double) -> XY {
            let s = min(max(s, 0), total)
            var i = 1
            while i < points.count - 1, cumulative[i] < s { i += 1 }
            let (a, b) = (points[i - 1], points[i])
            let len = cumulative[i] - cumulative[i - 1]
            let u = len > 0 ? (s - cumulative[i - 1]) / len : 0
            return (a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u)
        }

        /// The compass bearing (degrees clockwise from north) at `s`, looking 4 m either side.
        func bearing(_ s: Double) -> Double {
            let (a, b) = (at(s - 4), at(s + 4))
            return atan2(b.x - a.x, b.y - a.y) * 180 / .pi
        }

        /// The bearing as the camera turns it: the mean of the bearings over the stretch around `s`, so it does not jump at a corner.
        func smoothBearing(_ s: Double, window: Double = 18) -> Double {
            let samples = (-1...3).map { bearing(s + Double($0) * window / 3) * .pi / 180 }
            return atan2(samples.map(sin).reduce(0, +), samples.map(cos).reduce(0, +)) * 180 / .pi
        }

        /// The length at which the line is nearest to a point.
        func nearest(to p: XY) -> Double {
            var best = (d: Double.infinity, s: 0.0)
            for i in 1..<points.count {
                let (a, b) = (points[i - 1], points[i])
                let (dx, dy) = (b.x - a.x, b.y - a.y)
                let len2 = dx * dx + dy * dy
                let u = len2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
                let q = (x: a.x + dx * u, y: a.y + dy * u)
                let d = hypot(p.x - q.x, p.y - q.y)
                if d < best.d { best = (d, cumulative[i - 1] + sqrt(len2) * u) }
            }
            return best.s
        }

        func coordinates(from s0: Double = 0, to s1: Double? = nil, step: Double = 2) -> [CLLocationCoordinate2D] {
            let end = s1 ?? total
            var out: [CLLocationCoordinate2D] = []
            var s = s0
            while s < end { out.append(DemoRoute.coordinate(at(s))); s += step }
            out.append(DemoRoute.coordinate(at(end)))
            return out
        }
    }
}

/// What the card at the top of the demo says.
nonisolated enum DemoCard: Equatable, Sendable {
    case walkToTram, waiting, onTram, getOff, walkToStation, arrived
}

/// Where everything is `t` seconds into the demo: a pure function of time, so the map just draws it. Times are in demo seconds
/// at the normal pace; holding a finger on the picture runs the clock twice as fast.
nonisolated struct DemoFrame: Equatable, Sendable {
    var act: Int                       // 1…3
    var card: DemoCard
    var you: CLLocationCoordinate2D
    var center: CLLocationCoordinate2D // where the camera looks
    var heading: Double
    var distance: Double               // camera distance, metres
    var asTram: Bool
    var planVisible: Bool
    var arrived: Bool

    static func == (a: DemoFrame, b: DemoFrame) -> Bool {
        a.act == b.act && a.card == b.card && a.asTram == b.asTram && a.planVisible == b.planVisible && a.arrived == b.arrived
            && a.you.latitude == b.you.latitude && a.you.longitude == b.you.longitude && a.heading == b.heading
    }
}

nonisolated enum DemoTimeline {
    static let plan = 3.8                  // the trip at a glance, long enough to be read, and until the map is there
    static let walk1 = 5.8
    static let wait = 3.4                  // to the tram's door, and the wait
    static let board = 1.5                 // the app notices that you got on
    static let ride = 7.2
    static let getOff = 1.8
    static let walk3 = 8.2

    static var t1: Double { plan }
    static var t2: Double { t1 + walk1 }
    static var t3: Double { t2 + wait }
    static var t4: Double { t3 + board }
    static var t5: Double { t4 + ride }
    static var t6: Double { t5 + getOff }
    static var end: Double { t6 + walk3 }

    /// How much of each act is played, 0…1 (the bar's three parts).
    static func progress(at t: Double) -> [Double] {
        [(t1, t2), (t2, t6), (t6, end)].map { min(max((t - $0.0) / ($0.1 - $0.0), 0), 1) }
    }

    /// A still picture per act, for "reduce motion": the end of each act.
    static let stills: [Double] = [t2 - 0.01, t5 + getOff - 0.01, end]

    private static func ease(_ u: Double) -> Double { let u = min(max(u, 0), 1); return u * u * u * (u * (u * 6 - 15) + 10) }
    private static func gentle(_ u: Double) -> Double { let u = min(max(u, 0), 1); return u * u * (3 - 2 * u) }
    private static func mix(_ a: Double, _ b: Double, _ u: Double) -> Double { a + (b - a) * u }

    static let walkDistance = 430.0
    static let rideDistance = 700.0

    static func frame(at t: Double) -> DemoFrame {
        let w1 = DemoRoute.walk1, w3 = DemoRoute.walk3, tr = DemoRoute.track
        func look(_ line: DemoRoute.Line, _ s: Double, ahead: Double) -> CLLocationCoordinate2D { DemoRoute.coordinate(line.at(s + ahead)) }

        if t < t2 {
            // act 1: the walk across Hirschengraben to the tram stop
            let s = w1.total * gentle((t - t1) / walk1)
            return DemoFrame(act: 1, card: .walkToTram, you: DemoRoute.coordinate(w1.at(s)), center: look(w1, s, ahead: 8),
                             heading: w1.smoothBearing(s), distance: walkDistance, asTram: false, planVisible: t < t1, arrived: false)
        }
        if t < t3 {
            // from the end of the walk to the tram's door, while the map draws back a little; then the wait
            let u = ease((t - t2) / 0.9)
            let from = w1.at(w1.total), to = tr.at(DemoRoute.rideStart)
            let you = (x: mix(from.x, to.x, u), y: mix(from.y, to.y, u))
            return DemoFrame(act: 2, card: .waiting, you: DemoRoute.coordinate(you), center: DemoRoute.coordinate(you),
                             heading: mix(w1.smoothBearing(w1.total), tr.smoothBearing(DemoRoute.rideStart + 22), u), distance: mix(walkDistance, rideDistance, u),
                             asTram: false, planVisible: false, arrived: false)
        }
        if t < t4 {
            let you = tr.at(DemoRoute.rideStart)
            return DemoFrame(act: 2, card: .onTram, you: DemoRoute.coordinate(you), center: DemoRoute.coordinate(you),
                             heading: tr.smoothBearing(DemoRoute.rideStart + 22), distance: rideDistance, asTram: true, planVisible: false, arrived: false)
        }
        if t < t5 {
            let u = ease((t - t4) / ride)
            let s = mix(DemoRoute.rideStart, DemoRoute.rideEnd, u)
            return DemoFrame(act: 2, card: .onTram, you: DemoRoute.coordinate(tr.at(s)), center: look(tr, s, ahead: 16),
                             heading: tr.smoothBearing(s), distance: rideDistance - 90 * sin(.pi * u), asTram: true, planVisible: false, arrived: false)
        }
        if t < t6 {
            let you = tr.at(DemoRoute.rideEnd)
            return DemoFrame(act: 2, card: .getOff, you: DemoRoute.coordinate(you), center: DemoRoute.coordinate(you),
                             heading: tr.smoothBearing(DemoRoute.rideEnd), distance: rideDistance, asTram: true, planVisible: false, arrived: false)
        }
        // act 3: the walk from the tram stop to the main entrance
        let u = min((t - t6) / walk3, 1)
        let s = w3.total * gentle(u)
        let from = tr.at(DemoRoute.rideEnd)
        // the first moments step off the tram onto the walk
        let hop = ease((t - t6) / 1.2)
        let base = w3.at(s)
        let you = u < 1 ? (x: mix(from.x, base.x, hop), y: mix(from.y, base.y, hop)) : base
        return DemoFrame(act: 3, card: u >= 1 ? .arrived : .walkToStation, you: DemoRoute.coordinate(you),
                         center: look(w3, s, ahead: 8), heading: mix(tr.smoothBearing(DemoRoute.rideEnd), w3.smoothBearing(s), hop),
                         distance: mix(rideDistance, walkDistance, hop), asTram: false, planVisible: false, arrived: u >= 1)
    }
}
