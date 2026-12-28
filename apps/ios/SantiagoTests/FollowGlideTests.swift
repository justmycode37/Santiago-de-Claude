// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

/// A followed ride, replayed frame by frame as the map draws it: nothing of the camera jumps, and what has no reason to change stays.
struct FollowGlideTests {
    private static let start = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), rate = 1 / 60.0
    private static func at(_ e: Double,
                           _ n: Double) -> CLLocationCoordinate2D
    {
        LiveGeo.offset(start, east: e, north: n)
    }

    /// 1.2 km straight on, a quarter turn of 350 m radius, and on; 25 m/s, with a stop of 20 s after 1000 m.
    private struct Ride {
        static let line: LiveLine = {
            var p = [at(0, 0), at(0, 1200)]
            for d in stride(from: 5.0, through: 90, by: 5) { p.append(at(
                350 * (1 - cos(d * .pi / 180)),
                1200 + 350 * sin(d * .pi / 180)
            )) }
            return LiveLine(p + [at(4000, 1550)])
        }()
        static let v = 25.0, brakes = 0.8
        /// Metres along the line, and m/s, after so many seconds.
        static func on(_ t: Double) -> (m: Double, v: Double) {
            let slows = v / brakes, way = v * v / 2 / brakes, stops = (1000 - way) / v, stands = stops + slows,
                goes = stands + 20
            switch t {
            case ..<stops: return (v * t, v)
            case ..<stands: let s = t - stops; return (1000 - way + v * s - brakes * s * s / 2, v - brakes * s)
            case ..<goes: return (1000, 0)
            case ..<(goes + slows): let s = t - goes; return (1000 + brakes * s * s / 2, brakes * s)
            default: return (1000 + way + v * (t - goes - slows), v)
            }
        }
    }
    private struct Dice {
        var x: UInt64 = 42; mutating func roll() -> Double {
            x = x &* 6364136223846793005 &+
                1442695040888963407; return Double(x >> 33) / Double(1 << 30) - 1
        }
    }

    private struct Fix { var t: Double, p: CLLocationCoordinate2D, v: Double, km: Double }
    /// About one a second, up to 0.15 s early or late and some metres off (which goes slowly to and fro, as with a phone), none for 7 s in a tunnel.
    private static func fixes(until end: Double) -> [Fix] {
        var dice = Dice(), all: [Fix] = [], off = (0.0, 0.0), t = 0.0
        while t < end {
            let on = Ride.on(t), p = Ride.line.point(atKm: on.m / 1000)!
            off = (off.0 * 0.8 + dice.roll() * 2, off.1 * 0.8 + dice.roll() * 2)
            let q = LiveGeo.offset(p, east: off.0, north: off.1)
            if !(20 ..< 27).contains(t) { all.append(Fix(
                t: t + 0.15 * (1 + dice.roll()),
                p: q,
                v: on.v,
                km: Ride.line.project(q)!.km
            )) }
            t += 1
        }
        return all
    }

    /// The most each value of the camera moves in a second, and the most that pace changes in one: the place in points of the screen, the rest in degrees, steps of zoom and metres.
    private struct Film {
        var shots: [MapShot] = []
        mutating func add(_ s: MapShot) {
            shots.append(s)
        }
        private func most(_ x: [Double]) -> (v: Double, a: Double) {
            let v = zip(x, x.dropFirst()).map { ($1 - $0) / rate }, a = zip(v, v.dropFirst()).map { ($1 - $0) / rate }
            return (v.map(abs).max() ?? 0, a.map(abs).max() ?? 0)
        }
        var place: (v: Double, a: Double) {
            let xy = shots.map { LiveGeo.xy($0.center, from: start) }, m = MapZoom.metresPerPoint(
                zoom: 14,
                latitude: start.latitude
            )
            let x = most(xy.map { $0.x / m }), y = most(xy.map { $0.y / m })
            return (hypot(x.v, y.v), max(x.a, y.a))
        }
        var heading: (v: Double, a: Double) {
            var all = [shots[0].heading]
            for s in shots.dropFirst() { all.append(all.last! + LiveGeo.angDiff(s.heading, LiveGeo.norm(all.last!))) }
            return most(all)
        }
        var zoom: (v: Double, a: Double) { most(shots.map(\.zoom)) }
        var pitch: (v: Double, a: Double) { most(shots.map(\.pitch)) }
        func since(_ i: Int) -> Film {
            Film(shots: Array(shots[i...]))
        }
        static func heights(_ h: [Double]) -> (v: Double, a: Double) {
            Film().most(h)
        }
    }
    /// What the eye takes for one calm motion.
    private static func isCalm(_ f: Film) -> Bool {
        f.place.v < 14 && f.place.a < 20 && f.heading.v < 12 && f.heading
            .a < 40
    }

    /// As `FollowCamera` does it: a look at each fix and four times a second, a shot in every frame, and the map's own dolly under it.
    private func ride(until end: Double, tilt: (Double) -> Double = { _ in 45 }) -> (film: Film, off: [Double]) {
        var coming = Self.fixes(until: end)[...], last = coming.removeFirst(), looked = 0.0
        var g = FollowGlide(last.p, .init(heading: 0, zoom: 14, pitch: 45), onRide: true, at: last.t)
        var d = MapDolly(MapShot(center: last.p, zoom: 14, heading: 0, pitch: 45), insets: .zero, at: last.t),
            film = Film(), off: [Double] = [], t = last.t
        d.goAlong(zoom: 14, heading: 0, pitch: 45, takes: 0.9)
        while t < end {
            t += Self.rate
            let isNew = coming.first.map { $0.t <= t } == true
            if isNew { last = coming.removeFirst(); g.note(last.p, speed: last.v, at: t) }
            if isNew || t - looked > FollowCam.everyS {
                looked = t
                if let b = FollowCam
                    .lineBearing(Ride.line, atKm: last.km, ahead: FollowCam.ahead(speed: last.v))
                { g.turn(
                    to: b,
                    deadband: 3,
                    onRide: true
                ) }
                g.lie(zoom: 14, pitch: tilt(t), at: t)
            }
            let s = g.shot(at: t)
            d.lie(zoom: s.zoom, heading: s.heading, pitch: s.pitch)
            d.move(to: t, place: s.center)
            film.add(d.shot)
            off.append(LiveGeo.distM(d.shot.center, Ride.line.point(atKm: Ride.on(t).m / 1000)!))
        }
        return (film, off)
    }

    @Test func aRideIsOneCalmMotion() {
        let (all, off) = ride(until: 150), f = all.since(180), later = all.since(60 * 36)
        #expect(Self.isCalm(later))
        #expect(off.dropFirst(60 * 36).max()! < 20, "with them, to a few points of the screen")
        #expect(
            f.place.v < 30 && f.place.a < 70 && f.heading.a < 40,
            "out of the tunnel, 100 m further on: quickly, and yet softly"
        )
        #expect(f.zoom.v < 1e-6 && f.pitch.v < 1e-6, "nothing asks for another distance or tilt")
        #expect(abs(LiveGeo.angDiff(all.shots.last!.heading, 90)) < 3, "through the curve")
    }

    /// The way before: with every fix another even move of 0.9 s. It stops and goes, and the limits above see it.
    @Test func moveAfterMoveWasNone() {
        var coming = Self.fixes(until: 150)[...], last = coming.removeFirst(), film = Film(), t = last.t, heading = 0.0
        var d = MapDolly(MapShot(center: last.p, zoom: 14, heading: 0, pitch: 45), insets: .zero, at: t)
        while t < 150 {
            t += Self.rate
            if let next = coming.first, next.t <= t {
                last = coming.removeFirst()
                if let b = FollowCam.lineBearing(Ride.line, atKm: last.km),
                   abs(LiveGeo.angDiff(b, heading)) >= 5 { heading = b }
                d.go(to: MapShot(center: last.p, zoom: 14, heading: heading, pitch: 45), takes: 0.9, evenly: true)
            }
            d.move(to: t)
            film.add(d.shot)
        }
        let f = film.since(180)
        #expect(f.place.v > 50 && f.place.a > 1000 && f.heading.a > 200)
    }

    /// In a poor fix, or at a stop, another tilt is wanted for a moment: that is no reason.
    @Test func theTiltChangesOnlyForAReasonThatLasts() {
        let (flicker, _) = ride(until: 60) { Int($0 * 2) % 2 == 0 ? 45 : 40 }
        #expect(flicker.pitch.v < 1e-6)
        let (laid, _) = ride(until: 60) { $0 > 30 ? 0 : 45 }
        #expect(abs(laid.shots.last!.pitch) < 0.01 && laid.pitch.v < 60 && laid.pitch.a < 120)
    }

    /// Fixes stop coming in a tunnel: it goes on a little, comes to a stand, and goes over when they are back.
    @Test func withoutFixesItComesToAStand() {
        var g = FixGlide(Self.at(0, 0), at: 0), y: [Double] = [], t = 0.0, next = 0.0
        while t < 40 {
            t += Self.rate
            if t >= next { next += 1; if !(12 ..< 25).contains(t) { g.note(Self.at(0, 20 * t), at: t, speed: 20) } }
            y.append(LiveGeo.xy(g.place(at: t), from: Self.at(0, 0)).y)
        }
        func at(_ s: Double) -> Double {
            y[Int(s * 60)]
        }
        #expect(abs(at(11.5) - 230) < 2)
        #expect(at(24) - at(18) < 1 && at(24) < 300, "not on and on by itself")
        #expect(abs(at(39.9) - 798) < 2)
        #expect(zip(y, y.dropFirst()).allSatisfy { $1 - $0 > -0.01 }, "never back")
    }

    /// They stand: what the fixes tremble by is hardly seen.
    @Test func whoStandsIsNotShaken() {
        var g = FixGlide(Self.at(0, 0), at: 0), dice = Dice(), t = 0.0, next = 0.0, far = 0.0
        while t < 60 {
            t += Self.rate
            if t >= next { next += 1; g.note(Self.at(dice.roll() * 3, dice.roll() * 3), at: t, speed: 0) }
            let was = LiveGeo.xy(g.place(at: t), from: Self.at(0, 0))
            if t > 5 { far = max(far, hypot(was.x, was.y)) }
        }
        #expect(far < 4)
    }

    /// A minute at a stop with a phone in the hand: how many frames of it move the picture (as `MapHost.lay` counts, at the zoom on foot).
    @Test func whoStandsCostsNoFrames() {
        var g = FollowGlide(Self.at(0, 0), .init(heading: 0, zoom: 17.6, pitch: 45), onRide: false, at: 0),
            dice = Dice(), t = 0.0, next = 1.0, off = (
                0.0,
                0.0
            ), sent: CLLocationCoordinate2D?, redraws = 0, awake = 0
        while t < 60 {
            t += Self.rate
            if t >= next {
                next += 1
                off = (off.0 * 0.8 + dice.roll() * 2.5, off.1 * 0.8 + dice.roll() * 2.5)
                g.note(Self.at(off.0, off.1), speed: abs(dice.roll()) * 0.35, accuracy: 8, at: t)
            }
            if !g.isStill(at: t) { awake += 1 }
            let c = g.shot(at: t).center
            if sent.map({ LiveGeo.distM($0, c) > 0.27 * 0.03 }) ?? true { (sent, redraws) = (c, redraws + 1) }
        }
        #expect(redraws < 200 && awake < 300, "\(redraws) of 3600 frames redrawn, \(awake) asked for")
        // they are somewhere else after all: it goes there
        for k in 1 ...
            8 { g.note(Self.at(40, 0), speed: 0, accuracy: 8, at: t + Double(k)); _ = g.shot(at: t + Double(k)) }
        let there = g.shot(at: t + 9).center
        #expect(LiveGeo.distM(there, Self.at(40, 0)) < 8)
    }

    /// The camera looked just before the fix came: that one is not lost, nor that they stand.
    @Test func aFixRightAfterALookIsTakenWithTheNext() {
        var g = FixGlide(Self.at(0, 0), at: 0)
        for k in 1 ... 10 { g.note(Self.at(0, 10 * Double(k)), at: Double(k), speed: 10) }
        let taken = [10.03, 10.25].map { t in g.note(Self.at(0, 101), at: t, speed: 0) }
        #expect(taken == [false, true])
        for k in 0 ..< 600 { _ = g.place(at: 10.25 + Double(k) / 60) }
        #expect(g.isStill(at: 20.25))
    }

    /// Into a tunnel the land goes up to the mountain and the rails go on; over somebody else's tunnel it is the other way round.
    @Test func inATunnelTheCameraStaysWithTheRails() {
        var g = GroundGlide(), h: [Double] = []
        for k in 0 ..< 600 {
            let m = Double(k) / 2, rock = m > 100 ? 500 + min((m - 100) * 4, 600) : 500
            h.append(g.height(g.nearer(m > 100 ? 500 + (m - 100) * 0.01 : nil, rock)!, at: Double(k) / 60))
        }
        #expect(h.allSatisfy { abs($0 - 500) < 3 })
        #expect(g.nearer(-200, 503) == 503, "a line over a tunnel")
        #expect(GroundGlide().nearer(500, 1100) == 500, "begun in one")
        // without the tunnel's height: up at a train's pace, and not in one leap once it is 150 m
        var up = GroundGlide(), last = 500.0, most = 0.0
        for k in 0 ..< 1200 { let x = up.height(500 + min(Double(k), 600), at: Double(k) / 60); most = max(
            most,
            abs(x - last)
        ); last = x }
        #expect(most < 0.5)
        let finer = up.height(300, at: 20)
        #expect(finer == 300, "finer land is there at once")
    }

    /// A viaduct 40 m over its gorge, where the ground is asked for between the pillars too, and embankments: the plane under the camera goes along with the way as a whole.
    @Test func theGroundGoesOverBridgesSoftly() {
        var g = GroundGlide(), h: [Double] = [], raw: [Double] = [], t = 0.0
        while t < 40 {
            t += Self.rate
            let m = 25 * t,
                sea = 500 + m * 0.02 + (Int(m / 60) % 4 == 3 ? 6 : 0) + ((400 ..< 415).contains(m) ? -40 : 0)
            raw.append(sea)
            h.append(g.height(sea, at: t))
        }
        let f = Film.heights(h)
        #expect(f.v < 9 && f.a < 25 && Film.heights(raw).v > 300)
        #expect(abs(h.last! - raw.last!) < 7)
    }

    /// Crest after crest between the camera and the train: it goes back once, and is near again once there has been room for a while.
    @Test func outOfTheWayOfAMountainItDoesNotGoInAndOut() {
        var y = MapYield(), all: [Double] = []
        for k in 0 ..< 200 { let t = Double(k) / 10; all.append(y.needs(
            t < 10 ? (Int(t) % 2 == 0 ? 0.8 : 0.1) : 0,
            at: t
        )) }
        #expect(zip(all, all.dropFirst()).filter { $0 != $1 }.count <= 2, "out, and back")
        #expect(all[50] == 0.8 && all.last == 0)
        #expect(y.needs(0.5, at: 21) == 0.5, "out at once")
    }
}

// MARK: On a trip

extension FollowGlideTests {
    /// As in the app: what the trip makes of the fixes (smoothed, and put on the line), looked at with each of them and four times a second.
    @Test func onATripItIsAsCalm() throws {
        let t0 = Town.noon, a = Town.at(0, 0)
        var m = Traveller(
            [Town.ride(
                "IC 1",
                Town.stop(1, "a", "Bern", a, at: t0),
                Town.stop(2, "b", "Zürich HB", Town.at(40_000, 0), at: t0 + 1600),
                category: "IC",
                mode: .rail
            )],
            to: "Zürich HB"
        )
        var dice = Dice(), off = (0.0, 0.0), g: FollowGlide?, seen: (fix: Double?, p: CLLocationCoordinate2D)?,
            film = Film(), far: [Double] = [], t = 20.0, next = 20.0, looks = 0.0
        func way(_ t: Double) -> Double {
            25 * t
        }
        while t < 110 {
            t += Self.rate
            let isFix = t >= next
            if isFix {
                next = t + 1 + dice.roll() * 0.15
                off = (off.0 * 0.8 + dice.roll() * 2, off.1 * 0.8 + dice.roll() * 2)
                m.fix(way(t) + off.0, off.1, t0 + t, acc: 8, speed: 25 + dice.roll())
            }
            if isFix || t >= looks, let here = m.f.here(now: t0 + t) {
                looks = t + FollowCam.everyS
                if g == nil { g = FollowGlide(
                    here.position,
                    .init(heading: 90, zoom: 14, pitch: 45),
                    onRide: true,
                    at: t
                ) }
                let isNew = seen?.fix != here.fixAt
                if isNew || seen?.p.latitude != here.position.latitude || seen?.p.longitude != here.position.longitude {
                    if g!
                        .note(here.position, speed: isNew ? here.speed : nil, accuracy: here.accuracy, at: t)
                    { seen = (
                        here.fixAt,
                        here.position
                    ) }
                }
            }
            guard let s = g?.shot(at: t) else { continue }
            film.add(s)
            far.append(LiveGeo.distM(s.center, Town.at(way(t), 0)))
        }
        #expect(film.shots.count > 5000)
        #expect(Self.isCalm(film.since(60 * 15)))
        #expect(far.dropFirst(60 * 15).max()! < 20)
    }
}
