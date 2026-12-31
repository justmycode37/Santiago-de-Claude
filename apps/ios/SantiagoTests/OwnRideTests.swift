// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

struct OwnRideTests {
    struct Result { var phone: [Double] = [], train: [Double] = [], back = 0.0, jerk = 0.0, jumps = 0, seat = 0.0,
                        found: Double?, wrong = 0, left = false, engine: [Double] = []
    }

    /// Replays a ride whose vehicle is known from the start on.
    private func replay(
        _ real: RealRide,
        _ phone: RidePhone,
        length: Double,
        seed: Int,
        off: Double = 12,
        late: Double = 0,
        from: Double = 30,
        watch: (Double, OwnRide, OwnRide.Now) -> Void = { _, _, _ in }
    ) -> Result {
        var dice = Dice(seed)
        let way = OwnWay(mode: .rail)
        way.take(real.hops(&dice, off: off, late: late))
        let fixes = phone.fixes(of: real, &dice)
        var next = 0, ride: OwnRide?, out = Result(), last: OwnRide.Now?, t = real.from
        while t < (real.arr.last ?? real.end) + 10 {
            t += 0.1
            while next < fixes.count, fixes[next].comes <= t {
                let f = fixes[next].fix
                next += 1
                if ride == nil, let hit = way.project(f.coordinate, run: 0, in: -200 ... 2000),
                   t > real.from + 8
                { ride = OwnRide(
                    id: "a",
                    way: way,
                    length: length,
                    at: f,
                    place: hit.s
                ) } else { ride?.take(f) }
            }
            guard let now = ride?.show(at: t) else { continue }
            if let last {
                if !now.jumped {
                    out.back = max(out.back, last.s - now.s)
                    out.jerk = max(out.jerk, abs(now.v - last.v) / 0.1)
                } else { out.jumps += 1 }
            }
            last = now
            if t > real.from + from {
                out.phone.append(LiveGeo.distM(
                    ride!.way.point(at: now.s + now.seat)!,
                    real.line.at(real.at(t) + phone.seat)
                ))
                out.train.append(LiveGeo.distM(ride!.way.point(at: now.s)!, real.line.at(real.at(t))))
                out.engine.append(LiveGeo.distM(way.point(at: way.timed(at: t) ?? 0)!, real.line.at(real.at(t))))
            }
            watch(t, ride!, now)
        }
        out.seat = ride?.seat ?? 0
        out.left = ride?.isLeft ?? false
        return out
    }

    private let line = RideLine.bends(16000)
    private let stops: [Double] = [300, 3400, 6100, 10800, 15600]

    /// The phone was wrong by 400 m along the line, and is right from one second to the next: the train is there some seconds later, not a minute.
    @Test(arguments: [-400.0, 400]) func afterFixesThatWereWrongAlongTheLine(by metres: Double) throws {
        var dice = Dice(1)
        let way = OwnWay(mode: .rail)
        let real = RealRide(line, stops: stops, from: 100_000)
        way.take(real.hops(&dice, off: 0))
        let turns = real.dep[1] + 60
        var ride: OwnRide?, off = 0.0
        for k in 0 ..< 100 {
            let t = turns - 30 + Double(k), s = real.at(t) + (t < turns ? metres : 0)
            let fix = LiveFix(
                coordinate: line.at(s),
                accuracy: 6,
                time: t * 1000,
                speed: (real.at(t + 0.5) - real.at(t - 0.5)),
                course: line.course(s)
            )
            if ride == nil { ride = OwnRide(
                id: "a",
                way: way,
                length: 200,
                at: fix,
                place: try #require(way.project(fix.coordinate, run: 0)).s
            ) } else { ride!.take(fix) }
            let now = ride!.show(at: t)
            if t > turns + 8 { off = max(
                off,
                LiveGeo.distM(try #require(ride!.way.point(at: now.s + now.seat)), line.at(real.at(t)))
            ) }
        }
        #expect(off < 60)
        #expect(ride?.isLeft == false)
    }

    @Test func whereThePhoneSaysWithGoodSignal() {
        var phone: [Double] = [], train: [Double] = [], late: [Double] = [], engine: [Double] = []
        for seed in 1 ... 4 {
            var dice = Dice(1000 + seed)
            let real = RealRide(
                line,
                stops: stops,
                from: 100_000,
                cruise: 26 + 14 * dice.share(),
                dwell: 30 + 30 * dice.share()
            )
            let seat = 170 * (dice.share() - 0.5)
            let r = replay(real, RidePhone(seat: seat), length: 200, seed: seed, late: 60 * (dice.share() - 0.5))
            phone += r.phone; train += r.train; engine += r.engine
            late += [abs(r.seat - seat)]
            #expect(r.back <= 0, "never back (\(seed): \(r.back))")
            #expect(r.jerk < 6, "\(seed): \(r.jerk)")
            #expect(!r.left)
        }
        print(
            "OWN good: phone \(share(phone, 0.5)) / \(share(phone, 0.95)), train \(share(train, 0.5)) / \(share(train, 0.95)), seat \(share(late, 0.5)) / \(late.max()!), engine \(share(engine, 0.5)) / \(share(engine, 0.95))"
        )
        #expect(share(phone, 0.5) < 6)
        #expect(share(phone, 0.95) < 16)
    }

    private func say(_ name: String, _ r: Result) {
        print(
            "OWN \(name): phone \(whole(share(r.phone, 0.5))) / \(whole(share(r.phone, 0.95))) / \(whole(share(r.phone, 1))), train \(whole(share(r.train, 0.5))) / \(whole(share(r.train, 0.95))), times \(whole(share(r.engine, 0.5))) / \(whole(share(r.engine, 0.95))), jumps \(r.jumps), jerk \(Int(r.jerk))"
        )
    }

    @Test func goesOnInATunnel() {
        // 3.2 km of it between two stops; and the whole of an underground station.
        var all = Result()
        for seed in 1 ... 3 {
            var dice = Dice(2000 + seed)
            let real = RealRide(line, stops: stops, from: 100_000, cruise: 28 + 10 * dice.share())
            let r = replay(
                real,
                RidePhone(seat: 80 * (dice.share() - 0.5), tunnels: [7000 ... 10200]),
                length: 200,
                seed: seed,
                late: 40 * (dice.share() - 0.5)
            )
            all.phone += r.phone; all.train += r.train; all.engine += r.engine; all.jumps += r.jumps; all.jerk = max(
                all.jerk,
                r.jerk
            )
            #expect(r.back <= 0)
            #expect(!r.left)
        }
        say("tunnel", all)
        #expect(share(all.phone, 0.5) < 6)
        #expect(share(all.phone, 0.95) < 150)
    }

    @Test func goesOnWithoutAFixForAWhile() {
        var all = Result()
        for seed in 1 ... 3 {
            var dice = Dice(3000 + seed)
            let real = RealRide(line, stops: stops, from: 100_000, cruise: 30)
            let gaps = (0 ..< 8)
                .map { k in let a = Double(k) * 70 + 40 * dice.share(); return a ... (a + 6 + 14 * dice.share()) }
            let r = replay(real, RidePhone(seat: 30, gaps: gaps), length: 200, seed: seed)
            all.phone += r.phone; all.train += r.train; all.engine += r.engine; all.jumps += r.jumps; all.jerk = max(
                all.jerk,
                r.jerk
            )
            #expect(r.back <= 0)
        }
        say("gaps", all)
        #expect(share(all.phone, 0.5) < 7)
        #expect(share(all.phone, 0.95) < 45)
    }

    @Test func standsWhereItStandsOnTheOpenTrack() {
        var all = Result()
        for seed in 1 ... 4 {
            let real = RealRide(line, stops: stops, from: 100_000, halts: [(at: 8200, for: 70)])
            var stood: [Double] = []
            let r = replay(real, RidePhone(seat: -40), length: 200, seed: seed) { t, _, now in
                if real.at(t) == 8200, real.at(t - 15) == 8200 { stood.append(now.s) }
            }
            all.phone += r.phone; all.train += r.train; all.engine += r.engine; all.jumps += r.jumps
            #expect((stood.max() ?? 0) - (stood.min() ?? 100) < 6, "it stands still")
            #expect(r.back <= 0)
        }
        say("halt", all)
        #expect(share(all.phone, 0.95) < 16)
    }

    @Test func doesWithoutTheSpeedOfThePhone() {
        var all = Result()
        for seed in 1 ... 4 {
            let r = replay(
                RealRide(line, stops: stops, from: 100_000),
                RidePhone(seat: 20, hasSpeed: false),
                length: 200,
                seed: seed
            )
            all.phone += r.phone; all.train += r.train; all.engine += r.engine; all.jumps += r.jumps
            #expect(r.back <= 0)
        }
        say("no speed", all)
        #expect(share(all.phone, 0.5) < 9)
        #expect(share(all.phone, 0.95) < 35)
    }

    /// The phone's place in the train is learned at the stops, and does not change while it goes.
    @Test func keepsTheSeat() {
        var off: [Double] = []
        for seed in 1 ... 3 {
            var dice = Dice(4000 + seed), last: Double?, most = 0.0
            let seat = 160 * (dice.share() - 0.5), real = RealRide(line, stops: stops, from: 100_000)
            let r = replay(real, RidePhone(seat: seat), length: 200, seed: seed) { _, _, now in
                if let last, !now.jumped { most = max(most, abs(now.seat - last) / 0.1) }
                last = now.seat
            }
            off.append(abs(r.seat - seat))
            #expect(most < 1.6, "it never slides through the coaches: \(most) m/s")
        }
        print("OWN seat: off by \(whole(share(off, 0.5))) / \(Int(off.max()!)) m")
        #expect(share(off, 0.5) < 12)
    }

    /// A bus drives into a road and back out of it, and the fixes lie to one side of it, nearer to where it goes the other way: they stay in it.
    @Test(arguments: [(600.0, 5.0), (250, 8), (600, -5), (250, -8)])
    func aRoadDrivenInAndBackOut(metres: Double, aside: Double) throws {
        func road(_ from: CLLocationCoordinate2D, _ course: Double, _ m: Double) -> [CLLocationCoordinate2D] {
            stride(from: 0, through: m, by: 25).map {
                LiveGeo.offset(from, east: sin(course * .pi / 180) * $0, north: cos(course * .pi / 180) * $0)
            }
        }
        let a = road(.init(latitude: 46.9, longitude: 7.5), 90, 1500), side = road(a.last!, 0, metres),
            b = road(a.last!, 90, 2000),
            line = RideLine(a + side.dropFirst() + side.reversed().dropFirst() + b.dropFirst())
        let way = HopWayData(
            path: Polyline.encode(line.line.points, precision: Polyline.hopPrecision),
            side: .of(.bus)
        ), mps = 9.0, end = line.length / mps
        let on = OwnWay(mode: .bus)
        var ride: OwnRide?
        on.take([VehicleHop(from: a[0], to: b.last!, dep: 1000, arr: 1000 + end, nextSeq: 1, way: way, mode: .bus)])
        for k in 20 ..< Int(end) - 20 {
            let s = mps * Double(k)
            let fix = LiveFix(
                coordinate: LiveGeo.offset(line.at(s), east: aside, north: 0),
                accuracy: 8,
                time: (1000 + Double(k)) * 1000,
                speed: mps,
                course: line.course(s)
            )
            if ride == nil { ride = OwnRide(
                id: "a",
                way: on,
                length: 12,
                at: fix,
                place: try #require(on.project(fix.coordinate, run: 0, in: 0 ... 400)).s
            ) } else { ride!.take(fix) }
            guard ride?.isLeft == false else { break }
        }
        #expect(
            ride?.isLeft == false,
            "out at \(Int(((ride?.fixedAt ?? 0) - 1000) * mps)) m: \(ride?.out.map { "\($0)" } ?? "")"
        )
    }

    /// A train that turns round goes back over the points it came by, and who sat in front sits at the back.
    @Test func turnsRoundAtATerminus() throws {
        let line = RideLine.bends(9000), out = RealRide(line, stops: [200, 4000, 8800], from: 100_000),
            arrives = out.arr[2]
        let home = RealRide(line.back, stops: [200, 5000, 8800], from: arrives, waits: 120)
        let way = OwnWay(mode: .rail)
        var dice = Dice(5), hops = out.hops(&dice, beside: 0)
        hops += home.hops(&dice, beside: 0).map { var v = $0; v.nextSeq += 2; return v }
        way.take(hops)
        #expect(way.runCount == 2)
        var a = RidePhone(seat: 60).fixes(of: out, &dice).filter { $0.fix.time < arrives * 1000 }
        a += RidePhone(seat: -60).fixes(of: home, &dice)
        var ride: OwnRide?, last = 0.0, next = 0, off: [Double] = [], t = out.from + 20
        while t < home.arr[2] {
            t += 0.1
            while next < a.count, a[next].comes <= t {
                if ride == nil { ride = try OwnRide(
                    id: "a",
                    way: way,
                    length: 200,
                    at: a[next].fix,
                    place: #require(way.project(a[next].fix.coordinate, run: 0)).s
                ) } else { ride!.take(a[next].fix) }
                next += 1
            }
            guard let now = ride?.show(at: t) else { continue }
            #expect(now.s >= last)
            last = now.s
            if t > home.dep[0] + 20 { off.append(abs(now.s + now.seat - (8600 + home.at(t) - 200 - 60))) }
        }
        #expect(ride?.isLeft == false)
        print("OWN turned: \(share(off, 0.5)) / \(share(off, 0.95))")
        #expect(share(off, 0.5) < 8)
        #expect(share(off, 0.95) < 30)
    }

    /// Five minutes behind what the engine says, it comes five minutes later, less what it can make up for at its stops.
    @Test func saysWhenItComesByWhereItIs() throws {
        let real = RealRide(line, stops: stops, from: 100_000)
        var seen: [OwnRide.Times] = []
        _ = replay(real, RidePhone(), length: 200, seed: 3, off: 0, late: -180) { t, ride, _ in
            if abs(t - (real.dep[1] + 60)) < 0.06 { seen = ride.times(at: t) }
        }
        #expect(seen.map(\.seq) == [2, 3, 4])
        for (k, x) in seen
            .enumerated() { #expect(abs(x.arr - real.arr[k + 2]) < 35, "\(k): \(x.arr - real.arr[k + 2])") }
        // One that is early waits for its time.
        _ = replay(real, RidePhone(), length: 200, seed: 3, off: 0, late: 60) { t, ride, _ in
            if abs(t - (real.dep[1] + 60)) < 0.06 { seen = ride.times(at: t) }
        }
        #expect(seen.allSatisfy { x in
            abs((x.dep ?? real.dep[min(x.seq, 3)] + 60) - (real.dep[min(x.seq, 3)] + 60)) < 1
        })
    }

    @Test func whoWalksAwayHasGotOff() {
        let real = RealRide(line, stops: stops, from: 100_000)
        var dice = Dice(8)
        let way = OwnWay(mode: .rail)
        way.take(real.hops(&dice))
        let fixes = RidePhone(seat: 10).fixes(of: real, &dice).map(\.fix), there = real.arr[2] + 15
        var ride = OwnRide(id: "a", way: way, length: 200, at: fixes[0], place: 10)
        for f in fixes where f.time / 1000 < there { ride.take(f) }
        #expect(!ride.isLeft)
        // along the platform, at 1.3 m/s: within the length of the train it may as well be through the train
        func walk(_ k: Int) {
            let p = LiveGeo.offset(line.at(6110 + 1.3 * Double(k)), east: 2 + dice.bell(2), north: 3 + dice.bell(2))
            ride.take(LiveFix(
                coordinate: p,
                accuracy: 6,
                time: (there + Double(k)) * 1000,
                speed: 1.3,
                course: line.course(6110)
            ))
        }
        for k in 0 ..< 35 { walk(k) }
        #expect(!ride.isLeft)
        for k in 35 ..< 110 { walk(k) }
        #expect(ride.isLeft)
    }

    /// Between houses the fixes are a hundred metres off for a minute and call themselves good: nobody has got off. Who goes on foot there has.
    @Test func fixesBesideTheWayAreNotGotOff() {
        let real = RealRide(line, stops: stops, from: 100_000)
        var dice = Dice(9)
        let hops = real.hops(&dice)
        let fixes = RidePhone().fixes(of: real, &dice).map(\.fix), from = real.dep[1] + 60
        // (a ride is one session: its copy would be the same one)
        func before() -> OwnRide {
            let way = OwnWay(mode: .rail)
            way.take(hops)
            var ride = OwnRide(id: "a", way: way, length: 200, at: fixes[0], place: 0)
            for f in fixes where f.time / 1000 < from { ride.take(f) }
            return ride
        }
        var ride = before()
        for f in fixes where f.time / 1000 >= from && f.time / 1000 < from + 60 {
            var g = f
            (g.coordinate, g.accuracy) = (LiveGeo.offset(f.coordinate, east: 0, north: 140), 15)
            ride.take(g)
        }
        #expect(!ride.isLeft)
        ride = before()
        let there = LiveGeo.offset(line.at(real.at(from)), east: 0, north: 90)
        for k in 0 ..< 60 { ride.take(LiveFix(
            coordinate: LiveGeo.offset(there, east: 0, north: 1.4 * Double(k)),
            accuracy: 8,
            time: (from + Double(k)) * 1000,
            speed: 1.4,
            course: 0
        )) }
        #expect(ride.isLeft)
    }

    /// Without a signal a train five minutes late stays five minutes late; and when the engine comes to know of it, it is not late twice.
    @Test func staysAsLateAsItWas() throws {
        let real = RealRide(line, stops: stops, from: 100_000)
        var dice = Dice(10)
        let way = OwnWay(mode: .rail)
        let late = real.hops(&dice, off: 0, late: -300)
        way.take(late)
        let fixes = RidePhone().fixes(of: real, &dice).map(\.fix), last = real.dep[2] + 60
        var ride = OwnRide(id: "a", way: way, length: 200, at: fixes[0], place: 0)
        for f in fixes where f.time / 1000 < last { ride.take(f) }
        _ = ride.show(at: last)
        #expect(!ride.isSeen(last + 200))
        for t in stride(from: last, to: last + 200, by: 1) { _ = ride.show(at: t) }
        let end = try #require(real.arr.last)
        #expect(abs(try #require(ride.times(at: last + 200).last).arr - end) < 40)
        let known = late.map { h in var h = h; h.dep += 300; h.arr += 300; return h }
        ride.take(known)
        #expect(abs(try #require(ride.times(at: last + 200).last).arr - end) < 40)
    }

    /// The engine's clock is another one by up to two seconds with each answer: what goes by it neither jumps nor goes back.
    @Test func theClockDoesNotJump() {
        var clock = OwnClock(), dice = Dice(11), ahead = 0.0, last = 0.0, most = 0.0
        for k in 0 ..< 6000 {
            let t = 1000 + 0.1 * Double(k)
            if k % 150 == 0 { ahead = 50 + 2 * dice.share() }
            let now = clock.now(t + ahead, device: t)
            if k > 0 { most = max(most, abs(now - last - 0.1)); #expect(now >= last) }
            last = now
        }
        #expect(most < 0.01)
        #expect(abs(last - 1599.9 - 51) < 1.1)
        // The app has gone on at another time of day.
        #expect(clock.now(90_000, device: 1601) == 90_000)
    }

    /// Ten minutes held at a station, 12 m from where the engine has the stop: when it is at the next ones is said by that, while it stands and after it has gone.
    @Test func whatItStandsLongerIsNoSpeed() throws {
        let real = RealRide(line, stops: stops, from: 100_000, dwells: [2: 600]), asPlanned = RealRide(
            line,
            stops: [300, 3400, 6112, 10800, 15600],
            from: 100_000
        )
        let way = OwnWay(mode: .rail)
        var dice = Dice(12), off: [Double] = [], ride: OwnRide?, next = 0, t = real.from
        way.take(asPlanned.hops(&dice, off: 0, beside: 0))
        let fixes = RidePhone(seat: 30).fixes(of: real, &dice)
        while t < real.arr[4] - 60 {
            t += 0.5
            while next < fixes.count, fixes[next].comes <= t { if ride == nil { ride = OwnRide(
                id: "a",
                way: way,
                length: 200,
                at: fixes[next].fix,
                place: 300
            ) } else { ride!.take(fixes[next].fix) }; next += 1 }
            _ = ride?.show(at: t)
            guard let ride, Int(t * 2) % 40 == 0 else { continue }
            // (when it goes nobody knows: at once, for all that anybody can say)
            if t > asPlanned.dep[2] + 30,
               t < real
                   .dep[2] -
                   1
            {
                off.append(try #require(ride.times(at: t).first { $0.seq == 3 }).arr - (t + real.arr[3] - real.dep[2]))
            }
            if t > real.dep[2] + 20,
               t < real.arr[3] { off.append(try #require(ride.times(at: t).first { $0.seq == 3 }).arr - real.arr[3]) }
        }
        #expect(off.count > 30)
        #expect(off.allSatisfy { abs($0) < 30 }, "\(off.map { Int($0) })")
    }

    /// The fixes are 25 to 35 m wrong all the time: who gets off and walks away is not in the train any more all the same.
    @Test func whoWalksAwayHasGotOffWithRoughFixesToo() {
        for seed in 1 ... 4 {
            let real = RealRide(line, stops: stops, from: 100_000)
            var dice = Dice(1700 + seed)
            let way = OwnWay(mode: .rail)
            way.take(real.hops(&dice))
            let fixes = RidePhone(seat: 10, accuracy: 25 ... 35).fixes(of: real, &dice).map(\.fix),
                there = real.arr[2] + 15
            var ride = OwnRide(id: "a", way: way, length: 200, at: fixes[0], place: 300), left: Double?
            for f in fixes where f.time / 1000 < there { ride.take(f) }
            #expect(!ride.isLeft)
            var e = dice.bell(12), n = dice.bell(12)
            let course = line.course(6110) * .pi / 180
            for k in 0 ..< 400 where left == nil {
                let t = there + Double(k), far = 1.3 * Double(k)
                (e, n) = (e * 0.96 + dice.bell(4), n * 0.96 + dice.bell(4))
                ride.take(LiveFix(
                    coordinate: LiveGeo
                        .offset(line.at(6110), east: far * cos(course) + e, north: -far * sin(course) + n),
                    accuracy: 25 + 10 * dice.share(),
                    time: t * 1000,
                    speed: 1.3,
                    course: nil
                ))
                if ride.isLeft { left = Double(k) }
            }
            #expect((left ?? 1000) < 210, "\(seed): \(left ?? -1)")
        }
    }

    /// At the terminus it halts 60 m beyond where the engine has the stop: it still goes to the end first, whatever the answers tell anew, and turns round when it goes back.
    @Test func turnsRoundWhenItIsThere() throws {
        let line = RideLine.bends(9000), out = RealRide(line, stops: [200, 4000, 8800], from: 100_000),
            arrives = out.arr[2]
        let home = RealRide(line.back, stops: [200, 5000, 8800], from: arrives, waits: 120)
        let way = OwnWay(mode: .rail)
        var dice = Dice(5),
            hops = RealRide(line, stops: [200, 4000, 8740], from: 100_000).hops(
                &dice,
                late: -20,
                beside: 0
            )
        hops += RealRide(line.back, stops: [260, 5000, 8800], from: arrives, waits: 120).hops(&dice, beside: 0)
            .map { var v = $0; v.nextSeq += 2; return v }
        way.take(hops)
        var a = RidePhone(seat: 60).fixes(of: out, &dice).filter { $0.fix.time < arrives * 1000 }
        a += RidePhone(seat: -60).fixes(of: home, &dice)
        var ride: OwnRide?, next = 0, t = out.from, off: [Double] = []
        while t < home.arr[1] {
            t += 0.1
            while next < a.count, a[next].comes <= t {
                if ride == nil { ride = OwnRide(id: "a", way: way, length: 200, at: a[next].fix, place: 200) }
                else { ride!.take(a[next].fix) }
                next += 1
                if next % 5 == 0 { ride!.take(hops) }
            }
            guard let now = ride?.show(at: t), t > out.dep[1] + 30 else { continue }
            // (metres of the engine's way: to its end at 8540, and back from there)
            let real = t < home.dep[0] ? min(8540, out.at(t) - 200) : 8540 + max(0, home.at(t) - 260)
            off.append(abs(now.s - real))
        }
        #expect(share(off, 0.9) < 40)
        #expect(share(off, 1) < 130)
        #expect(ride?.isLeft == false)
    }
}

extension OwnRide {
    struct Entry {
        var body: Double?
        var dot: Double, east: Double, north: Double
    }

    var fixedAt: Double { state.fixedAt }
    var ahead: Double { state.ahead }
    var out: Out? { state.out }
    var isLeft: Bool { out != nil }
    init(id: String, way: OwnWay, length: Double, at fix: LiveFix, place: Double,
         seat: Double? = nil, entry: Entry? = nil)
    {
        let start = OwnWire.Begin(body: entry?.body, dot: entry?.dot, east: entry?.east ?? 0, id: id,
                                  length: length, north: entry?.north ?? 0, place: place, seat: seat)
        self.init(way: way, state: way.session.ask(.begin, fix.time / 1000) {
            $0.fix = OwnWire.seen(fix)
            $0.begin = start
        }!)
    }
    mutating func take(_ f: LiveFix) {
        state = way.session.ask(.advance, f.time / 1000) { $0.fix = OwnWire.seen(f) }!
    }
    mutating func take(_ hops: [VehicleHop]) {
        state = way.session.ask(.advance, state.now) {
            $0.plan = .init(hops: hops.map { OwnWire.hop($0) }, id: id, length: length)
        }!
    }
    mutating func show(at t: Double) -> Now {
        state = way.session.ask(.show, t)!
        return Now(state)
    }
}
