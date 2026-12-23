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
        let corner = line.smoothBearing(100)
        XCTAssertTrue(corner > 0 && corner < 90)                // the camera turns through the corner
    }

    func testTheNearestPointOnALine() {
        let line = DemoRoute.Line([(0, 0), (100, 0)])
        XCTAssertEqual(line.nearest(to: (30, 10)), 30, accuracy: 1e-9)
        XCTAssertEqual(line.nearest(to: (-20, 5)), 0, accuracy: 1e-9)
        XCTAssertEqual(line.nearest(to: (500, 5)), 100, accuracy: 1e-9)
    }

    func testTheDemoGoesThroughItsThreeActs() {
        func card(_ t: Double) -> DemoCard { DemoTimeline.frame(at: t).card }
        XCTAssertTrue(DemoTimeline.frame(at: 0).planVisible)
        XCTAssertEqual(card(DemoTimeline.t1 + 1), .walkToTram)
        XCTAssertEqual(card(DemoTimeline.t2 + 2), .waiting)
        XCTAssertEqual(card(DemoTimeline.t3 + 0.5), .onTram)
        XCTAssertEqual(card(DemoTimeline.t4 + 3), .onTram)
        XCTAssertEqual(card(DemoTimeline.t5 + 0.5), .getOff)
        XCTAssertEqual(card(DemoTimeline.t6 + 3), .walkToStation)
        XCTAssertEqual(card(DemoTimeline.end + 5), .arrived)
        XCTAssertTrue(DemoTimeline.frame(at: DemoTimeline.end + 5).arrived)
        XCTAssertEqual(DemoTimeline.frame(at: DemoTimeline.t1 + 1).act, 1)
        XCTAssertEqual(DemoTimeline.frame(at: DemoTimeline.t4 + 3).act, 2)
        XCTAssertEqual(DemoTimeline.frame(at: DemoTimeline.end - 1).act, 3)
        XCTAssertEqual(DemoTimeline.stills.count, 3)
    }

    func testYouStayOnTheRouteAndNeverJump() {
        var last = DemoTimeline.frame(at: 0).you
        var t = 0.0
        while t < DemoTimeline.end + 1 {
            let f = DemoTimeline.frame(at: t)
            let step = PaceTracker.distance(last, f.you)
            XCTAssertLessThan(step, 12, "jumped \(step) m at \(t) s") // at 30 pictures a second even the tram moves a few metres at most
            last = f.you
            t += 1.0 / 30
        }
        // the walk ends at the main entrance, the ride at Bern, Bahnhof
        let arrival = DemoTimeline.frame(at: DemoTimeline.end).you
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
        play(p, seconds: 0.2)
        XCTAssertFalse(p.planVisible)
        // with the map there at once it is still long enough to be read
        let q = DemoPlayer()
        q.mapReady()
        q.start(reduceMotion: false)
        play(q, seconds: 3.6)
        XCTAssertTrue(q.planVisible)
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
        p.mapReady()
        p.start(reduceMotion: false)
        p.holding = true
        play(p, seconds: 3.6)
        XCTAssertTrue(p.planVisible)
        play(p, seconds: 0.4)
        let from = p.elapsed
        play(p, seconds: 2)
        XCTAssertEqual(p.elapsed - from, 4, accuracy: 0.01)
        play(p, seconds: 30)
        XCTAssertTrue(p.arrived && p.finished)
        XCTAssertEqual(p.progress, [1, 1, 1])
    }

    func testReduceMotionStepsThroughTheActs() {
        let p = DemoPlayer()
        p.start(reduceMotion: true)
        p.next()
        XCTAssertTrue(p.planVisible) // nothing before its picture can be there
        p.mapReady()
        play(p, seconds: 10)
        XCTAssertTrue(p.planVisible) // nothing moves by itself
        p.next()
        XCTAssertEqual(p.act, 1)
        XCTAssertFalse(p.planVisible)
        p.next()
        XCTAssertEqual(p.card, .getOff)
        p.next()
        XCTAssertTrue(p.arrived)
    }
}
