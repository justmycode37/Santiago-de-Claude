// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// A ride drawn at random, all of it: the line and its stops, what the train does and what the engine thinks of it, who sits where in it, what the phone makes of that, and what comes after it. The same number makes the same ride on every machine.
nonisolated struct OwnRides: Sendable {
    /// One vehicle as it really goes: leg after leg, between those it turns round.
    struct Real: Sendable {
        var id: String, legs: [RealRide], length: Double, seat = 0.0
        /// The metres where it stands on the open line, or goes slower than the timetable reckons, by leg.
        var trouble: [[ClosedRange<Double>]] = []
        /// When it is at its stops, by their number in the trip (from 0 on).
        var arr: [Double] {
            legs.enumerated().flatMap { $0.offset == 0 ? $0.element.arr : Array($0.element.arr.dropFirst()) }
        }
        var dep: [Double] { legs.enumerated().flatMap { l in Array(l.element.dep.prefix(l.element.stops.count - 1)) } }
        func leg(_ t: Double) -> Int {
            legs.lastIndex { $0.from <= t } ?? 0
        }
        /// Metres ahead of the middle, on the leg it is on; who sat in front sits at the back after a turn.
        func ahead(_ n: Int, _ seat: Double) -> Double {
            n % 2 == 0 ? seat : -seat
        }
        func place(_ t: Double, seat: Double,
                   right: Double = 0) -> (at: CLLocationCoordinate2D, speed: Double, course: Double)
        {
            let n = leg(t), r = legs[n], s = r.at(t) + ahead(n, seat)
            return (r.line.beyond(s, right: right), r.speed(t), r.line.course(min(max(0, s), r.line.length)))
        }
        /// It stands on the open line, or something of the kind lies before its next stop.
        func isTroubled(_ t: Double) -> Bool {
            let n = leg(t), r = legs[n], s = r.at(t)
            guard trouble.indices.contains(n), let next = r.stops.first(where: { $0 > s + 0.5 }) else { return false }
            return trouble[n].contains { $0.upperBound > s - 1 && $0.lowerBound < next }
        }
    }
    /// What the engine says of a vehicle, from a moment on.
    struct Told: Sendable {
        var id: String, length: Double, isLive = true, says: [(from: Double, hops: [VehicleHop])]
        func hops(_ t: Double) -> [VehicleHop] {
            (says.last { $0.from <= t } ?? says[0]).hops
        }
        /// As the answer for the map has it.
        func near(_ t: Double) -> OwnTracker.Near? {
            let hops = hops(t)
            guard let first = hops.first, let last = hops.last, t > first.dep - 300,
                  t < last.arr + 60 else { return nil }
            let k = hops.lastIndex { $0.dep <= t } ?? 0
            var v = hops[k]
            let next = hops.indices.contains(k + 1) ? hops[k + 1] : nil
            if t < first.dep { v = VehicleHop(
                from: v.from,
                to: v.from,
                dep: v.dep,
                arr: v.dep,
                nextSeq: v.nextSeq - 1,
                onward: OnwardHop(nextSeq: v.nextSeq, to: v.to, dep: v.dep, arr: v.arr, way: v.way!),
                mode: v.mode
            ); return .init(id: id, hop: v, length: length, isLive: isLive) }
            if t >= v.arr, let next { v = VehicleHop(
                from: v.to,
                to: v.to,
                dep: next.dep,
                arr: v.arr,
                nextSeq: v.nextSeq,
                mode: v.mode
            ); v.behind = hops[k].way } else if k > 0 { v.behind = hops[k - 1].way }
            if let next { v.onward = OnwardHop(
                nextSeq: next.nextSeq,
                to: next.to,
                dep: next.dep,
                arr: next.arr,
                way: next.way!
            ) }
            return .init(id: id, hop: v, length: length, isLive: isLive)
        }
    }
    /// What they do, one after the other.
    enum Does: Sendable { case rides(Real), walks([(t: Double, at: CLLocationCoordinate2D)]), drives(
        RealRide,
        right: Double
    ) }

    let seed: Int
    /// What was drawn, in words.
    private(set) var words: [String] = []
    private(set) var parts: [(from: Double, does: Does)] = []
    private(set) var told: [Told] = []
    private(set) var plans: [(t: Double, id: String, isSure: Bool, to: Int?)] = []
    private(set) var fixes: [(comes: Double, fix: LiveFix)] = []
    private(set) var isBlind = false, jumps = 0.0, opens = 0.0, end = 0.0
    /// Two that go as one for a while: until when.
    private(set) var twin: (id: String, until: Double)?
    /// The vehicle they sit in first.
    private(set) var own: Real?
    private(set) var accuracy = 5.0 ... 12.0
    var hasJourney: Bool { !plans.isEmpty }

    /// The one they are in, and as it really goes.
    func truth(_ t: Double) -> Real? {
        if case .rides(let r)? = parts.last(where: { $0.from <= t })?.does { r }
        else { nil }
    }
    func place(_ t: Double) -> (at: CLLocationCoordinate2D, speed: Double, course: Double) {
        switch (parts.last { $0.from <= t } ?? parts[0]).does {
        case .rides(let r): return r.place(t, seat: r.seat)
        case .drives(let r, let right): let s = r.at(t); return (
                r.line.beyond(s, right: right),
                r.speed(t),
                r.line.course(s)
            )
        case .walks(let p):
            guard let k = p.lastIndex(where: { $0.t <= t }), k + 1 < p.count, case let a = p[k], case let b = p[k + 1],
                  b.t > a.t
            else { return (
                (p.last { $0.t <= t } ?? p[0]).at,
                0,
                0
            ) }
            let u = (t - a.t) / (b.t - a.t), v = LiveGeo.xy(b.at, from: a.at)
            return (
                LiveGeo.offset(a.at, east: v.x * u, north: v.y * u),
                hypot(v.x, v.y) / (b.t - a.t),
                LiveGeo.bearing(a.at, b.at)
            )
        }
    }

    // MARK: How it is drawn

    /// - Parameter isRider: false: they go by car or bicycle on the road beside it, whatever is drawn
    init(_ seed: Int, isRider only: Bool? = nil) {
        self.seed = seed
        var d = Dice(70_000 + seed)
        for _ in 0 ..< 8 { _ = d.next() }
        let zero = 100_000.0, x = d.share(),
            mode: Kante_V1_Mode = x < 0.68 ? .rail : x < 0.80 ? .tram : x < 0.94 ? .bus : .boat, isRail = mode == .rail,
            drawn = d.is(0.9), isRider = only ?? drawn
        words.append(isRider ? "\(mode)" : "nobody's")

        // The line, its stops, and what the train does.
        let hops = isRail ? d.whole(1, 5) : mode == .boat ? d.whole(1, 3) : d.whole(4, 14)
        var lengths: [Double] = [], room = isRail ? 60_000.0 : 14_000
        for _ in 0 ..< hops {
            let m = isRail ? d.evenly(1000, 50_000) : mode == .boat ? d.evenly(1500, 7000) : d.evenly(
                mode == .tram ? 280 : 300,
                mode == .tram ? 1000 : 2500
            )
            if m <= room || lengths.isEmpty { lengths.append(min(m, room)); room -= m }
        }
        let turn = isRail && lengths.count > 1 && d.is(0.18) ? d.whole(1, lengths.count - 1) : nil
        let length = isRail ? d.within(50, 400) : mode == .boat ? d.within(25, 70) : mode == .tram ? d
            .within(25, 43) : d.within(
                10,
                18
            )
        let thought = !isRail || d.is(0.45) ? length : [length / 2, min(400, length * 2), d.within(50, 400)][d.whole(
            0,
            2
        )]
        if abs(thought - length) > 30 { words.append("thought \(whole(thought)) of \(whole(length)) m") }
        if turn != nil { words.append("turns") }
        let cruise = isRail ? d.within(15, 42) : mode == .boat ? d.within(5, 8) : mode == .tram ? d.within(7, 14) : d
            .within(
                8,
                20
            )
        var legs: [RealRide] = [], trouble: [[ClosedRange<Double>]] = [], t = zero, dwells: [Double] = []
        let punctual = d.share(),
            late = punctual < 0.55 ? d.within(-20, 20) : punctual < 0.88 ? -d.evenly(20, 120) : -d.evenly(
                120,
                420
            )
        let isUneven = d.is(isRail ? 0.45 : 0.8), hasHolds = d.is(isRail ? 0.35 : 0.7),
            knowsAfter = d.is(0.7) ? d.within(
                30,
                180
            ) : nil
        // (one that is late stands no longer than it has to)
        let hurries = late < -60 || hasHolds && knowsAfter == nil
        func dwell(_ d: inout Dice) -> Double {
            isRail ? d.evenly(20, hurries ? 80 : 360) : mode == .boat ? d.evenly(
                60,
                hurries ? 120 : 360
            ) : d.evenly(10, 60)
        }
        // (nobody wanted some stops, and the engine does not say that they are on request)
        let skips = mode == .bus ? 0.15 : mode == .tram ? 0.05 : isRail && d.is(0.1) ? 0.3 : 0
        let out = Array(lengths[..<(turn ?? lengths.count)]), back = turn.map { Array(lengths[$0...]) }
        let first = RideLine.wanders(out.reduce(900, +), &d, bend: isRail ? 400 : mode == .boat ? 900 : 60)
        func leg(_ line: RideLine, _ lengths: [Double], waits: Double, _ d: inout Dice) {
            var stops = [450.0], passes: Set<Int> = [], holds: [(at: Double, for: Double)] = [], slower: [(
                from: Double,
                to: Double,
                cruise: Double
            )] = [], waited: [Int: Double] = [:]
            for m in lengths {
                let a = stops.last!, b = a + m
                stops.append(b)
                waited[stops.count - 1] = dwell(&d)
                if stops.count <= lengths.count,
                   d.is(skips) { passes.insert(stops.count - 1); waited[stops.count - 1] = 0 }
                if hasHolds, m > 500, d.is(isRail ? 0.5 : 0.7) { holds.append((
                    d.within(a + 200, b - 200),
                    isRail ? d.evenly(20, 360) : d.evenly(5, 60)
                )) }
                if isUneven, m > 900, d.is(0.7) { let from = d.within(a, b - 400); slower.append((
                    from,
                    min(b, from + d.within(0.1, 0.6) * m),
                    max(3.2, cruise * d.within(0.3, 0.75))
                )) }
            }
            let accel = isRail ? d.within(0.35, 0.9) : mode == .boat ? 0.15 : d.within(0.8, 1.2)
            legs.append(RealRide(
                line,
                stops: stops,
                passes: passes,
                from: t,
                cruise: cruise,
                accel: accel,
                brake: accel * d.within(0.9, 1.3),
                dwells: waited,
                waits: waits,
                halts: holds,
                slower: slower
            ))
            trouble.append(holds.map { $0.at - 30 ... $0.at + 5 } + slower.map { $0.from ... $0.to })
            dwells += (1 ..< stops.count).map { waited[$0]! }
        }
        leg(first, out, waits: d.within(30, 240), &d)
        if let back {
            t = legs[0].arr.last!
            leg(
                first.returns(at: 450 + out.reduce(0, +), &d, metres: back.reduce(900, +)),
                back,
                waits: d.evenly(100, hurries ? 160 : 420),
                &d
            )
        }
        if hasHolds { words.append("held") }
        if isUneven { words.append("uneven") }
        if skips > 0.1, isRail { words.append("on request") }
        var real = Real(id: "own", legs: legs, length: length, trouble: trouble)
        real.seat = length * d.within(-0.47, 0.47)

        // What the engine makes of it.
        let aside = isRail && d.is(0.3) ? d.sign() * d.within(3, 10) : d.sign() * d.within(0, mode == .boat ? 50 : 2),
            isLive = d.is(0.8), off = d.within(
                1,
                9
            )
        if late < -100 { words.append("\(whole(-late)) s late") }
        if abs(aside) > 3 { words.append("drawn \(whole(abs(aside))) m beside") }
        told.append(Self.tell(
            "own",
            real,
            thought,
            mode,
            aside: aside,
            late: late,
            off: off,
            isLive: isLive,
            marks: isRail ? 30 : 6,
            knowsAfter: knowsAfter,
            &d
        ))
        let stops = real.arr.count, train = real

        // Others.
        if isRail {
            if d.is(0.5) {
                let a = legs[0], total = a.line.length, n = d.whole(1, 3), at = ([450] + (0 ..< n).map { _ in d.within(
                    1000,
                    max(1001, total - 500)
                ) } + [total - 450]).sorted()
                let some = at.enumerated().filter { $0.offset == 0 || $0.element - at[$0.offset - 1] > 700 }
                    .map(\.element)
                let from = d.within(zero - 900, a.arr.last!)
                if some.count > 1 { others(
                    &d,
                    "against",
                    RealRide(
                        a.line.beside(-d.within(4, 8)).back,
                        stops: some.map { total - $0 }.reversed(),
                        from: from,
                        cruise: d.within(20, 40)
                    )
                ) }
            }
            if d.is(0.4) {
                // (on the next track, the same way, about when theirs goes)
                let a = legs[0], isFast = d.is(0.5), k = isFast ? [a.stops[0], a.stops.last!] : a.stops
                others(
                    &d,
                    "beside",
                    RealRide(
                        a.line.beside(d.sign() * d.within(4, 8)),
                        stops: k,
                        from: a.dep[0] - 60 + d.within(-60, 180),
                        cruise: cruise * d.within(0.8, 1.4),
                        dwell: d.within(20, 90),
                        waits: 50
                    )
                )
                words.append("one beside it")
            }
            if d.is(0.35) {
                let a = legs[0], by = d.sign() * d.within(480, 1200)
                others(
                    &d,
                    "next",
                    RealRide(
                        a.line,
                        stops: a.stops,
                        from: a.from + by,
                        cruise: cruise,
                        dwell: d.within(20, 60),
                        waits: d.within(20, 200)
                    )
                )
                words.append("the next of the line")
            }
            if isRider, stops > 2, turn == nil, d.is(0.14) {
                // (coupled, with a number of its own: they part at some stop, or never)
                let until = d.is(0.5) ? d.whole(1, stops - 2) : stops - 1
                var other = told[0]
                other.id = "twin"
                if until < stops - 1 { let from = told[0].says[0].hops[until].from, way = RideLine.wanders(
                    6000,
                    &d,
                    bend: 400,
                    from: from
                ); other.says = other.says.map { s in (
                    s.from,
                    Array(s.hops[..<until]) + [Self.hop(
                        way,
                        0,
                        6000,
                        dep: s.hops[until].dep + 40,
                        arr: s.hops[until].dep + 400,
                        seq: until + 1,
                        mode
                    )]
                ) } }
                told.append(other)
                twin = ("twin", until < stops - 1 ? real.dep[until] + 40 : .infinity)
                words.append("coupled")
            }
        } else if d.is(0.3) {
            let a = legs[0]
            others(
                &d,
                "next",
                RealRide(
                    a.line,
                    stops: a.stops,
                    from: a.from + d.sign() * d.within(240, 600),
                    cruise: cruise,
                    dwell: 15,
                    waits: 30
                ),
                mode
            )
        }

        // What they do.
        var last = zero, offAt = stops - 1
        if !isRider {
            // (on the road, by car or bicycle)
            let a = legs[0], isCar = d.is(0.7), right = d.sign() * d.within(9, 40),
                goes = isCar ? d.within(12, 32) : d.within(
                    4,
                    8
                )
            let lights = stride(from: 900.0, to: a.line.length - 600, by: 2500).filter { _ in d.is(0.4) }.map { (
                at: $0 + 900 * d.share(),
                for: d.within(10, 60)
            ) }
            let car = RealRide(
                a.line,
                stops: [100, a.line.length - 100],
                from: a.dep[0] + d.within(-60, 60),
                cruise: goes,
                accel: 1.4,
                brake: 1.8,
                waits: 5,
                halts: lights
            )
            parts = [(car.from, .drives(car, right: right))]
            words.append(isCar ? "a car \(whole(abs(right))) m beside" : "a bicycle beside")
            (opens, last) = (car.from, car.arr.last!)
        } else {
            own = real
            parts = [(zero, .rides(real))]
            last = real.arr.last! + 20
            opens = d.is(0.7) ? zero : d.within(zero, real.arr.last! - 60)
            let after = d.share(), k = Self.stop(after < 0.45 ? stops - 1 : d.whole(1, stops - 1), dwells),
                leaves = real.arr[k] + d.within(
                    6,
                    min(25, dwells[k - 1] - 2)
                )
            offAt = k
            if after >= 0.45 {
                let n = real.leg(leaves - 1), l = real.legs[n], s = l.at(leaves) + real.ahead(n, real.seat),
                    side = d.sign(), line = l.line
                opens = min(opens, max(zero, real.dep[k - 1] - 5))
                func pace(_ from: CLLocationCoordinate2D, _ to: CLLocationCoordinate2D,
                          _ v: Double) -> Double
                {
                    LiveGeo.distM(
                        from,
                        to
                    ) / v
                }
                var walk: [(t: Double, at: CLLocationCoordinate2D)] = [(leaves, line.beyond(s, right: side * 2.5))]
                func go(_ to: CLLocationCoordinate2D, _ v: Double) {
                    walk.append((
                        walk.last!.t + max(0.5, pace(walk.last!.at, to, v)),
                        to
                    ))
                }
                func wait(_ s: Double) {
                    walk.append((walk.last!.t + s, walk.last!.at))
                }
                if after < 0.65, isRail || mode == .tram, k < stops {
                    // Into another one across the platform.
                    let gap = d.within(7, 13), sits = d.within(-0.4, 0.4), long = d.within(60, 400),
                        way = line.beside(side * gap),
                        isSame = d.is(0.5) && k < l.stops.count - 1 && n == legs.count - 1
                    let to = isSame ? way : way.leaves(
                        after: l.at(leaves) + d.within(500, 3000),
                        from: l.at(leaves) - 400,
                        &d,
                        metres: 12_000
                    ), at = isSame ? l.at(leaves) : 400, m = d.evenly(1000, 9000)
                    let goes = max(
                        leaves + 40,
                        (real.dep.indices.contains(k) ? real.dep[k] : leaves + 60) + d.within(-30, 300)
                    ), total = min(to.length - 300, at + m)
                    if total > at + 700 {
                        let b = RealRide(
                            to,
                            stops: d.is(0.6) && total - at > 2500 ? [at, (at + total) / 2, total] : [at, total],
                            from: goes - 90,
                            cruise: isRail ? d.within(15, 38) : 11,
                            dwell: d.within(20, 80),
                            waits: 90
                        )
                        var other = Real(id: "after", legs: [b], length: long, trouble: [[]])
                        other.seat = long * sits
                        go(b.line.beyond(b.at(leaves + 15) + min(max(other.seat, -long / 2), long / 2), right: 0), 1.6)
                        parts += [(leaves, .walks(walk)), (min(goes - 2, walk.last!.t), .rides(other))]
                        told.append(Self.tell(
                            "after",
                            other,
                            long,
                            mode,
                            aside: 0,
                            late: d.within(-90, 10),
                            off: off,
                            isLive: true,
                            marks: 20,
                            knowsAfter: nil,
                            &d
                        ))
                        words.append("changes at \(k)")
                        last = b.arr.last! + 20
                    }
                }
                if parts.count == 1 {
                    // On foot: along the platform, away from it, and perhaps on by bus.
                    let along = s + d.sign() * d.within(20, 180),
                        c = line.course(min(max(0, s), line.length)) + d.within(
                            60,
                            120
                        ) * d.sign(), rad = c * .pi / 180
                    go(line.beyond(along, right: side * 4), 1.3)
                    let a = walk.last!.at, far = d.within(60, 350)
                    go(LiveGeo.offset(a, east: far * sin(rad), north: far * cos(rad)), d.within(1, 1.6))
                    parts.append((leaves, .walks(walk)))
                    if d.is(0.5) {
                        wait(d.within(5, 240))
                        let road = RideLine.wanders(6000, &d, bend: 60, from: walk.last!.at), at = stride(
                            from: 0.0,
                            to: 5000,
                            by: 1
                        ).reduce(into: [0.0]) { a, _ in if a.last! < 4500 { a.append(a.last! + d.within(300, 900)) } }
                        let bus = RealRide(
                            road,
                            stops: at,
                            from: walk.last!.t,
                            cruise: d.within(8, 15),
                            accel: 1,
                            brake: 1.1,
                            dwell: d.within(8, 20),
                            waits: d.within(5, 60)
                        ), isKnown = d.is(0.5)
                        parts[1].does = .walks(walk)
                        if isKnown {
                            let it = Real(id: "bus", legs: [bus], length: 12, trouble: [[]])
                            parts.append((bus.from, .rides(it)))
                            told.append(Self.tell(
                                "bus",
                                it,
                                12,
                                .bus,
                                aside: 0,
                                late: d.within(-60, 10),
                                off: off,
                                isLive: true,
                                marks: 5,
                                knowsAfter: nil,
                                &d
                            ))
                        } else { parts.append((bus.from, .drives(bus, right: 0))) }
                        last = bus.arr.last!
                        words.append("gets off at \(k), then \(isKnown ? "a bus" : "a car")")
                    } else {
                        wait(300); parts[1].does = .walks(walk); last = walk.last!.t; words
                            .append("gets off at \(k), on foot")
                    }
                }
            }
        }
        end = last

        // The journey.
        if isRider, d.is(0.5) {
            let isSure = isLive && d.is(0.5)
            plans = [(zero, "own", isSure, d.is(0.85) ? offAt : nil)]
            if let b = parts
                .first(where: { if case .rides(let r) = $0.does { r.id == "after" } else { false } })
            { plans.append((
                d.within(parts[1].from + 5, b.from + 90),
                "after",
                true,
                nil
            )) }
            isBlind = d.is(0.3)
            words.append("journey\(isBlind ? ", out of sight" : "")")
        }

        // The phone.
        let q = d.share(), kind = q < 0.45 ? "good" : q < 0.72 ? "middling" : "rough"
        accuracy = kind == "good" ? 4 ... d.within(7, 14) : kind == "middling" ? 8 ... d.within(15, 28) : d.within(
            16,
            26
        ) ... d.within(28, 45)
        words.append("\(kind) fixes")
        let e = d.share(), every = e < 0.65 ? 1.0 ... 1.0 : e < 0.88 ? 2.0 ... 8 : 5.0 ... 30, hasSpeed = d.is(0.92),
            hasCourse = d.is(0.92), towers = d.is(0.12) ? 0.05 : 0, delay = d.is(0.8) ? 0.3 ... 1.5 : 0.5 ... 4.0
        jumps = d.is(0.5) ? 0 : d.within(0, 2)
        if every.upperBound > 10 { words.append("few") }
        if !hasSpeed { words.append("no speed") }
        if towers > 0 { words.append("towers") }
        let stays = d.is(0.15) ? (0 ..< d.whole(1, 3)).map { _ in (
            from: d.within(zero, last),
            for: d.within(20, 70),
            metres: d.within(50, 150),
            to: d.within(0, 2 * .pi)
        ) } : []
        if !stays.isEmpty { words.append("errors that stay") }
        // (a gap of time, or a tunnel, which in a train is none that the train stands in for long)
        var gaps = d.is(0.3) ? (0 ..< d.whole(1, 2)).map { _ -> ClosedRange<Double> in let a = d.within(
            zero,
            last
        ); return a ... a + d.evenly(30, 600) } : []
        if isRail, isRider, d.is(0.3) { for (n, l) in legs.enumerated() where d.is(0.7) { let a = d.within(
            500,
            l.line.length - 500
        ), b = min(l.line.length, a + d.evenly(400, 9000)); gaps.append(Self.when(l, a) ... max(
            Self.when(l, a),
            Self.when(l, b)
        )); _ = n } }
        if !gaps.isEmpty { words.append("gaps") }
        fix(
            from: opens,
            every: every,
            hasSpeed: hasSpeed,
            hasCourse: hasCourse,
            towers: towers,
            delay: delay,
            stays: stays,
            gaps: gaps,
            &d
        )

        func others(_ d: inout Dice, _ id: String, _ r: RealRide, _ mode: Kante_V1_Mode = .rail) {
            told.append(Self.tell(
                id,
                Real(id: id, legs: [r], length: 200),
                mode == .rail ? 200 : 20,
                mode,
                aside: d.is(0.5) ? aside : 0,
                late: d.within(-60, 15),
                off: 6,
                isLive: d.is(0.8),
                marks: 20,
                knowsAfter: nil,
                &d
            ))
        }
        _ = train
    }

    /// The first one from there on where it halts.
    private static func stop(_ k: Int,
                             _ dwells: [Double]) -> Int
    {
        (k ... dwells.count).first { dwells[$0 - 1] > 0 } ?? dwells.count
    }
    private static func when(_ r: RealRide,
                             _ s: Double) -> Double
    {
        r.from + Double(r.s.firstIndex { $0 >= s } ?? r.s.count) / 10
    }

    /// - Parameters:
    ///   - late: by so much it thinks it is elsewhere, all along (less than 0: earlier than it is)
    ///   - knowsAfter: so long after a time on the open line it has heard of it; nil: it knows from the beginning
    private static func tell(
        _ id: String,
        _ r: Real,
        _ length: Double,
        _ mode: Kante_V1_Mode,
        aside: Double,
        late: Double,
        off: Double,
        isLive: Bool,
        marks: Double,
        knowsAfter: Double?,
        _ d: inout Dice
    ) -> Told {
        var seq = 0, pieces: [(line: RideLine, a: Double, b: Double)] = []
        for (n, l) in r.legs.enumerated() {
            let line = l.line.beside(n % 2 == 0 ? aside : -aside),
                at = l.stops.enumerated().map { $0.offset == 0 && n > 0 ? $0.element : $0.element + d.within(
                    -marks,
                    marks
                ) }
            for k in 1 ..< at.count { pieces.append((line, at[k - 1], at[k])) }
        }
        let arr = r.arr, dep = r.dep, noise = pieces.map { _ in (d.bell(off), d.bell(off)) }
        func hops(without: (Int, Double) -> Double) -> [VehicleHop] {
            var last = -Double.infinity
            seq = 0
            return pieces.indices.map { k in
                let out = max(last + 8, dep[k] + late + noise[k].0 - without(k, 0)), into = max(
                    out + 20,
                    arr[k + 1] + late + noise[k].1 - without(k, 1)
                )
                last = into
                return hop(pieces[k].line, pieces[k].a, pieces[k].b, dep: out, arr: into, seq: k + 1, mode)
            }
        }
        // (what it was held for on the open line: known only once that has happened)
        var held: [(k: Int, t: Double, for: Double)] = [], n = 0
        for l in r.legs {
            var k = 0
            while k < l.s.count {
                guard l.v[k] == 0,
                      let hop = (1 ..< l.stops.count)
                          .first(where: { l.s[k] > l.stops[$0 - 1] + 1 && l.s[k] < l.stops[$0] - 1 })
                else { k += 1; continue }
                let from = k
                while k < l.s.count, l.v[k] == 0 { k += 1 }
                if k - from > 100 { held.append((n + hop - 1, l.from + Double(k) / 10, Double(k - from) / 10)) }
            }
            n += l.stops.count - 1
        }
        guard !held.isEmpty else { return Told(
            id: id,
            length: length,
            isLive: isLive,
            says: [(-.infinity, hops { _, _ in 0 })]
        ) }
        func known(_ m: Int) -> [VehicleHop] {
            hops { k, i in
                held.dropFirst(m).reduce(0) { $0 + (k > $1.k || k == $1.k && i == 1 ? $1.for : 0) }
            }
        }
        // (it hears of it later, or never: then it goes on as if nothing had been)
        guard let knowsAfter
        else { return Told(id: id, length: length, isLive: isLive, says: [(-.infinity, known(0))]) }
        return Told(
            id: id,
            length: length,
            isLive: isLive,
            says: [(-.infinity, known(0))] + held.indices.map { (held[$0].t + knowsAfter, known($0 + 1)) }
        )
    }

    private static func hop(
        _ line: RideLine,
        _ a: Double,
        _ b: Double,
        dep: Double,
        arr: Double,
        seq: Int,
        _ mode: Kante_V1_Mode
    ) -> VehicleHop {
        let points = [line.at(a)] + zip(line.line.points, line.line.cum)
            .filter { $0.1 * 1000 > a + 1 && $0.1 * 1000 < b - 1 }.map(\.0) + [line.at(b)]
        return VehicleHop(
            from: points[0],
            to: points.last!,
            dep: dep,
            arr: arr,
            nextSeq: seq,
            way: HopWayData(path: Polyline.encode(points, precision: Polyline.hopPrecision)),
            mode: mode
        )
    }

    private mutating func fix(
        from: Double,
        every: ClosedRange<Double>,
        hasSpeed: Bool,
        hasCourse: Bool,
        towers: Double,
        delay: ClosedRange<Double>,
        stays: [(from: Double, for: Double, metres: Double, to: Double)],
        gaps: [ClosedRange<Double>],
        _ d: inout Dice
    ) {
        var t = from + 0.3, e = d.bell(4), n = d.bell(4), rough = 0.0
        while t < end {
            let dt = every.lowerBound + (every.upperBound - every.lowerBound) * d.share() + d.bell(0.02)
            defer { t += dt }
            var acc = d.within(accuracy.lowerBound, accuracy.upperBound)
            // (what it is off changes slowly, and jumps about a little)
            let keeps = exp(-dt / 25), jump = 0.45 * acc * (1 - keeps * keeps).squareRoot()
            e = e * keeps + d.bell(jump); n = n * keeps + d.bell(jump)
            if gaps.contains(where: { $0.contains(t) }) { rough = 3; continue }
            let bad = rough > 0 ? 25.0 : 0, isTower = d.is(towers), x = place(t), y = place(t - 0.4)
            rough -= 1
            var p = LiveGeo.offset(x.at, east: e + d.bell(1 + bad), north: n + d.bell(1 + bad))
            if let s = stays.first(where: { t >= $0.from && t < $0.from + $0.for }) { p = LiveGeo.offset(
                p,
                east: s.metres * sin(s.to),
                north: s.metres * cos(s.to)
            ); acc = 20 }
            if isTower {
                let far = d.within(200, 500), to = 2 * .pi * d.share()
                p = LiveGeo.offset(p, east: far * sin(to), north: far * cos(to))
                acc = d.is(0.3) ? 45 : far
            }
            let has = hasSpeed && !isTower, noise = 0.25 + acc / 60
            fixes.append((
                t + d.within(delay.lowerBound, delay.upperBound),
                LiveFix(
                    coordinate: p,
                    accuracy: acc + bad * 1.5,
                    time: t * 1000,
                    speed: has ? max(0, y.speed < 0.2 ? abs(d.bell(0.08 + acc / 200)) : y.speed + d.bell(noise)) : nil,
                    course: has && hasCourse && y.speed > 1.2 ? LiveGeo.norm(y.course + d.bell(3 + acc / 5)) : nil,
                    speedAccuracy: has ? 0.3 + acc / 60 : nil
                )
            ))
        }
        fixes.sort { $0.comes < $1.comes }
    }
}

nonisolated extension Dice {
    mutating func within(_ a: Double, _ b: Double) -> Double {
        a + (max(a, b) - a) * share()
    }
    /// As many short ones as long ones.
    mutating func evenly(_ a: Double, _ b: Double) -> Double {
        exp(within(log(a), log(b)))
    }
    mutating func whole(_ a: Int, _ b: Int) -> Int {
        a + Int(next() % UInt64(max(1, b - a + 1)))
    }
    mutating func `is`(_ p: Double) -> Bool {
        share() < p
    }
    mutating func sign() -> Double {
        share() < 0.5 ? -1 : 1
    }
}

nonisolated extension RideLine {
    /// Anywhere: straight on, and bends to either side, none narrower than `bend` metres.
    static func wanders(
        _ metres: Double,
        _ d: inout Dice,
        bend: Double,
        from: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.5),
        course: Double? = nil
    ) -> RideLine {
        var out = [from], c = course ?? 360 * d.share(), m = 0.0, left = 0.0, turns = 0.0
        while m < metres - 1 {
            let step = min(20, metres - m)
            if left <= 0 { left = d.evenly(bend * 0.5, bend * 6); turns = d.is(0.4) ? 0 : d.sign() / d.evenly(
                bend,
                bend * 12
            ) }
            c += turns * step * 180 / .pi
            left -= step
            m += step
            out.append(LiveGeo.offset(out.last!, east: sin(c * .pi / 180) * step, north: cos(c * .pi / 180) * step))
        }
        return RideLine(out)
    }
    /// The way back from a stop where the train turns round: beside the way there for a while, then another one. The stop is 450 m from its start.
    func returns(at stop: Double, _ d: inout Dice, metres: Double) -> RideLine {
        let beside = beside(d.sign() * d.within(0, 8) - 0.1), from = min(length, stop + 450), until = max(
            300,
            stop - d.within(600, 4000)
        )
        return RideLine(stride(from: from, to: until, by: -20).map { beside.at($0) }).goesOn(&d, metres: metres)
    }
    /// The same way for a while, then another one.
    func leaves(after: Double, from: Double, _ d: inout Dice, metres: Double) -> RideLine {
        RideLine(stride(from: max(0, from), to: min(length - 50, max(after, from + 200)), by: 20).map { at($0) })
            .goesOn(
                &d,
                metres: metres
            )
    }
    private func goesOn(_ d: inout Dice, metres: Double) -> RideLine {
        let p = line.points
        guard length < metres else { return self }
        return RideLine(p + RideLine.wanders(
            metres - length,
            &d,
            bend: 400,
            from: p.last!,
            course: LiveGeo.bearing(p[p.count - 2], p[p.count - 1])
        ).line.points.dropFirst())
    }
    /// A place on it, or straight on beyond its ends, and so many metres to the right.
    func beyond(_ s: Double, right: Double) -> CLLocationCoordinate2D {
        let inside = min(max(0, s), length), over = s - inside, rad = course(inside) * .pi / 180
        return LiveGeo.offset(
            at(inside),
            east: sin(rad) * over + cos(rad) * right,
            north: cos(rad) * over - sin(rad) * right
        )
    }
}
