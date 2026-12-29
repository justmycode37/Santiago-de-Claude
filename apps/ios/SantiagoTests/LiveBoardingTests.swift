// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Who stands where their next ride is boarded is there: nothing says to walk, nothing to hurry, no line is left, and no other way is asked for (docs/live.md). Made-up places and fixes.
final class LiveBoardingTests: XCTestCase {
    private let noon = Town.noon

    /// From a door 200 m to the south, through the underpass, to the train's platform that goes to the east.
    private func toTrain(leaves: Double = 600, climbs: Bool = false) -> Traveller {
        var walk = Town.walk(
            .access,
            [Town.at(-120, -160), Town.at(-120, -40), Town.at(0, -40), Town.at(0, 0)],
            dep: noon,
            seconds: 300
        )
        if climbs {
            walk.walk.levels = [0, 0, -1, 0].map { level in .with { $0.level = level } }
            walk.walk.stairsUp = 20
        }
        return Traveller([walk, train(leaves)], to: "B")
    }
    private func train(_ leaves: Double) -> Kante_V1_Leg {
        Town.ride(
            "S1",
            Town.stop(1, "a", "A", Town.at(0, 0), at: noon + leaves, label: "2"),
            Town.stop(2, "b", "B", Town.at(9000, 0), at: noon + leaves + 500, label: "1"),
            category: "S",
            mode: .rail
        )
    }
    /// They stand at a place, with a position that hops so many metres round it. What is said at the end, and after how many seconds they were first told to wait.
    @discardableResult
    private func stand(
        _ m: inout Traveller, _ e: Double, _ n: Double, hop: Double = 4, acc: Double = 14, speed: Double? = 0.1,
        from: Double, for s: Int
    ) -> Int? {
        var first: Int?
        for i in 0 ..< s {
            let a = Double(i) * 2.4
            m.fix(e + hop * cos(a), n + hop * sin(1.7 * a), from + Double(i), acc: acc, speed: speed)
            if first == nil, m.says?.action == .wait { first = i }
        }
        return first
    }

    func testOnThePlatformNobodyIsSentThere() throws {
        // (90 m along the platform, 40 m further than the walk ends and beside it, and on the far side of it)
        for (e, n) in [(-90.0, 6.0), (-40, 8), (150, -8), (20, 28)] {
            var m = toTrain()
            let after = stand(&m, e, n, from: noon + 400, for: 60), g = try XCTUnwrap(m.says)
            XCTAssertLessThan(try XCTUnwrap(after, "\(e) \(n)"), 25)
            XCTAssertEqual(g.action, .wait)
            XCTAssertEqual(g.place, "Platform 2")
            XCTAssertNil(g.metres)
            XCTAssertNil(g.hurry)
            XCTAssertEqual(g.leaves, "in 2 min")
            XCTAssertTrue(m.asked.isEmpty, "another way asked for \(m.asked.count) times")
            // (nothing of the walk is left to draw)
            let p = try XCTUnwrap(m.f.mapProgress(now: m.now))
            XCTAssertTrue(p.step > 0 || p.km >= m.f.layout.lens[0] - 0.01, "\(p)")
            XCTAssertFalse(m.shown.off)
        }
    }

    func testAlsoBeforeTheTripStartsAndOnTheLockScreen() throws {
        var m = toTrain(leaves: 1200)
        stand(&m, -60, 5, from: noon - 300, for: 40)
        let g = try XCTUnwrap(m.says), t = TripNow(m.f, g, now: m.now)
        XCTAssertEqual(g.action, .wait)
        XCTAssertEqual(t.verb, "Get on")
    }

    func testAPositionThatHopsAndAGapDoNotSendThemBack() {
        var m = toTrain(leaves: 900)
        stand(&m, -90, 6, from: noon + 300, for: 40)
        // (tens of metres off for a moment, then nothing for two minutes, then coarse)
        for (k, p) in [(-60.0, 70.0), (-150, -45), (-90, 40)].enumerated() {
            m.fix(p.0, p.1, noon + 341 + Double(k), acc: 25)
            XCTAssertEqual(m.says?.action, .wait, "\(p)")
        }
        stand(&m, -80, 15, hop: 20, acc: 30, speed: nil, from: noon + 460, for: 30)
        XCTAssertEqual(m.says?.action, .wait)
        XCTAssertTrue(m.asked.isEmpty)
    }

    func testWhoWalksOffIsOnTheirWayAgain() {
        var m = toTrain(leaves: 1200)
        stand(&m, 0, 5, from: noon + 300, for: 30)
        for i in 0 ..< 110 { m.fix(0, -1.3 * Double(i), noon + 330 + Double(i), acc: 8, speed: 1.3) }
        XCTAssertNotEqual(m.says?.action, .wait)
    }

    func testBelowThePlatformAndAcrossTheTracksTheyAreNot() {
        // on their way there through the underpass, seen as well as in the open
        var m = toTrain(climbs: true)
        for i in 0 ..< 80 {
            m.fix(-120 + 1.3 * Double(i), -40, noon + 200 + Double(i), acc: 12, speed: 1.3)
            XCTAssertEqual(m.says?.action, .walk, "\(i)")
        }
        // on platform 1, which others leave from
        m = toTrain(climbs: true)
        m.f.otherEdges = [0: [PlatformEdge(
            ref: "1",
            key: "1",
            recordedBearing: false,
            longitude: Town.at(0, -25).longitude,
            latitude: Town.at(0, -25).latitude
        )]]
        XCTAssertNil(stand(&m, -70, -24, from: noon + 300, for: 90))
    }

    func testAnotherPlatformIsAnotherPlace() {
        var m = toTrain(leaves: 1200)
        stand(&m, -90, 6, from: noon + 300, for: 40)
        XCTAssertEqual(m.says?.action, .wait)
        m.live { t in (t.calls[0].quay.label, t.calls[0].quay.pos) = ("7", Kante_V1_Coord(Town.at(0, 120))) }
        stand(&m, -90, 6, from: noon + 345, for: 30)
        XCTAssertEqual(m.says?.action, .walk)
    }

    /// The tram's stop in the street, with the position of one who came up from below: rough, no speed, hopping among a few places.
    func testAtTheTramStopThePositionMayWander() throws {
        var m = Traveller([
            Town.walk(.access, [Town.at(-200, 0), Town.at(-60, 40), Town.at(0, 0)], dep: noon, seconds: 200),
            Town.ride(
                "6",
                Town.stop(1, "a", "A", Town.at(0, 0), at: noon + 600, label: "C"),
                Town.stop(2, "b", "B", Town.at(0, 900), at: noon + 800),
                category: "T",
                mode: .tram
            )
        ], to: "B")
        for i in 0 ..< 12 { m.fix(-160 + 12 * Double(i), 60 - 3 * Double(i), noon + 100 + 5 * Double(i), acc: 40) }
        let asked = m.asked.count
        let after = stand(&m, -24, 22, hop: 10, acc: 12, speed: nil, from: noon + 170, for: 120)
        XCTAssertLessThan(try XCTUnwrap(after), 50)
        XCTAssertEqual(m.says?.action, .wait)
        XCTAssertNil(m.says?.hurry)
        XCTAssertLessThanOrEqual(m.asked.count - asked, 1)
        // (and it leaves with them: they are on it)
        for i in 0 ..< 40 { m.fix(0, 10 * Double(i), noon + 600 + Double(i), acc: 10, speed: 10) }
        XCTAssertEqual(m.says?.action, .alight)
    }
}
