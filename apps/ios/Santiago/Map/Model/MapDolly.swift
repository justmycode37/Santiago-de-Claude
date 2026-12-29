import CoreLocation
import Foundation

/// What the camera looks at, and how: the middle of the free part.
nonisolated struct MapShot: Sendable {
    var center: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double
    /// A camera there is. (MapLibre ends the app over a place that is no number.)
    var isValid: Bool { CLLocationCoordinate2DIsValid(center) && zoom.isFinite && heading.isFinite && pitch.isFinite }
}

/// What a camera shows in this frame that glides by itself (`MapModel.goAlong(at:by:chosen:with:)`), and what stands in its middle.
nonisolated struct MapSteer: Sendable {
    var shot: MapShot
    /// What they ride in, where they do: it stands on rails and bridges.
    var mode: Kante_V1_Mode?
    /// It is a vehicle of the map, drawn there in this very frame: who draws it says how high that is (`MapHost.stood`).
    var isVehicle = false
    /// Nothing of it changes from here on, until somebody says so (`MapHost.looksAgain`): no frame has to be asked for it.
    var isStill = false
}

/// How far the camera goes back out of the way of a mountain (`WorldAnchor.back`, looked at ten times a second): at once as far as it has to, and nearer again only once
/// there has been room for some seconds. With each crest between it would go in and out else.
nonisolated struct MapYield: Sendable {
    private(set) var out = 0.0
    private var room: (since: Double, most: Double)?
    static let waits = 2.5, slack = 0.12

    mutating func needs(_ steps: Double, at now: Double, atOnce: Bool = false) -> Double {
        if atOnce || steps > out { (out, room) = (steps, nil); return out }
        // (all the way back near as soon as nothing stands there any more; else not for a little)
        guard out - steps > (steps == 0 ? 0 : Self.slack) else { room = nil; return out }
        let r = (since: room?.since ?? now, most: max(room?.most ?? 0, steps))
        room = r
        if now - r.since >= Self.waits { (out, room) = (r.most, nil) }
        return out
    }
}

/// What is left between where something is and where it is meant to be, going away as on a spring that does not swing: whatever becomes of the
/// goal, it goes on from the place and at the pace it has.
nonisolated struct Easing<V: SIMD & Sendable>: Sendable where V.Scalar == Double {
    var left = V.zero
    /// …a second.
    var pace = V.zero
    private(set) var stiff: Double

    /// - Parameter takes: seconds until nothing is seen of it any more, about
    init(takes: Double) {
        stiff = Self.stiff(takes)
    }
    mutating func set(takes: Double) {
        stiff = Self.stiff(takes)
    }
    private static func stiff(_ takes: Double) -> Double {
        2 * .pi / max(takes, 0.05)
    }

    mutating func step(_ dt: Double) {
        let a = pace + left * stiff, e = exp(-stiff * dt)
        left = (left + a * dt) * e
        pace = (pace - a * (stiff * dt)) * e
    }

    /// How far it still goes from the pace alone, coming to a stand without turning back.
    var run: V { pace / stiff }
}

/// The map's camera on its way, frame by frame: to a place, evenly from one place to the next, or along with something that moves by itself. It
/// never jumps and never changes its pace at once, whatever comes in between: another goal, the sheet going up or down, a vehicle that turns out
/// to be somewhere else than thought. (MapLibre's own moves begin and end one by one, and know nothing of the sheet.)
nonisolated struct MapDolly: Sendable {
    /// Mercator's x and y (0…1), zoom, heading, pitch.
    private typealias Point = SIMD8<Double>
    private enum Rail {
        case still(Point)
        case line(from: Point, to: Point, start: Double, end: Double)
        /// Zoom and so on from `view`; `at`: where that which moves was last (before it has been seen: where the camera was), and its pace, known once
        /// it has been seen twice.
        case along(view: Point, at: SIMD2<Double>, isSeen: Bool, pace: SIMD2<Double>?)
    }

    /// Reduce Motion: what it goes along with stays where it belongs, nothing glides there. But for the way out of a mountain and back (`set(lift:)`): a leap of the whole picture would be harsher
    /// than that slow step back, which no finger asked for.
    var isCalm = false
    private var rail: Rail
    private var easing: Easing<Point>
    /// top, left, bottom, right
    private var room: SIMD4<Double>, roomEasing: Easing<SIMD4<Double>>
    /// How much further away it is to be than its zoom says, in steps of zoom: out of the way of a mountain (`WorldAnchor.back`).
    private var out = 0.0, outEasing = Easing<SIMD2<Double>>(takes: 0.5)
    private var t: Double

    /// A camera that rests. - Parameter lift: how much of its zoom is `lift`
    init(_ shot: MapShot, insets: SIMD4<Double>, lift: Double = 0, at t: Double) {
        var p = Self.point(shot)
        p[2] += lift
        out = lift
        rail = .still(p)
        easing = Easing(takes: 0.5)
        (room, roomEasing) = (insets, Easing(takes: 0.5))
        self.t = t
    }

    private static func point(_ s: MapShot) -> Point {
        Point(
            (s.center.longitude + 180) / 360,
            MapFit.mercatorY(s.center.latitude),
            s.zoom,
            s.heading,
            s.pitch,
            0,
            0,
            0
        )
    }

    // MARK: What it shows

    private var goal: (at: Point, pace: Point) {
        switch rail {
        case .still(let p): return (p, .zero)
        case .line(let a, let b, let start, let end):
            guard t < end else { return (b, .zero) }
            let pace = (b - a) / max(end - start, 1e-6)
            return (a + pace * max(0, t - start), pace)
        case .along(let view, let at, _, let pace):
            return (
                Point(at.x, at.y, view[2], view[3], view[4], 0, 0, 0),
                Point(pace?.x ?? 0, pace?.y ?? 0, 0, 0, 0, 0, 0, 0)
            )
        }
    }

    var shot: MapShot {
        let p = goal.at + easing.left, heading = p[3].truncatingRemainder(dividingBy: 360)
        return MapShot(
            center: .init(latitude: MapFit.latitude(mercatorY: p[1]), longitude: p[0] * 360 - 180),
            zoom: p[2] - lift,
            heading: heading < 0 ? heading + 360 : heading,
            pitch: max(0, p[4])
        )
    }
    var insets: SIMD4<Double> { room + roomEasing.left }
    /// How much further away it is now than its own zoom has it.
    var lift: Double { out + outEasing.left.x }
    /// Metres a second to the east and to the north, of what it goes along with or on its even way; else zero.
    var pace: SIMD2<Double> {
        let g = goal, metre = MapZoom.equatorM * cos(MapFit.latitude(mercatorY: g.at[1]) * .pi / 180)
        return SIMD2(g.pace[0], -g.pace[1]) * metre
    }

    var goesAlong: Bool { if case .along = rail { true } else { false } }

    /// It has come to where it was sent: less than a fifth of a point is missing.
    var isThere: Bool { isBeside && abs(outEasing.left.x) < 0.0004 }
    /// The same, but it may still go out of the way of a mountain, or come back from there.
    var isBeside: Bool {
        if case .line(_, _, _, let end) = rail, t < end { return false }
        let p = easing.left, points = MapZoom.tile * pow(2, goal.at[2])
        return hypot(p[0], p[1]) * points < 0.2 && abs(p[2]) < 0.0004 && abs(p[3]) < 0.02 && abs(p[4]) < 0.02 &&
            roomEasing.left.max() < 0.2 && roomEasing.left.min() > -0.2
    }

    /// The last fifth of a point.
    mutating func arrive() {
        (
            easing.left,
            easing.pace,
            roomEasing.left,
            roomEasing.pace,
            outEasing.left,
            outEasing.pace
        ) = (.zero, .zero, .zero, .zero, .zero, .zero)
    }

    // MARK: Where it goes

    /// Another rail: from the place and at the pace it has now.
    private mutating func change(to new: Rail, takes: Double) {
        let was = goal, at = was.at + easing.left
        var pace = was.pace + easing.pace
        // (sent on evenly just as it arrives: it does not stop in between)
        if case .line(let a, let b, let start, let end) = rail, t >= end, t < end + 0.15 { pace += (b - a) / max(
            end - start,
            1e-6
        ) }
        rail = new
        let now = goal
        easing = Easing(takes: takes)
        if isCalm { return }
        easing.left = at - now.at
        easing.left[3] = Self.turn(easing.left[3])
        easing.pace = pace - now.pace
    }

    /// The short way round.
    private static func turn(_ degrees: Double) -> Double {
        let d = degrees
            .truncatingRemainder(dividingBy: 360); return d > 180 ? d - 360 : d < -180 ? d + 360 : d
    }

    /// - Parameter evenly: at one pace, there after exactly this long (what follows something is sent on again and again)
    mutating func go(to shot: MapShot, takes: Double, evenly: Bool) {
        var to = Self.point(shot)
        guard evenly else { change(to: .still(to), takes: takes); return }
        let from = goal.at + easing.left
        to[3] = from[3] + Self.turn(to[3] - from[3])
        change(to: .line(from: from, to: to, start: t, end: t + takes), takes: Self.evens)
    }
    /// How soon an even move has its pace.
    private static let evens = 0.4

    /// From now on along with something: `move(to:place:)` says where it is.
    mutating func goAlong(zoom: Double, heading: Double, pitch: Double, takes: Double) {
        let view = Point(0, 0, zoom, heading, pitch, 0, 0, 0), now = goal.at + easing.left
        if case .along(_, let at, let isSeen, let pace) = rail { change(
            to: .along(view: view, at: at, isSeen: isSeen, pace: pace),
            takes: takes
        ) } else {
            change(to: .along(view: view, at: SIMD2(now[0], now[1]), isSeen: false, pace: nil), takes: takes)
        }
    }

    /// How it lies in the frame to come, from a camera that glides by itself (`FollowGlide`): it is laid so, without another glide over that one.
    mutating func lie(zoom: Double, heading: Double, pitch: Double) {
        guard case .along(var view, let at, let isSeen, let pace) = rail else { return }
        view[2] = zoom
        view[3] += Self.turn(heading - view[3])
        view[4] = pitch
        rail = .along(view: view, at: at, isSeen: isSeen, pace: pace)
    }

    /// Softly to a stand, the way it goes: along with nothing any more.
    mutating func halt() {
        // (as far away as it is: that is its zoom now)
        let was = goal, further = Point(0, 0, lift, 0, 0, 0, 0, 0), at = was.at + easing.left - further,
            pace = was.pace + easing.pace
        var to = was.at - further
        (out, outEasing.left, outEasing.pace) = (0, .zero, .zero)
        easing = Easing(takes: 0.9)
        easing.pace = pace
        let run = easing.run
        for k in 0 ..< 2 { to[k] = isCalm ? at[k] : at[k] + run[k] }
        rail = .still(to)
        if isCalm { easing.pace = .zero } else { easing.left = at - to }
    }

    /// What the sheet leaves free is to be this.
    mutating func set(insets: SIMD4<Double>, takes: Double = 0.5) {
        roomEasing.set(takes: takes)
        if !isCalm { roomEasing.left += room - insets }
        room = insets
    }

    /// So much further away, to be out of a mountain: softly with Reduce Motion too. - Parameter takes: 0: at once
    mutating func set(lift: Double, takes: Double) {
        outEasing.set(takes: takes)
        if takes > 0 { outEasing.left.x += out - lift } else { (outEasing.left, outEasing.pace) = (.zero, .zero) }
        out = lift
    }

    // MARK: On

    /// To the next frame. `place`: where that is which it goes along with, nil while nobody knows.
    mutating func move(to now: Double, place: CLLocationCoordinate2D? = nil) {
        let dt = max(0, now - t)
        t = now
        // (after a pause everything is where it belongs)
        guard dt < 1 else {
            arrive()
            if case .along(let view, let at, let isSeen, _) = rail { rail = .along(
                view: view,
                at: place.map(Self.at) ?? at,
                isSeen: isSeen || place != nil,
                pace: nil
            ) }
            return
        }
        // (a frame that took long is not made up for: what glides goes on from where it was last seen)
        let glides = min(dt, Self.longest)
        easing.step(glides)
        roomEasing.step(glides)
        outEasing.step(glides)
        guard case .along(let view, let was, let isSeen, let pace) = rail, let place else { return }
        let p = Self.at(place)
        guard isSeen else {
            rail = .along(view: view, at: p, isSeen: true, pace: nil)
            if !isCalm { easing.left[0] += was.x - p.x; easing.left[1] += was.y - p.y }
            return
        }
        guard dt > 1e-4 else { return }
        let metre = 1 / (MapZoom.equatorM * cos(place.latitude * .pi / 180)), expected = was + (pace ?? .zero) * dt,
            miss = p - expected, seen = (p - was) / dt
        let fast = pace.map { hypot($0.x, $0.y) * dt } ?? Self.fastest * metre * dt
        guard hypot(miss.x, miss.y) > Self.slack * metre + fast else {
            // (it is seen for the second time: the camera had no part of its pace yet)
            if pace == nil, !isCalm { easing.pace[0] -= seen.x; easing.pace[1] -= seen.y }
            rail = .along(view: view, at: p, isSeen: true, pace: seen)
            return
        }
        // It is somewhere else than it was thought to be: the camera goes on as it went, and over to it.
        if !isCalm { easing.left[0] -= miss.x; easing.left[1] -= miss.y }
        rail = .along(view: view, at: p, isSeen: true, pace: pace)
    }

    private static func at(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2(
            (c.longitude + 180) / 360,
            MapFit.mercatorY(c.latitude)
        )
    }
    /// Metres it may be off from one frame to the next without being taken for a correction; metres a second nothing on the ground goes faster than.
    private static let slack = 0.7, fastest = 100.0
    /// Seconds a glide goes on by in one frame, at most.
    private static let longest = 1 / 30.0
}
