import XCTest
@testable import Santiago

final class DisplayRegionsTests: XCTestCase {
    private func t(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> SeenText {
        SeenText(text: text, box: TextBox(x, y, w, h), score: 0.9)
    }

    func testOneDisplayOneVehicle() {
        let v = DisplayRegions.vehicles([t("9", 0.1, 0.2, 0.03, 0.04), t("Wabern", 0.15, 0.2, 0.15, 0.04)])
        XCTAssertEqual(v.count, 1)
        // the text lies in the box, in its display band
        let det = v[0]
        let read = VehicleReader.read([t("9", 0.1, 0.2, 0.03, 0.04), t("Wabern", 0.15, 0.2, 0.15, 0.04)], detection: det, others: [],
                                      at: 0, frameID: "r")
        XCTAssertEqual(read.line, "9")
        XCTAssertEqual(read.destination, "wabern")
    }

    func testTwoDisplaysApartAreTwoVehicles() {
        let v = DisplayRegions.vehicles([t("9 Wabern", 0.05, 0.2, 0.2, 0.04), t("10 Ostermundigen", 0.6, 0.25, 0.3, 0.04)])
        XCTAssertEqual(v.count, 2)
        XCTAssertFalse(v[0].box.intersects(v[1].box))
    }

    func testSignsAndNoiseAreNoVehicles() {
        XCTAssertTrue(DisplayRegions.vehicles([t("Zytglogge", 0.1, 0.1, 0.6, 0.3)]).isEmpty, "big lettering seen close")
        XCTAssertTrue(DisplayRegions.vehicles([t("ab", 0.1, 0.1, 0.05, 0.03)]).isEmpty, "too little text")
        XCTAssertTrue(DisplayRegions.vehicles([t("Zytglogge", 0.1, 0.1, 0.3, 0.05)], exclude: { $0.text == "Zytglogge" }).isEmpty)
    }
}
