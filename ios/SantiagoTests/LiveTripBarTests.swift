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
        let q = T.stop(1, "q", "Bern, Zytglogge", T.at(300, 0), at: start + 360, live: true), r = T.stop(3, "r", "Bern, Ostring", T.at(4300, 0), at: start + 760, live: true)
        return Traveller([T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride("10", q, r),
                          T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)], to: "Home", pin: T.at(4300, 200))
    }

    func testTheBarHasTheRidesInOrderAndFindsATimeOnIt() {
        let trip = traveller().f.trip, line = TripLine(trip), spans = line.spans(width: 300)
        XCTAssertEqual(line.parts.map { $0.line?.label }, [nil, "10", nil])
        XCTAssertEqual([line.departure, line.arrival], [trip.start, trip.end])
        let ride = line.parts[1], middle = ((ride.start + ride.end) / 2 - trip.start) / (trip.end - trip.start)
        XCTAssertEqual(Double(line.place(of: line.time(at: middle), in: spans)), Double(spans[1].from + spans[1].to) / 2, accuracy: 0.001)
    }

    func testTheLastWalkAndTheArrivalOnTheBar() {
        let trip = traveller().f.trip, line = TripLine(trip), all = line.controls(on: trip, in: line.art(width: 400).spans, width: 400, at: line.departure, followed: 0)
        XCTAssertEqual(all.map(\.use), [.step(0), .ride(step: 1), .step(2), .step(3)])
        XCTAssertEqual(trip.steps[3].kind, .arrive)
        XCTAssertLessThan(all[3].to - all[3].from, 10, "only its end")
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
        // (its times have yet to be asked for once more: out of sight the app runs on for that, with as little as it needs, and no longer)
        XCTAssertEqual(m.f.gpsMode(isHidden: true, askedAt: trip.end + 1700, now: trip.end + 1801), .coarse)
        XCTAssertEqual(m.f.gpsMode(isHidden: false, askedAt: trip.end + 1700, now: trip.end + 1801), .off)
        XCTAssertEqual(m.f.gpsMode(isHidden: true, askedAt: trip.end + 1790, now: trip.end + 1801), .off)
        XCTAssertEqual(m.f.gpsMode(isHidden: false, isPrecise: false, now: m.now), .coarse, "a rough position is not worth the battery")
        XCTAssertEqual(m.f.gpsMode(isHidden: false, isPrecise: false, now: trip.end + 1801), .off)
    }

    func testFollowingEndsByItself() {
        let f = traveller().f, end = f.trip.end
        XCTAssertFalse(f.isOver(arrivedAt: nil, now: end + 1700))
        XCTAssertTrue(f.isOver(arrivedAt: nil, now: end + 1801))
        XCTAssertFalse(f.isOver(arrivedAt: nil, askedAt: end + 1700, now: end + 9000), "it may have become later since")
        XCTAssertTrue(f.isOver(arrivedAt: nil, askedAt: end + 8990, now: end + 9000))
        XCTAssertFalse(f.isOver(arrivedAt: end, now: end + 599))
        XCTAssertTrue(f.isOver(arrivedAt: end, now: end + 601))
        XCTAssertTrue(f.keepsScreenOn(now: end + 60))
        XCTAssertFalse(f.keepsScreenOn(now: end + 121))
        XCTAssertFalse(f.keepsScreenOn(now: f.trip.start - 7200))
    }

    /// They stayed behind on the way, with a position all along, and nothing is heard of the ride: it is over half an hour after its end all the same, and
    /// does not go on with the clock.
    func testATripNothingIsHeardOfIsOverForWhoStayedBehind() {
        for isRefused in [false, true] {
            var m = traveller(), askedAt = -Double.infinity, unknown: Set<JourneyTimeline.LiveAsk> = []
            for s in stride(from: 0.0, through: 230, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
            for s in stride(from: 0.0, through: 200, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
            let end = m.f.trip.end
            var over: Double?
            for t in stride(from: m.now + 30, through: end + 4 * 3600, by: 30) where over == nil {
                m.fix(2300, 0, t)
                let asks = m.f.trip.toAsk(now: t, isFollowed: true, except: unknown)
                if !asks.isEmpty { _ = m.f.took(asks.map { ($0, nil) }, at: t, now: t) }
                if isRefused { unknown.formUnion(asks) }
                m.f.rewalked([(step: 2, walk: nil)], watch: &m.watch, now: t)
                askedAt = t
                if m.f.isOver(arrivedAt: nil, askedAt: askedAt, now: t) { over = t }
            }
            XCTAssertLessThan(over ?? .infinity, end + 1800 + 300, "refused: \(isRefused)")
            XCTAssertEqual(m.f.gpsMode(isHidden: false, askedAt: askedAt, now: m.now), .off)
            XCTAssertFalse(m.f.keepsScreenOn(now: m.now))
        }
    }

    func testTheScreenStaysOnWhereItIsLookedAt() {
        var m = traveller()
        let trip = m.f.trip
        XCTAssertFalse(m.f.keepsScreenOn(now: trip.start - 301), "not yet")
        XCTAssertTrue(m.f.keepsScreenOn(now: trip.start - 300))
        XCTAssertFalse(m.f.keepsScreenOn(isSaving: true, now: trip.start - 200), "Low Power Mode: they have yet to set off")
        for s in stride(from: 0.0, through: 120, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        XCTAssertTrue(m.f.keepsScreenOn(now: m.now) && m.f.keepsScreenOn(isSaving: true, now: m.now), "on foot")
        for s in stride(from: 130.0, through: 230, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        for s in stride(from: 0.0, through: 50, by: 10) { m.fix(300, 0, start + 300 + s) }
        XCTAssertTrue(m.f.keepsScreenOn(now: m.now), "at the stop")
        XCTAssertFalse(m.f.keepsScreenOn(isSaving: true, now: m.now), "they wait")
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        XCTAssertFalse(m.f.keepsScreenOn(now: m.now), "five minutes to go")
        for s in stride(from: 110.0, through: 300, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        XCTAssertTrue(m.f.keepsScreenOn(now: m.now), "soon to get off")
        XCTAssertTrue(m.f.keepsScreenOn(isSaving: true, now: m.now), "it is looked at then")
    }

    /// In a pocket, before the trip: seldom, but not a moment late for what matters.
    func testBeforeTheTripItIsLookedAtLessOften() throws {
        let f = traveller().f, live = try XCTUnwrap(f.liveFrom)
        XCTAssertEqual(f.pauseS(isHidden: false, now: live - 1000), 1)
        XCTAssertEqual(f.pauseS(isHidden: true, now: live - 1000), 15)
        XCTAssertEqual(f.pauseS(isHidden: true, now: live - 4), 4, accuracy: 0.001)
        XCTAssertEqual(f.pauseS(isHidden: true, alarms: [live - 1500, live - 993], now: live - 1000), 7, accuracy: 0.001)
        XCTAssertEqual(f.pauseS(isHidden: true, now: live), 1)
        XCTAssertTrue(f.isLive(now: live) && !f.isLive(now: live - 1))
        XCTAssertEqual(f.pauseS(isHidden: true, now: f.trip.end + 60), 1)
    }

    /// With location off the clock says whether they ride.
    func testWithoutAPositionTheScreenGoesByTheTimetable() {
        let f = traveller().f
        XCTAssertTrue(f.keepsScreenOn(now: start + 100) && f.keepsScreenOn(isSaving: true, now: start + 100), "on foot")
        XCTAssertTrue(f.keepsScreenOn(now: start + 320))
        XCTAssertFalse(f.keepsScreenOn(isSaving: true, now: start + 320), "they wait")
        XCTAssertFalse(f.keepsScreenOn(now: start + 400))
        XCTAssertTrue(f.keepsScreenOn(now: start + 760 - 170), "soon to get off")
        XCTAssertTrue(f.keepsScreenOn(isSaving: true, now: start + 760 - 170))
        XCTAssertTrue(f.keepsScreenOn(now: start + 800) && f.keepsScreenOn(isSaving: true, now: start + 800), "on foot")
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
        for k in 1...40 { m.fix(130 + Double(k), 60, start + 160 + 2 * Double(k)) }
        XCTAssertFalse(m.asked.isEmpty)
        XCTAssertEqual(Array(m.f.mapWays(planned: planned).keys), [0])
        XCTAssertEqual(m.f.mapFromTraveller, [0])
    }
}
