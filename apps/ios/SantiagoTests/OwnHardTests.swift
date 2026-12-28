// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The same rides as bad as a phone, a line and an engine can make them: errors that stay for a minute, cell towers, a fix now and then, a clock that jumps, a line drawn beside the track, trams in traffic, stops on request.
/// With a journey they are to be right all the time; without one a few of them go wrong, and the numbers here say how few (docs/live.md).
struct OwnHardTests {
    struct Other { var id: String, hops: [VehicleHop], length = 200.0, isLive = true }
    /// `lost`: how often they were taken out of the one they sit in, and for how long until the end; `after`: when it was found, from the departure on.
    struct Seen { var after: Double?, wrong = 0.0, wrongs = 0, right = 0.0, lost = 0, without = 0.0, off: [Double] = [],
                      back = 0.0, getOff: Double?
    }
    struct Sum { var name: String, all: [Seen]
        var found: Int { all.filter { $0.after != nil }.count }
        var off: [Double] { all.flatMap(\.off) }
        var lost: Int { all.reduce(0) { $0 + $1.lost } }
        var without: Double { all.reduce(0) { $0 + $1.without } / max(1, all.reduce(0) { $0 + $1.without + $1.right }) }
        var wrong: Int { all.filter { $0.wrong > 0 }.count }
        func say() {
            let took = all.compactMap(\.after), get = all.compactMap(\.getOff)
            let isTrip = name.contains("journey") || name
                .contains("their"); print(
                    "OWN | \(name) | \(found) of \(all.count) | \(whole(share(took, 0.5))) / \(whole(took.max() ?? .nan)) s | \(lost) times, \(Int((without * 100).rounded())) % | \(whole(share(off, 0.5))) / \(whole(share(off, 0.95))) m | \(wrong), longest \(Int(all.map(\.wrong).max() ?? 0)) s |\(get.isEmpty || !isTrip ? "" : " get off \(whole(get.min()!)) … \(whole(get.max()!)) s |")"
                )
        }
    }

    private func answer(_ o: Other, _ t: Double) -> OwnTracker.Near? {
        guard let first = o.hops.first, let last = o.hops.last, t > first.dep - 60,
              t < last.arr + 60 else { return nil }
        let k = o.hops.lastIndex { $0.dep <= t } ?? 0
        var v = o.hops[k]
        let next = o.hops.indices.contains(k + 1) ? o.hops[k + 1] : nil
        if t >= v.arr, let next { v = VehicleHop(
            from: v.to,
            to: v.to,
            dep: next.dep,
            arr: v.arr,
            nextSeq: v.nextSeq,
            mode: v.mode
        ); v.behind = o.hops[k].way } else if k > 0 { v.behind = o.hops[k - 1].way }
        if let next { v.onward = OnwardHop(
            nextSeq: next.nextSeq,
            to: next.to,
            dep: next.dep,
            arr: next.arr,
            way: next.way!
        ) }
        return OwnTracker.Near(id: o.id, hop: v, length: o.length, isLive: o.isLive)
    }

    /// - Parameters:
    ///   - own: the one they sit in; nil: none
    ///   - isBlind: the app is out of sight: nobody tells of the vehicles around
    ///   - jumps: by so much the engine's clock may be another one with each answer (s)
    ///   - starts: the app is opened so long after the departure
    private func replay(
        _ real: RealRide,
        _ phone: RidePhone,
        own: String?,
        among all: [Other],
        plan: String? = nil,
        isSure: Bool = false,
        isBlind: Bool = false,
        jumps: Double = 0,
        starts: Double = -1000,
        seed: Int
    ) -> Seen {
        var dice = Dice(seed), tracker = OwnTracker(), clock = OwnClock(), out = Seen(), next = 0, t = real.from,
            told = -Double.infinity, ahead = 0.0, was: String?, last: Double?
        if let p = all.first(where: { $0.id == plan }) { tracker.plan(.init(
            id: p.id,
            hops: p.hops,
            length: p.length,
            isLive: p.isLive,
            isSure: isSure
        )) }
        let fixes = phone.fixes(of: real, &dice), end = real.arr.last!
        while t < end {
            t += 0.1
            if t < real.dep[0] + starts { while next < fixes.count, fixes[next].comes <= t { next += 1 }; continue }
            if t - told > 15 { told = t; ahead = jumps * dice.share(); if !isBlind { tracker.know(
                all.compactMap { answer($0, t + ahead) },
                at: t + ahead
            ) } }
            let now = clock.now(t + ahead, device: t)
            while next < fixes.count,
                  fixes[next]
                      .comes <= t { var f = fixes[next].fix; f.time += (now - t) * 1000; tracker.take(f); next += 1 }
            let shown = tracker.show(at: now), id = tracker.ride?.id
            defer { was = id }
            if let own, was == own, id != own, t < end - 30 { out.lost += 1 }
            guard let id,
                  let shown else { if own != nil, out.after != nil { out.without += 0.1 }; last = nil; continue }
            if id != own { out.wrong += 0.1; if was != id { out.wrongs += 1 }; last = nil; continue }
            out.right += 0.1
            if out.after == nil { out.after = t - real.dep[0] }
            if let last, !shown.jumped { out.back = max(out.back, last - shown.s) }
            last = shown.s
            if out.getOff == nil, let x = tracker.ride!.times(at: now).last,
               x.arr - now <= 90 { out.getOff = t - (end - 90) }
            if let p = tracker.ride!.way.point(at: shown.s + shown.seat),
               t - real.dep[0] - out.after! > 15
            { out.off.append(LiveGeo.distM(
                p,
                real.line.at(min(real.line.length, max(0, real.at(t) + phone.seat(t))))
            )) }
        }
        return out
    }

    private let line = RideLine.bends(16000), stops: [Double] = [300, 3400, 6100, 10800, 15600]
    private static let rides = 12

    /// Rides of one kind: `phone` makes the phone worse, `more` the rest of it.
    private func rides(
        _ name: String,
        isPlanned: Bool,
        jumps: Double = 0,
        beside: Bool = false,
        stops: [Double]? = nil,
        passes: Set<Int> = [],
        tells: Set<Int> = [],
        late: Double? = nil,
        starts: Double = -1000,
        phone: (inout RidePhone, inout Dice, RealRide) -> Void = { _, _, _ in }
    ) -> Sum {
        let stops = stops ?? self.stops
        let out = (1 ... Self.rides).map { seed in
            var dice = Dice(2100 + seed)
            let real = RealRide(
                line,
                stops: stops,
                passes: passes,
                from: 100_000,
                cruise: 25 + 10 * dice.share(),
                dwell: 30 + 40 * dice.share()
            ), fast = RealRide(
                line.beside(-4.5),
                stops: [0, 15900],
                from: 100_000 + 20 + 160 * dice.share(),
                cruise: 40,
                waits: 1
            )
            let against = RealRide(
                line.beside(-9).back,
                stops: self.stops.map { 16000 - $0 }.reversed(),
                from: 99_900 + 200 * dice.share()
            )
            // (all tracks of the line are drawn beside the real ones)
            let aside = beside ? (dice.share() < 0.5 ? -1 : 1) * (5 + 10 * dice.share()) : 0
            var hops = real.hops(&dice, late: late ?? 50 * (dice.share() - 0.3), on: beside ? line.beside(aside) : nil)
            for k in hops.indices where tells.contains(k + 1) { hops[k].onRequest = true }
            var p = RidePhone(seat: 150 * (dice.share() - 0.5))
            phone(&p, &dice, real)
            return replay(
                real,
                p,
                own: "own",
                among: [
                    Other(id: "own", hops: hops),
                    Other(id: "fast", hops: fast.hops(&dice, on: beside ? fast.line.beside(aside) : nil)),
                    Other(id: "against", hops: against.hops(&dice, on: beside ? against.line.beside(-aside) : nil))
                ],
                plan: isPlanned ? "own" : nil,
                jumps: jumps,
                starts: starts,
                seed: seed
            )
        }
        let sum = Sum(name: "\(name), \(isPlanned ? "journey" : "none")", all: out)
        sum.say()
        return sum
    }
    private func staying(_ p: inout RidePhone, _ dice: inout Dice, _ n: Int = 3) {
        p.stays = (0 ..< n).map { k in (
            from: 90 + 170 * Double(k) + 60 * dice.share(),
            for: 60,
            metres: 60 + 90 * dice.share(),
            to: 360 * dice.share()
        ) }
    }

    @Test(arguments: [true, false]) func errorsThatStay(isPlanned: Bool) {
        let s = rides("Errors of 60 to 150 m for a minute, said to be 20", isPlanned: isPlanned) { p, d, _ in staying(
            &p,
            &d
        ) }
        #expect(s.found == Self.rides && s.lost <= (isPlanned ? 0 : 1) && s.wrong <= (isPlanned ? 0 : 0))
    }
    @Test(arguments: [true, false]) func cellTowers(isPlanned: Bool) {
        let s = rides("Cell towers, 200 to 500 m off, each tenth fix", isPlanned: isPlanned) { p, _, _ in
            p.towers = 0.1
        }
        #expect(s.found == Self.rides && s.lost <= (isPlanned ? 0 : 2) && s.wrong <= (isPlanned ? 0 : 1))
    }
    @Test(arguments: [true, false]) func aFixNowAndThen(isPlanned: Bool) {
        let s = rides("A fix every 5 to 30 s", isPlanned: isPlanned) { p, _, _ in p.every = 5 ... 30 }
        #expect(s.found >= (isPlanned ? Self.rides : Self.rides - 2) && s.lost == 0 && s.wrong == 0)
    }
    @Test(arguments: [true, false]) func noCourseAndSpeed(isPlanned: Bool) {
        let s = rides("No course, no speed", isPlanned: isPlanned) { p, _, _ in p.hasSpeed = false }
        #expect(s.found == Self.rides && s.lost <= (isPlanned ? 0 : 1) && s.wrong <= (isPlanned ? 0 : 1))
    }
    @Test(arguments: [true, false]) func aClockThatJumps(isPlanned: Bool) {
        let s = rides("Fixes up to 4 s late, the clock jumps by up to 2 s", isPlanned: isPlanned, jumps: 2) { p, _, _ in
            p.delay = 0.5 ... 4
        }
        #expect(s.found == Self.rides && s.lost <= (isPlanned ? 0 : 1) && s.wrong <= (isPlanned ? 0 : 1))
    }
    @Test(arguments: [true, false]) func aLineBesideTheTrack(isPlanned: Bool) {
        let s = rides("The line is drawn 5 to 15 m beside the track", isPlanned: isPlanned, beside: true)
        #expect(s.found == Self.rides && s.lost <= (isPlanned ? 1 : 3) && s.wrong <= (isPlanned ? 0 : 2))
    }
    /// Nobody says which ones they are (of 28 December 2026 the engine marks none).
    @Test(arguments: [true, false]) func stopsOnRequest(isPlanned: Bool) {
        let stops: [Double] = [300, 2400, 4100, 6100, 8300, 10800, 13000, 15600]
        for passes in [[2], [2, 4, 5]] as [Set<Int>] {
            let s = rides(
                "\(passes.count) of 6 stops passed, on request",
                isPlanned: isPlanned,
                stops: stops,
                passes: passes
            )
            #expect(s.found == Self.rides && s.lost == 0 && s.wrong <= (isPlanned ? 0 : 1))
        }
    }
    /// Where the engine does say it, going through such a stop says nothing at all.
    @Test func aStopKnownToBeOnRequest() {
        let s = rides(
            "3 of 6 stops passed, known to be on request",
            isPlanned: false,
            stops: [300, 2400, 4100, 6100, 8300, 10800, 13000, 15600],
            passes: [2, 4, 5],
            tells: [2, 4, 5]
        )
        #expect(s.found == Self.rides && s.lost == 0 && s.wrong <= 1)
    }
    @Test(arguments: [true, false]) func whoWalksThroughTheStandingTrain(isPlanned: Bool) {
        let s = rides("Walks 60 m through the standing train", isPlanned: isPlanned) { p, d, r in
            p.seat = -70 + 40 * d.share()
            p.walks = [(from: r.arr[1] + 8, speed: 1.3, for: 46)]
        }
        #expect(s.found == Self.rides && s.lost == 0 && s.wrong == 0)
    }
    @Test(arguments: [true, false]) func allOfIt(isPlanned: Bool) {
        let s = rides("All of it, a fix every 2 to 8 s", isPlanned: isPlanned, jumps: 2, beside: true) { p, d, _ in
            staying(&p, &d, 1)
            (p.towers, p.every, p.delay) = (0.05, 2 ... 8, 0.5 ... 4)
        }
        #expect(s.found == Self.rides && s.lost <= (isPlanned ? 1 : 3) && s.wrong <= (isPlanned ? 0 : 1))
    }

    /// Five minutes late, of which the engine knows nothing, and no signal over the last kilometres: "Get off" comes when it is time.
    @Test func aTunnelBeforeTheirStop() {
        let s = rides("Five minutes late, 6.5 km of tunnel to their stop", isPlanned: true, late: -300) { p, _, _ in
            p.tunnels = [9000 ... 16000]
        }
        #expect(s.lost == 0)
        #expect(s.all.allSatisfy { abs($0.getOff ?? 1000) < 60 })
    }

    // MARK: Trams

    private func tram(_ dice: inout Dice, _ road: RideLine, _ stops: [Double]) -> RealRide {
        // (red lights and queues, each some hundred metres)
        let halts = stride(from: 350.0, to: 5600, by: 420).filter { _ in dice.share() < 0.6 }.map { x in (
            at: x + 120 * dice.share(),
            for: 6 + 35 * dice.share()
        ) }
        return RealRide(
            road,
            stops: stops,
            from: 100_000,
            cruise: 8 + 4 * dice.share(),
            accel: 1,
            brake: 1.1,
            dwell: 18,
            waits: 20,
            halts: halts.filter { h in !stops.contains { abs($0 - h.at) < 45 } }
        )
    }
    private let road = RideLine.bends(6000, swing: 50, every: 1500), tramStops: [Double] = [
        100,
        520,
        980,
        1400,
        1950,
        2400,
        2900,
        3500,
        4050,
        4600,
        5200,
        5800
    ]

    @Test(arguments: [true, false]) func aTramInTraffic(isPlanned: Bool) {
        let s = Sum(name: "A tram in traffic, \(isPlanned ? "journey" : "none")", all: (1 ... Self.rides).map { seed in
            var dice = Dice(3100 + seed)
            let real = tram(&dice, road, tramStops), hops = real.hops(
                &dice,
                off: 25,
                late: -30 * dice.share(),
                beside: 5,
                mode: .tram
            )
            return replay(
                real,
                RidePhone(seat: 30 * (dice.share() - 0.5)),
                own: "own",
                among: [Other(id: "own", hops: hops, length: 42)],
                plan: isPlanned ? "own" : nil,
                seed: seed
            )
        })
        s.say()
        #expect(s.found == Self.rides && s.lost == 0 && s.wrong == 0)
    }
    /// It goes on the rails behind the tram, stands behind it at its stops, and goes on by itself later.
    @Test(arguments: ["car", "bicycle"]) func whoGoesBehindATramIsNotInIt(_ what: String) {
        let s = Sum(name: "A \(what) behind the tram", all: (1 ... 24).map { seed in
            var dice = Dice(3300 + seed)
            let real = tram(&dice, road, tramStops), hops = real.hops(&dice, off: 15, late: 0, beside: 5, mode: .tram)
            let behind = 21 + 6 + 6 * dice.share(), isCar = what == "car"
            // (a car stands behind it each time; a bicycle goes past at every second stop, and comes up from behind again)
            let stands = tramStops.dropFirst().dropLast().enumerated().filter { isCar || $0.offset % 2 == 0 }.map { (
                at: $0.element - behind,
                for: isCar ? 17.0 : 8
            ) }
            let red = stride(from: 700.0, to: 5000, by: 900).map { (
                at: $0 + 60 * dice.share() - behind,
                for: 6 + 15 * dice.share()
            ) }
            let it = RealRide(
                road,
                stops: [70, 5900],
                from: 100_000,
                cruise: isCar ? 10.5 : 6,
                accel: 1.4,
                brake: 1.6,
                waits: 22,
                halts: (stands + red).sorted { $0.at < $1.at }
            )
            return replay(
                it,
                RidePhone(right: isCar ? 0 : 1.5),
                own: nil,
                among: [Other(id: "tram", hops: hops, length: 42)],
                seed: seed
            )
        })
        s.say()
        #expect(s.wrong <= 2)
    }

    // MARK: Beside a railway

    @Test func aCarBesideTheRailway() {
        for isHard in [false, true] {
            let s = Sum(
                name: "A car 9 to 25 m beside the railway\(isHard ? ", bad fixes" : "")",
                all: (1 ... 36).map { seed in
                    var dice = Dice(4300 + seed)
                    let right = 9 + 16 * dice.share(), car = RealRide(
                        line,
                        stops: [200, 15900],
                        from: 100_000,
                        cruise: 20 + 10 * dice.share(),
                        accel: 1.5,
                        brake: 2,
                        waits: 5,
                        halts: dice.share() < 0.5 ? [(at: 5200, for: 20)] : [],
                        slower: [(from: 8000, to: 9000, cruise: 13)]
                    )
                    let train = RealRide(line, stops: stops, from: 100_000 - 40 + 100 * dice.share())
                    var phone = RidePhone(right: right)
                    if isHard { staying(&phone, &dice, 2); (phone.towers, phone.every) = (0.05, 1 ... 4) }
                    return replay(
                        car,
                        phone,
                        own: nil,
                        among: [Other(id: "train", hops: train.hops(&dice))],
                        seed: seed
                    )
                }
            )
            s.say()
            #expect(s.wrong <= 2)
        }
    }

    // MARK: A long way from stop to stop

    /// They sit in a train that goes 45 km without a stop, nobody follows a journey, and others are about: one ten minutes later, and one the other way.
    private func longWay(
        _ name: String,
        stops: [Double] = [300, 3400, 44000],
        halts: @escaping (inout Dice) -> [(at: Double, for: Double)] = { _ in [] },
        slower: @escaping (inout Dice) -> [(from: Double, to: Double, cruise: Double)] = { _ in [] },
        phone: (inout RidePhone) -> Void = { _ in }
    ) -> Sum {
        let line = RideLine.bends(45000)
        let s = Sum(name: "\(name), none", all: (1 ... Self.rides).map { seed in
            var dice = Dice(6100 + seed)
            let real = RealRide(
                line, stops: stops, from: 100_000, cruise: 28 + 8 * dice.share(), halts: halts(&dice),
                slower: slower(&dice)
            )
            let asPlanned = RealRide(line, stops: stops, from: 100_000, cruise: 30), next = RealRide(
                line,
                stops: stops,
                from: 100_600
            )
            let against = RealRide(line.beside(-4.5).back, stops: [1000, 44700], from: 99_500 + 300 * dice.share())
            // (the line is drawn some metres beside its track, as many are)
            let aside = (dice.share() < 0.5 ? -1 : 1) * (5 + 4 * dice.share())
            var p = RidePhone(seat: 100 * (dice.share() - 0.5))
            phone(&p)
            return replay(
                real,
                p,
                own: "own",
                among: [
                    Other(id: "own", hops: asPlanned.hops(&dice, on: line.beside(aside))),
                    Other(id: "next", hops: next.hops(&dice, on: line.beside(aside))),
                    Other(id: "against", hops: against.hops(&dice, on: against.line.beside(-aside)))
                ],
                seed: seed
            )
        })
        s.say()
        return s
    }
    /// The way they go is told ever more surely the longer they go on it: good fixes do not lose it.
    @Test func aLongWayWithoutAStop() {
        for (name, off) in [("45 km without a stop, very good fixes", 3.0 ... 4.0), (
            "45 km without a stop",
            5 ... 12
        )] {
            let s = longWay(name, phone: { $0.accuracy = off })
            #expect(s.found == Self.rides && s.lost == 0 && s.wrong == 0)
        }
    }
    /// Held for two to six minutes where there is no stop: they are still in it.
    @Test func heldOnTheOpenLine() {
        let s = longWay(
            "Held 2 to 6 min on the open line",
            stops: [300, 44000],
            halts: { d in [(at: 15000 + 9000 * d.share(), for: 120 + 240 * d.share())] }
        )
        #expect(s.found == Self.rides && s.lost == 0 && s.wrong == 0)
    }
    /// It goes slowly for a third of a long way: that is no reason to look for it for ten minutes.
    @Test func aLongWayRiddenUnevenly() {
        let s = longWay(
            "A long way, slowly at first",
            stops: [300, 44000],
            slower: { d in [(from: 4500, to: 12000 + 6000 * d.share(), cruise: 12 + 5 * d.share())] }
        )
        // (where the line is drawn beside its track and it goes like nothing the times know, a few stay unknown until the next stop)
        #expect(s.found >= Self.rides - 3 && s.lost == 0 && s.wrong == 0)
        #expect(share(s.all.compactMap(\.after), 0.5) < 240)
    }

    // MARK: Another train of the same line

    /// They took the next one, a quarter of an hour after the train of their journey; `isSure`: the engine has seen that one go, in time.
    @Test func theNextOneOfTheLineIsNotTheirs() {
        for (isSure, isBlind) in [(true, false), (true, true), (false, false)] {
            let s = Sum(
                name: "In the next train of the line, \(isSure ? "theirs was seen in time" : "nobody knows of theirs")\(isBlind ? ", out of sight" : "")",
                all: (1 ... Self.rides).map { seed in
                    var dice = Dice(5100 + seed)
                    let real = RealRide(line, stops: stops, from: 100_000), planned = RealRide(
                        line,
                        stops: stops,
                        from: 99_100
                    )
                    let all = [
                        Other(id: "planned", hops: planned.hops(&dice), isLive: isSure),
                        Other(id: "own", hops: real.hops(&dice))
                    ]
                    return replay(
                        real,
                        RidePhone(seat: 40),
                        own: "own",
                        among: all,
                        plan: "planned",
                        isSure: isSure,
                        isBlind: isBlind,
                        seed: seed
                    )
                }
            )
            s.say()
            #expect(s.wrong <= (isSure ? 0 : 1))
            #expect(isBlind || s.found == Self.rides)
        }
    }
    /// The train of their journey really is twenty minutes late, and the engine has nothing but its timetable; the next one, half an hour after it, is on its way too.
    @Test func theirsIsFoundThoughItIsVeryLate() {
        for isBlind in [false, true] {
            let s = Sum(
                name: "Theirs is 20 min late, and nobody knows\(isBlind ? ", out of sight" : "")",
                all: (1 ... Self.rides).map { seed in
                    var dice = Dice(5300 + seed)
                    let real = RealRide(line, stops: stops, from: 100_000), after = RealRide(
                        line,
                        stops: stops,
                        from: 100_600
                    )
                    return replay(
                        real,
                        RidePhone(seat: 40),
                        own: "own",
                        among: [
                            Other(id: "own", hops: real.hops(&dice, late: -1200), isLive: false),
                            Other(id: "after", hops: after.hops(&dice))
                        ],
                        plan: "own",
                        isBlind: isBlind,
                        seed: seed
                    )
                }
            )
            s.say()
            #expect(s.found == Self.rides && s.lost == 0 && s.wrong == 0)
        }
    }

    /// A line that comes back over itself in a spiral: after a gap the phone is on the loop it has come to, not on the one over it.
    @Test func aSpiralAfterATunnel() {
        var points = [CLLocationCoordinate2D(latitude: 46.6, longitude: 9.8)], c = 0.0
        for k in 0 ..< 560 {
            // straight on, once and a half around with 300 m of radius, straight on
            if k > 160, k < 160 + 189 { c += 25 / 300 * 180 / .pi / 1.0 * 1.0 }
            points.append(LiveGeo.offset(points.last!, east: 25 * sin(c * .pi / 180), north: 25 * cos(c * .pi / 180)))
        }
        let line = RideLine(points), stops = [200.0, line.length - 200]
        let s = Sum(name: "A spiral, tunnels in it", all: (1 ... Self.rides).map { seed in
            var dice = Dice(6100 + seed)
            let real = RealRide(line, stops: stops, from: 100_000, cruise: 14 + 6 * dice.share()),
                a = 4000 + 1500 * dice.share()
            return replay(
                real,
                RidePhone(tunnels: [a ... (a + 700), (a + 1500) ... (a + 2300)]),
                own: "own",
                among: [Other(id: "own", hops: real.hops(&dice, off: 20, late: -60 * dice.share()), length: 120)],
                plan: "own",
                seed: seed
            )
        })
        s.say()
        #expect(s.found == Self.rides && s.lost == 0)
        #expect(share(s.off, 0.95) < 120)
    }
}
