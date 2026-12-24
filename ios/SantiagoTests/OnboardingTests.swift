import CoreLocation
import XCTest
@testable import Santiago
// LOGIC_TEST

final class OnboardingTests: XCTestCase {
    func testTheStationModelFrameMatchesTheWebApp() {
        // x = (lng − lng0) × 111 320 × cos(lat0), y = (lat − lat0) × 110 540
        let c = DemoRoute.coordinate((x: 100, y: 200))
        XCTAssertEqual((c.latitude - 46.9488) * 110_540, 200, accuracy: 1e-6)
        XCTAssertEqual((c.longitude - 7.4391) * 111_320 * cos(46.9488 * .pi / 180), 100, accuracy: 1e-6)
    }

    func testTheWalksAreAsLongAsTheWebAppSaysTheyAre() {
        // "40 m" across Hirschengraben, "100 m" to the main entrance
        XCTAssertEqual(DemoRoute.walk1.total, 40, accuracy: 4)
        XCTAssertEqual(DemoRoute.walk3.total, 100, accuracy: 15)
    }

    func testTheTramStopsAreAlongTheTrack() {
        XCTAssertGreaterThan(DemoRoute.sBahnhof, DemoRoute.sHirschengraben)
        XCTAssertLessThan(DemoRoute.rideEnd, DemoRoute.track.total)
        XCTAssertGreaterThan(DemoRoute.rideStart, 0)
    }

    func testBearingsPointTheWayTheLineGoes() {
        let line = DemoRoute.Line([(0, 0), (0, 100), (100, 100)])
        XCTAssertEqual(line.bearing(50), 0, accuracy: 0.01)     // north
        XCTAssertEqual(line.bearing(150), 90, accuracy: 0.01)   // east
    }

    func testTheCameraComesAfterWhatItLooksAt() {
        var eye = DemoEye(), f = DemoFrame(act: 1, card: .walkToTram, you: (0, 0), aim: (0, 0), bearing: 0, zoom: 18)
        eye.look(at: f)
        (f.aim, f.bearing) = ((100, 0), -170)
        eye.follow(f, after: 0.35)
        XCTAssertEqual(eye.center.x, 100 * (1 - exp(-1)), accuracy: 1e-9)
        eye.follow(f, after: 0.55)
        XCTAssertTrue(eye.bearing < 0 && eye.bearing > -170) // (the shorter way round)
        let was = eye.bearing
        f.isMoving = false
        eye.follow(f, after: 1)
        XCTAssertEqual(eye.bearing, was) // it rests with you
    }

    func testTheNearestPointOnALine() {
        let line = DemoRoute.Line([(0, 0), (100, 0)])
        XCTAssertEqual(line.nearest(to: (30, 10)), 30, accuracy: 1e-9)
        XCTAssertEqual(line.nearest(to: (-20, 5)), 0, accuracy: 1e-9)
        XCTAssertEqual(line.nearest(to: (500, 5)), 100, accuracy: 1e-9)
    }

    func testTheDemoGoesThroughItsThreeActs() {
        typealias T = DemoTimeline
        func card(_ t: Double) -> DemoCard { T.frame(at: t).card }
        XCTAssertEqual(card(0), .walkToTram)
        XCTAssertEqual(card(T.t1 + 0.1), .waiting)
        XCTAssertEqual(card(T.t2 + 0.1), .waiting)
        XCTAssertEqual(card(T.t3 + 0.1), .onTram)
        XCTAssertEqual(card(T.t4 + 1), .onTram)
        XCTAssertEqual(card(T.t5 + 0.1), .getOff)
        XCTAssertEqual(card(T.t6 + 0.1), .walkToStation)
        XCTAssertEqual(card(T.end - 0.1), .walkToStation)
        XCTAssertEqual(card(T.end), .arrived)
        XCTAssertEqual([0, T.t1 + 0.1, T.t5, T.t6 + 0.1, T.end].map { T.frame(at: $0).act }, [1, 2, 2, 3, 3])
        XCTAssertEqual([T.t2 + 0.1, T.t3 + 0.1, T.t5, T.t6 + 0.1].map { T.frame(at: $0).asTram }, [false, true, true, false])
    }

    /// The web's own times, three times as fast as life: the ride 9 s, the wait 2.4 s, the walks at 1.95 and 2.47 m/s.
    func testTheDemoTakesAsLongAsOnTheWeb() {
        typealias T = DemoTimeline
        XCTAssertEqual(T.t1 * 3, DemoRoute.walk1.total / 1.95, accuracy: 1e-9)
        XCTAssertEqual((T.t3 - T.t2) * 3, 2.4, accuracy: 1e-9)
        XCTAssertEqual((T.t5 - T.t4) * 3, 9, accuracy: 1e-9)
        XCTAssertEqual((T.end - T.t7) * 3, DemoRoute.walk3.total / 2.47, accuracy: 1e-9)
        XCTAssertEqual(T.frame(at: 0).zoom, 18.6)
        XCTAssertEqual(T.frame(at: (T.t4 + T.t5) / 2).zoom, 17.7 - 0.55, accuracy: 1e-9)
        XCTAssertEqual(T.frame(at: T.end).zoom, 18.6)
    }

    func testYouStayOnTheRouteAndNeverJump() {
        func here(_ t: Double) -> CLLocationCoordinate2D { DemoRoute.coordinate(DemoTimeline.frame(at: t).you) }
        var last = here(0)
        var t = 0.0
        while t < DemoTimeline.end + 1 {
            let now = here(t), step = PaceTracker.distance(last, now)
            XCTAssertLessThan(step, 12, "jumped \(step) m at \(t) s") // at 30 pictures a second even the tram moves a few metres at most
            last = now
            t += 1.0 / 30
        }
        // the walk ends at the main entrance, the ride at Bern, Bahnhof
        let arrival = here(DemoTimeline.end)
        let entrance = DemoRoute.coordinate(DemoRoute.walk3Points.last!)
        XCTAssertLessThan(PaceTracker.distance(arrival, entrance), 0.5)
    }

    /// Runs the player's clock in pictures of a thirtieth of a second.
    private func play(_ p: DemoPlayer, seconds: Double) { for _ in 0..<Int((seconds * 30).rounded()) { p.tick(1.0 / 30) } }

    func testTheTripAtAGlanceStaysUntilTheMapIsThere() {
        let p = DemoPlayer()
        p.start(reduceMotion: false)
        play(p, seconds: 8)
        XCTAssertTrue(p.planVisible)
        p.mapReady()
        play(p, seconds: 0.5)
        XCTAssertFalse(p.planVisible)
        XCTAssertEqual(p.elapsed, 0) // it fades before the walk sets off
        play(p, seconds: 1)
        XCTAssertGreaterThan(p.elapsed, 0)
        // with the map there at once it is still long enough to be read
        let q = DemoPlayer()
        q.start(reduceMotion: false)
        q.mapReady()
        play(q, seconds: 4)
        XCTAssertTrue(q.planVisible)
        play(q, seconds: 0.3)
        XCTAssertFalse(q.planVisible)
    }

    func testWithoutAMapTheTourGoesOn() {
        let p = DemoPlayer()
        p.start(reduceMotion: false)
        play(p, seconds: 11.5)
        XCTAssertFalse(p.finished)
        play(p, seconds: 1)
        XCTAssertTrue(p.failed && p.finished && p.planVisible && !p.arrived)
        p.mapReady() // too late
        play(p, seconds: 5)
        XCTAssertTrue(p.planVisible)
    }

    func testHoldingPlaysTwiceAsFastButNotTheGlance() {
        let p = DemoPlayer()
        p.start(reduceMotion: false)
        p.mapReady()
        p.holding = true
        play(p, seconds: 4)
        XCTAssertTrue(p.planVisible)
        play(p, seconds: 1.5)
        let from = p.elapsed
        play(p, seconds: 2)
        XCTAssertEqual(p.elapsed - from, 4, accuracy: 0.01)
        play(p, seconds: 20)
        XCTAssertTrue(p.arrived && p.finished)
        XCTAssertFalse(p.holding)
    }

    func testReduceMotionStepsThroughTheActs() {
        let p = DemoPlayer()
        p.start(reduceMotion: true)
        play(p, seconds: 1)
        p.next()
        XCTAssertTrue(p.planVisible && p.act == 1) // nothing before its picture can be there
        p.mapReady()
        play(p, seconds: 10)
        XCTAssertFalse(p.planVisible)
        XCTAssertEqual(p.card, .waiting) // the first act as a still, and nothing moves by itself
        XCTAssertEqual(p.act, 1)
        p.next()
        XCTAssertEqual(p.card, .getOff)
        XCTAssertFalse(p.finished)
        p.next()
        XCTAssertTrue(p.arrived)
        XCTAssertEqual(p.card, .arrived)
    }

    func testTheDemoCanBePlayedAgain() {
        let p = DemoPlayer()
        for _ in 0..<2 {
            p.start(reduceMotion: false)
            XCTAssertTrue(p.planVisible && !p.finished && !p.ready)
            p.mapReady()
            play(p, seconds: 40)
            XCTAssertTrue(p.arrived)
            p.stop()
        }
    }
}
