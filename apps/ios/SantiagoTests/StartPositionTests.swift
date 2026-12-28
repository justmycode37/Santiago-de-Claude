// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

/// A trip from the icon's menu or a widget starts where the traveller is now, not where the iPhone was locked.
@MainActor
struct StartPositionTests {
    private func fix(_ lat: Double, age: Double, accuracy: Double = 10) -> CLLocation {
        CLLocation(
            coordinate: .init(latitude: lat, longitude: 7.44),
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: 5,
            timestamp: Date(timeIntervalSinceNow: -age)
        )
    }

    @Test func theNewPositionIsTheStart() async {
        var known = fix(46.95, age: 3 * 3600)
        let new = fix(47.38, age: 0),
            now = Date() // (a clock that stands: other tests can hold the main actor for minutes)
        let coming = Task { try? await Task.sleep(for: .seconds(1)); known = new }
        #expect(await StartPosition.wait { StartPosition.isCurrent(known, now: now) })
        #expect(known === new, "the plan starts at the new one")
        await coming.value
    }

    @Test func withoutANewOneItGoesOn() async {
        let known = fix(46.95, age: 3 * 3600), start = ContinuousClock.now
        #expect(await !StartPosition.wait(0.3) { StartPosition.isCurrent(known) })
        #expect(start.duration(to: .now) >= .seconds(0.3))
        #expect(StartPosition.plansAgain(from: known, at: fix(47.38, age: 0)))
        #expect(!StartPosition.plansAgain(from: known, at: fix(46.9502, age: 0)), "20 m on: the same journeys")
        #expect(
            [46.955, 46.97].map { StartPosition.staysUseful(from: known, at: fix($0, age: 0)) } == [true, false],
            "560 m and 2.2 km"
        )
    }

    @Test func whatCountsAsNow() {
        #expect(!StartPosition.isCurrent(nil))
        #expect(StartPosition.isCurrent(fix(46.95, age: 30)))
        #expect(!StartPosition.isCurrent(fix(46.95, age: 130)))
        #expect(!StartPosition.isCurrent(fix(46.95, age: 0, accuracy: 3000)), "a first guess")
        #expect(
            StartPosition.isCurrent(fix(46.95, age: 0, accuracy: 3000), isPrecise: false),
            "without the exact position there is no better one"
        )
    }
}
