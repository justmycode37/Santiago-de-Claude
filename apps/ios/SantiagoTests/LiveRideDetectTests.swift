// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class LiveRideDetectTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let origin = CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4400)
    private let t0 = 1_800_000_000.0 // unix s the tram leaves its first stop

    /// A tram line going north: stops every 600 m, 20 s at each, driving at 8 m/s between them.
    private func tram(
        key: String = "t1|2026-12-09",
        leaves: Double? = nil,
        planned: Bool = false,
        eastM: Double = 0,
        live: Bool = true,
        stops n: Int = 6
    ) -> RideCandidate {
        let start = leaves ?? t0
        let pts = [
            LiveGeo.offset(origin, east: eastM, north: 0),
            LiveGeo.offset(origin, east: eastM, north: Double(n - 1) * 600)
        ]
        var stops: [RideStop] = []
        var t = start
        for i in 0 ..< n {
            let arr = t, dep = t + (i == n - 1 ? 0 : 20)
            stops.append(RideStop(seq: i, km: Double(i) * 0.6, arr: i == 0 ? nil : arr, dep: i == n - 1 ? nil : dep))
            t = dep + 600 / 8.0
        }
        return RideCandidate(key: key, line: "T 9", planned: planned, live: live, path: LiveLine(pts), stops: stops)
    }

    /// Fixes of someone on the tram every 5 s from `from` to `to` s after it left, with `noise` metres of scatter.
    private func ride(
        _ c: RideCandidate,
        from: Double = 5,
        to: Double = 120,
        noise: Double = 6,
        acc: Double = 10,
        eastM: Double = 0
    ) -> [LiveFix] {
        var out: [LiveFix] = []
        var s = from
        var i = 0
        while s <= to {
            // The fixture tram drives for 75 s, waits 20 s at its second stop, then drives again.
            let elapsed = t0 + s - c.stops[0].dep!
            let n = min(600, max(0, elapsed) * 8) + max(0, elapsed - 95) * 8
            let jitter = Double((i % 3) - 1) * noise / 2
            out.append(LiveFix(
                coordinate: LiveGeo.offset(origin, east: eastM + jitter, north: n),
                accuracy: acc,
                time: (t0 + s) * 1000
            ))
            s += 5
            i += 1
        }
        return out
    }

    private var now: Double { (t0 + 122) * 1000 }

    // MARK: Moving like a vehicle

    func testStandingAndWalkingAreNotRiding() throws {
        let standing = (0 ..< 30).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: Double($0 % 3), north: 0),
            accuracy: 8,
            time: (t0 + Double($0) * 4) * 1000
        ) }
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(standing, now: (t0 + 116) * 1000)).motion)
        // walking at 1.4 m/s for 2 minutes: 168 m, nowhere near 300 m and 3.5 m/s
        let walking = (0 ..< 24).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 0, north: Double($0) * 7),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(walking, now: (t0 + 120) * 1000)).motion)
        // running for the bus at 4 m/s for 90 s is 360 m at 4 m/s, but never 6.5 m/s over 15 s
        let running = (0 ..< 19).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 0, north: Double($0) * 20),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(running, now: (t0 + 90) * 1000)).motion)
    }

    func testARideMovesLikeAVehicle() throws {
        let c = tram()
        let fixes = ride(c)
        let m = try XCTUnwrap(RideDetect.detect(fixes, now: now)?.motion)
        XCTAssertGreaterThan(m.dispM, 300)
    }

    func testWaitingAtTheStopBeforeItLeavesIsLeftOut() throws {
        let c = tram()
        let wait = (0 ..< 12).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 2, north: 0),
            accuracy: 8,
            time: (t0 - 70 + Double($0) * 5) * 1000
        ) }
        let fixes = wait + ride(c)
        let first = try XCTUnwrap(RideDetect.detect(fixes, now: now)?.indices.first)
        XCTAssertGreaterThanOrEqual(fixes[first].time, (t0 - 20) * 1000, "only from when it set off")
    }

    func testTheNewestFixMustBeRecent() throws {
        let c = tram()
        let fixes = ride(c, to: 100)
        let later = (t0 + 160) * 1000
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(fixes, now: later)).motion)
    }

    // MARK: On a trip

    func testFixesAlongTheTripWithItsVehicleMatch() throws {
        let c = tram()
        let m = try XCTUnwrap(RideDetect.detect(ride(c), [c], now: now)?.decision.match)
        XCTAssertLessThan(m.score, 20, "the median gap to its vehicle is small")
        XCTAssertEqual(m.boardSeq, 0)
        XCTAssertGreaterThan(m.km, 0.5)
        XCTAssertNotNil(m.nextSeq)
    }

    func testAnotherTripOfTheLineTenMinutesLaterDoesNotMatch() throws {
        let later = tram(key: "t2|2026-12-09", leaves: t0 + 600)
        XCTAssertNil(
            try XCTUnwrap(RideDetect.detect(ride(tram()), [later], now: now)).decision.match,
            "the same road, but its vehicle is nowhere near"
        )
    }

    func testAnotherRoadDoesNotMatch() throws {
        let beside = tram(key: "b|2026-12-09", eastM: 400)
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(ride(tram()), [beside], now: now)).decision.match)
    }

    func testGoingTheOtherWayAlongTheTripDoesNotMatch() throws {
        let c = tram()
        // the same fixes in reverse order of position: south along a line that goes north
        let fixes = ride(c).enumerated().map { i, f in
            LiveFix(
                coordinate: LiveGeo.offset(origin, east: 0, north: 1000 - Double(i) * 30),
                accuracy: f.accuracy,
                time: f.time
            )
        }
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(fixes, [c], now: now)).decision.match)
    }

    func testTimetableTimesAllowMoreSlackThanLiveOnes() throws {
        // the vehicle really runs 100 s before what the trip's times say: a live trip's median may be 90 s, a timetable's 150 s
        let live = tram(key: "l|d", leaves: t0 + 100, live: true)
        let timetable = tram(key: "tt|d", leaves: t0 + 100, live: false)
        let fixes = ride(tram(), from: 40, to: 120)
        XCTAssertNil(try XCTUnwrap(RideDetect.detect(fixes, [live], now: now)).decision.match)
        XCTAssertNotNil(try XCTUnwrap(RideDetect.detect(fixes, [timetable], now: now)).decision.match)
    }

    // MARK: All of them

    func testStillWhenNotMoving() throws {
        let c = tram()
        XCTAssertEqual(try XCTUnwrap(RideDetect.detect([], [c], now: now)).decision.kind, .still)
    }

    func testThePlannedRideIsTheOneYouAreOn() throws {
        let planned = tram(key: "p|d", planned: true)
        let other = tram(key: "o|d", leaves: t0 + 300)
        let d = try XCTUnwrap(RideDetect.detect(ride(planned), [planned, other], now: now)).decision
        XCTAssertEqual(d.kind, .planned)
        XCTAssertEqual(d.key, "p|d")
    }

    func testAnotherTripThatFitsIsOfferedOnceItIsTheOnlyOne() throws {
        let planned = tram(key: "p|d", leaves: t0 + 900,
                           planned: true) // the planned ride runs a quarter of an hour later
        let actual = tram(key: "a|d")
        let d = try XCTUnwrap(RideDetect.detect(ride(actual), [planned, actual], now: now)).decision
        XCTAssertEqual(d.kind, .ride)
        XCTAssertEqual(d.index, 1)
        XCTAssertEqual(d.match?.key, "a|d")
    }

    func testTwoTripsThatFitAboutAsWellAreNotToldApart() throws {
        let a = tram(key: "a|d"), b = tram(key: "b|d", leaves: t0 + 15) // 15 s behind it on the same road
        XCTAssertEqual(try XCTUnwrap(RideDetect.detect(ride(a), [a, b], now: now)).decision.kind, .unsure)
    }

    func testNothingFitsOnAnotherRoad() throws {
        let beside = tram(key: "b|d", eastM: 500)
        XCTAssertEqual(try XCTUnwrap(RideDetect.detect(ride(tram()), [beside], now: now)).decision.kind, .none)
    }

    func testItIsBelievedOnlyAfterTwoAnswersFifteenSecondsApart() throws {
        let actual = tram(key: "a|d")
        let fixes = ride(actual)
        func answer(_ seen: RideDetect.Seen?, _ at: Double, crowded: Bool = false) throws -> RideDetect.Detection {
            try XCTUnwrap(RideDetect.detect(fixes, [actual], now: now, seen: seen, fixAt: at, crowded: crowded))
        }
        var r = try answer(nil, 1000)
        XCTAssertFalse(r.sure)
        r = try answer(r.seen, 6000) // too soon after the first
        XCTAssertFalse(r.sure)
        r = try answer(r.seen, 20000)
        XCTAssertTrue(r.sure)
        // another answer in between starts again
        r = try answer(r.seen, 21000, crowded: true)
        XCTAssertEqual(r.decision.kind, .unsure)
        XCTAssertNil(r.seen)
        // answers too far apart start again
        let first = try answer(nil, 0)
        XCTAssertFalse(try answer(first.seen, 200_000).sure)
    }

    // MARK: Asked: I'm on board

    func testRankPutsTheOneMovingWithYouFirstAndSaysWhenSure() throws {
        let mine = tram(key: "mine|d"), later = tram(key: "later|d", leaves: t0 + 400)
        let r = try XCTUnwrap(RideDetect.rank(ride(mine), [later, mine], now: now))
        XCTAssertTrue(r.moving)
        XCTAssertEqual(r.pace, .vehicle)
        XCTAssertEqual(r.ranked.first?.match.key, "mine|d")
        XCTAssertTrue(r.ranked.first?.track == true)
        XCTAssertTrue(r.sure)
    }

    func testRankIsNotSureWithTwoOnTheSameRoadAtOnce() throws {
        let a = tram(key: "a|d"), b = tram(key: "b|d", leaves: t0 + 10)
        let r = try XCTUnwrap(RideDetect.rank(ride(a), [a, b], now: now))
        XCTAssertFalse(r.sure)
        XCTAssertEqual(r.ranked.count, 2)
    }

    func testStandingAtAStopCountsTheNearestVehicleByItsTimes() throws {
        // at the first stop 30 s before the tram leaves: no movement, but its vehicle is right there by its times
        let c = tram(), other = tram(key: "other|d", leaves: t0 + 300)
        let here = [LiveFix(
            coordinate: LiveGeo.offset(origin, east: 3, north: 4),
            accuracy: 10,
            time: (t0 - 30) * 1000
        )]
        let at = (t0 - 29) * 1000
        let r = try XCTUnwrap(RideDetect.rank(here, [other, c], now: at))
        XCTAssertFalse(r.moving)
        XCTAssertEqual(r.ranked.first?.match.key, c.key)
        XCTAssertFalse(r.sure, "from the newest fix alone it is never sure")
        XCTAssertFalse(r.ranked.first?.track ?? true)
        XCTAssertEqual(r.pace, .still)
    }

    func testWhichWayYouGoDecidesBetweenTwoLinesAtTheSameStop() throws {
        // two lines at one stop going opposite ways: someone walking north is on the one going north
        let north = tram(key: "n|d")
        let southPts = [LiveGeo.offset(origin, east: 0, north: 3000), origin]
        var south = north
        south.key = "s|d"
        south.path = LiveLine(southPts)
        south.stops = north.stops.enumerated().map { i, s in RideStop(seq: i, km: 3 - s.km, arr: s.arr, dep: s.dep) }
            .reversed()
        // fixes: north-going at the first stop, a few metres each 5 s (a bus about to leave)
        let fixes = (0 ..< 5).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 2, north: Double($0) * 25),
            accuracy: 10,
            time: (t0 - 15 + Double($0) * 5) * 1000,
            speed: 5,
            course: 0
        ) }
        let r = try XCTUnwrap(RideDetect.rank(fixes, [south, north], now: (t0 + 6) * 1000))
        XCTAssertEqual(r.ranked.first?.match.key, "n|d")
    }

    func testPaceTellsWalkingFromStanding() throws {
        let walking = (0 ..< 14).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 0, north: Double($0) * 7),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertEqual(try XCTUnwrap(RideDetect.rank(walking, [], now: (t0 + 66) * 1000)).pace, .walk)
        let still = (0 ..< 14).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: Double($0 % 2), north: 0),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertEqual(try XCTUnwrap(RideDetect.rank(still, [], now: (t0 + 66) * 1000)).pace, .still)
    }
}
