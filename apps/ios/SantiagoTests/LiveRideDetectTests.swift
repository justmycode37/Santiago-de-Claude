// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class LiveRideDetectTests: XCTestCase {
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

    /// Where a tram that leaves its first stop at `leaves` is `after` seconds later, metres north, from its stop times.
    private func metres(after s: Double, stops: [RideStop]) -> Double {
        (RideDetect.vehicleKm(stops, at: t0 + s) ?? 0) * 1000
    }

    /// Fixes of someone on the tram every 5 s from `from` to `to` s after it left, with `noise` metres of scatter.
    private func ride(
        _ c: RideCandidate,
        from: Double = 5,
        to: Double = 120,
        noise: Double = 6,
        acc: Double = 10,
        eastM: Double = 0,
        start: Double? = nil
    ) -> [LiveFix] {
        var out: [LiveFix] = []
        var s = from
        var i = 0
        while s <= to {
            let n = metres(after: s - (start.map { $0 - t0 } ?? 0), stops: c.stops)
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

    func testStandingAndWalkingAreNotRiding() {
        let standing = (0 ..< 30).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: Double($0 % 3), north: 0),
            accuracy: 8,
            time: (t0 + Double($0) * 4) * 1000
        ) }
        XCTAssertNil(RideDetect.motion(
            RideDetect.recentFixes(standing, now: (t0 + 116) * 1000),
            now: (t0 + 116) * 1000
        ))
        // walking at 1.4 m/s for 2 minutes: 168 m, nowhere near 300 m and 3.5 m/s
        let walking = (0 ..< 24).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 0, north: Double($0) * 7),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertNil(RideDetect.motion(RideDetect.recentFixes(walking, now: (t0 + 120) * 1000), now: (t0 + 120) * 1000))
        // running for the bus at 4 m/s for 90 s is 360 m at 4 m/s, but never 6.5 m/s over 15 s
        let running = (0 ..< 19).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 0, north: Double($0) * 20),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertNil(RideDetect.motion(RideDetect.recentFixes(running, now: (t0 + 90) * 1000), now: (t0 + 90) * 1000))
    }

    func testARideMovesLikeAVehicle() {
        let c = tram()
        let fixes = ride(c)
        let m = RideDetect.motion(RideDetect.recentFixes(fixes, now: now), now: now)
        XCTAssertNotNil(m)
        XCTAssertGreaterThan(m!.dispM, 300)
    }

    func testWaitingAtTheStopBeforeItLeavesIsLeftOut() {
        let c = tram()
        let wait = (0 ..< 12).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 2, north: 0),
            accuracy: 8,
            time: (t0 - 70 + Double($0) * 5) * 1000
        ) }
        let fixes = wait + ride(c)
        let win = RideDetect.recentFixes(fixes, now: now)
        XCTAssertGreaterThanOrEqual(win.first!.time, (t0 - 20) * 1000, "only from when it set off")
    }

    func testTheNewestFixMustBeRecent() {
        let c = tram()
        let fixes = ride(c, to: 100)
        let later = (t0 + 160) * 1000
        XCTAssertNil(RideDetect.motion(RideDetect.recentFixes(fixes, now: later), now: later))
    }

    // MARK: On a trip

    func testFixesAlongTheTripWithItsVehicleMatch() throws {
        let c = tram()
        let m = try XCTUnwrap(RideDetect.match(RideDetect.recentFixes(ride(c), now: now), c, now: now))
        XCTAssertLessThan(m.score, 20, "the median gap to its vehicle is small")
        XCTAssertEqual(m.boardSeq, 0)
        XCTAssertGreaterThan(m.km, 0.5)
        XCTAssertNotNil(m.nextSeq)
    }

    func testAnotherTripOfTheLineTenMinutesLaterDoesNotMatch() {
        let later = tram(key: "t2|2026-12-09", leaves: t0 + 600)
        XCTAssertNil(
            RideDetect.match(RideDetect.recentFixes(ride(tram()), now: now), later, now: now),
            "the same road, but its vehicle is nowhere near"
        )
    }

    func testAnotherRoadDoesNotMatch() {
        let beside = tram(key: "b|2026-12-09", eastM: 400)
        XCTAssertNil(RideDetect.match(RideDetect.recentFixes(ride(tram()), now: now), beside, now: now))
    }

    func testGoingTheOtherWayAlongTheTripDoesNotMatch() {
        let c = tram()
        // the same fixes in reverse order of position: south along a line that goes north
        let fixes = ride(c).enumerated().map { i, f in
            LiveFix(
                coordinate: LiveGeo.offset(origin, east: 0, north: 1000 - Double(i) * 30),
                accuracy: f.accuracy,
                time: f.time
            )
        }
        XCTAssertNil(RideDetect.match(RideDetect.recentFixes(fixes, now: now), c, now: now))
    }

    func testTimetableTimesAllowMoreSlackThanLiveOnes() {
        // the vehicle really runs 100 s before what the trip's times say: a live trip's median may be 90 s, a timetable's 150 s
        let live = tram(key: "l|d", leaves: t0 + 100, live: true)
        let timetable = tram(key: "tt|d", leaves: t0 + 100, live: false)
        let win = RideDetect.recentFixes(ride(tram(), from: 40, to: 120), now: now)
        XCTAssertNil(RideDetect.match(win, live, now: now))
        XCTAssertNotNil(RideDetect.match(win, timetable, now: now))
    }

    // MARK: All of them

    func testStillWhenNotMoving() {
        let c = tram()
        XCTAssertTrue(isStill(RideDetect.decide([], [c], now: now)))
    }

    func testThePlannedRideIsTheOneYouAreOn() {
        let planned = tram(key: "p|d", planned: true)
        let other = tram(key: "o|d", leaves: t0 + 300)
        guard case .planned(let key, _) = RideDetect.decide(ride(planned), [other, planned], now: now)
        else { return XCTFail("planned") }
        XCTAssertEqual(key, "p|d")
    }

    func testAnotherTripThatFitsIsOfferedOnceItIsTheOnlyOne() {
        let planned = tram(key: "p|d", leaves: t0 + 900,
                           planned: true) // the planned ride runs a quarter of an hour later
        let actual = tram(key: "a|d")
        guard case .ride(let cand, let m) = RideDetect.decide(ride(actual), [planned, actual], now: now)
        else { return XCTFail("ride") }
        XCTAssertEqual(cand.key, "a|d")
        XCTAssertEqual(m.key, "a|d")
    }

    func testTwoTripsThatFitAboutAsWellAreNotToldApart() {
        let a = tram(key: "a|d"), b = tram(key: "b|d", leaves: t0 + 15) // 15 s behind it on the same road
        guard case .unsure = RideDetect.decide(ride(a), [a, b], now: now) else { return XCTFail("unsure") }
    }

    func testNothingFitsOnAnotherRoad() {
        let beside = tram(key: "b|d", eastM: 500)
        guard case .none = RideDetect.decide(ride(tram()), [beside], now: now) else { return XCTFail("none") }
    }

    func testItIsBelievedOnlyAfterTwoAnswersFifteenSecondsApart() {
        let actual = tram(key: "a|d")
        let m = RideMatch(key: "a|d", score: 5, boardSeq: 0, lastSeq: 1, nextSeq: 2, km: 0.9)
        let d = RideDecision.ride(actual, m)
        var r = RideDetect.confirm(nil, d, fixAt: 1000)
        XCTAssertFalse(r.sure)
        r = RideDetect.confirm(r.seen, d, fixAt: 6000) // too soon after the first
        XCTAssertFalse(r.sure)
        r = RideDetect.confirm(r.seen, d, fixAt: 20000)
        XCTAssertTrue(r.sure)
        // another answer in between starts again
        r = RideDetect.confirm(r.seen, .unsure, fixAt: 21000)
        XCTAssertNil(r.seen)
        // answers too far apart start again
        let first = RideDetect.confirm(nil, d, fixAt: 0)
        XCTAssertFalse(RideDetect.confirm(first.seen, d, fixAt: 200_000).sure)
    }

    // MARK: Asked: I'm on board

    func testRankPutsTheOneMovingWithYouFirstAndSaysWhenSure() {
        let mine = tram(key: "mine|d"), later = tram(key: "later|d", leaves: t0 + 400)
        let r = RideDetect.rank(ride(mine), [later, mine], now: now)
        XCTAssertTrue(r.moving)
        XCTAssertEqual(r.pace, .vehicle)
        XCTAssertEqual(r.ranked.first?.cand.key, "mine|d")
        XCTAssertTrue(r.ranked.first?.track == true)
        XCTAssertTrue(r.sure)
    }

    func testRankIsNotSureWithTwoOnTheSameRoadAtOnce() {
        let a = tram(key: "a|d"), b = tram(key: "b|d", leaves: t0 + 10)
        let r = RideDetect.rank(ride(a), [a, b], now: now)
        XCTAssertFalse(r.sure)
        XCTAssertEqual(r.ranked.count, 2)
    }

    func testStandingAtAStopCountsTheNearestVehicleByItsTimes() {
        // at the first stop 30 s before the tram leaves: no movement, but its vehicle is right there by its times
        let c = tram(), other = tram(key: "other|d", leaves: t0 + 300)
        let here = [LiveFix(
            coordinate: LiveGeo.offset(origin, east: 3, north: 4),
            accuracy: 10,
            time: (t0 - 30) * 1000
        )]
        let at = (t0 - 29) * 1000
        let r = RideDetect.rank(here, [other, c], now: at)
        XCTAssertFalse(r.moving)
        XCTAssertEqual(r.ranked.first?.cand.key, c.key)
        XCTAssertFalse(r.sure, "from the newest fix alone it is never sure")
        XCTAssertFalse(r.ranked.first?.track ?? true)
        XCTAssertEqual(r.pace, .still)
    }

    func testWhichWayYouGoDecidesBetweenTwoLinesAtTheSameStop() {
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
        let r = RideDetect.rank(fixes, [south, north], now: (t0 + 6) * 1000)
        XCTAssertEqual(r.ranked.first?.cand.key, "n|d")
    }

    func testPaceTellsWalkingFromStanding() {
        let walking = (0 ..< 14).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: 0, north: Double($0) * 7),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertEqual(RideDetect.pace(walking, now: (t0 + 66) * 1000), .walk)
        let still = (0 ..< 14).map { LiveFix(
            coordinate: LiveGeo.offset(origin, east: Double($0 % 2), north: 0),
            accuracy: 8,
            time: (t0 + Double($0) * 5) * 1000
        ) }
        XCTAssertEqual(RideDetect.pace(still, now: (t0 + 66) * 1000), .still)
    }

    private func isStill(_ d: RideDecision) -> Bool {
        if case .still = d { return true } else { return false }
    }
}
