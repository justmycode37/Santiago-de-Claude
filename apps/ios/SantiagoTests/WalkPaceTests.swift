import CoreLocation
import XCTest
@testable import Santiago
// LOGIC_TEST

final class WalkPaceTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// Fixes every 3 s along a straight line at `speed` m/s, for `seconds`.
    private func fixes(speed: Double, seconds: Double, accuracy: Double = 8, start: Double = 0) -> [PaceFix] {
        let mPerDegree = 111_195.0
        return stride(from: 0.0, through: seconds, by: 3).map { t in
            PaceFix(
                coordinate: .init(latitude: 46.95 + speed * t / mPerDegree, longitude: 7.44),
                accuracy: accuracy,
                speed: speed,
                time: start + t
            )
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
        XCTAssertGreaterThanOrEqual(stretches.count,
                                    2) // a long walk is kept as several stretches of at most three minutes
        for s in stretches { XCTAssertEqual(s.m / s.s * 3.6, 4.68, accuracy: 0.3) }
        XCTAssertTrue(stretches.allSatisfy { $0.s <= 195 })
    }

    func testStandingRidingAndPoorFixesMeasureNothing() {
        XCTAssertTrue(run(fixes(speed: 0.1, seconds: 300)).isEmpty) // standing
        XCTAssertTrue(run(fixes(speed: 8, seconds: 300)).isEmpty) // on a tram
        XCTAssertTrue(run(fixes(speed: 1.3, seconds: 300, accuracy: 60)).isEmpty) // fixes too vague
        XCTAssertTrue(run(fixes(speed: 1.3, seconds: 30)).isEmpty) // too short to count
    }

    func testAGapInTheFixesSplitsTheWalk() {
        let a = fixes(speed: 1.3, seconds: 60)
        let b = fixes(speed: 1.3, seconds: 60, start: 200)
        XCTAssertEqual(run(a + b).count, 2)
    }

    func testAStretchThatWanderedOnTheSpotIsDropped() {
        let spot = (0 ..< 40).map { i in
            PaceFix(
                coordinate: .init(latitude: 46.95 + (i % 2 == 0 ? 0.0003 : 0), longitude: 7.44),
                accuracy: 8,
                speed: 1.0,
                time: Double(i) * 3
            )
        }
        XCTAssertTrue(run(spot).isEmpty) // 1 m/s on paper, but start and end are the same place
    }

    // MARK: Deciding

    private func walk(_ kmh: Double, seconds: Double = 200) -> PaceData.Walk {
        .init(d: 1, s: seconds, m: kmh / 3.6 * seconds)
    }

    /// The app of the App Store over a build for developing: logged walks and the sample are nobody's.
    func testWhatTheToolsMadeIsLeftOutWithoutThem() throws {
        let d = UserDefaults(suiteName: "santiago.tests.\(UUID().uuidString)")!
        func again(tools: Bool) -> WalkPace {
            WalkPace(defaults: d, tools: tools)
        }
        let pace = again(tools: true)
        pace.log(metres: 1000, kmh: 6) // 600 s in four stretches: enough for the usual rules too
        pace.showSample(current: 4.7)
        XCTAssertEqual(again(tools: true).data, pace.data)
        XCTAssertEqual(again(tools: false).data, PaceData())
        XCTAssertNil(again(tools: false).check(current: 4.7))
        // what was measured, and the notice of the check, stay
        let real = PaceData(walks: [walk(6), walk(6), walk(6)], notice: .init(from: 4.7, to: 5.5))
        d.set(try JSONEncoder().encode(real), forKey: WalkPace.key)
        XCTAssertEqual(again(tools: false).data, real)
    }

    func testTooLittleWalkingDecidesNothing() {
        XCTAssertNil(PaceDecision.usualKmh([walk(6), walk(6)])) // two stretches
        XCTAssertNil(PaceDecision.usualKmh([
            walk(6, seconds: 100),
            walk(6, seconds: 100),
            walk(6, seconds: 100)
        ])) // 300 s
        XCTAssertNotNil(PaceDecision.usualKmh([walk(6), walk(6), walk(6)]))
        XCTAssertNotNil(PaceDecision.usualKmh([walk(6, seconds: 60)], dev: true))
    }

    func testTheUsualPaceIsTheMiddleOneCountedByDuration() throws {
        // 5 km/h for 600 s, 3 km/h for 100 s and 7 km/h for 100 s: the middle by time is 5
        let usual = try XCTUnwrap(PaceDecision.usualKmh([
            walk(3, seconds: 100),
            walk(5, seconds: 600),
            walk(7, seconds: 100)
        ]))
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
        pace.log(metres: 1083, kmh: 6.5)
        let to = pace.check(current: 4.7)
        XCTAssertEqual(to, 6.5)
        XCTAssertEqual(pace.data.notice, PaceData.Notice(from: 4.7, to: 6.5))
        XCTAssertEqual(WalkPace(defaults: defaults).data.notice?.to, 6.5) // kept until it is closed
        pace.closeNotice()
        XCTAssertNil(WalkPace(defaults: defaults).data.notice)
    }

    func testAPaceThatFitsChangesNothing() {
        let (pace, _) = store()
        pace.log(metres: 783, kmh: 4.7)
        XCTAssertNil(pace.check(current: 4.7))
        XCTAssertNil(pace.data.notice)
    }

    func testForgetDeletesWhatWasMeasured() {
        let (pace, defaults) = store()
        pace.log(metres: 1000, kmh: 6)
        pace.forget()
        XCTAssertTrue(pace.data.walks.isEmpty)
        XCTAssertNil(defaults.data(forKey: WalkPace.key))
    }

    /// apps/web/src/walk-pace.ts: whoever changes the speed or switches it off, what was measured goes; the check's own change keeps it.
    func testAChangeOfTheSettingsDeletesWhatWasMeasured() {
        var on = Settings()
        on.autoSpeed = true
        func after(_ change: (inout Settings) -> Void) -> WalkPace {
            let (pace, _) = store()
            pace.log(metres: 1083, kmh: 6.5)
            var new = on
            change(&new)
            pace.settingsChanged(from: on, to: new)
            return pace
        }
        XCTAssertTrue(after { $0.walkKmh = 3 }.data.walks.isEmpty)
        XCTAssertTrue(after { $0.autoSpeed = false }.data.walks.isEmpty)
        XCTAssertFalse(after { $0.stepFree = true }.data.walks.isEmpty)

        let (pace, _) = store()
        pace.log(metres: 1083, kmh: 6.5)
        var checked = on
        checked.walkKmh = pace.check(current: on.walkKmh)!
        pace.settingsChanged(from: on, to: checked)
        XCTAssertFalse(pace.data.walks.isEmpty)
        XCTAssertNotNil(pace.data.notice)
        pace.settingsChanged(from: checked, to: on) // back by hand
        XCTAssertTrue(pace.data.walks.isEmpty)
    }

    func testALoggedWalkIsKeptInStretches() {
        let (pace, _) = store()
        pace.log(metres: 1000, kmh: 6) // 600 s: four stretches of 150 s
        XCTAssertEqual(pace.data.walks.count, 4)
        XCTAssertEqual(pace.data.walks[0].s, 150)
        XCTAssertEqual(pace.data.walks[0].m, 250)
        XCTAssertTrue(pace.data.dev)
        XCTAssertFalse(pace.log(metres: 0, kmh: 6))
        XCTAssertEqual(pace.data.walks.count, 4) // a walk without a length replaces nothing
    }

    func testANoticeAboutASpeedNoLongerInUseGoes() {
        let (pace, _) = store()
        pace.log(metres: 1083, kmh: 6.5)
        _ = pace.check(current: 4.7)
        pace.dropStaleNotice(on: true, current: 6.5)
        XCTAssertNotNil(pace.data.notice)
        pace.dropStaleNotice(on: true, current: 3)
        XCTAssertNil(pace.data.notice)
        pace.showSample(current: 6.5) // from the fastest: the one below it
        XCTAssertEqual(pace.data.notice?.to, 5.5)
        pace.dropStaleNotice(on: false, current: 6.5) // a sample stays until it is closed
        XCTAssertNotNil(pace.data.notice)
        pace.deleteWalks()
        XCTAssertTrue(pace.data.walks.isEmpty && pace.data.notice != nil)
    }

    func testTheDeveloperStateText() {
        func data(_ walks: [PaceData.Walk], dev: Bool = false) -> PaceData {
            PaceData(walks: walks, dev: dev)
        }
        XCTAssertTrue(PaceDecision.state(on: false, data: data([]), current: 4.7).hasPrefix("Off."))
        XCTAssertEqual(PaceDecision.state(on: true, data: data([]), current: 4.7), "Nothing recorded yet.")
        XCTAssertEqual(PaceDecision.state(on: true, data: data([walk(5, seconds: 200)]), current: 4.7),
                       "3 min 20 s of walking in 1 stretch. A change needs at least 8 min of walking in 3 stretches.")
        XCTAssertEqual(
            PaceDecision.state(on: true, data: data(Array(repeating: walk(6.5, seconds: 180), count: 5)), current: 4.7),
            "15 min of walking in 5 stretches, usual pace 6.5 km/h. At the next start the speed changes from Normal to Fast."
        )
        XCTAssertEqual(PaceDecision.state(on: true, data: data([walk(4.7, seconds: 60)], dev: true), current: 4.7),
                       "1 min of walking in 1 stretch (logged here), usual pace 4.7 km/h. That fits Normal, the speed in use.")
    }
}
