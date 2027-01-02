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
    private let q = Town.at(400, 0)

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
        JourneyTimeline(Journey(Fx.journey("m", legs)), destination: "Home", via: via)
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
        XCTAssertEqual([3, 2, 1].map { t.visit($0)?.i }, [0, 3, 5])
        XCTAssertEqual(t.visit(1)?.stop, 1)
        XCTAssertEqual([t.steps[0].toName, t.steps[3].toName], ["Lunch", "Shop"])
        XCTAssertEqual([t.steps[1].t0, t.steps[4].t0], [t0 + 1050, t0 + 3440], "each stay after its own walk")
        XCTAssertEqual(t.visit(2)?.arrival, t0 + 1640)
        XCTAssertEqual(t.viaSpare(at: 1)?.seconds, 56)
        XCTAssertEqual(t.viaSpare(at: 4)?.seconds, 80)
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
        let leg = t.rides[1].legs[0]
        (live.tripID, live.serviceDate, live.calls) = (leg.tripID, leg.serviceDate, leg.calls)
        live.calls[1].skipped = true
        live.liveInfo.state = .predicted
        var gone = t
        gone.apply(live, ride: 1, leg: 0, at: Date(timeIntervalSince1970: t0))
        gone.lay(now: t0)
        XCTAssertEqual(gone.notices().map(\.name), ["Bern, Wankdorf"])
        XCTAssertEqual([3, 2, 1].map { gone.visit($0)?.i }, [0, 3, nil])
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

    // MARK: On the way

    func testWhatIsBehindIsSaid() {
        XCTAssertEqual(
            JourneyTrip.Message.behind(["Rosengarten"]),
            "Rosengarten is behind you, so it was taken off the trip."
        )
        XCTAssertEqual(
            JourneyTrip.Message.behind(["Lunch", "Shop"]),
            "Lunch and Shop are behind you, so they were taken off the trip."
        )
    }

    func testTheRoomForAStay() {
        XCTAssertEqual([lunch, shop].room(at: 0), JourneyVia.longestStay - 1800)
    }
}
