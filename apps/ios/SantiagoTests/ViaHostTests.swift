// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// A via where the trip gets on or off anyway is said on that stop's own row, never in a second one beside it (apps/web/tests/test_via_row.mts).
final class ViaHostTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private func at(_ east: Double, _ north: Double = 0) -> CLLocationCoordinate2D {
        .init(
            latitude: 47.3779 + north / 111_195,
            longitude: 8.5392 + east / 75_300
        )
    }
    private struct Quay { var name: String, id: String, label: String, pos: CLLocationCoordinate2D }
    private var thun: Quay { .init(name: "Thun", id: "st:thun", label: "1", pos: at(-9000)) }
    private var olten: Quay { .init(name: "Olten", id: "st:olten", label: "4", pos: at(-5000)) }
    private var hb11: Quay { .init(name: "Zürich HB", id: "st:hb", label: "11", pos: at(0)) }
    private var hb41: Quay { .init(name: "Zürich HB", id: "st:hb", label: "41/42", pos: at(150)) }
    private var quai: Quay { .init(name: "Zürich, Bahnhofquai/HB", id: "st:quai", label: "A", pos: at(-120, 60)) }
    private var uster: Quay { .init(name: "Uster", id: "st:uster", label: "2", pos: at(20_000)) }

    private func call(_ seq: UInt32, _ q: Quay, arr: Int? = nil, dep: Int? = nil) -> Kante_V1_StopCall {
        Fx.call(
            seq,
            q.name,
            id: q.id,
            label: q.label,
            arr: arr.map { Fx.at($0) },
            dep: dep.map { Fx.at($0) },
            pos: q.pos
        )
    }
    private func ride(_ id: String, _ a: Quay, _ dep: Int, _ b: Quay, _ arr: Int, over: [Quay] = []) -> Kante_V1_Leg {
        Fx.ride(
            id,
            line: Fx.s3,
            headsign: "x",
            from: call(1, a, dep: dep),
            to: call(9, b, arr: arr),
            via: over.enumerated().map { call(UInt32($0 + 2), $1, arr: dep + 2 + $0, dep: dep + 2 + $0) }
        )
    }
    private func walk(
        _ kind: Kante_V1_WalkKind,
        _ a: CLLocationCoordinate2D,
        _ b: CLLocationCoordinate2D,
        _ dep: Int,
        _ mins: Int
    ) -> Kante_V1_Leg {
        Fx.walk(kind, dep: Fx.at(dep), arr: Fx.at(dep + mins), from: a, to: b)
    }
    private func via(_ title: String, _ p: CLLocationCoordinate2D, _ id: String? = nil,
                     stay: Int = 0) -> JourneyVia
    {
        JourneyVia(
            place: JourneyEnd(title: title, at: p, kanteID: id),
            stayS: stay
        )
    }
    private func hb(_ stay: Int = 0) -> JourneyVia {
        via("Zürich HB", at(40), "st:hb", stay: stay)
    }
    private func change(_ a: Quay? = nil, _ b: Quay? = nil) -> [Kante_V1_Leg] {
        let a = a ?? hb11, b = b ?? hb41
        return [
            ride("a", thun, 0, a, 20, over: [olten]),
            walk(.transfer, a.pos, b.pos, 20, 3),
            ride("b", b, 60, uster, 80)
        ]
    }
    private func timeline(_ legs: [Kante_V1_Leg], _ vias: [JourneyVia], to: String = "Uster") -> JourneyTimeline {
        JourneyTimeline(Journey(Fx.journey("j", legs)), destination: to, via: .chain(vias))
    }
    /// The rows of stops and places, each with what is under its name.
    private func rows(_ t: JourneyTimeline, from: String = "Home") -> [String] {
        var c = SheetContext(now: Double(Fx.at(-30)))
        c.origin = from
        func row(_ name: String, _ note: String?) -> String {
            note.map { "\(name) | \($0)" } ?? name
        }
        return t.items(c).flatMap { item -> [String] in
            switch item {
            case .place(let p): return [row(p.name, p.note)]
            case .walk(let w): return ["\(w.lead) \(w.target)"]
            case .ladder(let l): return l.rows.compactMap { if case .stop(let s) = $0 { return "ladder " + row(
                    s.name,
                    s.via
                ) } else { return nil } }
            case .ride(let r):
                var out: [String] = []
                if case .stop(_, let name, _) = r.board { out.append(row(name, r.boardVia)) }
                out += r.notes.filter { $0.icon == .stay }.map { "\($0.text) \($0.name ?? "")" }
                if let a = r.alight { out.append(row(a.name, r.alightVia)) }
                return out
            }
        }
    }

    // MARK: On the stop's own row

    func testTheStationOneGetsOffAt() {
        XCTAssertEqual(
            rows(timeline(change(), [])),
            ["Thun", "Zürich HB", "Change to Platform 41/42", "Zürich HB", "Uster"]
        )
        XCTAssertEqual(
            rows(timeline(change(), [hb()])),
            ["Thun", "Zürich HB | Via", "Change to Platform 41/42", "Zürich HB", "Uster"]
        )
        XCTAssertEqual(
            rows(timeline(change(), [hb(1800)])),
            ["Thun", "Zürich HB | Via · Stay 30 min", "Change to Platform 41/42", "Zürich HB", "Uster"]
        )
    }

    func testTheStopTheChangeWalksTo() {
        XCTAssertEqual(
            rows(timeline(change(quai), [hb(1800)])),
            ["Thun", "Zürich, Bahnhofquai/HB", "Change to Platform 41/42", "Zürich HB | Via · Stay 30 min", "Uster"]
        )
        XCTAssertEqual(rows(timeline(change(quai), [via(quai.name, quai.pos, quai.id, stay: 600), hb(1200)])),
                       [
                           "Thun",
                           "Zürich, Bahnhofquai/HB | Via · Stay 10 min",
                           "Change to Platform 41/42",
                           "Zürich HB | Via · Stay 20 min",
                           "Uster"
                       ])
    }

    func testTheStationByAnotherName() {
        let square = via("Zürich, Bahnhofplatz/HB", at(60, -80), "st:platz", stay: 1800), p = square.place.coordinate
        let t = timeline(
            [ride("a", thun, 0, hb11, 20), walk(.toVia, hb11.pos, p, 20, 2), walk(.fromVia, p, hb41.pos, 52, 3), ride(
                "b",
                hb41,
                60,
                uster,
                80
            )],
            [square]
        )
        XCTAssertEqual(
            rows(t),
            [
                "Thun",
                "Zürich HB | Via · Stay 30 min",
                "Walk to Zürich, Bahnhofplatz/HB",
                "Walk to Platform 41/42",
                "Zürich HB",
                "Uster"
            ]
        )
        XCTAssertEqual(t.viaSpare(at: 2, now: 0)?.seconds, 300, "the stay is where it was")
    }

    func testTheFirstStopAndTheLast() {
        let legs = [walk(.access, at(-9100), thun.pos, -5, 4)] + change()
        XCTAssertEqual(rows(timeline(legs, [via("Thun", thun.pos, thun.id)]))[2], "Thun | Via")
        let last = rows(timeline(legs, [via("Uster", uster.pos, uster.id)]))
        XCTAssertEqual(last.filter { $0.contains("Uster") }, ["Uster | Via"])
    }

    func testAStartAndADestinationThatAreTheVia() {
        let garden = via("Garden", at(-9100), stay: 600), office = via("Office", at(20_100))
        XCTAssertEqual(
            rows(timeline(
                [walk(.fromVia, garden.place.coordinate, thun.pos, 10, 4), ride("a", thun, 20, uster, 80)],
                [garden]
            ), from: "Garden")[0],
            "Garden | Via · Stay 10 min"
        )
        let there = [ride("a", thun, 20, uster, 80), walk(.toVia, uster.pos, office.place.coordinate, 80, 3)]
        XCTAssertEqual(
            rows(timeline(there + [walk(.fromVia, office.place.coordinate, at(20_110), 83, 1)], [office], to: "Office"))
                .suffix(3),
            ["Walk to Office", "Walk to Office", "Office | Via"]
        )
        XCTAssertEqual(
            rows(timeline(there, [office], to: "Office")).last,
            "Office | Via",
            "with no row of the destination it has its own"
        )
    }

    // MARK: A row or a mark of its own

    func testAPlaceReachedOnFootHasItsRow() {
        func trip(_ v: JourneyVia) -> [String] {
            let p = v.place.coordinate
            return rows(timeline(
                [ride("a", thun, 0, hb11, 20), walk(.toVia, hb11.pos, p, 20, 5), walk(.fromVia, p, hb41.pos, 45, 5),
                 ride(
                     "b",
                     hb41,
                     60,
                     uster,
                     80
                 )],
                [v]
            ))
        }
        XCTAssertEqual(
            trip(via("Lunch", at(300), stay: 900)),
            [
                "Thun",
                "Zürich HB",
                "Walk to Lunch",
                "Lunch | Via · stay at least 15 min",
                "Walk to Platform 41/42",
                "Zürich HB",
                "Uster"
            ]
        )
        XCTAssertEqual(
            trip(via("Zürich, Löwenplatz", at(100, -100), "st:loewen"))[3],
            "Zürich, Löwenplatz | Via",
            "another stop beside the station"
        )
    }

    func testOneRiddenThrough() throws {
        let t = timeline(change(), [via("Olten", olten.pos, olten.id)])
        XCTAssertNil(t.viaHost(1))
        XCTAssertEqual(rows(t).filter { $0.contains("Olten") }, ["Via Olten"])
        guard case .ride(let r)? = t.items(SheetContext(now: 0)).first else { return XCTFail() }
        XCTAssertEqual(r.notes.first { $0.icon == .stay }?.openedIn, 0, "its stop says it once the stops are open")
        XCTAssertEqual(r.parts[0].stops.filter(\.isVia).map(\.name), ["Olten"])
    }

    // MARK: What is one station

    func testWhatIsOneStation() {
        func p(_ title: String, _ m: Double = 0, isStop: Bool = true) -> JourneyEnd {
            JourneyEnd(
                title: title,
                at: at(m),
                kanteID: isStop ? "st:\(title)" : nil
            )
        }
        for (a, b) in [("Zürich HB", "Zürich, Bahnhofplatz/HB"), ("Zürich HB", "Zürich, Sihlquai/HB"), (
            "Bern",
            "Bern, Bahnhof"
        ), ("Basel SBB", "Basel, Bahnhof SBB"), ("Genève", "Genève, gare Cornavin"),
        ("Lugano", "Lugano, Stazione"), ("Zürich Stadelhofen", "Zürich, Bahnhof Stadelhofen")] {
            XCTAssertTrue(
                p(a).isSameStation(as: p(b, 200)),
                "\(a) / \(b)"
            )
        }
        for (a, b, m) in [
            ("Zürich HB", "Zürich, Löwenplatz", 100.0),
            ("Bern", "Bern, Bärenplatz", 250),
            ("Bern", "Bern, Bahnhof", 400),
            ("Zürich HB", "Zürich Stadelhofen", 100),
            ("Basel SBB", "Basel Bad Bf", 100)
        ] {
            XCTAssertFalse(p(a).isSameStation(as: p(b, m)), "\(a) / \(b)")
        }
        XCTAssertFalse(p("Olten").isSameStation(as: p("Olten", 100, isStop: false)), "the town")
        XCTAssertEqual(
            [p("Thun"), p("Zürich HB"), p("Zürich, Bahnhofquai/HB", 150)].withoutRepeats.map(\.title),
            ["Thun", "Zürich HB"]
        )
        XCTAssertEqual([p("Thun"), p("Zürich HB"), p("Thun")].withoutRepeats.count, 3)
    }
}
