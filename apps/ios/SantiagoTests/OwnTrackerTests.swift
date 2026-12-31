// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Which vehicle they are in: rides replayed among others, on lines with several tracks, beside roads, at platforms with a train on each side.
struct OwnTrackerTests {
    private struct Other { var id: String, hops: [VehicleHop], length = 200.0, isLive = true }
    private struct Seen { var found: Double?, wrong = 0.0, right = 0.0, off: [Double] = [] }

    /// What the engine's answer has of one at a time: the hop it is on, the way it came, the one it goes on to.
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

    private func replay(
        _ real: RealRide,
        _ phone: RidePhone,
        own: String?,
        among all: [Other],
        plan: String? = nil,
        until: Double? = nil,
        seed: Int
    ) -> Seen {
        var dice = Dice(seed), tracker = OwnTracker(), out = Seen(), next = 0, t = real.from, told = -Double.infinity
        if let p = all.first(where: { $0.id == plan }) { tracker.plan(.init(id: p.id, hops: p.hops, length: p.length)) }
        let fixes = phone.fixes(of: real, &dice)
        while t < min(real.arr.last!, real.from + (until ?? .infinity)) {
            t += 0.1
            if t - told > 15 { told = t; tracker.know(all.compactMap { answer($0, t) }, at: t) }
            while next < fixes.count, fixes[next].comes <= t { tracker.take(fixes[next].fix); next += 1 }
            let now = tracker.show(at: t)
            guard let id = tracker.ride?.id, let now else { continue }
            if id != own { out.wrong += 0.1; continue }
            out.right += 0.1
            if out.found == nil { out.found = t }
            if let p = tracker.ride!.way.point(at: now.s + now.seat),
               t - out.found! > 15
            { out.off.append(LiveGeo.distM(
                p,
                real.line.at(min(real.line.length, max(0, real.at(t) + phone.seat)))
            )) }
        }
        return out
    }

    private let line = RideLine.bends(16000), stops: [Double] = [300, 3400, 6100, 10800, 15600]

    private func sum(_ name: String, _ all: [(Seen, RealRide)]) {
        let took = all.compactMap { s, r in s.found.map { $0 - r.dep[0] } }, off = all.flatMap(\.0.off)
        print(
            "OWN found \(name): \(took.count) of \(all.count), after \(whole(share(took, 0.5))) / \(whole(took.max() ?? .nan)) s, wrong \(all.filter { $0.0.wrong > 0 }.count) times for \(Int(all.reduce(0) { $0 + $1.0.wrong })) s, off \(whole(share(off, 0.5))) / \(whole(share(off, 0.95))) m"
        )
    }

    /// Two tracks, trains both ways, one that overtakes on a third.
    @Test(arguments: [false, true]) func findsItsTrainAmongOthers(isPlanned: Bool) {
        var all: [(Seen, RealRide)] = []
        for seed in 1 ... 10 {
            var dice = Dice(100 + seed)
            let real = RealRide(line, stops: stops, from: 100_000, cruise: 25 + 10 * dice.share())
            let fast = RealRide(
                line.beside(-4.5),
                stops: [0, 15900],
                from: 100_000 + 20 + 160 * dice.share(),
                cruise: 40,
                waits: 1
            )
            let against = RealRide(
                line.beside(-9).back,
                stops: stops.map { 16000 - $0 }.reversed(),
                from: 99_900 + 200 * dice.share()
            )
            let after = RealRide(line, stops: stops, from: 100_000 + 240, cruise: 30)
            let late = 50 * (dice.share() - 0.3)
            let others = [
                Other(id: "own", hops: real.hops(&dice, off: 12, late: late)),
                Other(id: "fast", hops: fast.hops(&dice)),
                Other(id: "against", hops: against.hops(&dice)),
                Other(id: "after", hops: after.hops(&dice))
            ]
            all.append((
                replay(real, RidePhone(seat: 150 * (dice.share() - 0.5)), own: "own", among: others,
                       plan: isPlanned ? "own" : nil, seed: seed),
                real
            ))
        }
        sum(isPlanned ? "planned" : "among others", all)
        #expect(all.allSatisfy { $0.0.found != nil })
        #expect(all.allSatisfy { $0.0.wrong == 0 })
        #expect(share(all.compactMap { s, r in s.found.map { $0 - r.dep[0] } }, 0.5) < (isPlanned ? 30 : 60))
    }

    /// Three hundred vehicles around, an answer each few seconds: who sits still costs next to nothing, and who goes little.
    @Test func manyAroundCostLittle() {
        let far = RideLine.bends(9000)
        let all = (0 ..< 300).map { n in
            var dice = Dice(n)
            let real = RealRide(far.beside(Double(n % 40) * 8), stops: [300, 8600], from: 100_000),
                hop = real.hops(&dice)[0]
            return OwnTracker.Near(id: "\(n)", hop: hop, length: 40)
        }
        func seconds(_ tracker: inout OwnTracker, _ t: Double, _ all: [OwnTracker.Near]) -> Double {
            let c = ContinuousClock().measure { tracker.know(all, at: t) }
            return Double(c.components.seconds) + Double(c.components.attoseconds) / 1e18
        }
        func goes(_ tracker: inout OwnTracker, _ mps: Double) {
            for k in 0 ..< 60 {
                tracker.take(LiveFix(
                    coordinate: far.at(2000 + mps * Double(k)),
                    accuracy: 6,
                    time: (100_100 + Double(k)) * 1000,
                    speed: mps
                ))
            }
        }
        var still = OwnTracker(), going = OwnTracker()
        goes(&still, 0)
        goes(&going, 12)
        let a = seconds(&still, 100_161, all), b = seconds(&going, 100_161, all), c = seconds(&going, 100_166, all)
        print("OWN know 300: still \(ms(a)), going \(ms(b)), again \(ms(c)) ms")
        // (by how much is what counts: a slow machine is slow at all of it. Rust is told of all of them each time, but their lines are read once.)
        #expect(a < b && c < b)
    }
    private func ms(_ s: Double) -> String {
        String(format: "%.2f", s * 1000)
    }

    /// A car on the road beside the railway, while a train goes the same way.
    @Test func aCarOnTheRoadBesideIsNoTrain() {
        var all: [(Seen, RealRide)] = []
        for seed in 1 ... 12 {
            var dice = Dice(300 + seed)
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
            all.append((
                replay(car, RidePhone(right: right), own: nil, among: [Other(id: "train", hops: train.hops(&dice))],
                       seed: seed),
                car
            ))
        }
        sum("car", all)
        #expect(all.allSatisfy { $0.0.wrong == 0 })
    }

    /// Two trains leave the two edges of a platform at nearly the same time, for the same line and for another one.
    @Test func theTrainAtTheOtherEdgeIsNotTheirs() {
        let fork = RideLine(Array(line.line.points[..<80]) + RideLine.bends(
            12000,
            from: line.line.points[79],
            course: 95,
            swing: 20
        ).line.points.dropFirst())
        var all: [(Seen, RealRide)] = []
        for seed in 1 ... 10 {
            var dice = Dice(500 + seed)
            let real = RealRide(line, stops: stops, from: 100_000), other = RealRide(
                fork.beside(9),
                stops: [300, 5000, 11000],
                from: 100_000 - 25 + 50 * dice.share()
            )
            all.append((
                replay(real, RidePhone(seat: 100 * (dice.share() - 0.5), right: 1), own: "own", among: [
                    Other(id: "own", hops: real.hops(&dice)),
                    Other(id: "other", hops: other.hops(&dice))
                ], seed: seed),
                real
            ))
        }
        sum("two edges", all)
        #expect(all.allSatisfy { $0.0.wrong == 0 && $0.0.found != nil })
    }

    /// Who stands on the platform is in none of the trains that come and go.
    @Test func whoWaitsIsInNone() {
        var wrong = 0.0
        for seed in 1 ... 6 {
            var dice = Dice(700 + seed)
            let train = RealRide(line, stops: stops, from: 100_000), waits = RealRide(
                line,
                stops: [3400, 3401],
                from: 100_000,
                cruise: 0.3,
                waits: 400
            )
            wrong += replay(
                waits,
                RidePhone(right: 4),
                own: nil,
                among: [Other(id: "a", hops: train.hops(&dice))],
                seed: seed
            ).wrong
        }
        #expect(wrong == 0)
    }

    /// A bus and the car behind it: only who stops at its stops is in it.
    @Test func whoStopsWithTheBusIsInIt() {
        let road = RideLine.bends(5000, swing: 60, every: 1200), stops: [Double] = [
            100,
            600,
            1050,
            1700,
            2300,
            3100,
            4000,
            4800
        ]
        var inBus: [(Seen, RealRide)] = [], inCar: [(Seen, RealRide)] = []
        for seed in 1 ... 12 {
            var dice = Dice(900 + seed)
            let bus = RealRide(road, stops: stops, from: 100_000, cruise: 12, accel: 1, brake: 1.1, dwell: 14),
                car = RealRide(
                    road,
                    stops: [50, 4900],
                    from: 100_005 + 20 * dice.share(),
                    cruise: 13,
                    accel: 1.6,
                    brake: 2,
                    halts: [(at: 1300, for: 15), (at: 2700, for: 9)]
                )
            let all = [Other(id: "bus", hops: bus.hops(&dice, off: 10, mode: .bus), length: 18)]
            inBus.append((replay(bus, RidePhone(right: 1.7), own: "bus", among: all, seed: seed), bus))
            inCar.append((replay(car, RidePhone(right: 1.7), own: nil, among: all, seed: seed), car))
        }
        sum("bus", inBus)
        sum("car behind the bus", inCar)
        #expect(inBus.allSatisfy { $0.0.found != nil })
        #expect(inCar.allSatisfy { $0.0.wrong == 0 })
    }

    /// No journey is followed, and the train is a minute and a half behind what the engine says.
    @Test func findsOneThatIsLate() {
        var all: [(Seen, RealRide)] = []
        for seed in 1 ... 10 {
            var dice = Dice(1100 + seed)
            let real = RealRide(line, stops: stops, from: 100_000)
            all.append((
                replay(real, RidePhone(), own: "own", among: [Other(
                    id: "own",
                    hops: real.hops(&dice, off: 10, late: -90)
                )], seed: seed),
                real
            ))
        }
        sum("late", all)
        #expect(all.allSatisfy { $0.0.found != nil })
    }

    /// Of a long way between two stops the engine tells only the part around the vehicle, a later one each time: the train they are in does not end where the first one did.
    @Test func goesOnWhereTheAnswersTellOnlyAPartOfTheWay() throws {
        var dice = Dice(1300), tracker = OwnTracker(), next = 0, off: [Double] = []
        let real = RealRide(line, stops: [300, 15600], from: 100_000),
            whole = try #require(real.hops(&dice, beside: 0).first), way = try #require(whole.way),
            l = try #require(way.path).line
        let fixes = RidePhone(seat: 20).fixes(of: real, &dice)
        var t = real.from, told = -Double.infinity
        while t < real.arr[1] - 30 {
            t += 0.1
            if t - told > 5 {
                told = t
                // (what it thinks is 40 s ahead, and 2 km each way)
                let at = VehicleMotion.wayShare(
                    way.motion,
                    whole.arr - whole.dep,
                    min(1, max(0, (t + 40 - whole.dep) / (whole.arr - whole.dep)))
                ), a = max(0, at - 0.13), b = min(1, at + 0.13)
                var part = whole, w = HopWayData(path: Polyline.encode(
                    l.points.indices.filter { l.cum[$0] >= a * l.lengthKm && l.cum[$0] <= b * l.lengthKm }
                        .map { l.points[$0] },
                    precision: Polyline.hopPrecision
                ))
                (w.start, w.end, w.motion) = (a, b, way.motion)
                part.way = w
                tracker.know([.init(id: "own", hop: part, length: 200)], at: t)
            }
            while next < fixes.count, fixes[next].comes <= t { tracker.take(fixes[next].fix); next += 1 }
            guard let now = tracker.show(at: t), let ride = tracker.ride, let (hop, f, _) = ride.way.hop(at: now.s),
                  let path = hop.way?.path else { continue }
            // where the map draws it: on what is known of its way
            let p = try #require(path.line
                .point(atKm: path.line.lengthKm * (f - hop.way!.start) / (hop.way!.end - hop.way!.start)))
            off.append(LiveGeo.distM(p, line.at(real.at(t))))
        }
        #expect(off.count > 3000)
        #expect(share(off, 0.95) < 45)
        #expect((off.max() ?? 1000) < 80)
    }

    /// On foot, on a bicycle, on a train: only the last one may be far from where the engine has it, and the vehicles of a larger area are asked for.
    @Test(arguments: [(1.4, false), (5.5, false), (14, true)]) func onlyWhoIsFastIsGoing(speed: Double, isGoing: Bool) {
        var tracker = OwnTracker()
        for k in 0 ..< 90 { tracker.take(LiveFix(
            coordinate: line.at(speed * Double(k)),
            accuracy: 6,
            time: (1000 + Double(k)) * 1000,
            speed: speed,
            course: line.course(speed * Double(k))
        )) }
        #expect(tracker.isGoing(at: 1090) == isGoing)
    }

    /// They came home by a train that was not found, and the phone knows its place only roughly there: nobody goes any more, and better fixes are not asked for all evening.
    @Test func itIsOverIndoorsToo() {
        var tracker = OwnTracker(), sense = RideSense(), dice = Dice(1), last = 0.0
        func take(_ s: Double, _ accuracy: Double, _ t: Double, _ mps: Double?) {
            let f = LiveFix(
                coordinate: LiveGeo.offset(line.at(s), east: dice.bell(accuracy / 4), north: dice.bell(accuracy / 4)),
                accuracy: accuracy,
                time: t * 1000,
                speed: mps
            )
            sense.take(f)
            tracker.take(f)
            if sense.wants(isRiding: tracker.isGoing(at: t), at: t) { last = t }
        }
        for k in 0 ..< 120 { take(20 * Double(k), 6, 1000 + Double(k), 20) }
        #expect(last == 1119)
        for k in 0 ..< 720 { take(2400, 65, 1120 + 5 * Double(k), nil) }
        #expect(last < 1120 + 360)
    }

    /// One wrong speed, which the phone itself does not trust, or does: no train brakes like that, but it is found as soon as ever.
    @Test(arguments: [12.0, 0.5]) func aWrongSpeedIsNoHardBrake(accuracy: Double) {
        var all: [(Seen, RealRide)] = []
        for seed in 1 ... 8 {
            var dice = Dice(700 + seed)
            let real = RealRide(line, stops: [300, 15600], from: 100_000, cruise: 30)
            all.append((
                replay(real, RidePhone(seat: 20, speedOff: (55, 1, 10, accuracy)), own: "own",
                       among: [Other(id: "own", hops: real.hops(&dice, off: 5))], seed: seed),
                real
            ))
        }
        sum("a wrong speed", all)
        #expect(all.allSatisfy { ($0.0.found ?? .infinity) - $0.1.dep[0] < 90 })
    }

    /// The train of their journey is held at a stop and the engine does not know it yet: they sit in it, and it goes no earlier than now. (To a millisecond: a time in JSON may be read a last digit off.) Where they get off nobody can tell.
    @Test(arguments: [3, 1, nil]) func aTrainThatIsHeldKeepsItsTimes(exit: Int?) throws {
        var dice = Dice(3), tracker = OwnTracker(), says = 0, waits = 0
        let real = RealRide(line, stops: stops, from: 100_000, dwells: [1: 400])
        var hops = real.hops(&dice, off: 0, beside: 0)
        // (it should go on after 40 s)
        for k in 1 ..< hops.count { hops[k].dep -= 360; hops[k].arr -= 360 }
        tracker.plan(.init(id: "own", hops: hops, length: 200, to: exit))
        for f in RidePhone(seat: 20).fixes(of: real, &dice) {
            let t = f.fix.time / 1000
            tracker.take(f.fix)
            _ = tracker.show(at: t)
            guard t > real.arr[1] + 100, t < real.dep[1] - 5 else { continue }
            waits += 1
            let times = tracker.times(at: t)
            guard let first = times.first else { continue }
            says += 1
            #expect(tracker.ride?.id == "own" && first.seq == 1 && (first.dep ?? 0) >= t - 0.001)
        }
        #expect(waits > 200)
        #expect(exit == 1 ? says == 0 : says > waits * 9 / 10, "\(says) of \(waits)")
    }

    /// An answer with the same times may know better how long it is.
    @Test func howLongItIsMayComeLater() {
        var dice = Dice(4), tracker = OwnTracker()
        let real = RealRide(line, stops: [300, 15600], from: 100_000), own = Other(
            id: "own",
            hops: real.hops(&dice, off: 0)
        )
        for (n, f) in RidePhone().fixes(of: real, &dice).prefix(300).enumerated() {
            tracker.take(f.fix)
            if n % 3 == 0, var v = answer(own, f.fix.time / 1000) {
                v.length = tracker.isGoing(at: f.fix.time / 1000) ? 300 : 100
                tracker.know([v], at: f.fix.time / 1000)
            }
        }
        #expect(tracker.ride?.length == 300)
    }

    /// The ride of a journey that was given up is one like the others: nobody tells of it any more, and it is forgotten.
    @Test func anOldPlanIsForgotten() {
        var dice = Dice(1500), tracker = OwnTracker()
        let real = RealRide(line, stops: stops, from: 100_000), fixes = RidePhone().fixes(of: real, &dice).map(\.fix),
            hops = real.hops(&dice)
        tracker.take(fixes[0])
        tracker.plan(.init(id: "own", hops: hops, length: 200))
        tracker.plan(nil)
        for f in fixes where f.time / 1000 > real.dep[1] {
            if Int(f.time / 1000) % 15 == 0 { tracker.know([], at: f.time / 1000) }
            tracker.take(f)
        }
        #expect(tracker.ride == nil)
        // …and as long as it is the plan it is there.
        tracker = OwnTracker()
        tracker.take(fixes[0])
        tracker.plan(.init(id: "own", hops: hops, length: 200))
        for f in fixes where f.time / 1000 > real.dep[1] && f.time / 1000 < real.dep[1] + 100 { tracker.take(f) }
        #expect(tracker.ride?.id == "own")
    }

    /// A train of 400 m of which the app thinks that it has 100: who sits far in front is not thrown out at the stops.
    @Test(arguments: [false, true]) func inATrainThatIsLongerThanAnybodyThinks(isPlanned: Bool) {
        var all: [(Seen, RealRide)] = []
        for seed in 1 ... 10 {
            var dice = Dice(1900 + seed)
            let real = RealRide(line, stops: stops, from: 100_000),
                seat = (seed % 2 == 0 ? 1 : -1) * (150 + 40 * dice.share())
            all.append((
                replay(real, RidePhone(seat: seat), own: "own", among: [Other(
                    id: "own",
                    hops: real.hops(&dice),
                    length: 100
                )], plan: isPlanned ? "own" : nil, seed: seed),
                real
            ))
        }
        sum("longer train", all)
        #expect(all.allSatisfy { s, r in s.found.map { s.right > r.arr.last! - $0 - 1 } == true })
    }

    /// Out of one and into the one at the other edge of the platform, which goes on along the same line a minute later.
    @Test func whoChangesAcrossThePlatformIsInTheOther() {
        for seed in 1 ... 10 {
            var dice = Dice(2300 + seed), tracker = OwnTracker(), next = 0, told = -Double.infinity
            let one = RealRide(line, stops: stops, from: 100_000, dwells: [2: 150]), t0 = one.arr[2], other = RealRide(
                line.beside(9),
                stops: [6100, 10800, 15600],
                from: t0 - 30,
                waits: 120
            )
            var fixes = RidePhone(seat: 30).fixes(of: one, &dice).filter { $0.fix.time < (t0 + 40) * 1000 }
            fixes += RidePhone(seat: 20).fixes(of: other, &dice).filter { $0.fix.time > (t0 + 50) * 1000 }
            let all = [Other(id: "one", hops: one.hops(&dice)), Other(id: "other", hops: other.hops(&dice))]
            var t = one.from, since: Double?
            while t < other.dep[0] + 200 {
                t += 0.1
                if t - told > 15 { told = t; tracker.know(all.compactMap { answer($0, t) }, at: t) }
                while next < fixes.count, fixes[next].comes <= t { tracker.take(fixes[next].fix); next += 1 }
                _ = tracker.show(at: t)
                if tracker.ride?.id == "other" { since = since ?? t } else { since = nil }
            }
            #expect(
                (since ?? .infinity) < other.dep[0] + 90,
                "\(seed): \(since.map { $0 - other.dep[0] } ?? -1), \(tracker.ride?.id ?? "none")"
            )
        }
    }

    /// Off the train and through a station whose ways say where they are, three times a second, and on with another train: one of the two leads all the time, and never both. `isBelow`: the station is below ground, the last fix two kilometres before it.
    @Test(arguments: [false, true]) func theStationTakesOverAndGivesBack(isBelow: Bool) throws {
        var dice = Dice(2500), tracker = OwnTracker(), next = 0, told = -Double.infinity
        let one = RealRide(line, stops: stops, from: 100_000), there = one.arr[3], other = RealRide(
            line.beside(9),
            stops: [10800, 15600],
            from: there,
            waits: 240
        )
        var fixes = RidePhone(seat: 30, tunnels: isBelow ? [8800 ... 10900] : []).fixes(of: one, &dice)
            .filter { $0.fix.time < (there + 20) * 1000 }
        if !isBelow { fixes += RidePhone().fixes(
            of: RealRide(line.beside(4), stops: [10800, 10801], from: there, cruise: 0.3, waits: 230),
            &dice
        ).filter { $0.fix.time > (there + 20) * 1000 && $0.fix.time < (there + 230) * 1000 } }
        fixes += RidePhone(seat: 10).fixes(of: other, &dice).filter { $0.fix.time > (there + 235) * 1000 }
        let all = [
            Other(id: "one", hops: one.hops(&dice, off: 5, beside: 5)),
            Other(id: "other", hops: other.hops(&dice, off: 5))
        ]
        tracker.plan(.init(id: "one", hops: all[0].hops, length: 200, isSure: true, to: 3))
        var t = one.from, inside: Double?, back: Double?, changes = 0, was = false, isNext = false
        while t < other.dep[0] + 120 {
            t += 0.33
            if t - told > 15 { told = t; tracker.know(all.compactMap { answer($0, t) }, at: t) }
            while next < fixes.count, fixes[next].comes <= t { tracker.take(fixes[next].fix); next += 1 }
            _ = tracker.show(at: t)
            if !isNext, t > there + 5 { isNext = true; tracker.plan(.init(
                id: "other",
                hops: all[1].hops,
                length: 200,
                isSure: true,
                to: 1
            )) }
            // (the walk of the journey begins when they are there, and the station says where they are as long as it may)
            let isInside = t > there + 15 && t < other.dep[0] + 60 && tracker.walks(at: t, isProven: true)
            if isInside { inside = inside ?? t; #expect(tracker.ride == nil) }
            if t < there - 5, t > one.dep[0] + 60,
               !isBelow { #expect(tracker.isUnderWay(at: t) || tracker.ride?.waits != nil) }
            if isInside != was { (was, changes) = (isInside, changes + 1) }
            if tracker.ride?.id == "other" { back = back ?? t; #expect(!isInside) }
        }
        #expect(try #require(inside) < there + 40)
        #expect(try #require(back) < other.dep[0] + 110)
        #expect(changes == 2)
        #expect(tracker.isUnderWay(at: t))
    }
}
