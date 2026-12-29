// LOGIC_TEST
import XCTest
@testable import Santiago

/// The step under way in the two short lines of the strip over the tabs.
final class LiveStripTests: XCTestCase {
    private let now = Town.noon
    private func words(_ kind: Guidance.Kind, _ action: Guidance.Action,
                       _ change: (inout Guidance) -> Void) -> [String]
    {
        var g = Guidance(kind: kind, action: action, key: "k")
        change(&g)
        let w = g.strip(now: now, destination: "Home")
        return [w.title, w.detail]
    }

    func testWhereToGetOffAndInHowManyMinutes() {
        func ride(_ seconds: Double) -> [String] {
            words(.gps, .alight) { ($0.place, $0.stops, $0.arrivesAt) = ("Olten", 1, now + seconds) }
        }
        XCTAssertEqual(ride(220), ["Get off at Olten in 4 min", "Next stop · \(Guidance.clock(now + 220))"])
        XCTAssertEqual(ride(20).first, "Get off at Olten in 1 min")
        XCTAssertEqual(ride(-20).first, "Get off at Olten", "it should have been there: no minutes")
        XCTAssertEqual(words(.estimated, .ride) { $0.place = "Olten" }, ["Get off at Olten", "to Home"])
    }

    func testOnFootTheDistanceAndTheDeparture() {
        XCTAssertEqual(
            words(.gps, .walk) { ($0.place, $0.metres, $0.leaves, $0.toward) = (
                "Platform 7",
                120,
                "in 4 min",
                "St. Gallen"
            ) },
            ["Walk to Platform 7", "120 m · in 4 min"]
        )
        XCTAssertEqual(
            words(.gps, .walk) { ($0.place, $0.leaves, $0.late, $0.cue) = (
                "Platform 7",
                "in 4 min",
                3,
                "Take the escalator up to level 0"
            ) },
            ["Walk to Platform 7", "in 4 min · \(SwissTime.delay(3)) · Take the escalator up to level 0"],
            "nobody knows how far it still is; the times are not what is cut off"
        )
        XCTAssertEqual(
            words(.gps, .wait) { ($0.place, $0.leaves, $0.moved) = (
                "Platform 5",
                "in 2 min",
                .init(kind: .platform, from: "7", to: "5")
            ) },
            ["Platform 5", "Platform 7 → 5 · in 2 min"],
            "what has changed comes first"
        )
    }

    func testWhatIsWrongAndTheEnd() {
        XCTAssertEqual(
            words(.trouble, .noTime) { ($0.place, $0.departure) = ("Thun", .left(now)) },
            ["Not enough time to change at Thun", "It left at \(Guidance.clock(now))"]
        )
        XCTAssertEqual(words(.gps, .arrived) { _ in }, ["You have arrived", ""])
    }
}
