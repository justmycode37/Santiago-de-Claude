// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Where the camera looks and whether to believe it, the way ahead, the picture on the screen, and when a phase counts.
final class CameraGeometryTests: XCTestCase {
    private let field = (h: 40.0, v: 60.0)

    func testShift() throws {
        let a = CameraPose(heading: 350, pitch: 0)
        let right = try XCTUnwrap(a.shift(to: CameraPose(heading: 10, pitch: 0), field: field))
        XCTAssertEqual(right.dx, -0.5, accuracy: 1e-9, "turning right moves the picture left, over north too")
        XCTAssertEqual(right.dy, 0)
        XCTAssertEqual(right.pan, 0.5, accuracy: 1e-9)
        let up = try XCTUnwrap(a.shift(to: CameraPose(heading: 350, pitch: 15), field: field))
        XCTAssertEqual(up.dx, 0)
        XCTAssertEqual(up.dy, 0.25, accuracy: 1e-9, "looking up moves it down")
        XCTAssertNil(a.shift(to: CameraPose(heading: nil, pitch: 0), field: field))
        XCTAssertNil(CameraPose(heading: nil, pitch: 0).shift(to: a, field: field))
    }

    func testScreenFit() throws {
        // a 3:4 picture fills a taller screen: cut at the sides
        let fit = try XCTUnwrap(ScreenFit(
            picture: CGSize(width: 1440, height: 1920),
            screen: CGSize(width: 400, height: 800)
        ))
        XCTAssertEqual(fit.rect(TextBox(0, 0, 1, 1)), CGRect(x: -100, y: 0, width: 600, height: 800))
        XCTAssertEqual(fit.rect(TextBox(0.5, 0.25, 0.1, 0.1)), CGRect(x: 200, y: 200, width: 60, height: 80))
        let p = try XCTUnwrap(fit.share(of: CGPoint(x: 200, y: 200)))
        XCTAssertEqual(p.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0.25, accuracy: 1e-9)
        XCTAssertNil(fit.share(of: CGPoint(x: 200, y: 900)))
        // and one lying on its side: cut above and below
        let wide = try XCTUnwrap(ScreenFit(
            picture: CGSize(width: 400, height: 400),
            screen: CGSize(width: 800, height: 400)
        ))
        XCTAssertEqual(wide.rect(TextBox(0, 0, 1, 1)), CGRect(x: 0, y: -200, width: 800, height: 800))
        XCTAssertNil(ScreenFit(picture: .zero, screen: CGSize(width: 1, height: 1)))
    }

    func testCompassIsBelievedOnlyWhenItKnows() {
        var t = CompassTrust()
        XCTAssertNil(t.check(CameraPose(heading: 90, pitch: 0), error: nil, now: 0), "it has not said anything")
        t = CompassTrust()
        XCTAssertEqual(t.check(CameraPose(heading: 90, pitch: 0, compass: 100), error: 5, now: 0)?.degrees, 90)
        XCTAssertEqual(t.check(CameraPose(heading: 90, pitch: 0), error: 5, now: 0)?.accuracy, 10)
        XCTAssertEqual(t.check(CameraPose(heading: 90, pitch: 0), error: 25, now: 0)?.accuracy, 25)
        XCTAssertNil(t.check(CameraPose(heading: 90, pitch: 0), error: -1, now: 1), "disturbed")
        XCTAssertNil(t.check(CameraPose(heading: 90, pitch: 0), error: 5, now: 2), "not at once again")
        XCTAssertNotNil(t.check(CameraPose(heading: 90, pitch: 0), error: 5, now: 4.1))
        XCTAssertNil(t.check(CameraPose(heading: 90, pitch: 0), error: 45, now: 5), "too vague")
        XCTAssertNil(t.check(CameraPose(heading: nil, pitch: 0), error: 5, now: 9))
    }

    func testArkitAndTheCompassDisagree() {
        var t = CompassTrust()
        XCTAssertNotNil(
            t.check(CameraPose(heading: 350, pitch: 0, compass: 20), error: 10, now: 0),
            "30° apart, over north"
        )
        XCTAssertNil(t.check(CameraPose(heading: 350, pitch: 0, compass: 80), error: 10, now: 1))
        XCTAssertEqual(t.apartSince, 1)
        XCTAssertNil(t.check(CameraPose(heading: 350, pitch: 0, compass: 85), error: 10, now: 5))
        XCTAssertEqual(t.apartSince, 1)
        _ = t.check(CameraPose(heading: 350, pitch: 0, compass: 85), error: -1, now: 6)
        XCTAssertNil(t.apartSince, "a compass that does not know proves nothing")
    }

    // MARK: The way

    private func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        .init(latitude: 46.9 + north / 111_195, longitude: 7.4 + east / (111_195 * cos(46.9 * .pi / 180)))
    }

    func testTheWayGoesRoundTheTracks() throws {
        // north to the underpass, then east; the platform lies straight across the tracks to the north-east
        let way = [at(0, 0), at(0, 60), at(60, 60)]
        let start = try XCTUnwrap(WayAhead(from: at(2, 10), accuracy: 5, along: way))
        XCTAssertEqual(start.bearing, 0, accuracy: 0.5, "the way's own direction, though the fix is two metres off")
        XCTAssertTrue(start.underfoot)
        XCTAssertEqual(try XCTUnwrap(WayAhead(from: at(20, 61), accuracy: 5, along: way)).bearing, 90, accuracy: 0.5)
        let beside = try XCTUnwrap(WayAhead(from: at(25, 20), accuracy: 5, along: way))
        XCTAssertFalse(beside.underfoot, "25 m off it: nothing on the ground")
        XCTAssertEqual(beside.bearing, 296, accuracy: 3, "back to it")
        XCTAssertFalse(try XCTUnwrap(WayAhead(from: at(0, 10), accuracy: 25, along: way)).underfoot, "a rough fix")
        XCTAssertNil(WayAhead(from: at(100, -50), accuracy: 5, along: way), "far from it")
        XCTAssertNil(WayAhead(from: at(0, 0), accuracy: 5, along: []))
        XCTAssertNil(WayAhead(from: at(0, 0), accuracy: 5, along: [at(0, 0), at(0, 0)]))
    }

    // MARK: Phases and words

    func testAPhaseHasToHold() {
        var s = PhaseSettle()
        XCTAssertEqual(s.settle(.board(0), from: nil, now: 0, sure: false), .board(0), "the first one counts at once")
        XCTAssertEqual(s.settle(.ride(0), from: .board(0), now: 1, sure: false), .board(0))
        XCTAssertEqual(s.settle(.ride(0), from: .board(0), now: 3.9, sure: false), .board(0))
        XCTAssertEqual(
            s.settle(.board(0), from: .board(0), now: 4, sure: false),
            .board(0),
            "it went back: begins again"
        )
        XCTAssertEqual(s.settle(.ride(0), from: .board(0), now: 5, sure: false), .board(0))
        XCTAssertEqual(s.settle(.walk, from: .board(0), now: 7, sure: false), .board(0), "another one: begins again")
        XCTAssertEqual(s.settle(.walk, from: .board(0), now: 10, sure: false), .walk)
        XCTAssertEqual(
            s.settle(.arrived, from: .walk, now: 10.1, sure: true),
            .arrived,
            "what the tracking says is settled"
        )
    }

    func testTheSameWordsAreNotNews() {
        var s = SaidLately()
        XCTAssertTrue(s.isNews("Your bus 7", now: 0))
        XCTAssertFalse(s.isNews("Your bus 7", now: 5), "lost and found again")
        XCTAssertTrue(s.isNews("Not yours: 9", now: 6))
        XCTAssertFalse(s.isNews("Your bus 7", now: 24))
        XCTAssertTrue(s.isNews("Your bus 7", now: 45))
    }
}
