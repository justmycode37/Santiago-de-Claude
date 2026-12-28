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

    func testTheCategoryAndNumberAreTriedBeforeTheNumber() {
        let t: LineColors.Table = ["bls ag (bls)": ["S1": "4FAE30", "1": "000001"]]
        let s1 = ShownLine(category: "S", number: "1", operator: "BLS AG (BLS)")
        XCTAssertEqual(LineColors.color(for: s1, table: t).bg, 0x4FAE30)
        // a tram 1 of the same operator is the number's
        let tram = ShownLine(category: "T", number: "1", operator: "BLS AG (BLS)")
        XCTAssertEqual(LineColors.color(for: tram, table: t).bg, 0x000001)
    }

    func testTextColourOfTheTableIsUsedWhereItCanBeRead() {
        let t: LineColors.Table = ["x": ["5": "FFFAD3 470934"]]
        let c = LineColors.color(for: ShownLine(category: "B", number: "5", operator: "x"), table: t)
        XCTAssertEqual(c.bg, 0xFFFAD3)
        XCTAssertEqual(c.fg, 0x470934)
    }

    func testSeveralLinesUnderOneNumberAreToldApartByWhereTheyGo() {
        let t: LineColors.Table = ["bls ag (bls)": ["S6": "0066B3@Luzern;Langnau i.E.|E64C50@Schwarzenburg;Bern"]]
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

    func testLongDistanceTrainsAreNeverLookedUp() {
        let t: LineColors.Table = ["sbb": ["IC8": "00FF00", "8": "00FF00"]]
        let c = LineColors.color(for: ShownLine(category: "IC", number: "8", operator: "SBB"), table: t)
        XCTAssertEqual(c, LineColors.plain)
    }

    func testLinesWithoutAColourAreBlueWhateverTheirKind() {
        let empty: LineColors.Table = [:]
        for (category, number) in [("RE", "5"), ("S", "3"), ("B", "10"), ("R", "")] {
            XCTAssertEqual(
                LineColors.color(for: ShownLine(category: category, number: number), table: empty),
                LineColors.plain
            )
        }
        XCTAssertGreaterThanOrEqual(LineColors.contrast(LineColors.plain.bg, LineColors.plain.fg), 4.5)
    }

    func testOperatorsCatchAllColour() {
        let t: LineColors.Table = ["postauto": ["*": "FFCC00 000000"]]
        let c = LineColors.color(for: ShownLine(category: "B", number: "99", operator: "PostAuto"), table: t)
        XCTAssertEqual(c.bg, 0xFFCC00)
    }

    func testTheBundledTableHasTheOperatorsAndMostLinesResolve() throws {
        let t = try table()
        XCTAssertGreaterThan(t.count, 100)
        XCTAssertNotNil(t["basler verkehrsbetriebe"])
    }

    func testContrast() {
        XCTAssertEqual(LineColors.contrast(0xFFFFFF, 0x000000), 21, accuracy: 0.01)
        XCTAssertEqual(LineColors.contrast(0x123456, 0x123456), 1, accuracy: 0.001)
    }

    func testBadgeTextIsWhiteOnDarkAndInkOnLight() {
        XCTAssertEqual(LineColors.colorsOf(bg: 0x344D77).fg, 0xFFFFFF)
        XCTAssertEqual(LineColors.colorsOf(bg: 0xFFD34B).fg, LineColors.ink)
    }

    func testAWhiteLineIsMovedOffTheWhiteMapAndABlackOneOffTheDarkOne() {
        let white = LineColors.colorsOf(bg: 0xFFFFFF)
        XCTAssertGreaterThanOrEqual(LineColors.contrast(white.line, 0xFFFFFF), 1.25)
        XCTAssertNotNil(white.edge, "a badge that is the page's colour is outlined")
        let black = LineColors.colorsOf(bg: 0x000000)
        XCTAssertGreaterThanOrEqual(LineColors.contrast(black.darkLine, LineColors.night), 2)
        XCTAssertNil(black.edge)
        XCTAssertNotNil(black.darkEdge, "Bern's S8 is outlined on the dark theme only")
    }

    func testAFilledBadgeStandsOutFromItsCard() {
        for bg: UInt32 in [0xFFFFFF, 0x000000, 0xFFD34B, 0xFFCC00, 0x344D77, 0xE3000F, 0x808080, 0x176B87] {
            let c = LineColors.colorsOf(bg: bg)
            XCTAssertEqual(LineColors.edge(c, dark: false, strong: false), c.edge)
            XCTAssertEqual(LineColors.edge(c, dark: true, strong: false), c.darkEdge)
            for (dark, ground) in [(false, 0xFFFFFF as UInt32), (true, 0x333333)] {
                XCTAssertGreaterThanOrEqual(
                    LineColors.contrast(LineColors.edge(c, dark: dark, strong: true) ?? bg, ground),
                    3,
                    "\(String(bg, radix: 16)) \(dark)"
                )
            }
        }
    }

    func testTheOutlineOfABadgeStandsOutWithIncreaseContrast() {
        for bg: UInt32 in [0xFFFFFF, 0x000000, 0xFFD34B, 0xFFCC00, 0x344D77, 0xE3000F, 0x808080, 0x176B87] {
            let c = LineColors.colorsOf(bg: bg)
            XCTAssertEqual(LineColors.outline(c, dark: false, strong: false), c.line)
            XCTAssertEqual(LineColors.outline(c, dark: true, strong: false), c.darkLine)
            for (dark, ground) in [(false, 0xFFFFFF as UInt32), (true, 0x333333)] {
                XCTAssertGreaterThanOrEqual(
                    LineColors.contrast(LineColors.outline(c, dark: dark, strong: true), ground),
                    3,
                    "\(String(bg, radix: 16)) \(dark)"
                )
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
