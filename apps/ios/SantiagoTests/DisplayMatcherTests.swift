// LOGIC_TEST
import XCTest
@testable import Santiago

/// What follows from a vehicle's display over a few pictures. How one text is matched is tested with the shared rules (engine/rust/crates/sight).
final class DisplayMatcherTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let ruti = Sight.Departure(line: "10", destination: "Ostermundigen, Rüti")
    private let wabern = Sight.Departure(line: "9", destination: "Wabern, Tram-Endstation")
    private var board: [Sight.Departure] {
        [wabern, .init(line: "9", destination: "Bern, Wankdorf Bahnhof"), ruti,
         .init(line: "10", destination: "Köniz, Schliern")]
    }

    private func matcher(_ ride: Sight.Departure, _ board: [Sight.Departure], ranks: [Double] = [],
                         before: [String] = []) -> DisplayMatcher
    {
        let m = DisplayMatcher()
        m.expect(ride, board: board, ranks: ranks, before: before)
        return m
    }

    private var frameNo = 0
    /// A display in `n` pictures, half a second apart.
    private func frames(_ m: DisplayMatcher, _ line: String, _ to: String, _ n: Int, from: Double = 0,
                        score: Double = 0.9) -> [DisplayReading]
    {
        var texts = [SeenText(text: to, box: TextBox(0.2, 0.1, 0.3, 0.08), score: score)]
        if !line.isEmpty { texts.append(SeenText(text: line, box: TextBox(0.1, 0.1, 0.05, 0.08), score: score)) }
        return (0 ..< n).compactMap { i in
            frameNo += 1
            return m.read(texts, detection: VehicleDetection(box: TextBox(0, 0, 1, 1), score: 1), others: [],
                          at: from + Double(i) * 0.5, frameID: "f\(frameNo)")
        }
    }

    func testYoursAnotherAndTooOld() {
        let mine = matcher(wabern, board), r9 = frames(mine, "9", "Wabern", 3)
        XCTAssertEqual(r9.count, 3)
        XCTAssertEqual(mine.decide(r9, lastSeen: 1, now: 1).state, .match)
        XCTAssertEqual(mine.decide(r9, lastSeen: 1, now: 1).frames, 3)
        XCTAssertEqual(mine.decide(r9, lastSeen: 1, now: 5).state, .unknown, "stale readings")
        let d = matcher(ruti, board).decide(r9, lastSeen: 1, now: 1)
        XCTAssertEqual(d.state, .wrong)
        XCTAssertEqual(d.other?.name, "9 → Wabern, Tram-Endstation")
        XCTAssertEqual(
            mine.decide(frames(mine, "", "Linie", 3), lastSeen: 1, now: 1).state,
            .unknown,
            "never wrong from nothing"
        )
    }

    func testNotYoursNamesEveryEqualDeparture() throws {
        // a clean "Wabern" while a 9 and a 19 both go there, and the rider wants the 10
        let b = [wabern, Sight.Departure(line: "19", destination: wabern.destination), ruti]
        let m = matcher(ruti, b, ranks: [0.3, 0.9, 0.1]), r = frames(m, "", "Wabern", 1)
        let said = try XCTUnwrap(m.says(r[0]))
        XCTAssertEqual(said.claim.other?.name, "19/9 → Wabern, Tram-Endstation", "the likelier in view first")
        m.expect(ruti, board: b, ranks: [0.9, 0.3, 0.1], before: [])
        let now = try XCTUnwrap(m.says(r[0]))
        XCTAssertEqual(now.claim.other?.name, "9/19 → Wabern, Tram-Endstation")
        XCTAssertEqual(now.claim.key, said.claim.key)
        let nine = try XCTUnwrap(m.says(frames(m, "9", "Wabern", 1)[0]))
        XCTAssertNotEqual(nine.claim.key, said.claim.key)
        XCTAssertTrue(
            try XCTUnwrap(nine.claim.other).displays.isSubset(of: XCTUnwrap(said.claim.other).displays),
            "one of the two"
        )
    }

    func testShortTurnIsNamed() {
        let before = ["Bern, Zytglogge"]
        for listed in [[Sight.Departure(line: "10", destination: "Bern, Zytglogge")], []] {
            let m = matcher(ruti, board + listed, before: before)
            let d = m.decide(frames(m, "10", "Zytglogge", 3), lastSeen: 1, now: 1)
            XCTAssertEqual(d.state, .wrong)
            XCTAssertEqual(d.reason, "display_short_turn_before_alighting")
            XCTAssertEqual(d.other?.name, "10 → Bern, Zytglogge")
        }
    }

    func testOutOfServiceAndWhatNobodyLists() {
        let m = matcher(ruti, board)
        let closed = m.decide(frames(m, "", "Ausser Betrieb", 1), lastSeen: 0, now: 0)
        XCTAssertEqual(closed.key, "out_of_service")
        let six = frames(m, "6", "Worb Dorf", 2), advert = frames(m, "", "BAUHAUS", 2)
        XCTAssertEqual(m.decide(six, lastSeen: 0.5, now: 0.5).state, .unknown, "it has no name to say")
        XCTAssertTrue(six.allSatisfy { m.shows($0)?.shows == .unlisted })
        XCTAssertFalse(advert.contains { m.shows($0)?.shows == .unlisted }, "no line's number beside it")
    }

    /// With nothing else on the board, no other departure could prove a misreading wrong.
    func testAloneItTakesThreePictures() {
        let m = matcher(ruti, [ruti]), r = frames(m, "10", "Ostermundigen Rüti", 3)
        XCTAssertEqual(m.decide(Array(r.prefix(2)), lastSeen: 0.5, now: 0.5).state, .unknown)
        XCTAssertEqual(m.decide(r, lastSeen: 1, now: 1).state, .match)
    }
}

/// What one picture shows on one vehicle. `at`: seconds.
nonisolated struct DisplayReading: Sendable {
    var frameID: String
    var at: Double
    /// The text on its display.
    var seen: Sight.Display
}

/// The display bench already knows which photographs show the same vehicle.
nonisolated extension DisplayMatcher {
    func read(_ texts: [SeenText], detection d: VehicleDetection, others: [TextBox], at: Double,
              frameID: String) -> DisplayReading?
    {
        let seen: Sight.Display? = sight.ask(
            "display",
            Sight.Vehicle(texts: texts, vehicle: d.box, score: d.score, others: others)
        )
        guard let seen, !seen.texts.isEmpty else { return nil }
        return DisplayReading(frameID: frameID, at: at, seen: seen)
    }
    func shows(_ r: DisplayReading) -> Sight.Shown? {
        sight.ask("compare", r.seen)
    }
    func says(_ r: DisplayReading) -> (claim: VehicleDecision, sure: Double)? {
        guard let s = shows(r), let claim = decision(s, frames: 1) else { return nil }
        return (claim, s.sure)
    }
    struct Picture: Encodable { var at: Double, seen: Sight.Display }
    struct Window: Encodable { var at: Double, pictures: [Picture] }
    struct Consensus: Decodable { var answer: Sight.Shown?, frames: Int? }
    func decide(_ readings: [DisplayReading], lastSeen: Double, now: Double) -> VehicleDecision {
        guard now >= lastSeen, now - lastSeen < 0.8 else { return VehicleDecision(.unknown, "track_stale") }
        var frames = Set<String>()
        let window = Window(
            at: now,
            pictures: readings.filter { frames.insert($0.frameID).inserted }.map { Picture(at: $0.at, seen: $0.seen) }
        )
        let answer: Consensus? = sight.ask("consensus", window)
        return answer?.answer.flatMap { decision($0, frames: answer?.frames ?? 0) } ?? VehicleDecision(
            .unknown,
            "display_unreadable"
        )
    }
}
