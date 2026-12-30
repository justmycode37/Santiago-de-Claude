// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Which walks, changes and platforms of a journey have a station view, and with which ends and trains (station-walk.ts).
final class JourneyStationsTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), zurich = CLLocationCoordinate2D(
        latitude: 47.378,
        longitude: 8.5403
    )
    private func off(_ c: CLLocationCoordinate2D, _ metres: Double) -> CLLocationCoordinate2D {
        .init(
            latitude: c.latitude + metres / 111_195,
            longitude: c.longitude
        )
    }

    /// Walk to Bern 12, S3 to Zürich HB 31, change to track 7, IC to Chur 9, walk.
    private func timeline(change walk: Bool = true) -> JourneyTimeline {
        var legs = [
            Fx.walk(.access, dep: Fx.at(4), arr: Fx.at(9), from: off(bern, -300), to: bern),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(
                    1,
                    "Bern",
                    id: "st:Parentch:1:sloid:7000",
                    label: "12",
                    sectors: "A-C",
                    dep: Fx.at(10),
                    pos: bern
                ),
                to: Fx.call(5, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(40), pos: zurich)
            ),
        ]
        if walk { legs.append(Fx.walk(.transfer, dep: Fx.at(40), arr: Fx.at(45), from: zurich, to: off(zurich, 150))) }
        legs += [
            Fx.ride(
                "s3",
                line: Fx.s3,
                headsign: "Chur",
                from: Fx.call(
                    2,
                    "Zürich HB",
                    id: "st:Parentch:1:sloid:3000",
                    label: "7",
                    dep: Fx.at(50),
                    pos: off(zurich, 150)
                ),
                to: Fx.call(
                    6,
                    "Nowhere",
                    id: "st:Parentch:1:sloid:99999",
                    label: "9",
                    arr: Fx.at(70),
                    pos: off(zurich, 9000)
                )
            ),
            Fx.walk(.egress, dep: Fx.at(70), arr: Fx.at(73), from: off(zurich, 9000), to: off(zurich, 9300)),
        ]
        return JourneyTimeline(Journey(Fx.journey("two", legs)), destination: "Home")
    }

    func testTheWalkToTheFirstTrain() throws {
        let r = try XCTUnwrap(JourneyStations(timeline()).request(forStep: 0))
        XCTAssertEqual(r.stationID, Station3DCatalog.modelKey(for: "8507000"))
        XCTAssertEqual(r.to?.ref, "12A-C"); XCTAssertEqual(r.from?.label, "the start"); XCTAssertEqual(
            r.day,
            "2026-12-08"
        ); XCTAssertEqual(r.step, 0)
        XCTAssertEqual(r.board?.sectors, "A-C"); XCTAssertEqual(r.board?.role, .board); XCTAssertNil(r.alight)
        // from where you are, and from the way in when that is far
        let near = try XCTUnwrap(JourneyStations(timeline(), user: off(bern, -100)).request(forStep: 0))
        XCTAssertNil(near.from?.label); XCTAssertEqual(
            near.from?.latitude ?? 0,
            off(bern, -100).latitude,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            JourneyStations(timeline(), user: off(bern, -2000)).request(forStep: 0)?.from?.label,
            "the way in"
        )
        XCTAssertEqual(
            JourneyStations(timeline(), user: off(bern, -2000), startIsChosen: true).request(forStep: 0)?.from?.label,
            "the start"
        )
    }

    func testAChangeHasBothTrains() throws {
        let t = timeline(), s = JourneyStations(t), r = try XCTUnwrap(s.request(forStep: 2))
        XCTAssertEqual(r.stationID, Station3DCatalog.modelKey(for: "8503000"))
        XCTAssertEqual([r.from?.ref, r.to?.ref], ["31", "7"]); XCTAssertEqual(
            [r.alight?.ref, r.board?.ref],
            ["31", "7"]
        )
        XCTAssertEqual(r.board?.chain.count, 2, "trains in a row are planned together")
        XCTAssertEqual(r.board?.board.via?.alight.ref, "31")
        XCTAssertEqual(r.board?.board.walk?.ref, "31"); XCTAssertEqual(r.alight?.alight.walk?.ref, "7")
        XCTAssertNil(s.request(forStep: 1),
                     "a ride"); XCTAssertNil(s.request(forStep: 9)); XCTAssertNil(
            JourneyStations(nil).request(forStep: 0)
        )
        XCTAssertNil(s.request(forStep: 4), "no model of the last station")
        XCTAssertEqual(s.keys, Set(["8507000", "8503000"].compactMap { Station3DCatalog.modelKey(for: $0) }))
    }

    func testTheButtonIsThereWhereverYouAre() {
        for t in [timeline(), timeline(change: false)] {
            for i in -1 ... t.steps.count {
                let has = JourneyStations(t).offers(step: i)
                for here in [nil, off(bern, -100), off(zurich, 50_000)] { XCTAssertEqual(
                    has,
                    JourneyStations(t, user: here).request(forStep: i) != nil,
                    "step \(i)"
                ) }
            }
        }
        XCTAssertTrue(JourneyStations(timeline()).offers(step: 0)); XCTAssertFalse(JourneyStations(nil).offers(step: 0))
    }

    func testStepsAndPartsOfTheJourney() {
        for t in [timeline(), timeline(change: false)] {
            let parts = t.journey.parts
            for i in t.steps.indices where t.steps[i].isFoot {
                let p = JourneyStations.part(ofStep: i, in: t)
                XCTAssertNotNil(p, "step \(i)")
                if let p, parts[p].ride == nil { XCTAssertEqual(JourneyStations.step(ofPart: p, in: t), i) }
            }
            for i in t.steps.indices where t.steps[i].kind == .ride { XCTAssertNotNil(JourneyStations.part(
                ofStep: i,
                in: t
            ).flatMap { parts[$0].ride }) }
            XCTAssertNil(JourneyStations.step(ofPart: 99, in: t))
        }
        XCTAssertEqual(timeline().steps.count, timeline(change: false).steps.count)
    }

    func testThePlatformsButton() throws {
        let s = JourneyStations(timeline(), user: off(zurich, 100))
        guard case .route(let r)? = s.platform(uic: "8503000", name: "Zürich HB", ref: "7", at: zurich)
        else { return XCTFail("the journey's change") }
        XCTAssertEqual(r.step, 2)
        guard case .explore(let e)? = s.platform(uic: "8503000", name: "Zürich HB", ref: "15", at: zurich)
        else { return XCTFail("another platform") }
        XCTAssertTrue(e.explore); XCTAssertEqual(e.to?.ref, "15"); XCTAssertNotNil(e.from, "from where you are")
        let whole = try XCTUnwrap(JourneyStations(nil, user: zurich).platform(
            uic: "8503000",
            name: "Zürich HB",
            ref: "",
            at: zurich,
            whole: true
        )?.request)
        XCTAssertNil(whole.to); XCTAssertNil(whole.from)
        XCTAssertNil(
            JourneyStations(nil, user: off(zurich, 5000)).platform(
                uic: "8503000",
                name: "Zürich HB",
                ref: "15",
                at: zurich
            )?.request.from,
            "too far away"
        )
        XCTAssertNil(s.platform(uic: "99999", name: "Nowhere", ref: "1", at: nil))
        // a station with a layout only
        let layout = try XCTUnwrap(JourneyStations(nil).platform(
            uic: "8500016",
            name: "Basel St. Johann",
            ref: "1",
            at: nil
        ))
        XCTAssertEqual(layout.title, "3D station layout"); XCTAssertEqual(layout.request.to?.ref, "1")
    }

    func testTheBearingOfALine() {
        let line = [off(bern, 0), off(bern, 30), off(bern, 100)]
        XCTAssertEqual(JourneyStations.bearing(line, atEnd: false) ?? 99, 0, accuracy: 0.01)
        XCTAssertEqual(JourneyStations.bearing(line, atEnd: true) ?? 99, 0, accuracy: 0.01)
        XCTAssertNil(JourneyStations.bearing([bern], atEnd: false)); XCTAssertNil(JourneyStations.bearing(
            [bern, bern],
            atEnd: true
        ))
    }
}
