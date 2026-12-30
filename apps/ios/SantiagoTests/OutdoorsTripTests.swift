// LOGIC_TEST
import XCTest
@testable import Santiago

/// Ski down, Ski there and the same by bike: which journeys they fit, their times and their words.
final class OutdoorsTripTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testWhatADetourCovers() {
        func place(_ name: String) -> AppPlace {
            AppPlace(
                id: name,
                name: name,
                coordinate: Out.p(8, 46).coordinate,
                kind: .stop
            )
        }
        let top = place("Top"), valley = place("Valley"), bern = place("Bern")
        let down = TripDetour(from: valley, leaving: Date(kante: Fx.noon)), there = TripDetour(to: top)
        XCTAssertTrue(down.covers(from: valley, to: bern))
        XCTAssertFalse(down.covers(from: top, to: bern), "the journeys from before")
        XCTAssertFalse(down.covers(from: nil, to: nil))
        XCTAssertTrue(there.covers(from: bern, to: top))
        XCTAssertFalse(there.covers(from: bern, to: valley))
        XCTAssertEqual(down.leaves(now: .distantFuture), down.leaving, "a time asked for stays")
        XCTAssertNil(there.leaves(now: Date()))
    }

    private let pin = SportVia(place: SportTripPlace(title: "Dropped pin", point: Out.p(8.0001, 46.0178)), stayS: 900)
    private let top = Out.p(8, 46.0178)

    /// A journey through named stops: "PB:top>mid" is a cable car, "w" a walk, "v" the walk to the stop on the way.
    private func journey(_ parts: String...) -> Journey {
        var legs: [Kante_V1_Leg] = [], t = 0
        for p in parts {
            if p == "w" || p == "v" {
                legs.append(Fx.walk(p == "v" ? .toVia : .transfer, dep: Fx.at(t), arr: Fx.at(t + 1)))
                t += 1
                continue
            }
            let halves = p.split(separator: ":"), stops = halves[1].split(separator: ">").map(String.init)
            let modes: [String: Kante_V1_Mode] = [
                "PB": .cableway,
                "GB": .cableway,
                "FUN": .funicular,
                "CC": .rack,
                "R": .rail,
                "IR": .rail,
                "B": .bus
            ]
            let calls = stops.enumerated().map { i, s in
                Fx.call(
                    UInt32(i + 1),
                    s,
                    id: "st:\(s)",
                    arr: i > 0 ? Fx.at(t + i * 5) : nil,
                    dep: i < stops.count - 1 ? Fx.at(t + i * 5) : nil
                )
            }
            legs.append(Fx.ride(
                "t\(legs.count)",
                line: Fx.line("1", category: String(halves[0]), mode: modes[String(halves[0])]!),
                headsign: "",
                from: calls[0],
                to: calls[calls.count - 1],
                via: Array(calls.dropFirst().dropLast())
            ))
            t += stops.count * 5
        }
        return Journey(Fx.journey(parts.joined(), legs))
    }

    private func plans(_ best: Journey, _ more: Journey...) -> SportPlans {
        SportPlans(
            journeys: [best] + more,
            walk: nil,
            best: best
        )
    }
    private func station(_ id: String) -> SportVia {
        SportVia(
            place: SportTripPlace(title: id, point: Out.p(9, 47), id: "st:" + id),
            stayS: 0
        )
    }

    func testTheValleyIsWhereTheLiftsEnd() {
        func valley(_ p: SportPlans) -> String? {
            SportTrip.valleyStop(p)?.stopName
        }
        XCTAssertEqual(
            valley(plans(journey("w", "PB:a>Mid", "w", "GB:b>Valley", "w", "B:c>Village", "GB:d>Other"))),
            "Valley"
        )
        XCTAssertEqual(valley(plans(journey("B:a>Village"), journey("FUN:a>Foot", "IR:b>City"))), "Foot")
        XCTAssertNil(valley(plans(journey("w"), journey("B:a>Village", "GB:b>Up"))))
        // a rack railway (Gornergrat) is a train, here and on the web
        XCTAssertNil(valley(plans(journey("CC:Gornergrat>Zermatt", "w", "R:Zermatt>Visp"))))
    }

    func testAStopOnTheLifts() {
        let lifts = plans(journey("PB:top>mid", "w", "GB:mid2>valley", "IR:valley>town>city"))
        XCTAssertTrue(SportTrip.isOnLifts(station("mid"), lifts))
        XCTAssertTrue(SportTrip.isOnLifts(station("mid2"), lifts))
        XCTAssertFalse(SportTrip.isOnLifts(station("valley"), lifts))
        XCTAssertFalse(SportTrip.isOnLifts(station("town"), lifts))
        XCTAssertFalse(SportTrip.isOnLifts(nil, lifts))
        XCTAssertTrue(SportTrip.isOnLifts(pin, plans(journey("PB:top>mid", "v", "w", "GB:mid2>valley"))))
        XCTAssertFalse(SportTrip.isOnLifts(pin, plans(journey("PB:top>mid", "w", "GB:mid2>valley", "v"))))
    }

    func testAStopAtTheTop() {
        let there = SportTrip.viaToTop(pin, top)
        XCTAssertNil(there.via)
        XCTAssertEqual(there.stayS, 900)
        var far = pin
        far.place.point = Out.p(8.01, 46.0178)
        XCTAssertEqual(SportTrip.viaToTop(far, top).via, far)
        XCTAssertEqual(SportTrip.viaToTop(far, top).stayS, 0)
        XCTAssertNil(SportTrip.viaToTop(nil, top).via)
        let platform = Out.p(8, 46.0178 - 100 * Out.degree)
        XCTAssertTrue(SportTrip.goesPast(pin, dropped: true, stop: platform))
        XCTAssertFalse(SportTrip.goesPast(pin, dropped: true, stop: Out.p(8.0001, 46.01785)))
        XCTAssertFalse(SportTrip.goesPast(pin, dropped: false, stop: platform))
        XCTAssertFalse(SportTrip.goesPast(nil, dropped: true, stop: platform))
    }

    func testTimes() {
        func swiss(_ s: String) -> Date {
            try! Date(s, strategy: .iso8601)
        }
        let now = swiss("2026-12-13T10:00:20Z")
        func down(_ date: Date?, _ now: Date, _ s: Double) -> Date {
            SportTrip.downAt(
                JourneyTimeQuery(date: date),
                now: now,
                seconds: s
            )
        }
        XCTAssertEqual(down(nil, now, 840), swiss("2026-12-13T10:15:00Z"))
        XCTAssertEqual(down(swiss("2026-12-14T08:00:00Z"), now, 600), swiss("2026-12-14T08:10:00Z"))
        XCTAssertEqual(
            down(swiss("2026-12-13T07:00:00Z"), swiss("2026-12-13T10:00:00Z"), 600),
            swiss("2026-12-13T10:10:00Z")
        )
        XCTAssertEqual(SportTrip.downS(601, .ski), 960)
        XCTAssertEqual(SportTrip.downS(600, .mtb), 720)
        XCTAssertEqual(SportTrip.thereS(61), 240)

        let season: [(String, Bool)] = [
            ("2026-11-30T22:59:00Z", false),
            ("2026-11-30T23:00:00Z", true),
            ("2027-04-30T21:59:00Z", true),
            ("2027-04-30T22:00:00Z", false)
        ]
        for (t, want) in season { XCTAssertEqual(SportTrip.isSkiSeason(swiss(t)), want, t) }
        let hours: [(String, Bool)] = [
            ("07:29", false),
            ("07:30", true),
            ("11:00", true),
            ("15:30", true),
            ("15:45", false),
            ("21:30", false)
        ]
        for (t, want) in hours { XCTAssertEqual(SportTrip.areLiftHours(swiss("2026-12-22T\(t):00Z")), want, t) }
        XCTAssertTrue(SportTrip.areLiftHours(swiss("2027-04-10T06:45:00Z")))
        XCTAssertFalse(SportTrip.areLiftHours(swiss("2027-04-10T14:45:00Z")))
    }

    func testWhichSportIsOffered() {
        let winter = Date(timeIntervalSince1970: 1_797_163_200), summer = winter + 200 * 86_400,
            now = JourneyTimeQuery()
        func offered(_ s: Sport, _ q: JourneyTimeQuery, _ at: Date, both: Bool) -> Bool {
            SportTrip.isOffered(
                s,
                q,
                now: at,
                otherIsOn: both
            )
        }
        XCTAssertTrue(offered(.ski, now, winter, both: true))
        XCTAssertFalse(offered(.mtb, now, winter, both: true))
        XCTAssertFalse(offered(.ski, now, summer, both: true))
        XCTAssertTrue(offered(.mtb, now, summer, both: true))
        XCTAssertTrue(offered(.ski, now, summer, both: false))
        XCTAssertTrue(offered(.mtb, now, winter, both: false))
        XCTAssertFalse(offered(.ski, JourneyTimeQuery(arriveBy: true, date: winter), winter, both: false))
        XCTAssertFalse(offered(.ski, JourneyTimeQuery(date: summer), winter, both: true))
    }

    func testTheFirstJourneyThere() {
        func ride(_ id: String, dep: Int, mins: Int, cancelled: Bool = false) -> Journey {
            var j = Fx.direct(id, dep: dep, mins: mins)
            if cancelled { j.legs[1].ride.cancelled = true }
            return Journey(SaidStandIn.said(j))
        }
        let early = ride("early", dep: 10, mins: 20), later = ride("later", dep: 10, mins: 40), off = ride(
            "off",
            dep: 10,
            mins: 5,
            cancelled: true
        )
        func first(_ js: [Journey], walk: Journey? = nil, at: Int = 0) -> String? {
            SportTrip.first(SportPlans(journeys: js, walk: walk, best: js[0]), at: Date(kante: Fx.at(at)))?.journey.id
        }
        XCTAssertEqual(first([later, early]), "early")
        XCTAssertEqual(first([off, later]), "later")
        XCTAssertNil(first([off]))
        XCTAssertNil(first([early], at: 30))
        // a change that no longer works
        let a = Fx.ride(
            "a",
            line: Fx.ic,
            headsign: "B",
            from: Fx.call(1, "A", dep: Fx.at(10)),
            to: Fx.call(2, "B", arr: Fx.at(20))
        )
        let b = Fx.ride(
            "b",
            line: Fx.s3,
            headsign: "C",
            from: Fx.call(1, "B", dep: Fx.at(18)),
            to: Fx.call(2, "C", arr: Fx.at(25))
        )
        XCTAssertEqual(first([Journey(Fx.journey("broken", [a, b])), later]), "later")
        // a walk leaves whenever you do
        let walk = Journey(Fx.journey("walk", [Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(15))]))
        XCTAssertEqual(first([later], walk: walk, at: 5), "walk")
        XCTAssertEqual(
            SportTrip.first(SportPlans(journeys: [], walk: walk, best: walk), at: Date(kante: Fx.at(5)))?.arrival,
            Date(kante: Fx.at(20))
        )
    }

    func testTheEndOfTheLastRide() {
        func end(_ tail: (inout Kante_V1_Walk) -> Void) -> Date {
            var walk = Fx.walk(.egress, dep: Fx.at(30), arr: Fx.at(60))
            tail(&walk.walk)
            let ride = Fx.ride(
                "a",
                line: Fx.ic,
                headsign: "B",
                from: Fx.call(1, "A", dep: Fx.at(10)),
                to: Fx.call(2, "B", arr: Fx.at(30))
            )
            return SportTrip.rideEnd(Journey(Fx.journey("j", [ride, walk])))
        }
        XCTAssertEqual(end { _ in }, Date(kante: Fx.at(30)))
        XCTAssertEqual(end { $0.dep = Fx.at(50) }, Date(kante: Fx.at(50)))
        XCTAssertEqual(end { $0.kind = .toVia }, Date(kante: Fx.at(60)))
    }

    func testBikes() {
        func j(_ bikes: Kante_V1_Bikes...) -> Journey {
            Journey(Fx.journey("j", bikes.enumerated().map { i, b in
                var leg = Fx.ride(
                    "t\(i)",
                    line: i == 0 ? Fx.ic : Fx.tram9,
                    headsign: "B",
                    from: Fx.call(1, "A", dep: Fx.at(i * 20)),
                    to: Fx.call(2, "B", arr: Fx.at(i * 20 + 10))
                )
                leg.ride.bikes = b
                return leg
            }))
        }
        XCTAssertTrue(SportTrip.takesBikes(j(.unspecified, .allowed)))
        XCTAssertFalse(SportTrip.needsBikeReservation(j(.unspecified, .allowed)))
        XCTAssertTrue(SportTrip.takesBikes(j(.allowed, .reservation)))
        XCTAssertTrue(SportTrip.needsBikeReservation(j(.allowed, .reservation)))
        XCTAssertFalse(SportTrip.takesBikes(j(.reservation, .none)))
        XCTAssertEqual(SportTrip.bikeNotes(j(.reservation, .none)), "IC 8: bike reservation needed · 9: takes no bikes")
        XCTAssertNil(SportTrip.bikeNotes(j(.allowed)))
    }

    func testStationsForAWayThere() {
        // the lift's top is 1 km above the hut's run; its middle is on the run
        let hut = Out.p(8.012, 46.009)
        func east(_ t: Double) -> SportPoint {
            Out.p(8.012, 46.018 - t * 0.018)
        }
        let red = Out.run(
            "Red",
            .intermediate,
            [Out.p(8.0003, 46.018), east(0), east(0.25), east(0.5), east(0.75), Out.p(8.0003, 46.0001)]
        )
        let ski = Out.area(
            box: SportBox(7.99, 46, 8.02, 46.02),
            lifts: [Out.lift("Lift", "gondola", [Out.p(8, 46), Out.p(8, 46.009), top])],
            ways: [red]
        )
        let routing = SportRouting(sport: .ski, pace: .standard(.ski))
        let tops = routing.tops([ski], to: hut)
        XCTAssertEqual(tops.map(\.point), [top])
        XCTAssertEqual(tops.first?.seconds, routing.seconds(ski, from: top, to: hut))
        XCTAssertEqual(routing.tops([ski], to: Out.p(8.5, 46.5)), [])
        XCTAssertEqual(routing.options(ski, from: top, to: Out.p(8, 46), down: true).map { Out.kinds($0) }, ["way:Red"])
        XCTAssertEqual(
            SportRouting(sport: .ski, pace: .standard(.ski), waits: ["test": [.infinity]]).tops([ski], to: hut),
            []
        )
    }
}
