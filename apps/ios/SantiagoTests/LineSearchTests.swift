// LOGIC_TEST
import XCTest
@testable import Santiago

/// Lines typed into the search (the web's cases: apps/web/tests/test_live_transit.mts "Vehicle picker").
final class LineSearchTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private func line(_ name: String, _ category: String, _ mode: Kante_V1_Mode, _ op: String = "X") -> Kante_V1_Line {
        var l = Kante_V1_Line()
        (l.name, l.category, l.mode, l.operator) = (name, category, mode, op)
        return l
    }
    private func vehicle(_ l: Kante_V1_Line, _ lon: Double, _ lat: Double, _ headsign: String) -> Kante_V1_Vehicle {
        var v = Kante_V1_Vehicle()
        (v.line, v.headsign) = (l, headsign)
        v.point = Kante_V1_Coord(LatLon(lat: lat, lon: lon).coordinate)
        return v
    }

    func testWhatIsALine() {
        let cases: [(String, LineSearch.Query?)] = [
            ("9", .init(category: "", number: "9")), ("Tram 9", .init(mode: .tram, category: "", number: "9")),
            ("tram9", .init(mode: .tram, category: "", number: "9")), (
                "Bus 12",
                .init(mode: .bus, category: "", number: "12")
            ),
            ("bus12", .init(mode: .bus, category: "", number: "12")), ("S1", .init(category: "s", number: "1")), (
                "s 1",
                .init(category: "s", number: "1")
            ),
            ("IC 8", .init(category: "ic", number: "8")), ("IC8", .init(category: "ic", number: "8")), (
                "T9",
                .init(mode: .tram, category: "", number: "9")
            ),
            ("Linie 10", .init(category: "", number: "10")), ("linie10", .init(category: "", number: "10")), (
                "N1",
                .init(category: "n", number: "1")
            ),
            ("Bus N1", .init(mode: .bus, category: "n", number: "1")), (
                "S-Bahn 3",
                .init(mode: .rail, category: "", number: "3")
            ),
            ("Tram 09", .init(mode: .tram, category: "", number: "9")),
            ("Kramgasse 9", nil), ("3011", nil), ("Bern", nil), ("Bahnhofstrasse 12", nil), ("", nil),
        ]
        for (text, want) in cases { XCTAssertEqual(LineSearch.query(text), want, text) }
    }

    func testWhichLinesFit() throws {
        let tram9 = line("9", "T", .tram), bus9 = line("9", "B", .bus), s9 = line("S9", "S", .rail), ic8 = line(
            "IC8",
            "IC",
            .rail
        )
        let s1 = line("S1", "S", .rail), n1 = line("N1", "B", .bus), bus12 = line("12", "B", .bus), ir9 = line(
            "IR9",
            "IR",
            .rail
        )
        for (text, l, fits) in [
            ("9", tram9, true), ("9", bus9, true), ("9", s9, false), ("9", ir9, false), ("Tram 9", tram9, true), (
                "Tram 9",
                bus9,
                false
            ),
            ("Bus 12", bus12, true), ("Tram 12", bus12, false), ("S1", s1, true), ("S1", s9, false),
            ("IC 8", ic8, true),
            (
                "ic8",
                ic8,
                true
            ),
            ("IR 8", ic8, false), ("N1", n1, true), ("1", n1, false), ("1", line("N1", "N", .bus), false), (
                "Zug 9",
                s9,
                true
            ),
        ] { XCTAssertEqual(LineSearch.matches(try XCTUnwrap(LineSearch.query(text)), l), fits, "\(text)/\(l.name)") }
    }

    func testTheLinesNearbyTheNearestFirst() throws {
        let tram9 = line("9", "T", .tram), bus9 = line("9", "B", .bus), here = LatLon(lat: 46.95, lon: 7.44)
        let all = [
            vehicle(tram9, 7.445, 46.95, "Wabern"),
            vehicle(tram9, 7.46, 46.95, "Wankdorf"),
            vehicle(tram9, 7.43, 46.94, "Wabern"),
            vehicle(line("9", "T", .tram, "VBZ"), 8.54, 47.37, "Triemli"),
            vehicle(bus9, 7.441, 46.951, "Bümpliz"),
            vehicle(line("S9", "S", .rail), 7.44, 46.95, "Biel")
        ]
        let groups = LineSearch.groups(try XCTUnwrap(LineSearch.query("9")), all, from: here)
        XCTAssertEqual(groups.map(\.title), ["Bus 9", "Tram 9", "Tram 9"])
        XCTAssertEqual(groups.map(\.vehicles.count), [1, 3, 1])
        XCTAssertEqual(groups[1].headsigns, ["Wabern", "Wankdorf"])
        XCTAssertEqual(groups[0].subtitle, "to Bümpliz · 1 on the way, 130 m away")
        XCTAssertEqual(groups[1].subtitle, "to Wabern · to Wankdorf · 3 on the way nearby")
        XCTAssertEqual(LineSearch.Group(id: "a", line: line("S1", "S", .rail)).title, "S1")
    }

    func testLooksFurtherOutOnlyWhenNoneIsNear() async throws {
        let q = try XCTUnwrap(LineSearch.query("Tram 9")), here = LatLon(lat: 46.95, lon: 7.44)
        let near = vehicle(line("9", "T", .tram), 7.445, 46.95, "Wabern")
        var asked: [GeoBox] = []
        let found = await LineSearch.find(q, from: here) { asked.append($0); return asked.count == 1 ? [] : [near] }
        XCTAssertEqual(asked, [LineSearch.box(around: here, 0), LineSearch.box(around: here, 1)])
        XCTAssertEqual(found.first?.box, asked[1])
        var many = 0
        let none = await LineSearch.find(q, from: here) { _ in many += 1; return nil }
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(many, 1, "no answer: not asked again")
        let lots = await LineSearch.find(try XCTUnwrap(LineSearch.query("9")), from: here) { _ in
            (0 ..< 6).map { self.vehicle(self.line("9", "B", .bus, "op\($0)"), 7.44, 46.95, "x") }
        }
        XCTAssertEqual(lots.count, LineSearch.maxRows)
    }

    func testTheBoxIsRounded() {
        XCTAssertEqual(
            GeoBox(west: 7.3849, south: 46.908, east: 7.505, north: 46.988).rounded,
            GeoBox(west: 7.38, south: 46.91, east: 7.51, north: 46.99)
        )
    }
}
