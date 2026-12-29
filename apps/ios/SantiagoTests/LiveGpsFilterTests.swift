// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class LiveGpsFilterTests: XCTestCase {
    private let bern = CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474)

    private func fix(east: Double = 0, north: Double = 0, acc: Double, t: Double, speed: Double? = nil) -> LiveFix {
        LiveFix(coordinate: LiveGeo.offset(bern, east: east, north: north), accuracy: acc, time: t * 1000, speed: speed)
    }

    func testAPreciseFixIsTakenAsItIs() {
        var f = GpsFilter()
        _ = f.update(fix(acc: 8, t: 0))
        let e = f.update(fix(east: 40, acc: 10, t: 5))
        XCTAssertTrue(e.taken)
        XCTAssertTrue(e.raw)
        XCTAssertEqual(LiveGeo.distM(e.coordinate, LiveGeo.offset(bern, east: 40, north: 0)), 0, accuracy: 0.01)
    }

    func testACoarseFixMovesYouLessTheCoarserItIs() {
        var a = GpsFilter(), b = GpsFilter()
        _ = a.update(fix(acc: 5, t: 0))
        _ = b.update(fix(acc: 5, t: 0))
        let nearer = a.update(fix(east: 60, acc: 40, t: 2))
        let farther = b.update(fix(east: 60, acc: 120, t: 2))
        XCTAssertFalse(nearer.raw)
        let moveA = LiveGeo.distM(nearer.coordinate, bern), moveB = LiveGeo.distM(farther.coordinate, bern)
        XCTAssertGreaterThan(moveA, moveB)
        XCTAssertGreaterThan(moveA, 0)
        XCTAssertLessThan(moveA, 60)
    }

    func testAStrayCoarseFixIsLeftOutUntilOthersAgree() {
        var f = GpsFilter()
        _ = f.update(fix(acc: 5, t: 0))
        let stray = f.update(fix(east: 2000, acc: 60, t: 2))
        XCTAssertFalse(stray.taken, "2 km in 2 s on a 60 m fix is a stray one")
        XCTAssertEqual(LiveGeo.distM(stray.coordinate, bern), 0, accuracy: 0.01, "you stay where you were")
        // a second and a third, near the first one, agree with it: you were really there
        _ = f.update(fix(east: 2005, acc: 60, t: 3))
        let third = f.update(fix(east: 2010, acc: 60, t: 4))
        XCTAssertTrue(third.taken)
        XCTAssertEqual(LiveGeo.distM(third.coordinate, LiveGeo.offset(bern, east: 2010, north: 0)), 0, accuracy: 0.01)
    }

    func testTwoFixesAsPreciseAsAgreeAccAndTwoSecondsApartAgree() {
        var f = GpsFilter()
        _ = f.update(fix(acc: 5, t: 0))
        XCTAssertFalse(f.update(fix(east: 1500, acc: 100, t: 1)).taken)
        XCTAssertTrue(f.update(fix(east: 1502, acc: 100, t: 3.5)).taken)
    }

    func testAfterAGapTheNextFixIsWhereYouAre() {
        var f = GpsFilter()
        _ = f.update(fix(acc: 5, t: 0))
        let e = f.update(fix(east: 3000, acc: 200, t: 60))
        XCTAssertTrue(e.taken)
        XCTAssertTrue(e.raw)
    }

    func testSpeedFromThePhoneWinsElseTheFixesLine() {
        XCTAssertEqual(
            GpsFilter.speedOf([fix(acc: 5, t: 0), fix(east: 10, acc: 5, t: 1, speed: 3.4)]) ?? -1,
            3.4,
            accuracy: 1e-9
        )
        // 4 fixes over 6 s, 10 m east every 2 s: 5 m/s, less what their scatter alone could make of it
        let run = (0 ..< 4).map { fix(east: Double($0) * 10, acc: 3, t: Double($0) * 2) }
        let v = GpsFilter.speedOf(run) ?? -1
        XCTAssertGreaterThan(v, 4)
        XCTAssertLessThanOrEqual(v, 5.01)
        // standing, with scatter that is within the accuracy: no speed
        let still = [
            fix(east: 2, acc: 15, t: 0),
            fix(east: -3, acc: 15, t: 2),
            fix(east: 1, acc: 15, t: 4),
            fix(east: -1, acc: 15, t: 6)
        ]
        XCTAssertLessThan(GpsFilter.speedOf(still) ?? 99, 0.5)
        XCTAssertNil(GpsFilter.speedOf([fix(acc: 5, t: 0)]))
    }

    func testCourseFromThePhoneOrFromTwoFixes() {
        let need = CourseNeed(withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1)
        var a = fix(acc: 5, t: 0), b = fix(north: 30, acc: 5, t: 10)
        XCTAssertEqual(Course.of([a, b], need: need)?.degrees ?? -1, 0, accuracy: 0.5, "north")
        b = fix(east: 30, acc: 5, t: 10)
        XCTAssertEqual(Course.of([a, b], need: need)?.degrees ?? -1, 90, accuracy: 0.5, "east")
        // too close together to tell
        XCTAssertNil(Course.of([a, fix(east: 4, acc: 5, t: 10)], need: need))
        // the phone's course counts from courseMinV
        a = LiveFix(coordinate: bern, accuracy: 5, time: 0, speed: 2, course: 270)
        XCTAssertEqual(Course.of([a], need: need)?.degrees, 270)
        a.speed = 0.3
        XCTAssertNil(Course.of([a], need: need))
    }

    func testDirectionsWrapRound() {
        XCTAssertEqual(LiveGeo.angDiff(10, 350), 20, accuracy: 1e-9)
        XCTAssertEqual(LiveGeo.angDiff(350, 10), -20, accuracy: 1e-9)
        XCTAssertEqual(LiveGeo.turn(0, 180), 180)
        XCTAssertEqual(LiveGeo.norm(-90), 270)
    }

    func testAlongALine() {
        let line = LiveLine([
            bern,
            LiveGeo.offset(bern, east: 0, north: 1000),
            LiveGeo.offset(bern, east: 1000, north: 1000)
        ])
        XCTAssertEqual(line.lengthKm, 2, accuracy: 0.01)
        let p = line.project(LiveGeo.offset(bern, east: 30, north: 500))!
        XCTAssertEqual(p.km, 0.5, accuracy: 0.01)
        XCTAssertEqual(p.d, 30, accuracy: 1)
        XCTAssertEqual(
            LiveGeo.distM(line.point(atKm: 1.5)!, LiveGeo.offset(bern, east: 500, north: 1000)),
            0,
            accuracy: 2
        )
        // only from a km on (a line that passes the same place twice)
        XCTAssertGreaterThanOrEqual(line.project(bern, from: 1.2)!.km, 1.2)
    }
}

/// The engine's clock as the device sees it.
final class LiveEngineClockTests: XCTestCase {
    func testItIsTheDevicesClockMovedByWhatTheLastAnswerSaid() {
        let c = EngineClock()
        c.note(engine: 1_000_030, device: 1_000_000)
        XCTAssertEqual(c.now(device: 1_000_010), 1_000_040)
    }

    func testItNeverGoesBackWhenALaterAnswerIsOlder() {
        let c = EngineClock()
        c.note(engine: 1_000_030, device: 1_000_000)
        XCTAssertEqual(c.now(device: 1_000_010), 1_000_040)
        c.note(engine: 1_000_011, device: 1_000_012) // the engine is now 1 s behind the device
        XCTAssertEqual(c.now(device: 1_000_012), 1_000_040)
        XCTAssertEqual(c.now(device: 1_000_050), 1_000_049, accuracy: 1e-9)
    }
}

final class LiveStreamWatchTests: XCTestCase {
    func testWhatFailedIsSoonAskedAgain() {
        XCTAssertEqual((0 ... 6).map { StreamWatch.pause(afterFails: $0, usual: 15) }, [15, 2, 4, 8, 15, 15, 15])
        XCTAssertEqual([1, 5, 6, 1_000].map { StreamWatch.pause(afterFails: $0, usual: 60) }, [2, 32, 60, 60])
        // (from the phone's own files a miss costs nobody anything)
        XCTAssertEqual(
            (0 ... 6).map { StreamWatch.pause(afterFails: $0, usual: 15, isLocal: true) },
            [15, 2, 2.5, 2.5, 2.5, 2.5, 2.5]
        )
    }

    func testAStreamThatSaysNothingStallsEvenWhilePollsAnswer() {
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(StreamWatch.stalled(lastStream: nil, started: start, now: start.addingTimeInterval(30)))
        // (no stream answer: the polls' answers are not passed in, so 41 s on it is stalled)
        XCTAssertTrue(StreamWatch.stalled(lastStream: nil, started: start, now: start.addingTimeInterval(41)))
        XCTAssertFalse(StreamWatch.stalled(
            lastStream: start.addingTimeInterval(30),
            started: start,
            now: start.addingTimeInterval(60)
        ))
        XCTAssertTrue(StreamWatch.stalled(
            lastStream: start.addingTimeInterval(30),
            started: start,
            now: start.addingTimeInterval(71)
        ))
    }

    func testWhileAStreamSaysNothingTheyArePolled() {
        let start = Date(timeIntervalSince1970: 1000)
        func isLate(_ stream: Double?, _ answer: Double?, after s: Double) -> Bool {
            StreamWatch.isLate(
                lastStream: stream.map(start.addingTimeInterval),
                lastAnswer: answer.map(start.addingTimeInterval),
                started: start,
                now: start.addingTimeInterval(s)
            )
        }
        XCTAssertFalse(isLate(nil, nil, after: 4), "a slow engine is not asked twice at once")
        XCTAssertTrue(isLate(nil, nil, after: 7))
        XCTAssertTrue(isLate(-5, nil, after: 7), "that was an earlier stream's")
        XCTAssertFalse(isLate(1, 1, after: 20))
        // (of the same area it is known where all are)
        XCTAssertFalse(isLate(-5, -5, after: 7))
        XCTAssertTrue(isLate(-5, -5, after: 14))
    }

    func testAnAnswerOfAnEarlierStreamDoesNotCountForANewOne() {
        let old = Date(timeIntervalSince1970: 1000), reopened = old.addingTimeInterval(100)
        XCTAssertFalse(StreamWatch.stalled(lastStream: old, started: reopened, now: reopened.addingTimeInterval(10)))
    }
}
