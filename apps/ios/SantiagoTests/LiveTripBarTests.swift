// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The trip on one line, how closely GPS is asked for, and what the map draws of the followed journey.
final class LiveTripBarTests: XCTestCase {
    private typealias T = Town
    private let start = Town.noon
    /// 300 m to the bus, 4 km with it in 400 s, 200 m on foot.
    private func traveller() -> Traveller {
        let q = T.stop(1, "q", "Bern, Zytglogge", T.at(300, 0), at: start + 360, live: true), r = T.stop(
            3,
            "r",
            "Bern, Ostring",
            T.at(4300, 0),
            at: start + 760,
            live: true
        )
        return Traveller(
            [T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride("10", q, r),
             T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)],
            to: "Home",
            pin: T.at(4300, 200)
        )
    }

    func testTheBarHasTheRidesInOrderAndFindsATimeOnIt() {
        let trip = traveller().f.trip, line = TripLine(trip), spans = line.spans(width: 300)
        XCTAssertEqual(line.parts.map { $0.line?.label }, [nil, "10", nil])
        XCTAssertEqual([line.departure, line.arrival], [trip.start, trip.end])
        let ride = line.parts[1], middle = ((ride.start + ride.end) / 2 - trip.start) / (trip.end - trip.start)
        XCTAssertEqual(
            Double(line.place(of: line.time(at: middle), in: spans)),
            Double(spans[1].from + spans[1].to) / 2,
            accuracy: 0.001
        )
    }

    /// In a pocket, before the trip: seldom, but not a moment late for what matters.
    func testBeforeTheTripItIsLookedAtLessOften() throws {
        let f = traveller().f, live = try XCTUnwrap(f.liveFrom)
        XCTAssertEqual(f.pauseS(isHidden: false, now: live - 1000), 1)
        XCTAssertEqual(f.pauseS(isHidden: true, now: live - 1000), 15)
        XCTAssertEqual(f.pauseS(isHidden: true, now: live - 4), 4, accuracy: 0.001)
        XCTAssertEqual(
            f.pauseS(isHidden: true, alarms: [live - 1500, live - 993], now: live - 1000),
            7,
            accuracy: 0.001
        )
        XCTAssertEqual(f.pauseS(isHidden: true, now: live), 1)
        XCTAssertTrue(f.isLive(now: live + 1) && !f.isLive(now: live - 1))
        XCTAssertEqual(f.pauseS(isHidden: true, now: f.trip.end + 60), 1)
    }

    func testTheMapShowsHowFarTheyAreAndOnlyTheWalksThatMoved() throws {
        var m = traveller()
        let planned = m.f.trip
        XCTAssertTrue(m.f.mapWays(planned: planned).isEmpty && m.f.mapFromTraveller.isEmpty)
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(1.3 * s, 0, start + 60 + s) }
        let p = try XCTUnwrap(m.f.mapProgress(now: m.now))
        XCTAssertEqual(p.step, 0)
        XCTAssertEqual(p.km, 0.13, accuracy: 0.011)
        XCTAssertEqual((p.km * 100).rounded() / 100, p.km)
        // off the way for long enough: walked from where they are, and only that walk is drawn anew
        for k in 1 ... 40 { m.fix(130 + Double(k), 60, start + 160 + 2 * Double(k)) }
        XCTAssertFalse(m.asked.isEmpty)
        XCTAssertEqual(Array(m.f.mapWays(planned: planned).keys), [0])
        XCTAssertEqual(m.f.mapFromTraveller, [0])
    }
}
