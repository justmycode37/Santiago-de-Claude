// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The trip on one line, how closely GPS is asked for, and what the map draws of the followed journey.
final class LiveTripBarTests: XCTestCase {
    func testWidthsAreSharedByTimeWithNoneTooNarrow() {
        XCTAssertEqual(TripBar.share(100, [1, 1], [10, 10]), [50, 50])
        XCTAssertEqual(TripBar.share(100, [1, 99], [16, 26]), [16, 84])
        XCTAssertEqual(TripBar.share(20, [1, 99], [16, 24]), [8, 12]) // (they do not fit: all narrower alike)
        XCTAssertEqual(TripBar.share(100, [0, 0], [10, 10]), [50, 50])
        XCTAssertEqual(TripBar.share(0, [1], [10]), [0])
    }

    private typealias T = Town
    private let start = Town.noon
    /// 300 m to the bus, 4 km with it in 400 s, 200 m on foot.
    private func traveller() -> Traveller {
        let q = T.stop(1, "q", "Bern, Zytglogge", T.at(300, 0), at: start + 360, live: true), r = T.stop(3, "r", "Bern, Ostring", T.at(4300, 0), at: start + 760, live: true)
        return Traveller([T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride("10", q, r),
                          T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)], to: "Home", pin: T.at(4300, 200))
    }

    func testTheBarHasTheRidesInOrderAndFindsATimeOnIt() throws {
        let bar = TripBar(traveller().f.trip, width: 300)
        XCTAssertEqual(bar.parts.map { $0.line?.label }, [nil, "10", nil])
        XCTAssertEqual(bar.parts.first?.x0, TripBar.pad)
        XCTAssertEqual(try XCTUnwrap(bar.parts.last).x1, 300 - TripBar.pad, accuracy: 0.001)
        for (a, b) in zip(bar.parts, bar.parts.dropFirst()) { XCTAssertEqual(a.x1, b.x0, accuracy: 0.001); XCTAssertEqual(a.to, b.from) }
        XCTAssertEqual(bar.x(at: 0), TripBar.pad)
        XCTAssertEqual(bar.x(at: 1), 300 - TripBar.pad, accuracy: 0.001)
        let ride = bar.parts[1], middle = ((ride.from + ride.to) / 2 - bar.start) / (bar.end - bar.start)
        XCTAssertEqual(bar.x(at: middle), (ride.x0 + ride.x1) / 2, accuracy: 0.001)
    }

    func testGPSIsAskedForAsCloselyAsTheStepNeeds() {
        var m = traveller()
        let trip = m.f.trip
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: trip.start - 7200), .off)
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: trip.start - 3000), .coarse)
        XCTAssertEqual(m.f.gpsMode(isHidden: false, now: trip.start - 3000), .precise)
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: trip.start - 600), .precise)
        for s in stride(from: 0.0, through: 230, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: m.now), .precise)
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: m.now), .ride)
        XCTAssertEqual(m.f.gpsMode(isHidden: false, now: m.now), .precise)
        for s in stride(from: 110.0, through: 300, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: m.now), .precise) // (soon to get off)
        XCTAssertEqual(m.f.gpsMode(isHidden: true, now: trip.end + 1801), .off)
    }

    func testFollowingEndsByItself() {
        let f = traveller().f, end = f.trip.end
        XCTAssertFalse(f.isOver(arrivedAt: nil, now: end + 1700))
        XCTAssertTrue(f.isOver(arrivedAt: nil, now: end + 1801))
        XCTAssertFalse(f.isOver(arrivedAt: end, now: end + 599))
        XCTAssertTrue(f.isOver(arrivedAt: end, now: end + 601))
        XCTAssertTrue(f.keepsScreenOn(now: end + 60))
        XCTAssertFalse(f.keepsScreenOn(now: end + 121))
        XCTAssertFalse(f.keepsScreenOn(now: f.trip.start - 7200))
    }

    func testTheMapShowsHowFarTheyAreAndOnlyTheWalksThatMoved() throws {
        var m = traveller()
        let planned = m.f.trip
        XCTAssertTrue(m.f.mapWays(planned: planned).isEmpty)
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(1.3 * s, 0, start + 60 + s) }
        let p = try XCTUnwrap(m.f.mapProgress(now: m.now))
        XCTAssertEqual(p.step, 0)
        XCTAssertEqual(p.km, 0.13, accuracy: 0.011)
        XCTAssertEqual((p.km * 100).rounded() / 100, p.km)
        // off the way for long enough: walked from where they are, and only that walk is drawn anew
        for k in 1...40 { m.fix(130 + Double(k), 60, start + 160 + 2 * Double(k)) }
        XCTAssertFalse(m.asked.isEmpty)
        XCTAssertEqual(Array(m.f.mapWays(planned: planned).keys), [0])
    }
}
