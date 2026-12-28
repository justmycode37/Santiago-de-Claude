// LOGIC_TEST
import simd
import XCTest
@testable import Santiago

/// Steps, heading and air pressure from the phone's sensors.
final class IndoorMotionTests: XCTestCase {
    func testStepsAndMedian() {
        var m = IndoorMotion(), steps = 0
        // two seconds still, then ten seconds of walking at 1.8 steps a second, the phone lying flat
        for i in 0 ..< 720 {
            let t = Double(i) / 60, up = t < 2 ? 0 : 0.25 * sin(2 * .pi * 1.8 * t)
            if m
                .motion(t: t, dt: 1.0 / 60, gravity: SIMD3(0, 0, -1), acceleration: SIMD3(0, 0, up), rotation: .zero) !=
                nil { steps += 1 }
        }
        XCTAssertEqual(Double(steps), 18, accuracy: 2)
        for p in [950.0, 950.1, 949.9, 990] { _ = m.pressure(p) }
        XCTAssertEqual(m.pressure(950) ?? 0, 950, accuracy: 0.11)
        XCTAssertNil(m.pressure(0))
    }

    /// The sensors do not keep to 60 readings a second.
    func testAReadingStandsForTheTimeSinceTheLast() {
        XCTAssertEqual(IndoorMotion.interval(since: nil, 5), 1.0 / 60)
        XCTAssertEqual(try XCTUnwrap(IndoorMotion.interval(since: 5, 5.04)), 0.04, accuracy: 1e-9)
        XCTAssertEqual(IndoorMotion.interval(since: 5, 300), 0.2, "the app was away")
        XCTAssertNil(IndoorMotion.interval(since: 5, 5))
        XCTAssertNil(IndoorMotion.interval(since: 5, 4.9))
    }

    func testHeadingTurnsWithThePhone() throws {
        var m = IndoorMotion()
        m.compass(90, accuracy: 5, t: 0)
        XCTAssertEqual(try XCTUnwrap(m.heading), 90, accuracy: 1)
        // a turn to the right by 90° in a second: about the upward axis, clockwise is negative
        for i in 1 ... 60 { _ = m.motion(
            t: Double(i) / 60,
            dt: 1.0 / 60,
            gravity: SIMD3(0, 0, -1),
            acceleration: .zero,
            rotation: SIMD3(0, 0, -.pi / 2)
        ) }
        XCTAssertEqual(try XCTUnwrap(m.heading), 180, accuracy: 4)
    }
}
