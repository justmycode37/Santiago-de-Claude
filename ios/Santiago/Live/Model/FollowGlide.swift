import CoreLocation
import Foundation
import simd

// What a camera that follows somebody shows in each frame. Fixes come about once a second, and neither evenly nor exactly: between them it goes on as they went, and
// what a new one says otherwise goes over softly. Place, direction, zoom and tilt each glide by themselves; the last two only for a reason that lasts.

/// Where somebody is in each frame, from fixes: on at the pace they have, never with a jump of the place or of the pace.
nonisolated struct FixGlide: Sendable {
    /// Metres east and north are counted from here.
    private var zero: CLLocationCoordinate2D
    /// Where the fixes have them at `t`, and how they go (m/s).
    private var at = SIMD2<Double>.zero, pace = SIMD2<Double>.zero
    /// When the last fix came.
    private(set) var t: Double
    /// What is shown is still so far from that.
    private var easing = Easing<SIMD2<Double>>(takes: FixGlide.over)
    private var shownAt: Double
    /// Fixes so far: the first ones have more to say.
    private var n = 0

    /// Seconds what is shown takes over to what a fix says: longer where it is far off, as after a tunnel, or the map would be torn along.
    static let over = 2.2, longest = 6.0
    private static func over(_ metres: Double) -> Double { min(longest, over * max(1, (metres / 15).squareRoot())) }
    /// Without another fix it goes on for so long (s) at that pace, and comes to a stand within about as long again.
    static let holds = 2.0, fades = 1.0
    /// How much of what a fix says otherwise is believed, of the place and of the pace.
    private static let trust = [1, 0.7, 0.5], trustPace = [1, 0.6, 0.4, 0.2]
    /// Further off than this (m), or after so long (s), it is another place, not the next fix.
    private static let far = 250.0, long = 20.0

    init(_ p: CLLocationCoordinate2D, at t: Double) { (zero, self.t, shownAt) = (p, t, t) }

    /// How far on they are `dt` after the last fix, in seconds of their pace; and how much of the pace is left then.
    private static func on(_ dt: Double) -> (s: Double, v: Double) {
        guard dt > holds else { return (max(0, dt), 1) }
        let e = exp(-(dt - holds) / fades)
        return (holds + fades * (1 - e), e)
    }
    private func goal(_ now: Double) -> (at: SIMD2<Double>, pace: SIMD2<Double>) { let o = Self.on(now - t); return (at + pace * o.s, pace * o.v) }

    /// A fix, as it comes. - Parameter speed: as the phone says it (m/s): standing is known for sure
    mutating func note(_ p: CLLocationCoordinate2D, at now: Double, speed: Double? = nil) {
        guard now - t > 0.05 else { return }
        // (from here on it goes over: what was left until now is gone by then)
        _ = place(at: now)
        let q = LiveGeo.xy(p, from: zero), z = SIMD2(q.x, q.y), dt = now - t, was = goal(now)
        let miss = z - was.at
        if simd_length(miss) > Self.far || dt > Self.long {
            // (how they go is known with the next one; the camera flies there, or goes over by itself)
            self = FixGlide(p, at: now)
            return
        }
        let much = dt < 6 ? Self.trust[min(n, Self.trust.count - 1)] : 1
        if let speed, speed < 0.4 { pace = .zero } else if dt < 6 {
            pace = was.pace + miss * (Self.trustPace[min(n, Self.trustPace.count - 1)] / max(dt, 0.5))
            // (the phone measures how fast it goes far better than two places a second apart say it)
            if let speed, case let v = simd_length(pace), v > 1, speed > 1 { pace *= 1 + (speed / v - 1) * 0.5 }
        } else { pace = (z - at) / dt }
        (at, t, n) = (was.at + miss * much, now, n + 1)
        let new = goal(now)
        easing.left += was.at - new.at
        easing.pace += was.pace - new.pace
        easing.set(takes: Self.over(simd_length(easing.left)))
        // (exact enough only near the point it is counted from)
        if simd_length(at) > 3000 {
            let next = LiveGeo.offset(zero, east: at.x, north: at.y)
            (zero, at) = (next, .zero)
        }
    }

    /// Where they are shown now.
    mutating func place(at now: Double) -> CLLocationCoordinate2D {
        let dt = max(0, now - shownAt)
        shownAt = max(shownAt, now)
        // (after a pause it is where it belongs)
        if dt > 1 { leap() } else { easing.step(dt) }
        let p = goal(now).at + easing.left
        return LiveGeo.offset(zero, east: p.x, north: p.y)
    }

    /// Nobody saw it for a while: there at once.
    mutating func leap() { (easing.left, easing.pace) = (.zero, .zero) }

    /// Nothing of it moves any more.
    func isStill(at now: Double) -> Bool { simd_length(goal(now).pace) < 0.02 && simd_length(easing.left) < 0.02 && simd_length(easing.pace) < 0.02 }
}

/// One value of the camera on its way to another: softly, and never faster than `most` a second.
nonisolated struct ValueGlide: Sendable {
    private(set) var goal: Double
    private var easing: Easing<SIMD2<Double>>
    private let most: Double
    /// What it is to be in the end.
    var wanted: Double

    init(_ x: Double, takes: Double, most: Double = .infinity) { (goal, wanted, self.most, easing) = (x, x, most, Easing(takes: takes)) }
    var shown: Double { goal + easing.left.x }
    var isThere: Bool { goal == wanted && abs(easing.left.x) < 1e-4 }

    mutating func step(_ dt: Double) {
        let d = min(most * dt, max(-most * dt, wanted - goal))
        goal += d
        easing.left.x -= d
        easing.step(dt)
    }
    mutating func leap(to x: Double) { (goal, wanted, easing.left, easing.pace) = (x, x, .zero, .zero) }
}

/// How high the ground under what is followed is to be taken: not each embankment and each gorge under a bridge, but the way as a whole.
nonisolated struct GroundGlide: Sendable {
    private var glide: ValueGlide?, last = 0.0
    /// Seconds it takes over, and the metres a second it climbs at most: no train does more.
    static let over = 4.0, most = 9.0

    mutating func height(_ sea: Double, at now: Double) -> Double {
        let dt = now - last
        last = now
        guard sea.isFinite else { return glide?.shown ?? 0 }
        guard var g = glide, dt < 1 else { glide = ValueGlide(sea, takes: Self.over, most: Self.most); return sea }
        g.wanted = sea
        // (finer land has come: that is no climb, and must not take minutes)
        if abs(sea - g.goal) > 150 { g.leap(to: sea) } else { g.step(max(0, dt)) }
        glide = g
        return g.shown
    }
    mutating func leap() { glide = nil }
}

/// The whole camera, frame by frame.
nonisolated struct FollowGlide: Sendable {
    struct View: Sendable, Equatable { var heading: Double, zoom: Double, pitch: Double }

    private(set) var place: FixGlide
    private var heading: ValueGlide, zoom: ValueGlide, pitch: ValueGlide
    private var isTurning = false
    /// Another zoom or tilt than the one it goes to, and since when.
    private var other: (view: SIMD2<Double>, since: Double)?
    private var t: Double

    /// Another zoom or tilt has to be wanted for so long (s): at a stop, in a poor fix, it is to and fro.
    static let lasts = 1.2
    /// Seconds a turn takes, and degrees a second at most; the same for zoom steps and the tilt.
    static let turns = 2.0, turnsOnFoot = 1.1, lies = 1.8

    init(_ p: CLLocationCoordinate2D, _ v: View, onRide: Bool, at t: Double) {
        place = FixGlide(p, at: t)
        heading = Self.heading(v.heading, onRide)
        zoom = ValueGlide(v.zoom, takes: Self.lies, most: 2)
        pitch = ValueGlide(v.pitch, takes: Self.lies, most: 30)
        self.onRide = onRide
        self.t = t
    }
    private var onRide: Bool
    private static func heading(_ x: Double, _ onRide: Bool) -> ValueGlide { ValueGlide(x, takes: onRide ? turns : turnsOnFoot, most: onRide ? 25 : 150) }

    mutating func note(_ p: CLLocationCoordinate2D, speed: Double?, at now: Double) { place.note(p, at: now, speed: speed) }

    /// Which way up is to be. Once it has clearly changed the map goes with it, all through a curve, until it lies right again.
    mutating func turn(to deg: Double, deadband: Double, onRide now: Bool) {
        if now != onRide, !isTurning { (onRide, heading) = (now, Self.heading(heading.shown, now)) }
        let to = heading.goal + LiveGeo.angDiff(deg, LiveGeo.norm(heading.goal))
        if abs(to - heading.goal) >= deadband { isTurning = true }
        if isTurning { heading.wanted = to }
    }

    /// How near and how tilted. - Parameter atOnce: chosen by hand
    mutating func lie(zoom z: Double, pitch p: Double, at now: Double, atOnce: Bool = false) {
        let v = SIMD2(z, p), to = SIMD2(zoom.wanted, pitch.wanted)
        guard abs(v.x - to.x) > 0.02 || abs(v.y - to.y) > 0.5 else { other = nil; return }
        if let o = other, abs(o.view.x - v.x) <= 0.02, abs(o.view.y - v.y) <= 0.5 {} else { other = (v, now) }
        guard atOnce || now - other!.since >= Self.lasts else { return }
        (zoom.wanted, pitch.wanted, other) = (v.x, v.y, nil)
    }

    /// Fingers have left the map so.
    mutating func hold(zoom z: Double, pitch p: Double) { zoom.leap(to: z); pitch.leap(to: p); other = nil }
    /// Nobody saw it for a while.
    mutating func leap() { place.leap(); heading.leap(to: heading.wanted); zoom.leap(to: zoom.wanted); pitch.leap(to: pitch.wanted) }

    /// - Parameter other: where what carries them is drawn in this frame: then the camera is with that, and not with the fixes
    mutating func shot(at now: Double, with other: CLLocationCoordinate2D? = nil) -> MapShot {
        let dt = max(0, now - t), p = place.place(at: now)
        t = max(t, now)
        if dt > 1 { leap() } else { heading.step(dt); zoom.step(dt); pitch.step(dt) }
        if isTurning, abs(heading.wanted - heading.shown) < 0.4 { isTurning = false }
        return MapShot(center: other ?? p, zoom: zoom.shown, heading: heading.shown, pitch: pitch.shown)
    }
}
