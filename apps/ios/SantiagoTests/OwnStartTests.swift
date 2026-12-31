// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The moment a vehicle leaves its stop with them, or without them: from the first metres on the drawn one goes with the phone, and the dot never goes back.
/// Rides of each kind are replayed each time where the rules are (`engine/rust/crates/rules/tests/own`), and these only when asked, for numbers and for tuning:
/// `OWN_STARTS=1-200 apps/ios/scripts/test-logic.sh --filter OwnStartTests`.
struct OwnStartTests {
    /// `narrow`: a tram between houses, where it goes slowly, and the phone is some 14 m off and leaps by 20 m now and then.
    enum Place: String, CaseIterable, Sendable { case tram, narrow, open, below }
    /// What they do as it leaves: ride in it, stand on the platform, walk along it, run beside it and give up, or drive off in a car beside it.
    enum Does: String, Sendable { case rides, stands, walks, runs, drives }
    struct Case: Sendable {
        var place: Place, does = Does.rides, late = 0.0, hasJourney = true, seed: Int
        /// Another train leaves from the next track at the same time; and they sit in that one, and not in their journey's.
        var beside = false, isIn = true
    }
    struct Seen: Sendable {
        /// Seconds and metres from its departure until it was known.
        var after: Double?, metres: Double?
        /// The largest gap between the dot and the drawn vehicle's ends while it leaves; how far the dot went back at most, how often, and its largest leap.
        var gap = 0.0, back = 0.0, backs = 0, leap = 0.0
        /// Seconds in a vehicle they do not sit in, and whether they were let go or never taken.
        var wrong = 0.0, lost = false
    }

    static let line = RideLine.bends(6000, swing: 25, every: 1800)
    static func replay(_ c: Case) -> Seen {
        var d = Dice(40_000 + c.seed * 7 + Int(c.late))
        for _ in 0 ..< 8 { _ = d.next() }
        let isTram = c.place == .tram || c.place == .narrow, mode: Kante_V1_Mode = isTram ? .tram : .rail,
            length = isTram ? 36.0 : 150,
            at = 900.0, waits = 45 + 30 * d.share()
        let real = RealRide(
            line,
            stops: isTram ? [at, 1350, 1900, 2500, 3200] : [at, 3300, 5600],
            from: 100_000,
            cruise: c.place == .narrow ? 5.5 : isTram ? 12 : 26,
            accel: isTram ? 0.9 + 0.3 * d.share() : 0.6 + 0.4 * d.share(),
            brake: 0.9,
            dwell: 25,
            waits: waits
        )
        let leaves = real.dep[0], hops = real.hops(&d, off: 3, late: c.late, beside: 4, mode: mode)
        let other = RealRide(
            line.beside(isTram ? 0 : 9),
            // (one that goes to the same stops at the same times is as good as theirs)
            stops: c.beside ? [at, 4200, 5600] : isTram ? [at, 1350, 1900, 2500, 3200] : [at, 3300, 5600],
            from: c.beside ? leaves - 20 : leaves + (d.share() < 0.5 ? -140 : 100) - 10 + 20 * d.share(),
            cruise: isTram ? 12 : 26,
            waits: 20
        ), others = other.hops(&d, off: 5, beside: 4, mode: mode)
        // A car that sets off beside it at the same moment, as cars do, and waits at the next light.
        let car = RealRide(
            line,
            stops: [at, 3200],
            from: leaves - 20,
            cruise: 12,
            accel: 2,
            brake: 2.4,
            waits: 20,
            halts: [(at: at + 240, for: 12)]
        )
        let way = OwnWay(mode: mode)
        way.take(hops)

        // Where they are: on foot to the stop, there they stand, and then what they do.
        let seat = (length - 8) * (d.share() - 0.5), right = isTram ? 1.0 : 2, side = right + 2.5,
            walked = 50.0, from = leaves - 40 - 60 * d.share(), run = 4.2 + 0.8 * d.share()
        func truth(_ t: Double) -> (at: CLLocationCoordinate2D, v: Double, course: Double) {
            func on(_ s: Double, _ r: Double) -> CLLocationCoordinate2D {
                let course = line.course(s) * .pi / 180
                return LiveGeo.offset(line.at(s), east: cos(course) * r, north: -sin(course) * r)
            }
            let here = at + seat, course = line.course(here)
            if t < from { return (on(here, side + 1.3 * min(walked, from - t)), from - t < walked ? 1.3 : 0,
                                  LiveGeo.norm(course - 90)) }
            let boards = c.does == .rides && t > leaves - 15
            guard t > leaves || boards else { return (on(here, side), 0, course) }
            let u = max(0, t - leaves)
            switch c.does {
            case .rides where !c.isIn: return (
                    on(other.at(t) + seat, 9 + right),
                    other.speed(t),
                    line.course(other.at(t) + seat)
                )
            case .rides: return (on(real.at(t) + seat, right), real.speed(t), line.course(real.at(t) + seat))
            case .drives: return (on(car.at(t), 7), car.speed(t), line.course(car.at(t)))
            case .stands: return (on(here, side), 0, course)
            case .walks: return (on(here + 1.4 * min(u, 40), side), u < 40 ? 1.4 : 0, course)
            case .runs: return (on(here + run * min(u, 7), side), u < 7 ? run : 0, course)
            }
        }
        // What the phone says of it: rough and seldom below ground, where most give no speed, and nothing in the tunnel.
        let isBelow = c.place == .below, isNarrow = c.place == .narrow, hasSpeed = !isBelow || d.share() < 0.3
        var fixes: [(comes: Double, fix: LiveFix)] = [], t = leaves - 150, e = d.bell(4), n = d.bell(4), leapt = 0.0
        while t < leaves + 100 {
            defer { t += isBelow ? 1 + 3 * d.share() : 1 }
            let acc = isBelow ? 25 + 35 * d.share() : isNarrow ? 14 : 5 + 8 * d.share(), p = truth(t - 0.4)
            (e, n) = (e * 0.96 + d.bell(0.14 * acc), n * 0.96 + d.bell(0.14 * acc))
            if isNarrow { leapt = d.share() < 0.12 ? d.bell(12) : leapt * 0.8 }
            let ahead = p.course * .pi / 180
            if isBelow, c.does == .rides, real.at(t) > at + 500 { continue }
            fixes.append((t + 0.2 + 0.6 * d.share(), LiveFix(
                coordinate: LiveGeo.offset(
                    p.at,
                    east: e + d.bell(0.5) + leapt * sin(ahead),
                    north: n + d.bell(0.5) + leapt * cos(ahead)
                ),
                accuracy: acc,
                time: t * 1000,
                // (every other phone says no speed as long as it stands, as they do)
                speed: hasSpeed && (p.v > 0.5 || c.seed % 2 == 0) ? max(
                    0,
                    p.v < 0.2 ? abs(d.bell(0.15)) : p.v + d.bell(0.35)
                ) : nil,
                course: hasSpeed && p.v > 1 ? LiveGeo.norm(p.course + d.bell(6)) : nil,
                speedAccuracy: hasSpeed ? 0.6 : nil
            )))
        }
        fixes.sort { $0.comes < $1.comes }

        var tracker = OwnTracker(), out = Seen(), next = 0, told = -Double.infinity
        let mine = OwnTracker.Plan(id: "own", hops: hops, length: length, isSure: true, from: 0, to: hops.count)
        if c.hasJourney { tracker.plan(mine) }
        // The dot as the map has it: a second from fix to fix; in a vehicle where that has it.
        var glide: (from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, at: Double)?, dot: CLLocationCoordinate2D?
        t = leaves - 148
        while t < leaves + 95 {
            t += 0.1
            if t - told > 15 {
                told = t
                func near(_ id: String, _ h: [VehicleHop]) -> OwnTracker.Near? {
                    OwnPlan.hop(h, at: t).map { .init(id: id, hop: $0, length: length) }
                }
                tracker.know([c.hasJourney ? nil : near("own", hops), near("other", others)].compactMap(\.self), at: t)
            }
            while next < fixes.count, fixes[next].comes <= t {
                let f = fixes[next].fix
                next += 1
                glide = (dot ?? f.coordinate, f.coordinate, t)
                tracker.take(f, shown: { id in
                    guard id == "own", let s = way.timed(at: t), let m = way.mark(at: s) else { return nil }
                    return (m.seq, min(1, max(0, m.share)))
                }, dot: dot)
            }
            let now = tracker.show(at: t), was = dot
            var body = way.timed(at: t)
            if let r = tracker.ride, let now {
                dot = tracker.place(at: t)
                body = r.id == "own" ? now.s : nil
            } else if let g = glide {
                let u = min(1, t - g.at), v = LiveGeo.xy(g.to, from: g.from)
                dot = LiveGeo.offset(g.from, east: v.x * u, north: v.y * u)
            }
            let isIn = c.does == .rides ? c.isIn ? "own" : "other" : nil
            if tracker.ride != nil, tracker.ride?.id != isIn { out.wrong += 0.1 }
            guard t > leaves - 5, let dot, let hit = way.project(dot, run: 0) else { continue }
            if c.does == .rides, tracker.ride?.id == isIn, out.after == nil, t > leaves {
                (out.after, out.metres) = (t - leaves, real.at(t) - at)
            }
            if c.does == .rides, out.after != nil, tracker.ride == nil { out.lost = true }
            if c.does == .rides, t < leaves + 60, let body {
                out.gap = max(out.gap, abs(hit.s - body) - length / 2)
            }
            if let was, let h = way.project(was, run: 0) {
                let isLed = tracker.ride != nil
                out.leap = max(out.leap, LiveGeo.distM(was, dot) - real.speed(t) * 0.1)
                if isLed, h.s - hit.s > 0.3 { out.back = max(out.back, h.s - hit.s); out.backs += 1 }
            }
        }
        return out
    }

    static func many(_ c: Case, _ seeds: ClosedRange<Int>) -> [Seen] {
        let box = Box()
        DispatchQueue.concurrentPerform(iterations: seeds.count) { k in
            var c = c
            c.seed = seeds.lowerBound + k
            box.add(replay(c))
        }
        return box.all
    }
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var some: [Seen] = []
        func add(_ s: Seen) {
            lock.withLock { some.append(s) }
        }
        var all: [Seen] { lock.withLock { some } }
    }
    static var isAsked: Bool { ProcessInfo.processInfo.environment["OWN_STARTS"] != nil }
    static var seeds: ClosedRange<Int> {
        let n = ProcessInfo.processInfo.environment["OWN_STARTS"]?.split(separator: "-").compactMap { Int($0) } ?? []
        return n.count == 2 ? n[0] ... n[1] : 1 ... 24
    }
    static func say(_ c: Case, _ all: [Seen]) {
        let took = all.compactMap(\.after), far = all.compactMap(\.metres)
        func two(_ x: [Double])
            -> String
        {
            "\(whole(share(x, 0.5))) / \(whole(share(x, 0.9))) / \(whole(x.max() ?? .nan))"
        }
        print(
            "OWN START \(c.place) \(c.does) late \(Int(-c.late)) \(c.hasJourney ? "journey" : "none")\(c.isIn ? c.beside ? ", another beside it" : "" : ", in the other one beside it"): known \(took.count) of \(all.count), after \(two(took)) s, \(two(far)) m; gap \(two(all.map(\.gap))) m; back \(all.filter { $0.backs > 0 }.count) times, at most \(whole(all.map(\.back).max() ?? 0)) m; leap \(two(all.map(\.leap))) m; wrong \(all.filter { $0.wrong > 0 }.count), \(whole(all.map(\.wrong).max() ?? 0)) s; lost \(all.filter(\.lost).count)"
        )
    }

    @Test(.enabled(if: isAsked), arguments: Place.allCases, [0.0, 20, -60]) func goesOffWithThem(
        place: Place,
        late: Double
    ) {
        let c = Case(place: place, late: late, seed: 0), all = Self.many(c, Self.seeds)
        Self.say(c, all)
        let n = Double(all.count)
        #expect(all.allSatisfy { $0.wrong == 0 && $0.backs == 0 && $0.leap < (place == .below ? 130 : 8) })
        #expect(Double(all.filter { $0.after != nil }.count) >= (place == .below ? 0.8 : 0.98) * n)
        #expect(share(all.compactMap(\.after), 0.5) < (place == .below ? 16 : place == .narrow ? 9 : 7))
        #expect(share(all.compactMap(\.after), 0.9) < (place == .below ? 25 : place == .narrow ? 14 : 11))
        if place != .below { #expect(all.allSatisfy { !$0.lost }) }
        // (the vehicle goes off with the dot, and not without it. One that leaves early is drawn by its times far off: it fades in where they are)
        if late >= 0 {
            #expect(share(all.map(\.gap), 0.9) < (place == .below ? 60 : 30))
            #expect(all.allSatisfy { $0.gap < (place == .below ? 100 : 45) })
        }
    }

    @Test(.enabled(if: isAsked), arguments: Place.allCases) func withoutAJourney(place: Place) {
        let c = Case(place: place, hasJourney: false, seed: 0), all = Self.many(c, Self.seeds)
        Self.say(c, all)
        #expect(all.allSatisfy { $0.wrong == 0 && $0.backs == 0 })
        if place != .below { #expect(share(all.compactMap(\.after), 0.5) < 12) }
    }

    /// The hard one: a train goes from the next track at the same time. Whoever sits in theirs stays in it. Whoever took the wrong one is taken to be in theirs until the two part or halt elsewhere: a few metres to the side are no more than a fix may be off.
    @Test(.enabled(if: isAsked)) func theNextTrackAtTheSameTime() {
        let own = Case(place: .open, seed: 0, beside: true), a = Self.many(own, Self.seeds)
        Self.say(own, a)
        #expect(a.allSatisfy { $0.wrong == 0 && $0.backs == 0 && $0.after != nil })
        let next = Case(place: .open, seed: 0, beside: true, isIn: false), b = Self.many(next, Self.seeds)
        Self.say(next, b)
        #expect(b.allSatisfy { $0.backs == 0 && !$0.lost })
    }

    /// Whoever stays behind stays behind: nobody is carried off, whether they stand there, walk along the platform or run beside it.
    @Test(.enabled(if: isAsked), arguments: Place.allCases, [
        Does.stands,
        .walks,
        .runs
    ]) func whoStaysIsLeftThere(place: Place, does: Does) {
        for (late, has) in [(0.0, true), (20, true), (-60, true), (0, false)] {
            let c = Case(place: place, does: does, late: late, hasJourney: has, seed: 0), all = Self.many(c, Self.seeds)
            Self.say(c, all)
            // (who runs beside it is in it as long as they run and some seconds more; below ground, or with fixes that leap, one now and then who does not run)
            #expect(all.allSatisfy { $0.wrong < 40 && $0.backs == 0 })
            if does != .runs { #expect(all.filter { $0.wrong > 0 }.count <= (place == .below || place == .narrow ? max(
                2,
                all.count / 20
            ) : 0)) }
        }
    }

    /// Whoever drives off beside their tram in a car is not in it for longer than some seconds: no tram sets off like that.
    @Test(.enabled(if: isAsked)) func aCarBesideTheTram() {
        let c = Case(place: .tram, does: .drives, seed: 0), all = Self.many(c, Self.seeds)
        Self.say(c, all)
        #expect(Double(all.filter { $0.wrong > 6 }.count) <= 0.1 * Double(all.count))
    }

    /// A recorded ride gone through again (`RIDE_LOG=<file>`), with the dot as the map has it: when each vehicle was known, how far the dot was from it then, and each time it went back.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIDE_LOG"] != nil)) func aRecordingGivenByHand() throws {
        let path = try #require(ProcessInfo.processInfo.environment["RIDE_LOG"])
        let all = RideLog.read(try Data(contentsOf: URL(filePath: path))), began = all.first?.t ?? 0
        var tracker = OwnTracker(), stands = RideLog.Stands(), t = began, id: String?, backs = 0, most = 0.0
        var glide: (from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, at: Double)?, dot: CLLocationCoordinate2D?
        var last: LiveFix?, rolls: (t: Double, at: CLLocationCoordinate2D)?
        func go(to end: Double) {
            guard end - t < 60 else { t = end; return }
            while t < end {
                t += 0.1
                let now = tracker.show(at: t), was = dot
                if tracker.ride != nil, now != nil { dot = tracker.place(at: t) } else if let g = glide {
                    let u = min(1, max(0, t - g.at)), v = LiveGeo.xy(g.to, from: g.from)
                    dot = LiveGeo.offset(g.from, east: v.x * u, north: v.y * u)
                }
                if let r = tracker.ride, let was, let dot, r.id == id,
                   let a = r.way.project(was, run: r.way.run(at: r.middle)),
                   let b = r.way.project(dot, run: r.way.run(at: r.middle)), a.s - b.s > 0.5, a.s - b.s < 500
                {
                    (backs, most) = (backs + 1, max(most, a.s - b.s))
                    print("OWN REPLAY \(Int(t - began)) s: the dot goes back \(whole(a.s - b.s)) m")
                }
                if tracker.ride?.id != id {
                    id = tracker.ride?.id
                    let leap = was.flatMap { a in dot.map { LiveGeo.distM(a, $0) } } ?? 0
                    var since = "-"
                    if let rolls,
                       let last
                    {
                        since =
                            "\(whole(t - rolls.t)) s and \(whole(LiveGeo.distM(last.coordinate, rolls.at))) m after it went off"
                    }
                    print(
                        "OWN REPLAY \(Int(t - began)) s: \(id == nil ? "out, \(tracker.out.map { "\($0)" } ?? "")" : "in \(id == tracker.plan?.id ? "the planned one" : "one")"), \(since); the dot leaps \(whole(leap)) m"
                    )
                }
            }
        }
        for (at, what) in all {
            go(to: at)
            switch what {
            case .fix(let f, let asked):
                stands.take(asked)
                if (f.speed ?? 0) < 0.8 { rolls = nil } else if rolls == nil, let last { rolls = (
                    last.time / 1000,
                    last.coordinate
                ) }
                last = f
                glide = (dot ?? f.coordinate, f.coordinate, at)
                tracker.take(
                    f,
                    stands: stands.told,
                    shown: { id in asked.shown.last { $0.id == id }.map { ($0.seq, $0.share) } },
                    dot: asked.dot ?? dot
                )
            case .know(let near): tracker.know(near, at: at)
            case .plan(let p): tracker.plan(p)
            case .walks: _ = tracker.walks(at: at, isProven: true)
            case .steps(let n, let up): tracker.step(n, up: up, at: at)
            case .reset:
                let plan = tracker.plan
                tracker = OwnTracker()
                tracker.plan(plan)
            default: break
            }
        }
        print("OWN REPLAY: back \(backs) times, at most \(whole(most)) m")
    }
}
