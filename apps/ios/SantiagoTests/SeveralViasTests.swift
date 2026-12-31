// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Several vias on one trip (group 29 of apps/web/tests/test_via_plan.mts): each is found where the journey has it, with its own walk and stay.
final class SeveralViasTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias T = Town
    private let t0 = Town.noon
    private let q = Town.at(400, 0), end = Town.at(400, -3010)

    private func via(_ title: String, _ p: CLLocationCoordinate2D, stay: Int, id: String? = nil) -> JourneyVia {
        JourneyVia(place: JourneyEnd(title: title, at: p, kanteID: id.map { "st:\($0)" }), stayS: stay)
    }
    private var lunch: JourneyVia { via("Lunch", T.at(200, 0), stay: 900) }
    private var shop: JourneyVia { via("Shop", T.at(400, -1100), stay: 1800) }
    private var wankdorf: JourneyVia { via("Bern, Wankdorf", T.at(400, -2000), stay: 0, id: "t") }
    private var all: JourneyVia { .chain([lunch, shop, wankdorf])! }

    private func stop(_ seq: UInt32, _ id: String, _ north: Double, _ s: Double) -> Kante_V1_StopCall {
        T.stop(
            seq,
            id,
            "Stop \(id)",
            T.at(400, north),
            at: t0 + s
        )
    }
    private func walk(
        _ kind: Kante_V1_WalkKind,
        _ pts: [CLLocationCoordinate2D],
        _ s: Double,
        _ seconds: Double,
        to: Kante_V1_StopCall? = nil
    ) -> Kante_V1_Leg {
        T.walk(kind, pts, dep: t0 + s, seconds: seconds, to: to)
    }
    /// To lunch, to the bus, to the shop and back, and past Wankdorf.
    private var legs: [Kante_V1_Leg] {
        let s = T.at(400, -1000), z = T.at(400, -1100)
        return [
            walk(.toVia, [T.at(0, 0), T.at(200, 0)], 0, 150),
            walk(.fromVia, [T.at(200, 0), q], 1050, 154, to: stop(1, "q", 0, 0)),
            T.ride("A", stop(1, "q", 0, 1260), stop(2, "s", -1000, 1560)),
            walk(.toVia, [s, z], 1560, 80),
            walk(.fromVia, [z, s], 3440, 80, to: stop(1, "s", -1000, 0)),
            T.ride("B", stop(1, "s", -1000, 3600), stop(3, "u", -3000, 4200), via: [stop(2, "t", -2000, 3900)])
        ]
    }
    private func timeline(_ via: JourneyVia, _ legs: [Kante_V1_Leg]) -> JourneyTimeline {
        var t = JourneyTimeline(Journey(Fx.journey("m", legs)), destination: "Home", via: via)
        t.applyLiveTimes(now: 0)
        return t
    }
    private func spots(_ t: JourneyTimeline) -> [JourneyTimeline.ViaSpot?] {
        (t.via?.all ?? [])
            .map { t.spot($0.number) }
    }
    private func traveller(_ via: JourneyVia, _ legs: [Kante_V1_Leg]) -> Traveller {
        var m = Traveller(legs, to: "Home", pin: end, via: via)
        m.answer = { _ in .down }
        return m
    }
    /// Walks to lunch, on the time of the plan: there, within 30 m of it, from 130 s on (`noteThere`), so that at 400 s 630 of its 900 are left.
    private func atLunch(_ via: JourneyVia) -> Traveller {
        var m = traveller(via, legs)
        for k in 0 ... 30 { m.fix(200 * Double(k) / 30, 0, t0 + 5 * Double(k)) }
        return m
    }

    // MARK: The chain

    func testAChainOfVias() throws {
        XCTAssertEqual(all.all.map(\.place.title), ["Lunch", "Shop", "Bern, Wankdorf"])
        XCTAssertEqual(all.all.map(\.number), [3, 2, 1])
        XCTAssertEqual(all.numbered(2), .chain([shop, wankdorf]))
        XCTAssertEqual([all.numbered(0), all.numbered(4)], [nil, nil])
        XCTAssertNil(JourneyVia.chain([]))
        XCTAssertEqual(JourneyVia.chain(all.all), all, "each of them had its own after it")
        XCTAssertTrue(all.isValid)
        XCTAssertFalse(JourneyVia.chain([lunch, lunch, shop, wankdorf])!.isValid, "the engine takes three")
        XCTAssertTrue(JourneyVia.chain([shop, via("Night", T.at(0, 9), stay: 41_400)])!.isValid)
        XCTAssertFalse(JourneyVia.chain([shop, via("Night", T.at(0, 9), stay: 41_401)])!.isValid, "twelve hours in all")
        XCTAssertFalse(JourneyVia.chain([shop, via(" ", T.at(0, 9), stay: 0)])!.isValid)
        let data = try JSONEncoder().encode(all)
        XCTAssertEqual(try JSONDecoder().decode(JourneyVia.self, from: data), all)
        // one kept by the app when it knew a single one
        let old = Data(#"{"place":{"title":"Pin","latitude":46.9,"longitude":7.4},"stayS":600}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(JourneyVia.self, from: old),
            JourneyVia(place: JourneyEnd(title: "Pin", latitude: 46.9, longitude: 7.4), stayS: 600)
        )
    }

    // MARK: The steps

    func testEachIsFoundWhereTheJourneyHasIt() {
        let t = timeline(all, legs)
        XCTAssertEqual(t.steps.map(\.kind), [.walk, .walk, .ride, .walk, .walk, .ride, .arrive])
        XCTAssertEqual(spots(t), [.init(i: 0, walk: .to), .init(i: 3, walk: .to), .init(i: 5, stop: 1)])
        XCTAssertEqual([t.steps[0].toName, t.steps[3].toName], ["Lunch", "Shop"])
        XCTAssertEqual([t.steps[1].t0, t.steps[4].t0], [t0 + 1050, t0 + 3440], "each stay after its own walk")
        XCTAssertEqual(t.viaArrival(2, now: 0)?.t, t0 + 1640)
        XCTAssertEqual(t.viaSpare(at: 1, now: 0)?.seconds, 56)
        XCTAssertEqual(t.viaSpare(at: 4, now: 0)?.seconds, 80)
        // the walks of the plan are the very ones, though there are two of each kind
        XCTAssertEqual([0, 1, 3, 4].map { t.place(part: $0, kmIn: 0)?.i }, [0, 1, 3, 4])
    }

    func testTheSheetHasARowForEach() {
        let t = timeline(all, legs), c = SheetContext(now: 0)
        let rows = t.items(c).compactMap { item -> String? in
            if case .place(let p) = item,
               p.kind == .via { return "\(p.clock) \(p.name) · \(p.note ?? "")" } else { return nil }
        }
        XCTAssertEqual(rows, ["12:02 Lunch · Via · stay at least 15 min", "12:27 Shop · Via · stay at least 30 min"])
        let rides = t.items(c).compactMap { if case .ride(let r) = $0 { return r } else { return nil } }
        XCTAssertEqual(rides.map { $0.notes.filter { $0.icon == .stay }.map(\.name) }, [[], ["Stop t"]])
        XCTAssertEqual(rides[1].parts.flatMap(\.stops).filter(\.isVia).map(\.name), ["Stop t"])
        XCTAssertEqual(
            t.chain().items
                .compactMap { if case .via(let n, let seated) = $0 { return "\(n) \(seated)" } else { return nil } },
            ["Lunch false", "Shop false", "Bern, Wankdorf true"]
        )
        XCTAssertTrue(t.notices().isEmpty)
        // one that is skipped is gone through no more, the others are
        var live = Kante_V1_Trip()
        live.calls = t.rides[1].legs[0].calls
        live.calls[1].skipped = true
        live.liveInfo.state = .predicted
        var gone = t
        gone.apply(live, ride: 1, leg: 0, at: Date(timeIntervalSince1970: t0))
        XCTAssertEqual(gone.notices().map(\.name), ["Bern, Wankdorf"])
        XCTAssertEqual(spots(gone).map { $0?.i }, [0, 3, nil])
    }

    func testOnlyTheWalkThatIsTooLongIsMarked() {
        var j = Fx.journey("m", legs, alerts: [Fx.alert(.longWalk, leg: 3)])
        XCTAssertEqual(
            JourneyTimeline(Journey(j), destination: "Home", via: all).chain(showLong: true).items
                .compactMap { if case .walk(
                    _,
                    let over
                ) = $0 { return over } else { return nil } },
            [true],
            "the other walks are short, and said nothing of"
        )
        j.alerts = []
        XCTAssertFalse(JourneyTimeline(Journey(j), destination: "Home", via: all).chain(showLong: true).items
            .contains { if case .walk(
                _,
                true
            ) = $0 { return true } else { return false } })
    }

    func testTwoStaysAtOneChange() {
        let m = via("Markt", T.at(400, -1000), stay: 1200, id: "m"), x = via(
            "Kreuz",
            T.at(400, -1200),
            stay: 1200,
            id: "x"
        ), dep = 660.0 + 1200 + 160 + 1200 + 180
        let legs = [
            walk(.access, [T.at(0, 0), q], 0, 300, to: stop(1, "q", 0, 0)),
            T.ride("A", stop(1, "q", 0, 360), stop(2, "m", -1000, 660)),
            walk(.transfer, [T.at(400, -1000), T.at(400, -1200)], 1860, 160, to: stop(1, "x", -1200, 0)),
            T.ride("B", stop(1, "x", -1200, dep), stop(2, "u", -3000, 4200))
        ]
        let t = timeline(.chain([m, x])!, legs)
        XCTAssertEqual(spots(t), [.init(i: 2), .init(i: 2)])
        XCTAssertEqual(t.viaStay(at: 2), 2400)
        XCTAssertEqual(t.spare(at: 2, now: 0)?.seconds, 180)
        XCTAssertEqual(
            t.viaArrival(1, now: 0)?.t,
            t0 + 660 + 1200 + 160,
            "at the second after the stay at the first and the walk"
        )
        XCTAssertEqual(t.viaArrival(now: 0)?.t, t0 + 660)
        // waiting at the first: still on time
        var w = traveller(.chain([m, x])!, legs)
        w.fix(400, -1000, t0 + 665)
        w.fix(400, -1000, t0 + 1260)
        XCTAssertEqual(w.f.trip.spare(at: 2, place: w.f.surePlace(now: w.now).place, now: w.now)?.seconds, 180)
    }

    func testAStayAtTheStopWalkedToFromAPlace() {
        let x = via("Kreuz", T.at(400, -100), stay: 1200, id: "q")
        let t = timeline(
            .chain([lunch, x])!,
            [
                walk(.toVia, [T.at(0, 0), T.at(200, 0)], 0, 150),
                walk(.fromVia, [T.at(200, 0), q], 1050, 154, to: stop(1, "q", 0, 0)),
                T.ride("A", stop(1, "q", 0, 1050 + 154 + 1200 + 60), stop(2, "u", -3000, 4200))
            ]
        )
        XCTAssertEqual(spots(t), [.init(i: 0, walk: .to), .init(i: 2, stop: 0)])
        XCTAssertEqual(t.viaSpare(at: 1, now: 0)?.seconds, 60)
    }

    func testAStayWhereTheRideEndsComesBeforeTheWalkToTheNext() {
        let m = via("Markt", T.at(400, -1000), stay: 1200, id: "m"), cafe = via("Café", T.at(400, -1300), stay: 600),
            there = [
                T.at(400, -1000),
                T.at(400, -1300)
            ]
        let t = timeline(
            .chain([m, cafe])!,
            [
                walk(.access, [T.at(0, 0), q], 0, 300, to: stop(1, "q", 0, 0)),
                T.ride("A", stop(1, "q", 0, 360), stop(2, "m", -1000, 660)),
                walk(.toVia, there, 1860, 240),
                walk(.fromVia, there.reversed(), 2700, 240, to: stop(1, "m", -1000, 0)),
                T.ride("B", stop(1, "m", -1000, 3000), stop(2, "u", -3000, 4200))
            ]
        )
        XCTAssertEqual(spots(t), [.init(i: 1, stop: 1), .init(i: 2, walk: .to)])
        XCTAssertEqual(t.steps[2].t0, t0 + 1860)
        XCTAssertEqual(t.viaSpare(at: 3, now: 0)?.seconds, 60)
    }

    /// The same on every client: test_via_plan.mts, TimelineTest.kt and timeline/tests.rs.
    func testAStayAtAPlaceIsNotCutShortForTheRideOn() {
        let there = [T.at(400, -1000), T.at(400, -1300)]
        for (dep, level) in [(760.0, Spare.Level.missed), (780, .tight), (890, .ok)] {
            let t = timeline(via("Café", T.at(400, -1300), stay: 60), [
                walk(.access, [T.at(0, 0), q], 0, 300, to: stop(1, "q", 0, 0)),
                T.ride("A", stop(1, "q", 0, 360), stop(2, "m", -1000, 660)),
                walk(.toVia, there, 660, 20),
                walk(.fromVia, there.reversed(), 740, 30, to: stop(1, "m", -1000, 0)),
                T.ride("B", stop(1, "m", -1000, dep), stop(2, "u", -3000, 4200))
            ])
            let spare = t.viaSpare(at: 3, now: 0)
            XCTAssertEqual(spare?.seconds, dep - 770)
            XCTAssertEqual(spare?.level, level)
        }
    }

    func testAStationGoneThroughTwice() {
        let m = via("Markt", T.at(400, -1000), stay: 300, id: "m"), w = via(
            "Bern, Wankdorf",
            T.at(400, -2000),
            stay: 300,
            id: "t"
        )
        let t = timeline(
            .chain([m, w, m])!,
            [
                walk(.access, [T.at(0, 0), q], 0, 300, to: stop(1, "q", 0, 0)),
                T.ride("A", stop(1, "q", 0, 360), stop(2, "m", -1000, 660)),
                T.ride("B", stop(1, "m", -1000, 1080), stop(2, "t", -2000, 1380)),
                T.ride("C", stop(1, "t", -2000, 1800), stop(2, "m", -1000, 2100)),
                walk(.fromVia, [T.at(400, -1000), T.at(400, -1300)], 2400, 240)
            ]
        )
        XCTAssertEqual(t.steps.map(\.kind), [.walk, .ride, .change, .ride, .change, .ride, .walk, .arrive])
        XCTAssertEqual(spots(t).map { $0?.i }, [2, 4, 6], "each visit in its place")
    }

    /// The vehicle makes stops the plan had not heard of, before and after the via: it is still the stop it was, with its stay.
    func testAStopMadeAfterAllMovesNoVia() {
        let w = via("Bern, Wankdorf", T.at(400, -2000), stay: 0, id: "t"), calls = [
            stop(1, "s", -1000, 360),
            stop(4, "t", -2000, 900),
            stop(9, "u", -3000, 1500)
        ]
        var t = timeline(
            .chain([lunch, w])!,
            [
                walk(.toVia, [T.at(0, 0), T.at(200, 0)], 0, 150),
                walk(.fromVia, [T.at(200, 0), T.at(400, -1000)], 200, 154, to: stop(1, "s", -1000, 0)),
                T.ride("B", calls[0], calls[2], via: [calls[1]])
            ]
        )
        XCTAssertEqual(spots(t).last??.stop, 1)
        t.apply(
            .with { $0.calls = [
                calls[0],
                stop(2, "x", -1300, 500),
                stop(3, "y", -1600, 700),
                calls[1],
                stop(6, "z", -2500, 1200),
                calls[2]
            ] },
            ride: 0,
            leg: 0,
            at: Date(timeIntervalSince1970: t0)
        )
        t.applyLiveTimes(now: 0)
        XCTAssertEqual(t.rides[0].stops.map(\.quay.stationID), ["s", "x", "y", "t", "z", "u"].map { "st:\($0)" })
        XCTAssertEqual(spots(t).last??.stop, 3)
    }

    // MARK: On the way

    func testWhichOfThemAreBehind() {
        var m = atLunch(all)
        m.fix(200, 0, t0 + 400)
        XCTAssertFalse(m.f.isViaDone(now: m.now))
        XCTAssertTrue(
            m.f.isViaDone(asking: .init(fromHere: true), now: m.now),
            "the engine plans nothing through one so near"
        )
        XCTAssertFalse(m.f.isViaDone(1, asking: .init(fromHere: true), now: m.now) || m.f.isViaDone(
            3,
            asking: .init(fromHere: true),
            now: m.now
        ))
        XCTAssertEqual(
            m.f.trip.viaAhead(place: m.f.surePlace(now: m.now).place, here: m.f.position, now: m.now)?.all.map(\.stayS),
            [630, 1800, 0],
            "what is left of the first stay"
        )
        m.fix(200, 0, t0 + 1100)
        m.fix(320, 0, t0 + 1140)
        XCTAssertTrue(m.f.isViaDone(now: m.now))
        XCTAssertFalse(m.f.isViaDone(1, now: m.now))
        XCTAssertEqual(
            m.f.trip.viaAhead(place: m.f.surePlace(now: m.now).place, here: m.f.position, now: m.now),
            .chain([shop, wankdorf])
        )
        // a single one is planned through also from where it is
        var one = atLunch(lunch)
        one.fix(200, 0, t0 + 400)
        XCTAssertFalse(one.f.isViaDone(asking: .init(fromHere: true), now: one.now))
    }

    func testAtTheSecondWithTheFirstBehind() {
        let near = via("Shop", T.at(320, 0), stay: 1800)
        var m = atLunch(.chain([lunch, near, wankdorf])!)
        m.fix(200, 0, t0 + 1100)
        m.fix(320, 0, t0 + 1140)
        XCTAssertTrue(m.f.isViaDone(now: m.now))
        XCTAssertFalse(m.f.isViaDone(1, now: m.now))
        XCTAssertTrue(m.f.isViaDone(1, asking: .init(fromHere: true), now: m.now))
    }

    func testTheWayAheadKeepsThoseToCome() {
        var m = atLunch(all)
        let trip = FollowedTrip(from: nil, startsHere: true, to: JourneyEnd(title: "Home", at: end), via: all)
        func ahead(_ been: Int) -> [Int]? {
            let at = m.f.surePlace(now: m.now)
            return trip.ahead(on: m.f.trip, place: at.place, here: at.here, been: been, now: m.now).via?.all
                .map(\.stayS)
        }
        m.fix(200, 0, t0 + 400)
        XCTAssertEqual(ahead(0), [630, 1800, 0])
        XCTAssertEqual(ahead(1), [1800, 0])
        m.fix(200, 0, t0 + 1100)
        m.fix(320, 0, t0 + 1140)
        XCTAssertEqual(ahead(0), [900, 1800, 0], "it looks done with, and they say they have not been there")
        XCTAssertEqual(ahead(1), [1800, 0])
        XCTAssertNil(ahead(3))
    }

    // MARK: Changed on the way

    func testAChangedListKeepsTheStayBegun() {
        var m = atLunch(lunch)
        let trip = FollowedTrip(from: nil, startsHere: true, to: JourneyEnd(title: "Home", at: end), via: lunch)
        m.fix(200, 0, t0 + 400)
        func stays(_ vias: [JourneyVia]) -> [Int]? {
            let at = m.f.surePlace(now: m.now)
            return trip.by(vias).ahead(on: m.f.trip, place: at.place, here: at.here, now: m.now).via?.all.map(\.stayS)
        }
        XCTAssertEqual(stays([lunch, shop]), [630, 1800], "one more after it: it has another number now")
        XCTAssertEqual(stays([shop, lunch]), [1800, 900])
        XCTAssertNil(stays([]))
        XCTAssertFalse(m.f.isViaDone(asking: .init(fromHere: true), now: m.now))
        XCTAssertTrue(
            m.f.isViaDone(asking: .init(among: true, fromHere: true), now: m.now),
            "beside another one it cannot be planned through from here"
        )
        XCTAssertEqual(m.f.viasBehind(now: m.now), 0)
        m.fix(200, 0, t0 + 1100)
        m.fix(320, 0, t0 + 1140)
        XCTAssertEqual(m.f.viasBehind(now: m.now), 1)
    }

    func testThoseBehindAreTakenOffOnceEach() {
        XCTAssertEqual([lunch, shop, lunch].without([lunch]), [shop, lunch])
        XCTAssertEqual([shop].without([lunch, wankdorf]), [shop])
        XCTAssertEqual([lunch, shop].without([]), [lunch, shop])
        XCTAssertEqual([lunch, shop].room(at: 0), JourneyVia.longestStay - 1800)
    }
}
