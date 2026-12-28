// LOGIC_TEST
import XCTest
@testable import Santiago

/// The vehicle-display matcher (AR/Core), with the cases of the web app's tools/test_arcore.mts.
final class DisplayMatcherTests: XCTestCase {
    private func t(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                   _ score: Double = 0.9) -> SeenText
    {
        SeenText(text: text, box: TextBox(x, y, w, h), score: score)
    }

    private let board = [
        DisplayCandidate(line: "9", destination: "Wabern, Tram-Endstation"),
        DisplayCandidate(line: "9", destination: "Bern, Wankdorf Bahnhof"),
        DisplayCandidate(line: "10", destination: "Ostermundigen, Rüti"),
        DisplayCandidate(line: "10", destination: "Köniz, Schliern"),
    ]

    // MARK: Display text

    func testWords() {
        XCTAssertEqual(DisplayText.words("9Wankdorf Bhf"), ["9", "wankdorf", "bahnhof"])
        XCTAssertEqual(DisplayText.words("BernBhf"), ["bern", "bahnhof"])
        XCTAssertEqual(DisplayText.words("Zürich, Hauptbahnhof"), ["zurich", "hauptbahnhof"])
        XCTAssertEqual(DisplayText.words("Straße"), ["strasse"])
        XCTAssertEqual(DisplayText.canonical("Genève, Cornavin"), "geneve cornavin")
    }

    func testLineKeysAndRouteTokens() {
        XCTAssertEqual(DisplayText.lineKey("Bus 10"), "10")
        XCTAssertEqual(DisplayText.lineKey("T 9"), "9")
        XCTAssertEqual(DisplayText.lineKey("S7"), "s7")
        XCTAssertTrue(DisplayText.isRouteToken("n1"))
        XCTAssertTrue(DisplayText.isRouteToken("10e"))
        XCTAssertFalse(DisplayText.isRouteToken("wabern"))
        XCTAssertFalse(DisplayText.isRouteToken("1234"))
        XCTAssertEqual(DisplayText.confusionKey("s1o"), "510")
    }

    func testNormalize() {
        XCTAssertEqual(DisplayText.normalize("  Außer Betrieb! "), "ausser betrieb")
        XCTAssertEqual(DisplayText.normalize("Zürich,HB"), "zurich hb")
    }

    func testSimilarity() {
        XCTAssertGreaterThanOrEqual(DisplayText.destinationSimilarity("Wabern, Tram-Endstation", "Wabern"), 0.9)
        XCTAssertGreaterThanOrEqual(DisplayText.destinationSimilarity("Bern, Wankdorf Bahnhof", "Wankdorf Bhf"), 0.9)
        XCTAssertGreaterThanOrEqual(DisplayText.similarity("Saali", "Soali"), 0.85, "LED a/o counts half an edit")
        XCTAssertEqual(DisplayText.similarity("Bern", "Bern"), 1)
        XCTAssertEqual(DisplayText.similarity("B0LL", "boll"), 1, "same-shape glyphs cost nothing")
    }

    func testSameDestination() {
        XCTAssertFalse(DisplayText.sameDestination("Bern, Bahnhof", "Bern Wankdorf, Bahnhof"))
        XCTAssertFalse(DisplayCandidate.sameDisplay(DisplayCandidate(line: "10", destination: "Bern, Bahnhof"),
                                                    DisplayCandidate(
                                                        line: "10",
                                                        destination: "Bern Wankdorf, Bahnhof"
                                                    )))
        XCTAssertTrue(DisplayText.sameDestination("Wabern, Tram-Endstation", "Wabern,Tram-Endstation"))
        XCTAssertTrue(DisplayText.sameDestination("Bern, Wankdorf Bahnhof", "Bern, Wankdorf Bhf"))
    }

    // MARK: One frame against a board

    func testMatchLineAndDestination() {
        let m = DisplayMatcher.match(
            [t("9", 0.1, 0.1, 0.05, 0.08), t("Wabern", 0.2, 0.1, 0.3, 0.08)],
            candidates: board
        )
        XCTAssertEqual(m.outcome, .matched)
        XCTAssertTrue(m.best!.candidate.destination.hasPrefix("Wabern"))
    }

    func testMatchDestinationWithoutNumber() {
        let m = DisplayMatcher.match([t("Ostermundigen Rüti", 0.2, 0.1, 0.4, 0.08)], candidates: board)
        XCTAssertEqual(m.outcome, .matched)
        XCTAssertEqual(m.best!.candidate.line, "10")
    }

    func testHalfANameIsNotEnough() {
        let m = DisplayMatcher.match([t("Ostermundigen", 0.2, 0.1, 0.4, 0.08)], candidates: board)
        XCTAssertNotEqual(m.outcome, .matched)
    }

    func testUnlistedAndAdverts() {
        XCTAssertEqual(DisplayMatcher.match([t("Bümpliz", 0.2, 0.1, 0.3, 0.08)], candidates: board).outcome, .unlisted)
        XCTAssertNotEqual(
            DisplayMatcher.match([t("AARE DACH AG", 0.2, 0.6, 0.3, 0.03)], candidates: board).outcome,
            .matched
        )
    }

    func testNotYoursNamesEveryEqualDeparture() {
        // a clean "Wabern" while a 9 and a 19 both go there, and the rider wants the 10
        let b = [DisplayCandidate(line: "10", destination: "Ostermundigen, Rüti", isExpected: true),
                 DisplayCandidate(line: "9", destination: "Wabern, Tram-Endstation", rank: 0.3),
                 DisplayCandidate(line: "19", destination: "Wabern, Tram-Endstation", rank: 0.9)]
        let m = DisplayMatcher.match([t("Wabern", 0.2, 0.1, 0.3, 0.08)], candidates: b)
        XCTAssertEqual(m.outcome, .ambiguous)
        let ny = try! XCTUnwrap(m.notYours)
        XCTAssertEqual(ny.candidate.line, "19/9", "the likelier in view first")
        XCTAssertEqual(ny.candidate.name, "19/9 → Wabern, Tram-Endstation")
    }

    // MARK: Reading a vehicle's display

    func testReadPairsRouteAndDestination() {
        let det = VehicleDetection(box: TextBox(0, 0, 1, 1), score: 1)
        let r = VehicleReader.read([t("9", 0.1, 0.1, 0.05, 0.08), t("Wabern", 0.2, 0.1, 0.3, 0.08)], detection: det,
                                   others: [], at: 0, frameID: "a")
        XCTAssertEqual(r.line, "9")
        XCTAssertEqual(r.destination, "wabern")
        XCTAssertFalse(r.ambiguous)
        XCTAssertFalse(r.outOfService)
        let closed = VehicleReader.read(
            [t("Ausser Betrieb", 0.1, 0.1, 0.4, 0.08)],
            detection: det,
            others: [],
            at: 0,
            frameID: "b"
        )
        XCTAssertTrue(closed.outOfService)
        // the route number right of the destination
        let suffix = VehicleReader.read(
            [t("Wabern", 0.1, 0.1, 0.3, 0.08), t("9", 0.45, 0.1, 0.05, 0.08)],
            detection: det,
            others: [],
            at: 0,
            frameID: "c"
        )
        XCTAssertEqual(suffix.line, "9")
        XCTAssertEqual(suffix.destination, "wabern")
    }

    func testTextInAnotherVehicleIsNotThisOnes() {
        let det = VehicleDetection(box: TextBox(0, 0, 0.5, 1), score: 1)
        // centred where the two vehicles overlap
        let r = VehicleReader.read(
            [t("9 Wabern", 0.32, 0.1, 0.15, 0.08)],
            detection: det,
            others: [TextBox(0.3, 0, 0.5, 1)],
            at: 0,
            frameID: "d"
        )
        XCTAssertNil(r.line)
        XCTAssertTrue(r.observed.isEmpty)
    }

    // MARK: The decision over frames

    private var frameNo = 0
    private func frames(_ texts: [SeenText], _ n: Int) -> [DisplayReading] {
        let det = VehicleDetection(box: TextBox(0, 0, 1, 1), score: 1)
        return (0 ..< n).map { i in
            frameNo += 1
            return VehicleReader.read(texts, detection: det, others: [], at: Double(i) * 0.5, frameID: "f\(frameNo)")
        }
    }

    func testDecision() {
        let r9 = frames([t("9", 0.1, 0.1, 0.05, 0.08), t("Wabern", 0.2, 0.1, 0.3, 0.08)], 3)
        let exp9 = RideExpectation(line: "9", destination: "Wabern, Tram-Endstation", board: board)
        XCTAssertEqual(VehicleReader.decide(r9, lastSeen: 1, expected: exp9, now: 1).state, .match)
        let exp10 = RideExpectation(line: "10", destination: "Ostermundigen, Rüti", board: board)
        let d10 = VehicleReader.decide(r9, lastSeen: 1, expected: exp10, now: 1)
        XCTAssertEqual(d10.state, .wrong)
        XCTAssertTrue(d10.observed?.contains("Wabern") == true)
        XCTAssertEqual(VehicleReader.decide(r9, lastSeen: 1, expected: exp9, now: 5).state, .unknown, "stale readings")
        let blank = frames([t("Linie", 0.1, 0.1, 0.1, 0.05)], 3)
        XCTAssertEqual(
            VehicleReader.decide(blank, lastSeen: 1, expected: exp9, now: 1).state,
            .unknown,
            "never wrong from nothing"
        )
    }

    func testShortTurnIsNamed() {
        let b = board + [DisplayCandidate(line: "10", destination: "Bern, Zytglogge")]
        let exp = RideExpectation(
            line: "10",
            destination: "Ostermundigen, Rüti",
            board: b,
            stopsBefore: ["Bern, Zytglogge"]
        )
        let rs = frames([t("10", 0.1, 0.1, 0.05, 0.08), t("Zytglogge", 0.2, 0.1, 0.3, 0.08)], 3)
        let d = VehicleReader.decide(rs, lastSeen: 1, expected: exp, now: 1)
        XCTAssertEqual(d.state, .wrong)
        XCTAssertEqual(d.reason, "display_short_turn_before_alighting")
    }

    func testCredibleContradiction() {
        let exp = RideExpectation(line: "9", destination: "Wabern, Tram-Endstation")
        func reading(_ line: String?, _ dest: String?) -> DisplayReading {
            DisplayReading(
                frameID: "x",
                at: 0,
                line: line,
                destination: dest,
                outOfService: false,
                ambiguous: false,
                raw: [],
                observed: [],
                frameQuality: 1
            )
        }
        XCTAssertFalse(
            VehicleReader.credibleContradiction(reading("9", "wabem"), expected: exp),
            "a misread of the right one"
        )
        XCTAssertFalse(VehicleReader.credibleContradiction(reading("9", "wabe"), expected: exp), "a cut-off read")
        XCTAssertTrue(VehicleReader.credibleContradiction(reading("10", "ostermundigen"), expected: exp))
        XCTAssertFalse(VehicleReader.credibleContradiction(reading("9", "via"), expected: exp))
    }
}
