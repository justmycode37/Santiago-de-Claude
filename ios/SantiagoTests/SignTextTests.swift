import XCTest
@testable import Santiago

final class SignTextTests: XCTestCase {
    private func w(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ h: Double) -> SeenText {
        SeenText(text: text, box: TextBox(x, y, width, h), score: 0.9)
    }

    func testNorm() {
        XCTAssertEqual(SignText.norm("  Zürich,  Hauptbahnhof! "), "zurich hauptbahnhof")
        XCTAssertEqual(SignText.norm("Gleis 3–18 →"), "gleis 3–18 →")
    }

    func testNameVariantsAndDistinctive() {
        XCTAssertEqual(SignText.nameVariants("Bern, Zytglogge"), ["bern zytglogge", "zytglogge"])
        XCTAssertEqual(SignText.nameVariants("Muri bei Bern"), ["muri bei bern"])
        XCTAssertTrue(SignText.distinctive("zytglogge"))
        XCTAssertFalse(SignText.distinctive("bahnhof"))
        XCTAssertFalse(SignText.distinctive("post"))
    }

    func testFindsTheNameOnASign() {
        let lines = [[w("Zytglogge", 0.2, 0.2, 0.5, 0.08)],
                     [w("9", 0.2, 0.3, 0.04, 0.04), w("Wabern", 0.25, 0.3, 0.2, 0.04)],
                     [w("B", 0.75, 0.3, 0.05, 0.06)]]
        let hits = SignText.nameHits(lines, names: ["Bern, Kursaal", "Bern, Zytglogge", "Bern, Bahnhof"])
        XCTAssertEqual(hits.first?.index, 1)
        XCTAssertTrue(hits.first!.recognised)
        XCTAssertEqual(hits.first!.box!, TextBox(0.2, 0.2, 0.5, 0.08))
        let region = SignText.signRegion(lines.flatMap { $0 }, name: hits[0].box!, height: hits[0].height)
        XCTAssertTrue(region.contains(x: 0.3, y: 0.32), "the destinations under the name are on the plate")
        XCTAssertEqual(SignText.boardingPoint(lines.flatMap { $0 }, in: region, name: hits[0].box), "B")
    }

    func testMisreadNameStillFound() {
        let hits = SignText.nameHits([[w("Zytg1ogge", 0.2, 0.2, 0.5, 0.08)]], names: ["Bern, Zytglogge"])
        XCTAssertEqual(hits.count, 1)
        XCTAssertGreaterThanOrEqual(hits[0].score, 0.8)
    }

    func testGenericNameIsNotRecognised() {
        let hits = SignText.nameHits([[w("Bahnhof", 0.2, 0.2, 0.5, 0.08)]], names: ["Thun, Bahnhof"])
        XCTAssertFalse(hits.first?.recognised ?? false)
    }

    func testParsePlatformsAndSectors() {
        XCTAssertEqual(SignText.parse("Gleis 7 Sektor A").platforms, ["7"])
        XCTAssertEqual(SignText.parse("Gleis 7 Sektor A").sectors, ["A"])
        XCTAssertEqual(SignText.parse("Voies 31/32").platforms, ["31", "32"])
        XCTAssertEqual(SignText.parse("Gleis 3-18").ranges, [3...18])
        XCTAssertEqual(SignText.parse("Gleis 3 - 18").ranges, [3...18])
        XCTAssertEqual(SignText.parse("Gleis 3 - 18").platforms, [])
        XCTAssertEqual(SignText.parse("Kante B").platforms, ["B"])
        XCTAssertTrue(SignText.parse("Ausgang Bahnhofplatz").exit)
        let bare = SignText.parse("7 A")
        XCTAssertTrue(bare.bare)
        XCTAssertEqual(bare.platforms, ["7"])
        XCTAssertEqual(SignText.parse("Sektoren A-C").sectors, ["A", "B", "C"])
    }
}
