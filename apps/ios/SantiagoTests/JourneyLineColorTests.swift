// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyLineColorTests: XCTestCase {
    /// The bundled table, from the folder the logic script points at or the one in the checkout.
    private func table() throws -> LineColors.Table {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
        return try JSONDecoder().decode(
            LineColors.Table.self,
            from: Data(contentsOf: URL(fileURLWithPath: dir + "/Journey/journey-line-colors.json"))
        )
    }

    func testRefOfMatchesTheTable() {
        XCTAssertEqual(LineColors.refOf("S 7"), "S7")
        XCTAssertEqual(LineColors.refOf("007"), "7")
        XCTAssertEqual(LineColors.refOf("0"), "0")
        XCTAssertEqual(LineColors.refOf("m45"), "M45")
    }

    func testAnOperatorsOwnLineColour() throws {
        let t = try table()
        // Bern's tram 9 is yellow (docs/line-colours.md)
        let line = ShownLine(category: "T", number: "9", operator: "Städtische Verkehrsbetriebe Bern", to: "Wabern")
        let c = LineColors.color(for: line, table: t)
        XCTAssertEqual(c.bg, 0xFDC300)
        // dark text on yellow, and a line that stands out from white
        XCTAssertEqual(c.fg, LineColors.ink)
        XCTAssertGreaterThanOrEqual(LineColors.contrast(c.line, 0xFFFFFF), 1.25)
    }

    func testTheCategoryAndNumberAreTriedBeforeTheNumber() throws {
        var t = try table()
        t.operators["bls ag (bls)"]?["1"] = [.init(color: "000000", ends: nil)]
        let s1 = ShownLine(category: "S", number: "1", operator: "BLS AG (BLS)")
        XCTAssertEqual(LineColors.color(for: s1, table: t).bg, 0x4FAE30)
        let tram = ShownLine(category: "T", number: "1", operator: "BLS AG (BLS)")
        XCTAssertEqual(LineColors.color(for: tram, table: t).bg, 0x000000)
    }

    func testTextColourOfTheTableIsUsedWhereItCanBeRead() throws {
        let line = ShownLine(category: "B", number: "M71", operator: "Städtische Verkehrsbetriebe Bern")
        let c = LineColors.color(for: line, table: try table())
        XCTAssertEqual(c.bg, 0xFFFAD3)
        XCTAssertEqual(c.fg, 0x470934)
    }

    func testSeveralLinesUnderOneNumberAreToldApartByWhereTheyGo() throws {
        let t = try table()
        func bg(_ to: String) -> UInt32 {
            LineColors.color(
                for: ShownLine(category: "S", number: "6", operator: "BLS AG (BLS)", to: to),
                table: t
            ).bg
        }
        XCTAssertEqual(bg("Luzern"), 0x0066B3)
        XCTAssertEqual(bg("Schwarzenburg"), 0xE64C50)
        // a train that divides goes to both
        XCTAssertEqual(bg("Luzern | Bern"), 0x0066B3)
        // a ride to a place that is in none of the lists has no colour of its own
        XCTAssertEqual(bg("Nowhere"), LineColors.plain.bg)
    }

    func testLongDistanceTrainsAreNeverLookedUp() throws {
        let line = ShownLine(category: "IC", number: "1", operator: "Schweizerische Bundesbahnen SBB")
        XCTAssertEqual(LineColors.color(for: line, table: try table()), LineColors.plain)
    }

    func testLinesWithoutAColourAreBlueWhateverTheirKind() {
        let empty = LineColors.Table()
        for (category, number) in [("RE", "5"), ("S", "3"), ("B", "10"), ("R", "")] {
            XCTAssertEqual(
                LineColors.color(for: ShownLine(category: category, number: number), table: empty),
                LineColors.plain
            )
        }
        XCTAssertGreaterThanOrEqual(LineColors.contrast(LineColors.plain.bg, LineColors.plain.fg), 4.5)
    }

    func testOperatorsCatchAllColour() throws {
        let line = ShownLine(category: "B", number: "99999", operator: "PostAuto AG")
        XCTAssertEqual(LineColors.color(for: line, table: try table()).bg, 0xFFCC00)
    }

    func testZurichTramsUseTheCurrentOperator() throws {
        let t = try table()
        let info = "verkehrsbetriebe zürich info+", vbz = "verkehrsbetriebe zürich", vbg = "verkehrsbetriebe glattal"
        func bg(_ op: String, _ ref: String) -> UInt32 {
            LineColors.colorOf(operator: op, refs: [ref, String(ref.filter { $0.isNumber })], table: t).bg
        }
        XCTAssertEqual(bg(vbz, "T10"), 0xCE1F75)
        XCTAssertEqual(bg(info, "T10"), bg(vbz, "T10"))
        XCTAssertEqual(bg(vbg, "T12"), 0x92D6E3)
        XCTAssertEqual(bg(info, "T12"), bg(vbg, "T12"))
        XCTAssertEqual(bg(vbz, "TRAM06"), 0xD89D3E)
        XCTAssertEqual(bg(vbz, "10"), LineColors.plain.bg)
    }

    func testTheBundledTableHasTheOperatorsAndMostLinesResolve() throws {
        let t = try table()
        XCTAssertGreaterThan(t.operators.count, 100)
        XCTAssertNotNil(t.operators["basler verkehrsbetriebe"])
        for lines in t.operators.values {
            for choice in lines.values.joined() { XCTAssertNotNil(t.palette[choice.color]) }
        }
    }

    func testContrast() {
        XCTAssertEqual(LineColors.contrast(0xFFFFFF, 0x000000), 21, accuracy: 0.01)
        XCTAssertEqual(LineColors.contrast(0x123456, 0x123456), 1, accuracy: 0.001)
    }

    func testLightAndDarkBadges() throws {
        let palette = try table().palette
        let white = try XCTUnwrap(palette["FFFFFF"])
        XCTAssertNotNil(white.edge)
        XCTAssertNil(white.darkEdge)
        let black = try XCTUnwrap(palette["000000"])
        XCTAssertNil(black.edge)
        XCTAssertNotNil(black.darkEdge)
        for c in Array(palette.values) + [LineColors.plain] {
            XCTAssertGreaterThanOrEqual(LineColors.contrast(c.bg, c.fg), 4.5)
            XCTAssertGreaterThanOrEqual(LineColors.contrast(c.line, 0xFFFFFF), 1.25)
            XCTAssertGreaterThanOrEqual(LineColors.contrast(c.darkLine, LineColors.night), 2)
            XCTAssertEqual(LineColors.edge(c, dark: false, strong: false), c.edge)
            XCTAssertEqual(LineColors.edge(c, dark: true, strong: false), c.darkEdge)
            XCTAssertEqual(LineColors.outline(c, dark: false, strong: false), c.line)
            XCTAssertEqual(LineColors.outline(c, dark: true, strong: false), c.darkLine)
            for (dark, ground) in [(false, 0xFFFFFF as UInt32), (true, 0x333333)] {
                let outline = LineColors.outline(c, dark: dark, strong: true)
                let edge = LineColors.edge(c, dark: dark, strong: true) ?? c.bg
                XCTAssertGreaterThanOrEqual(LineColors.contrast(outline, ground), 3)
                XCTAssertGreaterThanOrEqual(LineColors.contrast(edge, ground), 3)
            }
        }
    }

    func testCategoryModes() {
        XCTAssertEqual(LineColors.categoryMode("ic"), .train)
        XCTAssertEqual(LineColors.categoryMode("S"), .train)
        XCTAssertEqual(LineColors.categoryMode("T"), .tram)
        XCTAssertEqual(LineColors.categoryMode("BAT"), .boat)
        XCTAssertEqual(LineColors.categoryMode("FUN"), .cable)
        XCTAssertEqual(LineColors.categoryMode("B"), .bus)
        XCTAssertEqual(LineColors.categoryMode(nil), .bus)
    }

    func testLabels() {
        XCTAssertEqual(LineColors.label(category: "S", number: "7"), "S7")
        XCTAssertEqual(LineColors.label(category: "IC", number: "8"), "IC 8")
        XCTAssertEqual(LineColors.label(category: "T", number: "9"), "9")
        XCTAssertEqual(LineColors.label(category: "B", number: "000063"), "63")
        XCTAssertEqual(LineColors.label(category: "RE", number: "?"), "RE", "a placeholder is no number")
        XCTAssertEqual(LineColors.label(category: "BAT", number: "3"), "BAT 3")
    }

    func testShownLineFromTheEnginesLine() {
        // "IC8" with category IC → IC + 8
        let ic = ShownLine(Fx.ic, to: "Zürich HB")
        XCTAssertEqual(ic.category, "IC")
        XCTAssertEqual(ic.number, "8")
        XCTAssertEqual(ic.label, "IC 8")
        // a category the page would take for another mode: a plain one of the right mode, the full name its number
        let odd = ShownLine(Fx.line("X10", category: "XYZ", mode: .tram), to: "")
        XCTAssertEqual(odd.category, "T")
        XCTAssertEqual(odd.number, "X10")
        // a bus keeps its number
        let bus = ShownLine(Fx.line("101", category: "B", mode: .bus), to: "")
        XCTAssertEqual(bus.label, "101")
    }
}
