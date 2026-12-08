import CoreLocation
import XCTest
@testable import Santiago

final class WalkPaceTests: XCTestCase {
    /// Fixes every 3 s along a straight line at `speed` m/s, for `seconds`.
    private func fixes(speed: Double, seconds: Double, accuracy: Double = 8, start: Double = 0) -> [PaceFix] {
        let mPerDegree = 111_195.0
        return stride(from: 0.0, through: seconds, by: 3).map { t in
            PaceFix(coordinate: .init(latitude: 46.95 + speed * t / mPerDegree, longitude: 7.44), accuracy: accuracy, speed: speed, time: start + t)
        }
    }

    private func run(_ list: [PaceFix]) -> [PaceStretch] {
        var tracker = PaceTracker()
        var out: [PaceStretch] = []
        for f in list { out += tracker.fix(f) }
        out += tracker.stop()
        return out
    }

    func testAWalkIsMeasuredAsStretches() {
        let stretches = run(fixes(speed: 1.3, seconds: 400))
        XCTAssertGreaterThanOrEqual(stretches.count, 2) // a long walk is kept as several stretches of at most three minutes
        for s in stretches { XCTAssertEqual(s.m / s.s * 3.6, 4.68, accuracy: 0.3) }
        XCTAssertTrue(stretches.allSatisfy { $0.s <= 195 })
    }

    func testStandingRidingAndPoorFixesMeasureNothing() {
        XCTAssertTrue(run(fixes(speed: 0.1, seconds: 300)).isEmpty) // standing
        XCTAssertTrue(run(fixes(speed: 8, seconds: 300)).isEmpty)   // on a tram
        XCTAssertTrue(run(fixes(speed: 1.3, seconds: 300, accuracy: 60)).isEmpty) // fixes too vague
        XCTAssertTrue(run(fixes(speed: 1.3, seconds: 30)).isEmpty)  // too short to count
    }

    func testAGapInTheFixesSplitsTheWalk() {
        let a = fixes(speed: 1.3, seconds: 60)
        let b = fixes(speed: 1.3, seconds: 60, start: 200)
        XCTAssertEqual(run(a + b).count, 2)
    }

    func testAStretchThatWanderedOnTheSpotIsDropped() {
        let spot = (0..<40).map { i in
            PaceFix(coordinate: .init(latitude: 46.95 + (i % 2 == 0 ? 0.0003 : 0), longitude: 7.44), accuracy: 8, speed: 1.0, time: Double(i) * 3)
        }
        XCTAssertTrue(run(spot).isEmpty) // 1 m/s on paper, but start and end are the same place
    }

    // MARK: Deciding

    private func walk(_ kmh: Double, seconds: Double = 200) -> PaceData.Walk {
        .init(d: 1, s: seconds, m: kmh / 3.6 * seconds)
    }

    func testTooLittleWalkingDecidesNothing() {
        XCTAssertNil(PaceDecision.usualKmh([walk(6), walk(6)]))                       // two stretches
        XCTAssertNil(PaceDecision.usualKmh([walk(6, seconds: 100), walk(6, seconds: 100), walk(6, seconds: 100)])) // 300 s
        XCTAssertNotNil(PaceDecision.usualKmh([walk(6), walk(6), walk(6)]))
        XCTAssertNotNil(PaceDecision.usualKmh([walk(6, seconds: 60)], dev: true))
    }

    func testTheUsualPaceIsTheMiddleOneCountedByDuration() throws {
        // 5 km/h for 600 s, 3 km/h for 100 s and 7 km/h for 100 s: the middle by time is 5
        let usual = try XCTUnwrap(PaceDecision.usualKmh([walk(3, seconds: 100), walk(5, seconds: 600), walk(7, seconds: 100)]))
        XCTAssertEqual(usual, 5, accuracy: 0.01)
    }

    func testTheSpeedOnlyMovesOnPastTheHalfwayPoint() {
        // stops: 3, 4, 4.7, 5.5, 6.5 — from Normal (4.7) the halfway point to Brisk (5.5) is 5.1, plus 0.15
        XCTAssertEqual(PaceDecision.stop(for: 5.2, current: 2), 2)
        XCTAssertEqual(PaceDecision.stop(for: 5.3, current: 2), 3)
        XCTAssertEqual(PaceDecision.stop(for: 7.5, current: 2), 4)
        XCTAssertEqual(PaceDecision.stop(for: 3.0, current: 2), 0)
        XCTAssertEqual(PaceDecision.stop(for: 4.4, current: 2), 2) // halfway to Relaxed is 4.35, minus 0.15
    }

    // MARK: Keeping

    private func store() -> (WalkPace, UserDefaults) {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return (WalkPace(defaults: d), d)
    }

    func testALoggedWalkChangesTheSpeedAndLeavesANotice() {
        let (pace, defaults) = store()
        pace.logDevWalk(kmh: 6.5)
        let to = pace.check(current: 4.7)
        XCTAssertEqual(to, 6.5)
        XCTAssertEqual(pace.data.notice, PaceData.Notice(from: 4.7, to: 6.5))
        XCTAssertEqual(WalkPace(defaults: defaults).data.notice?.to, 6.5) // kept until it is closed
        pace.closeNotice()
        XCTAssertNil(WalkPace(defaults: defaults).data.notice)
    }

    func testAPaceThatFitsChangesNothing() {
        let (pace, _) = store()
        pace.logDevWalk(kmh: 4.7)
        XCTAssertNil(pace.check(current: 4.7))
        XCTAssertNil(pace.data.notice)
    }

    func testForgetDeletesWhatWasMeasured() {
        let (pace, defaults) = store()
        pace.logDevWalk(kmh: 6)
        pace.forget()
        XCTAssertTrue(pace.data.walks.isEmpty)
        XCTAssertNil(defaults.data(forKey: WalkPace.key))
    }

    func testTheDeveloperStateText() {
        XCTAssertTrue(PaceDecision.state(on: false, seconds: 0, stretches: 0, usual: nil, current: 4.7).hasPrefix("Off."))
        XCTAssertEqual(PaceDecision.state(on: true, seconds: 0, stretches: 0, usual: nil, current: 4.7), "Nothing recorded yet.")
        XCTAssertTrue(PaceDecision.state(on: true, seconds: 200, stretches: 1, usual: nil, current: 4.7).contains("A change needs at least 8 min"))
        XCTAssertTrue(PaceDecision.state(on: true, seconds: 900, stretches: 5, usual: 6.5, current: 4.7).contains("from Normal to Fast"))
    }
}
