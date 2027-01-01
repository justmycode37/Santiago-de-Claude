// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Walk tracking of apps/web/tests/test_walk_nav.mts, part B: guessed tails, arrival, loops, coarse GPS, tunnels, platforms and stops left out.
final class LiveTripTrackingTests: XCTestCase {
    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let NOW = Town.noon + 3600
    private var DEP: Double { NOW + 270 }
    private var ARR: Double { DEP + 300 }

    /// To the bus at Zytglogge, two stops with it, and a walk to a door.
    private func town(guessed: Bool = false, approxStart: Int? = nil, pin: CLLocationCoordinate2D? = nil) -> Traveller {
        let q = T.stop(1, "q", "Bern, Zytglogge", at(220, 0), at: DEP), r = T.stop(
            3,
            "r",
            "Bern, Kornhausplatz",
            at(-180, 2),
            at: ARR
        )
        var m = Traveller([
            T.walk(
                .access,
                [at(0, 0), at(35, 0), at(70, 0), at(220, 0)],
                dep: NOW,
                seconds: 240,
                to: q,
                approxStart: approxStart,
                approxEnd: guessed ? 2 : nil
            ),
            T.ride("10", q, r, via: [T.stop(2, "i", "Bern, Rathaus", at(210, 2), at: DEP + 20)]),
            T.walk(
                .egress,
                [at(-180, 2), at(-180, 60), at(-180, 102)],
                dep: ARR,
                seconds: 120,
                from: r,
                approxEnd: guessed ? 1 : nil
            ),
        ], to: "Kunsthaus", pin: pin ?? at(-180, 132))
        m.answer = { _ in .none }
        return m
    }
    @discardableResult
    private func walkToStop(_ m: inout Traveller, wait: Bool = true) -> [Traveller.Shown] {
        ([20, 50, 100, 150, 180] + (wait ? [220] : []))
            .map { m.fix($0, 0, NOW + $0 / 220 * 240 + ($0 == 220 ? 20 : 0)) }
    }
    private func walkOnly(
        _ pts: [CLLocationCoordinate2D],
        seconds: Double,
        approxStart: Int? = nil,
        approximate: Bool = false
    ) -> Traveller {
        Traveller(
            [T.walk(.direct, pts, dep: NOW, seconds: seconds, approxStart: approxStart, approximate: approximate)],
            to: "Kunsthaus",
            pin: pts[pts.count - 1]
        )
    }

    func testAGuessedTailOfAWalkIsFollowedButNotCountedAsWalked() {
        var plain = town(), guessed = town(guessed: true)
        XCTAssertEqual(plain.f.trip.steps.map(\.kind), [.walk, .ride, .walk, .arrive])
        let p = walkToStop(&plain, wait: false), g = walkToStop(&guessed, wait: false)
        XCTAssertEqual(g[4].km, 0.18, accuracy: 0.002)
        XCTAssertEqual(g[2 ... 4].map { ($0.says?.metres ?? 0).rounded() }, [120, 70, 40])
        XCTAssertEqual(g[2 ... 4].map(\.says?.title), p[2 ... 4].map(\.says?.title))
        XCTAssertEqual(g[2 ... 4].map(\.share), p[2 ... 4].map(\.share))
        XCTAssertTrue(g[2].share < g[3].share && g[3].share < g[4].share)
        for s in g[2 ... 4] { XCTAssertEqual(s.done, 70, accuracy: 0.5) }
        XCTAssertGreaterThanOrEqual(p[4].done, 179.9)
        for (k, m) in [62.0, 87, 112, 137, 162].enumerated() {
            let a = plain.fix(220 - m, 2, DEP + 15 + 5 * Double(k)), b = guessed.fix(
                220 - m,
                2,
                DEP + 15 + 5 * Double(k)
            )
            XCTAssertEqual([a.i, b.i], [1, 1])
            XCTAssertEqual(a.says, b.says)
        }
    }

    /// Two minutes without a fix: a train goes on in its tunnel and the map stays as it was; on foot they are about where they were.
    func testTheCameraWithoutFixes() throws {
        var m = town()
        XCTAssertEqual(try XCTUnwrap(m.f.here(now: NOW - 86_400) == nil), true, "nobody knows where they are")
        walkToStop(&m)
        m.fix(150, 2, DEP + 15)
        XCTAssertEqual(m.f.here(now: DEP + 15)?.onRide, true)
        m.wait(until: DEP + 135)
        XCTAssertNil(m.f.track)
        XCTAssertNil(m.f.here(now: DEP + 135))

        var foot = town()
        foot.fix(20, 0, NOW + 20)
        XCTAssertEqual(foot.f.here(now: NOW + 20)?.isOld, false)
        foot.wait(until: NOW + 140)
        let here = try XCTUnwrap(foot.f.here(now: NOW + 140))
        XCTAssertTrue(here.isOld && !here.onRide)
        XCTAssertEqual(T.en(here.position).e, 20, accuracy: 5)
        XCTAssertNil(here.bearing, "not turned to where the trip began")
    }

    /// However long before the trip: where they are, and which way it goes from there.
    func testTheCameraLongBeforeTheTrip() throws {
        for ahead: Double in [2_100, 72_000] {
            var m = town()
            m.fix(5, 0, NOW - ahead)
            let here = try XCTUnwrap(m.f.here(now: NOW - ahead))
            XCTAssertEqual(T.en(here.position).e, 5, accuracy: 1)
            XCTAssertEqual(try XCTUnwrap(here.bearing), 90, accuracy: 2)
            // (from there the trip's last walk is nearer than its first)
            for s in [1000.0, 1010, 1020] {
                m.fix(-500, 0, NOW - ahead + s)
                XCTAssertEqual(try XCTUnwrap(m.f.here(now: NOW - ahead + s)?.bearing), 90, accuracy: 5, "towards it")
            }
        }
    }

    /// Who lives beside the line, a while before the trip: on foot, towards where it begins.
    func testBesideTheLineBeforeTheTripIsNotOnBoard() throws {
        let a = T.stop(1, "a", "Bern", at(100, 0), at: DEP), b = T.stop(2, "b", "Zug", at(5000, 0), at: ARR),
            ride = T.ride(
                "a",
                a,
                b
            )
        for legs in [[T.walk(.access, [at(0, 0), at(100, 0)], dep: NOW, seconds: 120, to: a), ride], [ride]] {
            var m = Traveller(legs, to: "Zug")
            for s in [0.0, 10, 20] {
                m.fix(2100, 10, NOW - 600 + s)
                let here = try XCTUnwrap(m.f.here(now: NOW - 600 + s))
                XCTAssertFalse(here.onRide)
                XCTAssertEqual(try XCTUnwrap(here.bearing), 270, accuracy: 2)
            }
        }
        // (at the stop: the way the ride goes)
        var there = Traveller([ride], to: "Zug")
        there.fix(105, 0, NOW - 600)
        XCTAssertEqual(try XCTUnwrap(there.f.here(now: NOW - 600)?.bearing), 90, accuracy: 2)
    }

    /// Without a position it goes along by the timetable: on the ride as far away as one sees a ride from.
    func testTheCameraByTheClock() throws {
        let m = town()
        let first = try XCTUnwrap(m.f.hereByClock(now: NOW - 3600))
        XCTAssertTrue(!first.onRide && T.en(first.position).e < 1 && first.bearing != nil)
        let ride = try XCTUnwrap(m.f.hereByClock(now: DEP + 100))
        XCTAssertTrue(ride.onRide)
        XCTAssertEqual(try XCTUnwrap(ride.span).metres, 400, accuracy: 5)
        XCTAssertEqual(m.f.hereByClock(now: ARR + 60)?.onRide, false)
        // (a trip that begins with a ride: until it leaves they are at the stop, on foot)
        let a = T.stop(1, "a", "Bern", at(0, 0), at: DEP), b = T.stop(2, "b", "Zug", at(5000, 0), at: ARR),
            rides = Traveller(
                [T.ride("a", a, b)],
                to: "Zug"
            )
        XCTAssertEqual(rides.f.hereByClock(now: DEP - 600)?.onRide, false)
        XCTAssertEqual(rides.f.hereByClock(now: DEP + 100)?.onRide, true)
    }

    func testArrivedAtTheDoorAndStillInside() {
        for guessed in [false, true] {
            var m = town(guessed: guessed)
            walkToStop(&m)
            for (d, s) in [(62.0, 15.0), (200, 60), (390, 290)] { m.fix(220 - d, 2, DEP + s) }
            let walk = [(30.0, 1.0), (60, 2), (72, 3)].map { m.fix(-180, $0.0, ARR + 30 * $0.1) }
            XCTAssertFalse(walk.contains { $0.arrived })
            XCTAssertEqual(walk[2].says?.metres ?? 0, 30, accuracy: 1)
            XCTAssertEqual(walk[2].says?.title, "Walk to Kunsthaus")
            let door = m.fix(-180, 102, ARR + 120)
            XCTAssertTrue(door.arrived)
            for (k, p) in [(-185.0, 72.0), (-110, 132), (-110, 132)].enumerated() {
                let s = m.fix(p.0, p.1, ARR + 130 + 10 * Double(k))
                XCTAssertTrue(s.arrived && !s.off, "guessed: \(guessed), \(k)")
                XCTAssertEqual(s.says?.title, "You have arrived")
            }
        }
        // the bus goes past the destination
        var m = town(guessed: true, pin: at(0, 12))
        walkToStop(&m)
        m.fix(158, 2, DEP + 15)
        let s = m.fix(0, 2, DEP + 60)
        XCTAssertFalse(s.arrived)
        XCTAssertEqual([s.i, s.says?.action == .alight ? 1 : 0], [1, 1])
    }

    func testStrayFixesNearTheEndAreNoArrivalButOneThereStays() {
        let w0 = CLLocationCoordinate2D(latitude: 46.9485, longitude: 7.4382), end = CLLocationCoordinate2D(
            latitude: 46.9481,
            longitude: 7.4520
        ), bend = CLLocationCoordinate2D(latitude: 46.9481, longitude: 7.4450)
        func before(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ m: Double) -> CLLocationCoordinate2D {
            let f = m / LiveGeo.distM(a, b)
            return .init(
                latitude: b.latitude + (a.latitude - b.latitude) * f,
                longitude: b.longitude + (a.longitude - b.longitude) * f
            )
        }
        func rathaus(_ guessed: Bool) -> Traveller {
            walkOnly(
                guessed ? [w0, before(bend, w0, 20), bend, end] : [w0, bend, end],
                seconds: 810,
                approxStart: guessed ? 1 : nil
            )
        }
        let near = CLLocationCoordinate2D(latitude: 46.9480774, longitude: 7.450753)
        for guessed in [true, false] {
            var m = rathaus(guessed)
            let a = m.fix(near, NOW + 480, acc: 8)
            m.fix(.init(latitude: 46.9493026, longitude: 7.4519996), NOW + 485, acc: 8)
            let c = m.fix(near, NOW + 490, acc: 8)
            XCTAssertEqual([a, c].map { JourneyTimeline.distance($0.says?.metres ?? 0) }, ["90 m", "90 m"])
            XCTAssertFalse(c.arrived)
        }
        var m = rathaus(false)
        m.fix(before(bend, end, 82), NOW + 700)
        XCTAssertFalse(m.fix(LiveGeo.offset(end, east: 129, north: 0), NOW + 705, acc: 120).off)
        XCTAssertEqual(m.fix(before(bend, end, 82), NOW + 710).says?.metres ?? 0, 82, accuracy: 2)
        m = rathaus(true)
        XCTAssertTrue(m.fix(end, NOW + 800).arrived)
        m.wait(until: NOW + 900)
        XCTAssertTrue(m.fix(before(bend, end, 54), NOW + 920).arrived, "arrived stays, over a gap too")
        m = rathaus(true)
        let s = m.fix(before(bend, end, 54), NOW + 700)
        XCTAssertFalse(s.arrived)
        XCTAssertEqual(s.says?.metres ?? 0, 54, accuracy: 2)
    }

    func testAShortWalkFromTheBusIsNoArrivalOnTheBus() {
        let q = T.stop(1, "q", "Bern, Zytglogge", at(220, 0), at: NOW + 60), r = T.stop(
            3,
            "r",
            "Bern, Kornhausplatz",
            at(-180, 2),
            at: NOW + 360
        ), pin = at(-180, 14)
        var m = Traveller(
            [T.ride("10", q, r, via: [T.stop(2, "i", "Bern, Rathaus", at(210, 2), at: NOW + 80)]), T.walk(
                .egress,
                [at(-180, 2), pin],
                dep: NOW + 360,
                seconds: 20,
                from: r
            )],
            to: "Kunsthaus",
            pin: pin
        )
        let on = m.fix(-170, 2, NOW + 355), there = m.fix(-180, 14, NOW + 385)
        XCTAssertTrue(on.i == 0 && !on.arrived)
        XCTAssertEqual(on.says?.action, .alight)
        XCTAssertTrue(there.arrived)
    }

    func testAWalkWithNoWayIsNotWalkedAndTheDotStaysWhereGPSHasIt() throws {
        var m = walkOnly([at(0, 0), at(300, 0)], seconds: 300, approximate: true)
        let s = m.fix(130, 2, NOW + 130)
        XCTAssertEqual(s.done, 0)
        XCTAssertEqual(s.says?.metres ?? 0, 170, accuracy: 1)
        func dot(_ m: Traveller, _ e: Double, _ n: Double) throws {
            XCTAssertLessThan(
                LiveGeo.distM(CLLocationCoordinate2D(try XCTUnwrap(m.f.trackingView(now: m.now)?.dot)), at(e, n)),
                0.5
            )
        }
        m = town(guessed: true)
        for x in [20.0, 50] { m.fix(x, 3, NOW + x / 220 * 240) }
        try dot(m, 50, 0) // (on the way: on its line)
        m.fix(100, 0, NOW + 110); m.fix(150, 0, NOW + 164)
        XCTAssertEqual(m.fix(200, 3, NOW + 200).done, 200, accuracy: 0.5, "about there")
        try dot(m, 200, 3)
        m = town(approxStart: 1)
        m.fix(-3, 0, NOW + 1)
        try dot(m, -3, 0)
    }

    func testALineThatComesBackBesideItself() {
        func loop() -> Traveller {
            let a = T.stop(1, "a", "Loop, A", at(0, -400), at: NOW), b = T.stop(
                2,
                "b",
                "Loop, B",
                at(600, -370),
                at: NOW + 120
            ), c = T.stop(3, "c", "Loop, C", at(0, -340), at: NOW + 240)
            return Traveller(
                [T.ride(
                    "31",
                    a,
                    c,
                    via: [b],
                    path: [at(0, -400), at(600, -400), at(600, -370), at(600, -340), at(0, -340)],
                    pathAt: [0, 2, 4]
                )],
                to: "Loop, C",
                pin: at(0, -340)
            )
        }
        var m = loop()
        for n in 0 ... 2 { XCTAssertEqual(
            m.fix(100 * Double(n), -400, NOW + 10 * Double(n)).km,
            0.1 * Double(n),
            accuracy: 0.01
        ) }
        XCTAssertLessThan(m.fix(300, -345, NOW + 30).km, 0.4, "a stray fix nearer the way back")
        XCTAssertEqual(m.fix(400, -400, NOW + 40).km, 0.4, accuracy: 0.01)
        XCTAssertGreaterThan(m.fix(600, -360, NOW + 120).km, 0.6)
        XCTAssertGreaterThan(m.fix(450, -340, NOW + 140).km, 0.7)
        XCTAssertGreaterThan(m.fix(300, -345, NOW + 160).km, 0.8)
        m = loop()
        m.fix(100, -400, NOW + 10)
        let far = m.fix(590, -390, NOW + 12), again = m.fix(590, -390, NOW + 12)
        XCTAssertLessThan(far.km, 0.3)
        XCTAssertTrue(again.km <= far.km + 0.001 && !again.off)
        m = loop()
        XCTAssertGreaterThan(m.fix(300, -345, NOW + 60).km, 0.9)
        m.fix(350, -400, NOW + 65); m.fix(400, -400, NOW + 70)
        XCTAssertLessThan(m.fix(450, -400, NOW + 75).km, 0.5, "three fixes agree: back there")
        m = loop()
        m.fix(100, -400, NOW + 10)
        let lost = [(500.0, 15.0), (450, 17), (400, 19)].map { m.fix($0.0, -340, NOW + $0.1).km }
        XCTAssertTrue(lost[0] < 0.6 && lost[1] < 0.6 && lost[2] > 0.8, "\(lost)")
    }

    func testCoarseGPSTakesMoreToBeOffTheRoute() throws {
        var m = town()
        for x in [0.0, 20, 40] { m.fix(x, 0, NOW + x, acc: 60) }
        let off = (0 ..< 12).map { m.fix(40, 250, NOW + 42 + 2 * Double($0), acc: 60) },
            first = try XCTUnwrap(off.firstIndex { $0.off })
        XCTAssertGreaterThanOrEqual(first, 3)
        XCTAssertEqual(off[first].says?.title, "Off the route")
        XCTAssertEqual(off[first].says?.replan, true)
        XCTAssertEqual(
            [45.0, 50, 55].enumerated().map { m.fix($0.element, 0, NOW + 66 + 2 * Double($0.offset), acc: 60).off },
            [true, true, false]
        )
        m = town()
        m.fix(20, 0, NOW + 20)
        for k in 1 ... 30 { XCTAssertFalse(m.fix(20, 250, NOW + 20 + 2 * Double(k), acc: 500).off) }
    }

    func testInATunnelTheTripGoesOnWithTheVehicle() {
        var m = town()
        walkToStop(&m)
        func km(_ s: Double) -> Double {
            s <= 20 ? 0.01 * s / 20 : 0.01 + 0.39 * (s - 20) / 280
        }
        var last = Traveller.Shown()
        for s in [40.0, 80, 120, 160, 200, 235] { last = m.fix(220 - km(s) * 1000, 2, DEP + s) }
        m.wait(until: DEP + 265)
        XCTAssertEqual(last.i, 1)
        XCTAssertGreaterThan((m.shown.share - last.share) * (m.f.trip.end - m.f.trip.start), 20)
        let out = m.fix(220 - km(270) * 1000, 2, DEP + 270)
        XCTAssertEqual(out.i, 1)
        XCTAssertEqual(out.km, 0.22 + km(270), accuracy: 0.01)
    }

    func testFixesAroundTheEndAreNoArrivalBetweenThem() {
        var m = walkOnly([at(0, 0), at(100, 0), at(200, 0), at(300, 0)], seconds: 230)
        for x in [0.0, 100, 200] { m.fix(x, 0, NOW + x / 1.3) }
        for s in [218.0, 222, 226, 230] { m.fix(300, 60, NOW + s) }
        m.fix(300, -60, NOW + 243, acc: 40)
        XCTAssertEqual(m.f.view?.settled, false)
        XCTAssertFalse(m.fix(150, 0, NOW + 300).arrived)
    }

    func testTheTripIsLiveFromHalfAnHourBeforeWhicheverStartIsEarlier() {
        var m = town()
        for late in [3600.0, 0] {
            m
                .live {
                    for i in $0.calls
                        .indices
                    {
                        $0.calls[i].live = true; $0.calls[i].dep = UInt32(Double($0.calls[i].aimedDep) + late)
                    }
                }
            XCTAssertEqual(m.f.trip.steps[0].t0, NOW + late)
            XCTAssertTrue(m.f.isLive(now: NOW - 20 * 60))
            XCTAssertFalse(m.f.isLive(now: NOW - 40 * 60))
        }
    }

    // MARK: At the platform

    /// A train or tram along 2 km from a stop reached by a walk of 200 m: the platform goes on past it, the way it leaves.
    private func platform(_ mode: Kante_V1_Mode, _ category: String) -> (Traveller, dep: Double) {
        let dep = NOW + 600, a = T.stop(1, "pa", "Bern", at(200, 0), at: dep), c = T.stop(
            3,
            "pc",
            "Ostring",
            at(2200, 0),
            at: dep + 240
        )
        var m = Traveller([
            T.walk(.access, [at(200, -200), at(200, 0)], dep: NOW, seconds: 180, to: a),
            T.ride(
                "7",
                a,
                c,
                via: [T.stop(2, "pb", "Wankdorf", at(1200, 0), at: dep + 120)],
                category: category,
                mode: mode
            ),
            T.walk(.egress, [at(2200, 0), at(2200, 12)], dep: dep + 240, seconds: 20, from: c),
        ], to: "Home", pin: at(2200, 12))
        for k in 0 ... 4 { m.fix(200, -200 + 50 * Double(k), NOW + 40 * Double(k)) }
        return (m, dep)
    }

    func testWaitingFurtherAlongThePlatformIsNeitherOffTheRouteNorOnBoardNorMissed() {
        for (mode, category, m) in [(Kante_V1_Mode.rail, "S", 60.0), (.rail, "S", 200), (.tram, "T", 60)] {
            var (me, dep) = platform(mode, category)
            for when in [-300.0, -298, -296, -290, -90, -50, 0, 30, 120, 300, 500, 900] {
                let s = me.fix(200 + m + when.truncatingRemainder(dividingBy: 3), 1, dep + when).says
                XCTAssertEqual(s?.action, .wait, "\(category), \(m) m along at \(when) s: \(s?.spoken ?? "-")")
                XCTAssertEqual(s?.title, "Bern")
            }
            me.live(state: .observed, observed: 1)
            XCTAssertEqual(me.fix(200 + m, 1, dep + 901).says?.action, .missed)
        }
    }

    func testATrainYouAreOnIsNoticedAsItLeavesAndNeitherAJumpNorARunIsIt() throws {
        func onBoard(_ s: Traveller.Shown) -> Bool {
            [.ride, .alight].contains(s.says?.action)
        }
        var (me, dep) = platform(.rail, "S")
        me.fix(220, 1, dep)
        let noticed = try XCTUnwrap((1 ... 25)
            .first { onBoard(me.fix(220 + 0.4 * Double($0 * $0), 1, dep + Double($0))) })
        XCTAssertLessThanOrEqual(noticed, 18)
        XCTAssertLessThan(0.4 * Double(noticed * noticed), 150)
        XCTAssertTrue(onBoard(me.fix(400, 1, dep + 60)), "held at a signal beside the platform")
        me.live { $0.calls[0].skipped = true }
        XCTAssertNotEqual(me.says?.action, .skipped, "the stop to get on no longer matters")
        (me, dep) = platform(.rail, "S")
        for k in 0 ... 30 { XCTAssertFalse(
            onBoard(me.fix(200 + (k < 12 ? 20 : 120), 1, dep + Double(k))),
            "a jump at \(k) s"
        ) }
        (me, dep) = platform(.rail, "S")
        for k in 0 ... 40 { XCTAssertFalse(
            onBoard(me.fix(200 + 4.5 * Double(k), 1, dep + Double(k))),
            "running at \(k) s"
        ) }
        for (acc, speed, on) in [
            (45.0, nil, false),
            (45, 0, false),
            (15, 0.2, false),
            (45, 10, true),
            (25, nil, true)
        ] as [(Double, Double?, Bool)] {
            (me, dep) = platform(.rail, "S")
            var seen = false
            for k in 0 ... 25 { seen = onBoard(me.fix(
                220 + 10 * Double(k),
                1,
                dep + Double(k),
                acc: acc,
                speed: speed
            )) || seen }
            XCTAssertEqual(seen, on, "\(acc) m, \(speed ?? -1) m/s")
        }
        (me, dep) = platform(.rail, "S")
        me.fix(220, 1, dep)
        XCTAssertTrue(onBoard(me.fix(600, 1, dep + 40)), "past the platform")
    }

    // MARK: Stops left out

    /// A bus along a straight kilometre, a stop every 200 m, a minute from one to the next.
    private func line() -> Traveller {
        func halt(_ k: Int) -> Kante_V1_StopCall {
            T.stop(
                UInt32(k + 1),
                "l\(k)",
                "Halt \(k)",
                at(200 * Double(k), 0),
                at: NOW + 60 * Double(k),
                live: true
            )
        }
        return Traveller([T.ride("10", halt(0), halt(5), via: (1 ... 4).map(halt))], to: "Halt 5", pin: at(1000, 0))
    }

    func testAStopOfYoursLeftOutByTheLiveData() {
        var m = line()
        m.fix(0, 0, NOW - 120)
        m.live { $0.calls[0].skipped = true }
        XCTAssertEqual(m.says?.title, "Bus 10 no longer stops at Halt 0")
        XCTAssertEqual(m.says?.kind, .trouble)
        XCTAssertEqual(m.fix(3, 0, NOW + 30).says?.title, "Bus 10 no longer stops at Halt 0", "its time come: still so")
        XCTAssertEqual(m.fix(150, 0, NOW + 40).says?.title, "Get off at Halt 5", "on board: of no matter")
        m.wait(until: NOW + 140)
        XCTAssertEqual(m.says?.title, "Get off at Halt 5", "GPS lost since: still on board")
        m.live { $0.calls[5].skipped = true }
        XCTAssertEqual(m.says?.title, "Bus 10 no longer stops at Halt 5")
        XCTAssertEqual(
            m.fix(900, 0, NOW + 320).says?.title,
            "Bus 10 no longer stops at Halt 5",
            "past its time, still on it"
        )

        m = line()
        m.wait(until: NOW - 600)
        m.live { $0.calls[0].skipped = true }
        XCTAssertEqual(m.says?.title, "Bus 10 no longer stops at Halt 0")
        m.wait(until: NOW + 30)
        XCTAssertEqual(m.says?.kind, .trouble)
    }

    func testTheNextStopCountsNeitherOneLeftOutNorOnePassedSinceGPSWasLost() {
        var m = line()
        m.fix(0, 0, NOW)
        XCTAssertEqual(m.fix(650, 0, NOW + 195).says?.stops, 2)
        XCTAssertEqual(m.says?.nextStop, "Halt 4")
        XCTAssertEqual(m.says?.alight, false)
        m.live { $0.calls[4].skipped = true }
        XCTAssertEqual(m.says?.alight, true)
        XCTAssertEqual(m.says?.stopsText, "Next stop")

        m = line()
        m.fix(0, 0, NOW)
        XCTAssertEqual(m.fix(450, 0, NOW + 135).says?.stops, 3)
        m.wait(until: NOW + 200)
        XCTAssertEqual(m.says?.stops, 2, "a tunnel: past Halt 3 by its times")

        m = line()
        m.wait(until: NOW + 200)
        XCTAssertEqual(m.says?.stops, 2)
        XCTAssertEqual(m.says?.kind, .estimated)
        m.live { $0.calls[4].skipped = true }
        XCTAssertEqual(m.says?.alight, true, "by the timetable")
        XCTAssertEqual(m.says?.timetable, true)
    }

    // MARK: Off a through bus

    func testTheFirstStepsOffAThroughBus() {
        let dep = NOW + 30, arr = dep + 300
        let q = T.stop(1, "q", "Bern, Zytglogge", at(220, 0), at: dep), r = T.stop(
            3,
            "r",
            "Bern, Kornhausplatz",
            at(-180, 2),
            at: arr
        ), end = at(-60, 2)
        var quayed = r
        (quayed.quay.precision, quayed.quay.label) = (.edge, "")
        var m = Traveller(
            [T.ride("10", q, quayed, via: [T.stop(2, "i", "Bern, Rathaus", at(210, 2), at: dep + 20)]), T.walk(
                .egress,
                [at(-180, 2), end],
                dep: arr,
                seconds: 90,
                from: quayed
            )],
            to: "Park",
            pin: end
        )
        let edge = PlatformEdge(
            ref: "",
            key: "",
            bearing: 270,
            recordedBearing: true,
            level: nil,
            longitude: at(-180, 2).longitude,
            latitude: at(-180, 2).latitude
        )
        func cue(_ m: Traveller) -> String? {
            m.f.guidance(now: m.now) { _ in [edge] }?.cue
        }
        m.fix(220, 0, dep)
        m.fix(140, 2, dep + 40, acc: 4)
        XCTAssertNil(cue(m), "no trip")
        func answer(_ m: inout Traveller) {
            m.live { t in
                t.calls[2] = quayed
                var next = T.stop(4, "z", "Bern, Next", self.at(-480, 2), at: arr + 60)
                next.quay.precision = .edge
                t.calls.append(next)
            }
        }
        answer(&m)
        XCTAssertNil(m.says?.cue, "no boarding points known")
        XCTAssertEqual(cue(m), "When you get off, head toward the back of the bus")
        m.fix(-180, 2, arr, acc: 4)
        answer(&m)
        m.fix(-175, 2, arr + 4, acc: 4)
        XCTAssertEqual(cue(m), "Head toward the back of the bus")
        m.fix(-169, 2, arr + 8, acc: 4)
        m.fix(-162, 2, arr + 13, acc: 4)
        XCTAssertEqual(cue(m), "Continue straight")
        m.fix(-134, 2, arr + 34, acc: 4)
        XCTAssertNil(cue(m))
    }
}
