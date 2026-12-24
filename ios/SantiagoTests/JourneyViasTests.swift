// LOGIC_TEST
import CoreLocation
import Foundation
import XCTest
@testable import Santiago

private typealias T = Town

/// A journey through several vias, and what a via changed on the way needs to know. Ported from groups 28 and 29 of tools/test_via_plan.mts.
final class JourneyViasTests: XCTestCase {
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D { T.at(e, n) }
    private func via(_ title: String, _ e: Double, _ n: Double, stay: Int, id: String? = nil) -> JourneyVia {
        JourneyVia(place: JourneyEnd(title: title, latitude: at(e, n).latitude, longitude: at(e, n).longitude, kanteID: id), stayS: stay)
    }
    private func stop(_ seq: UInt32, _ id: String, _ n: Double, _ t: Double) -> Kante_V1_StopCall { T.stop(seq, id, "Bern, \(id)", at(400, n), at: t, live: true) }
    private let t0 = T.noon + 3600
    private var lunch: JourneyVia { via("Lunch", 200, 0, stay: 900) }
    private var shop: JourneyVia { via("Shop", 400, -1100, stay: 1800) }
    private var wankdorf: JourneyVia { via("Bern, Wankdorf", 400, -2000, stay: 0, id: "st:t") }
    private var markt: JourneyVia { via("Markt", 400, -1000, stay: 1200, id: "st:m") }

    /// By Lunch on foot, the bus A, by Shop on foot, and the bus B through Wankdorf.
    private var legs: [Kante_V1_Leg] {
        let t = t0
        return [
            T.walk(.toVia, [at(0, 0), at(200, 0)], dep: t, seconds: 150), T.walk(.fromVia, [at(200, 0), at(400, -100)], dep: t + 1050, seconds: 154, to: stop(1, "q", -100, t)),
            T.ride("A", stop(1, "q", -100, t + 1260), stop(2, "s", -1000, t + 1560)),
            T.walk(.toVia, [at(400, -1000), at(400, -1100)], dep: t + 1560, seconds: 80), T.walk(.fromVia, [at(400, -1100), at(400, -1000)], dep: t + 3440, seconds: 80, to: stop(1, "s", -1000, t)),
            T.ride("B", stop(1, "s", -1000, t + 3600), stop(3, "u", -3000, t + 4200), via: [stop(2, "t", -2000, t + 3900)]),
        ]
    }
    private func traveller(_ legs: [Kante_V1_Leg], _ vias: [JourneyVia]) -> Traveller { Traveller(legs, to: "Home", pin: at(400, -3010), vias: vias) }
    private func spots(_ m: Traveller) -> [JourneyTimeline.ViaSpot?] { m.f.trip.vias.indices.map { m.f.trip.viaSpot($0) } }
    /// At Lunch, 200 m along the first walk.
    private func walkThere(_ m: inout Traveller) {
        for k in 0...30 { m.fix(min(Double(k) * 6.5, 200), 0, t0 + Double(k) * 5) }
        m.fix(200, 0, t0 + 155)
    }

    func testEachViaIsFoundWhereTheJourneyHasIt() {
        let m = traveller(legs, [lunch, shop, wankdorf]), steps = m.f.trip.steps
        XCTAssertEqual(spots(m), [.init(i: 0, walk: .to), .init(i: 3, walk: .to), .init(i: 5, stop: 1)])
        XCTAssertEqual([steps[0].toName, steps[3].toName], ["Lunch", "Shop"])
        XCTAssertEqual([steps[1].t0, steps[4].t0], [t0 + 1050, t0 + 3440], "each walk on after its own stay")
    }

    func testAViaIsBehindThemOneAfterTheOther() {
        let vias = [lunch, shop, wankdorf]
        var m = traveller(legs, vias)
        walkThere(&m)
        m.fix(200, 0, t0 + 400)
        XCTAssertFalse(m.f.isViaDone(0, now: m.now))
        XCTAssertTrue(m.f.isAtVia(0, now: m.now), "the stay is not over, and the engine plans nothing from so near")
        XCTAssertEqual(m.f.trip.viaAhead(place: m.f.track?.snap.place, here: at(200, 0), now: m.now)?.n, 0)
        m.fix(200, 0, t0 + 1100)
        m.fix(320, 0, t0 + 1140)
        XCTAssertTrue(m.f.isViaDone(0, now: m.now))
        XCTAssertFalse(m.f.isViaDone(1, now: m.now))
        let ahead = FollowedTrip(to: JourneyEnd(title: "Home", at: at(400, -3010)), vias: vias).ahead(on: m.f.trip, place: m.f.track?.snap.place, here: at(320, 0), been: 1, now: m.now)
        XCTAssertEqual(ahead.vias, [shop, wankdorf], "on through the others, with all of their stays")
    }

    func testTwoStaysAtOneChange() throws {
        let kreuz = via("Kreuz", 400, -1200, stay: 1200, id: "st:x"), t = t0
        var m = traveller([
            T.walk(.access, [at(0, 0), at(400, -100)], dep: t, seconds: 300, to: stop(1, "q", -100, t)), T.ride("A", stop(1, "q", -100, t + 360), stop(2, "m", -1000, t + 660)),
            T.walk(.transfer, [at(400, -1000), at(400, -1200)], dep: t + 1860, seconds: 160, from: stop(2, "m", -1000, t), to: stop(1, "x", -1200, t)),
            T.ride("B", stop(1, "x", -1200, t + 660 + 1200 + 160 + 1200 + 180), stop(2, "u", -3000, t + 4200)),
        ], [markt, kreuz])
        XCTAssertEqual(m.f.trip.steps[2].kind, .change)
        XCTAssertEqual(m.f.trip.viaStay(at: 2), 2400)
        func check(_ place: StepPlace?, _ why: String) throws {
            XCTAssertEqual(try XCTUnwrap(m.f.trip.spare(at: 2, place: place, now: m.now)).seconds, 180, accuracy: 1, why)
            XCTAssertEqual(try XCTUnwrap(m.f.trip.viaArrival(1, place: StepPlace(i: 2, kmIn: 0), now: m.now)).t - t, 660 + 1200 + 160, accuracy: 1, why)
        }
        m.now = t + 300
        try check(nil, "each at its own stop")
        m.fix(400, -1000, t + 665)
        m.fix(400, -1000, t + 660 + 600)
        XCTAssertEqual(m.f.track?.i, 2)
        try check(m.f.track?.snap.place, "waiting at the first: still on time")
    }

    func testAStayAtTheStopWalkedToFromAPlaceCountsToo() {
        let t = t0, m = traveller([
            T.walk(.toVia, [at(0, 0), at(200, 0)], dep: t, seconds: 150), T.walk(.fromVia, [at(200, 0), at(400, -100)], dep: t + 1050, seconds: 154, to: stop(1, "q", -100, t)),
            T.ride("A", stop(1, "q", -100, t + 1050 + 154 + 1200 + 60), stop(2, "u", -3000, t + 4200)),
        ], [lunch, via("Kreuz", 400, -100, stay: 1200, id: "st:q")])
        XCTAssertEqual(m.f.trip.viaSpare(at: 1, now: t - 60)?.seconds ?? 0, 60, accuracy: 1)
    }

    func testAStayWhereTheRideEndsComesBeforeTheWalkToTheNextVia() throws {
        let t = t0, on = t + 660 + 1200 + 240 + 600, m = traveller([
            T.walk(.access, [at(0, 0), at(400, -100)], dep: t, seconds: 300, to: stop(1, "q", -100, t)), T.ride("A", stop(1, "q", -100, t + 360), stop(2, "m", -1000, t + 660)),
            T.walk(.toVia, [at(400, -1000), at(400, -1300)], dep: t + 660 + 1200, seconds: 240), T.walk(.fromVia, [at(400, -1300), at(400, -1000)], dep: on, seconds: 240, to: stop(1, "m", -1000, t)),
            T.ride("B", stop(1, "m", -1000, on + 240 + 60), stop(2, "u", -3000, t + 4200)),
        ], [markt, via("Café", 400, -1300, stay: 600)])
        XCTAssertEqual(try XCTUnwrap(m.f.trip.steps[2].t0) - t, 660 + 1200, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(m.f.trip.viaSpare(at: 3, now: t - 60)).seconds, 60, accuracy: 1)
    }

    func testAStationGoneThroughTwice() {
        var (there, between) = (markt, wankdorf)
        (there.stayS, between.stayS) = (300, 300)
        let t = t0, m = traveller([
            T.walk(.access, [at(0, 0), at(400, -100)], dep: t, seconds: 300, to: stop(1, "q", -100, t)), T.ride("A", stop(1, "q", -100, t + 360), stop(2, "m", -1000, t + 660)),
            T.ride("B", stop(1, "m", -1000, t + 1080), stop(2, "t", -2000, t + 1380)), T.ride("C", stop(1, "t", -2000, t + 1800), stop(2, "m", -1000, t + 2100)),
            T.walk(.fromVia, [at(400, -1000), at(400, -1300)], dep: t + 2400, seconds: 240),
        ], [there, between, there])
        XCTAssertEqual(m.f.trip.steps.map(\.kind), [.walk, .ride, .change, .ride, .change, .ride, .walk, .arrive])
        XCTAssertEqual(spots(m).map { $0?.i }, [2, 4, 6], "each visit in its place")
    }

    // MARK: The vehicle a changed via is planned on from

    /// On bus 11, `m` metres past the stop it was boarded at.
    private func board(_ metres: Double) -> (m: Traveller, dep: Double) {
        let dep = t0 + 460
        var m = Traveller([
            T.walk(.access, [at(0, 0), at(400, 0), at(400, -100)], dep: t0, seconds: 385, to: stop(1, "q", -100, t0)), T.ride("11", stop(1, "q", -100, dep), stop(2, "r", -600, dep + 300)),
        ], to: "Home", pin: at(400, -620))
        m.fix(400, -100, dep - 5)
        for d in stride(from: 0, through: metres, by: 50) { m.fix(400, -100 - d, dep + d / 5) }
        return (m, dep)
    }

    func testTheVehicleTheyAreOn() {
        let on = TripFollower.Aboard(trip: "trip-11", date: legs[2].ride.serviceDate, lastSeq: 1, nextSeq: 2)
        var (m, dep) = board(250)
        XCTAssertEqual(m.f.aboard(now: m.now), on)
        XCTAssertNil(m.f.gotOffAt(now: m.now), "there is a position")
        m.wait(until: m.now + 100)
        XCTAssertEqual(m.f.aboard(now: m.now), on, "no GPS for 100 s: by the live times")
        for _ in 0..<4 { m.fix(900, -300, m.now + 5, acc: 300) }
        XCTAssertEqual(m.f.aboard(now: m.now), on, "GPS too coarse to tell: by the live times")
        m = board(250).m
        m.wait(until: dep + 298)
        XCTAssertNil(m.f.aboard(now: m.now), "some metres before they get off: from where they are")
        m.wait(until: dep + 400)
        XCTAssertNil(m.f.aboard(now: m.now))
        XCTAssertEqual(m.f.gotOffAt(now: m.now)?.quay.stationID, "st:r")
        (m, dep) = board(50)
        XCTAssertNil(m.f.aboard(now: m.now), "still at the stop")
        XCTAssertNil(board(500).m.f.aboard(now: dep + 100), "where they get off")
    }
}
