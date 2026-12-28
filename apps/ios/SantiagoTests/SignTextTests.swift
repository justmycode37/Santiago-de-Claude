// LOGIC_TEST
import XCTest
@testable import Santiago

final class SignTextTests: XCTestCase {

    func testNorm() {
        XCTAssertEqual(SignText.norm("  Zürich,  Hauptbahnhof! "), "zurich hauptbahnhof")
        XCTAssertEqual(SignText.norm("Gleis 3–18 →"), "gleis 3 18")
        XCTAssertEqual(SignText.parse("Gleis 3–18 →").text, "gleis 3–18 →")
    }

    func testNameVariantsAndDistinctive() {
        XCTAssertEqual(SignText.nameVariants("Bern, Zytglogge"), ["bern zytglogge", "zytglogge"])
        XCTAssertEqual(SignText.nameVariants("Muri bei Bern"), ["muri bei bern"])
        XCTAssertTrue(SignText.distinctive("zytglogge"))
        XCTAssertFalse(SignText.distinctive("bahnhof"))
        XCTAssertFalse(SignText.distinctive("post"))
    }

    private func sign(_ lines: [(String, Double, Double, Double, Double)]) -> SignLayout {
        SignLayout(
            lines.map { SeenText(text: $0.0, box: TextBox($0.1, $0.2, $0.3, $0.4), score: 0.9) },
            region: PixelBox(x0: 0, y0: 0, x1: 1000, y1: 1000)
        )
    }

    func testNameAndItsPlate() {
        let l = sign([
            ("Bern Zytglogge", 0.2, 0.2, 0.4, 0.08),
            ("Kante B", 0.2, 0.3, 0.1, 0.04),
            ("Reisebüro", 0.7, 0.8, 0.2, 0.04)
        ])
        XCTAssertEqual(l.words.map(\.letters), ["bern", "zytglogge", "kante", "b", "reiseburo"])
        let at = SignText.locateName(l, "zytglogge")
        XCTAssertEqual(at.score, 1)
        XCTAssertEqual(at.box!.x0, 200 + 400 * 5 / 14, accuracy: 0.01)
        let plate = SignText.signRegion(l, name: at.box!, height: at.height)
        XCTAssertEqual(
            l.words.filter { plate.contains($0.box) }.map(\.letters),
            ["bern", "zytglogge", "kante", "b"],
            "the small text under the name is its plate, the rest is not"
        )
    }

    func testAMisreadLetterStillFits() {
        XCTAssertGreaterThan(SignText.matchIn(["zytg1ogge"], "zytglogge"), 0.85)
        XCTAssertLessThan(SignText.matchIn(["haltestelle"], "zytglogge"), 0.3)
    }

    func testParsePlatformsAndSectors() {
        XCTAssertEqual(SignText.parse("Gleis 7 Sektor A").platforms, ["7"])
        XCTAssertEqual(SignText.parse("Gleis 7 Sektor A").sectors, ["A"])
        XCTAssertEqual(SignText.parse("Voies 31/32").platforms, ["31", "32"])
        XCTAssertEqual(SignText.parse("Gleis 3-18").ranges, [3 ... 18])
        XCTAssertEqual(SignText.parse("Gleis 3 - 18").ranges, [3 ... 18])
        XCTAssertEqual(SignText.parse("Gleis 3 - 18").platforms, [])
        XCTAssertEqual(SignText.parse("Kante B").platforms, ["B"])
        XCTAssertTrue(SignText.parse("Ausgang Bahnhofplatz").exit)
        let bare = SignText.parse("7 A")
        XCTAssertTrue(bare.bare)
        XCTAssertEqual(bare.platforms, ["7"])
        XCTAssertEqual(SignText.parse("Sektoren A-C").sectors, ["A", "B", "C"])
    }
}
