// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// A whole trip that never was: the vehicles as they really go, a phone that is carried from the first step to the last, and what the engine says meanwhile.
final class MadeTrip {
    /// A run of a line with everything the engine tells of it.
    struct Run {
        var leg: Kante_V1_Leg, real: RealRide, id: String, length: Double, from: Int, to: Int
        /// What the engine says at a time.
        var trip: (Double) -> Kante_V1_Trip
        var leaves: Double { real.dep[from] }
        var comes: Double { real.arr[to] }
    }
    struct Stop {
        var id: String, name: String, label = "", station: String? = nil, at: Double
    }

    private(set) var t: Double
    let start: Double
    private(set) var events: [(t: Double, what: TripReplay.Event)] = []
    var truth = TripTruth()
    private var dice: Dice, off = (e: 0.0, n: 0.0), steps = 0, stepped = 0.0, moving: [(
        ClosedRange<Double>,
        (Double) -> Double
    )] = []
    private var runs: [Run] = []
    /// How good its fixes are (m), and whether it has any.
    var accuracy = 5.0 ... 11.0
    var isBlind = false

    init(_ seed: Int) {
        (dice, t, start) = (Dice(seed), Town.noon, Town.noon)
    }

    // MARK: The lines

    /// - Parameters:
    ///   - leaves: when it leaves the stop where they get on
    ///   - wrong: how many seconds the engine is wrong about the stops to come, more or less
    func run(
        _ name: String, id: String, _ category: String, _ mode: Kante_V1_Mode, along pts: [CLLocationCoordinate2D],
        _ stops: [Stop],
        from: Int, to: Int, leaves: Double, cruise: Double = 11, dwell: Double = 22, length: Double = 36,
        halts: [(at: Double, for: Double)] = [], slower: [(from: Double, to: Double, cruise: Double)] = [],
        wrong: Double = 8
    ) -> Run {
        let line = RideLine(pts)
        func real(_ begins: Double) -> RealRide {
            RealRide(
                line,
                stops: stops.map(\.at),
                from: begins,
                cruise: cruise,
                accel: 0.9,
                brake: 0.9,
                dwell: dwell,
                halts: halts,
                slower: slower
            )
        }
        let r = real(leaves - real(0).dep[from])
        // (each stop is a point of the way)
        var way: [CLLocationCoordinate2D] = [], at: [UInt32] = [], k = 0
        for (p, km) in zip(line.line.points, line.line.cum) {
            while k < stops.count, stops[k].at <= km * 1000 + 0.01 {
                way.append(line.at(stops[k].at)); at.append(UInt32(way.count - 1)); k += 1
            }
            way.append(p)
        }
        while k < stops.count { way.append(line.at(line.length)); at.append(UInt32(way.count - 1)); k += 1 }
        func minute(_ x: Double) -> UInt32 {
            UInt32(((x - 15) / 60).rounded(.down) * 60)
        }
        let errors = stops.map { _ in dice.bell(wrong) }
        func call(_ k: Int, _ now: Double) -> Kante_V1_StopCall {
            let s = stops[k], arr = r.arr[k], dep = k < r.dep.count ? r.dep[k] : arr
            func said(_ x: Double) -> UInt32 {
                UInt32(x < now ? x : max(x + errors[k], now))
            }
            return Fx.call(
                UInt32(k + 1),
                s.name,
                id: s.station ?? "st:\(s.id)",
                label: s.label,
                arr: said(arr),
                dep: max(said(dep), said(arr)),
                aimedArr: minute(arr),
                aimedDep: minute(dep),
                live: true,
                pos: line.at(s.at),
                quay: s.id
            )
        }
        let kLine = Fx.line(name, category: category, mode: mode), all = stops.indices.map { $0 }
        var leg = Town.ride(
            id,
            call(from, 0),
            call(to, 0),
            via: all[(from + 1) ..< to].map { call($0, 0) },
            category: category,
            mode: mode,
            path: Array(way[Int(at[from]) ... Int(at[to])]),
            pathAt: at[from ... to].map { $0 - at[from] }
        )
        leg.ride.line = kLine
        let path = Polyline.encode(way), date = leg.ride.serviceDate, trip = leg.ride.tripID
        let out = Run(leg: leg, real: r, id: "\(trip)|\(date)", length: length, from: from, to: to) { now in
            var x = Kante_V1_Trip()
            (x.tripID, x.serviceDate, x.line, x.path, x.pathAt) = (trip, date, kLine, path, at)
            x.calls = all.map { call($0, now) }
            // (the engine hears of a stop a little after)
            let seen = r.dep.lastIndex { $0 < now - 12 }
            x.live = seen == nil ? .predicted : .observed
            x.liveInfo.state = x.live
            if let seen {
                x.liveInfo.observedSeq = UInt32(seen + 1)
                x.liveInfo.observedKind = .dep
                x.liveInfo.ageS = Int32(now - r.dep[seen])
            }
            return x
        }
        runs.append(out)
        return out
    }
    /// The vehicles that go here too, theirs not: they are seen, and never followed.
    func others(_ r: Run) {
        if !runs.contains(where: { $0.id == r.id }) { runs.append(r) }
    }

    // MARK: What the phone feels

    func add(_ e: TripReplay.Event, at x: Double) {
        events.append((x, e))
    }

    private func fix(_ p: CLLocationCoordinate2D, speed: Double, course: Double?) {
        let acc = accuracy.lowerBound + (accuracy.upperBound - accuracy.lowerBound) * dice.share()
        (off.e, off.n) = (off.e * 0.96 + dice.bell(0.14 * acc), off.n * 0.96 + dice.bell(0.14 * acc))
        guard !isBlind else { return }
        let v = max(0, speed < 0.2 ? abs(dice.bell(0.1)) : speed + dice.bell(0.3))
        add(.fix(LiveFix(
            coordinate: LiveGeo.offset(p, east: off.e + dice.bell(0.7), north: off.n + dice.bell(0.7)), accuracy: acc,
            time: t * 1000, speed: v,
            course: v > 1 ? course.map { LiveGeo.norm($0 + dice.bell(6)) } : nil, speedAccuracy: 0.5
        )), at: t + 0.2 + 0.3 * dice.share())
    }
    private func step(_ v: Double) {
        stepped += v / 0.72
        if Int(stepped) != steps { steps = Int(stepped) }
        add(.steps(steps, up: nil, isRaw: true), at: t + 0.1)
    }
    private func part(_ what: TripTruth.What, from: Double) {
        if let last = truth.parts.last, last.what == what,
           abs(last.to - from) < 0.01 { truth.parts[truth.parts.count - 1].to = t }
        else { truth.parts.append(.init(from: from, to: t, what: what)) }
    }
    private(set) var at = Town.at(0, 0)

    /// On foot along these points.
    func walk(_ pts: [CLLocationCoordinate2D], speed: Double = 1.3, _ what: TripTruth.What = .walks) {
        let line = RideLine(pts), from = t
        var s = 0.0
        while s < line.length {
            at = line.at(s)
            fix(at, speed: speed, course: line.course(s))
            step(speed)
            s += speed; t += 1
        }
        at = line.at(line.length)
        part(what, from: from)
    }
    func stand(until: Double, _ what: TripTruth.What) {
        let from = t
        while t < until { fix(at, speed: 0, course: nil); step(0); t += 1 }
        part(what, from: from)
    }
    /// In it from its door at the stop until it stands at `to` (else where the plan says), and `off` seconds more until they are out.
    func ride(_ r: Run, _ n: Int, to: Int? = nil, seat: Double = 0, blind: [ClosedRange<Double>] = [],
              off: Double = 7)
    {
        let line = r.real.line, from = t, to = to ?? r.to
        let ends = r.real.arr[to] + off
        while t < ends {
            let s = min(line.length, max(0, r.real.at(t) + seat)), was = isBlind
            isBlind = was || blind.contains { $0.contains(s) }
            at = line.at(s)
            fix(at, speed: r.real.speed(t), course: line.course(s))
            isBlind = was
            step(0)
            t += 1
        }
        part(.rides(n), from: from)
        truth.rides[n] = .init(
            vehicle: r.id,
            rolls: r.leaves,
            stands: r.real.arr[to],
            leaves: t,
            lastStop: to > r.from + 1 ? r.real.dep[to - 1] : nil
        )
        let was = truth.speed
        truth.speed = { x in x >= from && x < ends ? r.real.speed(x) : was(x) }
    }
    /// It stands somewhere else on the platform.
    func moveTo(_ p: CLLocationCoordinate2D) {
        at = p
    }
    /// The clock goes on elsewhere (in a station's model).
    func passed(until x: Double, at p: CLLocationCoordinate2D, _ what: TripTruth.What) {
        let from = t
        (t, at) = (x, p)
        part(what, from: from)
    }

    // MARK: Gone through

    /// - Parameter noted: what else is asked of it before it goes
    func replay(_ plan: TripReplay.Plan, _ noted: (inout TripReplay) -> Void = { _ in }) async -> TripReplay {
        var all: [(t: Double, what: TripReplay.Event)] = [], r = TripReplay(), x = start
        all += runs.map { (start, .live($0.trip(start))) }
        all.append((start, .start(plan)))
        while x < t {
            for v in runs { all.append((x, .live(v.trip(x)))) }
            all.append((x + 3, .near(runs.compactMap { v in
                let k = v.trip(x)
                return OwnRides.Told(
                    id: v.id,
                    length: v.length,
                    says: [(0, OwnPlan.hops(k.calls, Polyline.decode(k.path), k.pathAt.map(Int.init), k.line))]
                )
                .near(x)
            })))
            x += 15
        }
        all += events
        noted(&r)
        // (what comes at the same moment stays in its order)
        let sorted = all.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        await r.run(sorted, from: start, to: t)
        return r
    }
}

/// Someone who walks through a station's model with a phone that feels it: turns, steps, the air's pressure, a few bad fixes (as `WalkSim`).
final class MadeStationWalk: FeelsStation {
    let model: Station3D.Model, session: IndoorSession, truth: [WalkSim.Truth], from: Double
    private(set) var fixes: [LiveFix] = []
    private var k = 0, rnd = WalkSim.Random(5), phase = 0.0, heading = 0.0, last: Double?, began = false
    /// They stand still before and after it.
    var ends: Double { from + (truth.last?.t ?? 0) }

    init(_ m: Station3D.Model, _ way: (pts: [Station3D.XYL], edges: [Int]), from: Double) {
        (model, self.from) = (m, from)
        truth = WalkSim(m: m).truth(way.pts, way.edges)
        session = IndoorSession(m, day: "2026-12-08", options: .init(seed: 6))
        var g = SIMD2(0.0, 0.0), r = WalkSim.Random(9)
        for (n, x) in truth.enumerated() where n % 10 == 0 {
            let isUnder = x.p.level < -0.3, acc = isUnder ? 45 + 25 * r.next() : 7 + 8 * r.next()
            g = g * 0.93 + SIMD2(r.gauss(), r.gauss()) * acc * 0.26
            guard !isUnder || r.next() < 0.3 else { continue }
            fixes.append(LiveFix(
                coordinate: m.toCoordinate(x.p.xy + g),
                accuracy: acc,
                time: (from + x.t) * 1000,
                speed: isUnder ? nil : 1.2
            ))
        }
    }
    func reading(_ start: StationStart?, _ t: Double) async -> StationProgress.Reading? {
        if let start { await session.start(level: start.level, at: start.at, key: "walk"); began = true }
        guard began else { return nil }
        await walk(until: t)
        return await session.reading(for: model.key, now: t)
    }

    /// What the phone feels of it until then. (A function of its own: as one with `reading` it is so large that Xcode 26.6, which does not optimise it, has it
    /// jump to a wrong address after the loop. SIGBUS in `aChangeOfPlatformInABigStation`.)
    private func walk(until t: Double) async {
        while k < truth.count, from + truth[k].t <= t {
            let now = truth[k], next = truth[min(k + 1, truth.count - 1)].p, dx = next.x - now.p.x,
                dy = next.y - now.p.y, at = from + now.t
            let isWalking = now.kind != "elevator" && now.kind != "escalator" && hypot(dx, dy) > 0.01
            if isWalking { heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
            let turn = last.map { IndoorFilter.angle(heading, $0) } ?? 0
            last = heading
            for n in 0 ..< 5 {
                phase += isWalking ? 0.02 * (now.kind == "stairs" ? 1.7 : 1.3 / 0.72) : 0
                let up = isWalking ? 3 * sin(2 * .pi * phase) + 0.2 * rnd.gauss() : 0.15 * rnd.gauss()
                await session.moved(
                    t: at + Double(n) * 0.02,
                    gravity: .init(0, 0, -1),
                    acceleration: .init(0, 0, -up / 9.81),
                    rotation: .init(0, 0, -turn / 5 / 0.02 * .pi / 180)
                )
            }
            if k % 5 == 0 {
                await session.compass(
                    (heading + 6 * rnd.gauss() + 720).truncatingRemainder(dividingBy: 360),
                    accuracy: 15,
                    now: at
                )
            }
            if k % 10 == 0 {
                let z = model.z(now.p.level)
                await session.pressure(960 - z / 8.8 + 0.02 * rnd.gauss(), t: at, height: z + 0.12 * rnd.gauss())
                for f in fixes where abs(f.time / 1000 - at) < 0.05 {
                    await session.gps(
                        latitude: f.coordinate.latitude,
                        longitude: f.coordinate.longitude,
                        accuracy: f.accuracy,
                        course: nil,
                        at: at,
                        now: at
                    )
                }
            }
            k += 1
        }
    }

    func climbs(_ at: Station3D.XY, _ t: Double) async {
        await session.climbs(at: at, now: t)
    }

    func climbs(_ at: Station3D.XY, _ t: Double) async {
        await session.climbs(at: at, now: t)
    }
}
