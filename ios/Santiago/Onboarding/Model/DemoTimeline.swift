import Foundation

/// What the card at the top of the demo says.
nonisolated enum DemoCard: Equatable, Sendable {
    case walkToTram, waiting, onTram, getOff, walkToStation, arrived
}

/// Where everything is at a moment of the demo.
nonisolated struct DemoFrame {
    var act: Int                       // 1…3
    var card: DemoCard
    var you: DemoRoute.XY
    /// Where the camera is on its way to, and how it turns (`DemoEye`).
    var aim: DemoRoute.XY
    var bearing: Double
    var zoom: Double
    var asTram = false
    /// You are on your way; else the camera rests with you.
    var isMoving = true
}

/// The camera: it comes after what it looks at, softly (`glide` in src/onboarding.ts).
nonisolated struct DemoEye {
    private(set) var center = DemoRoute.walk1.at(8)
    private(set) var bearing = DemoRoute.walk1.bearing(4)

    /// - Parameter dt: seconds of the clock on the wall, also while the demo goes twice as fast
    mutating func follow(_ f: DemoFrame, after dt: Double) {
        guard f.isMoving else { return }
        let near = 1 - exp(-dt / 0.35), turn = 1 - exp(-dt / 0.9)
        center = (center.x + (f.aim.x - center.x) * near, center.y + (f.aim.y - center.y) * near)
        bearing += ((f.bearing - bearing + 540).truncatingRemainder(dividingBy: 360) - 180) * turn
    }

    /// At once, for a still picture.
    mutating func look(at f: DemoFrame) { (center, bearing) = (f.aim, f.bearing) }
}

/// The demo's script as a pure function of time, so that the map just draws it. In seconds at its normal pace, from when the walk sets off
/// (`play` in src/onboarding.ts, which goes three times as fast as life).
nonisolated enum DemoTimeline {
    private static let pace = 3.0
    /// How fast you walk (m/s): the second way is longer and goes quicker.
    private static let walk1Speed = 1.3 * 1.5, walk3Speed = 1.3 * 1.9
    static let walkZoom = 18.6, rideZoom = 17.7

    /// The end of the first walk.
    static let t1 = DemoRoute.walk1.total / walk1Speed / pace
    /// At the tram's door, where you wait.
    static let t2 = t1 + 0.9 / pace
    /// The app notices that you got on.
    static let t3 = t2 + 2.4 / pace
    /// The tram leaves.
    static let t4 = t3 + 1.7 / pace
    /// At Bern, Bahnhof.
    static let t5 = t4 + 9 / pace
    static let t6 = t5 + 1.5 / pace
    /// Off the tram.
    static let t7 = t6 + 0.9 / pace
    static let end = t7 + DemoRoute.walk3.total / walk3Speed / pace

    private static func smooth(_ u: Double) -> Double { let u = min(max(u, 0), 1); return u * u * u * (u * (u * 6 - 15) + 10) }
    private static func gentle(_ u: Double) -> Double { let u = min(max(u, 0), 1); return u * u * (3 - 2 * u) }

    static func frame(at t: Double) -> DemoFrame {
        let w1 = DemoRoute.walk1, w3 = DemoRoute.walk3, track = DemoRoute.track, on = DemoRoute.rideStart, off = DemoRoute.rideEnd
        func share(_ from: Double, _ to: Double) -> Double { min(max((t - from) / (to - from), 0), 1) }
        /// `s` metres along a line, the camera `ahead` of you.
        func along(_ line: DemoRoute.Line, _ s: Double, ahead: Double, _ act: Int, _ card: DemoCard, zoom: Double, asTram: Bool = false) -> DemoFrame {
            DemoFrame(act: act, card: card, you: line.at(s), aim: line.at(s + ahead), bearing: line.bearing(s + ahead * 1.4), zoom: zoom, asTram: asTram)
        }
        /// The few steps between a way and the tram.
        func step(_ a: DemoRoute.XY, _ b: DemoRoute.XY, _ u: Double, _ act: Int, _ card: DemoCard, bearing: Double, zoom: Double) -> DemoFrame {
            let v = smooth(u), you = (x: a.x + (b.x - a.x) * v, y: a.y + (b.y - a.y) * v)
            return DemoFrame(act: act, card: card, you: you, aim: you, bearing: bearing, zoom: zoom)
        }

        if t < t1 { return along(w1, w1.total * gentle(share(0, t1)), ahead: 8, 1, .walkToTram, zoom: walkZoom) }
        if t < t4 {
            let u = share(t1, t2)
            var f = step(w1.at(w1.total), track.at(on), u, 2, .waiting, bearing: track.bearing(on + 22), zoom: walkZoom + (rideZoom - walkZoom) * smooth(u))
            f.isMoving = t < t2
            if t >= t3 { (f.card, f.asTram) = (.onTram, true) }
            return f
        }
        if t < t6 {
            let u = share(t4, t5)
            var f = along(track, on + (off - on) * smooth(u), ahead: 16, 2, .onTram, zoom: rideZoom - 0.55 * sin(.pi * u), asTram: true)
            if t >= t5 { (f.card, f.isMoving) = (.getOff, false) }
            return f
        }
        if t < t7 { return step(track.at(off), w3.at(0), share(t6, t7), 3, .walkToStation, bearing: w3.bearing(14), zoom: rideZoom) }
        let u = share(t7, end)
        var f = along(w3, w3.total * gentle(u), ahead: 10, 3, .walkToStation, zoom: rideZoom + (walkZoom - rideZoom) * smooth(u * 4))
        if t >= end { (f.card, f.isMoving) = (.arrived, false) }
        return f
    }

    /// The still picture of an act, with Reduce Motion: its end (`STILLS`).
    static func still(_ act: Int) -> DemoFrame {
        func picture(_ card: DemoCard, _ line: DemoRoute.Line, _ s: Double, ahead: Double, zoom: Double, before: Double) -> DemoFrame {
            DemoFrame(act: act, card: card, you: line.at(s), aim: line.at(s + ahead), bearing: line.bearing(s - before), zoom: zoom, asTram: act == 2, isMoving: false)
        }
        return switch act {
        case 1: picture(.waiting, DemoRoute.walk1, DemoRoute.walk1.total, ahead: 8, zoom: walkZoom, before: 6)
        case 2: picture(.getOff, DemoRoute.track, DemoRoute.rideEnd, ahead: -10, zoom: rideZoom, before: 20)
        default: picture(.arrived, DemoRoute.walk3, DemoRoute.walk3.total, ahead: -14, zoom: walkZoom - 0.3, before: 10)
        }
    }
}
