// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// "Already on board?": the trips around you as candidates, and what the list says.
final class LiveOnboardModelTests: XCTestCase {
    func trip(cancelled: Bool = false, withPath: Bool = true) -> Kante_V1_Trip {
        var t = Kante_V1_Trip()
        t.tripID = "t1"
        t.serviceDate = "2026-12-08"
        t.line = Fx.tram9
        t.headsign = "Wabern"
        t.cancelled = cancelled
        t.calls = [Fx.call(1, "A", dep: Fx.at(10)), Fx.call(2, "B", id: "st:b", arr: Fx.at(12), dep: Fx.at(12)), Fx.call(3, "C", id: "st:c", arr: Fx.at(15))]
        return t
    }

    func testATripBecomesACandidateWithItsStopsAlongTheStraightLineWhenItHasNoWay() throws {
        let c = try XCTUnwrap(OnboardModel.candidate(trip()))
        XCTAssertEqual(c.key, "t1|2026-12-08")
        XCTAssertEqual(c.stops.map(\.seq), [1, 2, 3])
        XCTAssertEqual(c.stops[0].km, 0, accuracy: 1e-9)
        XCTAssertEqual(c.stops[2].km, c.path.lengthKm, accuracy: 1e-6)
        XCTAssertEqual(c.stops[1].dep, Double(Fx.at(12)))
        XCTAssertFalse(c.live)
    }

    func testASkippedStopIsLeftOutAndACancelledTripIsNoCandidate() throws {
        var t = trip()
        t.calls[1].skipped = true
        XCTAssertEqual(try XCTUnwrap(OnboardModel.candidate(t)).stops.map(\.seq), [1, 3])
        XCTAssertNil(OnboardModel.candidate(trip(cancelled: true)))
        var short = trip()
        short.calls = [short.calls[0]]
        XCTAssertNil(OnboardModel.candidate(short))
    }

    func testTheNextStopIsNamedAsItsDisplayDoes() {
        let m = RideMatch(key: "t1|2026-12-08", score: 0, boardSeq: 1, lastSeq: 1, nextSeq: 2, km: 0.1)
        XCTAssertEqual(OnboardModel.nextStop(trip(), m), "B")
        XCTAssertNil(OnboardModel.nextStop(trip(), RideMatch(key: "", score: 0, boardSeq: 1, lastSeq: 3, nextSeq: nil, km: 1)))
    }

    func ranked(track: Bool, distM: Double?) -> RideRanked {
        let c = RideCandidate(key: "k", line: "9", path: LiveLine([]), stops: [])
        return RideRanked(cand: c, match: RideMatch(key: "k", score: 0, boardSeq: 1, lastSeq: 1, nextSeq: 2, km: 0), score: 0, track: track, distM: distM, turn: nil, toward: nil)
    }

    func testImWalkingHeadsTheListWhenYouWalkOrStandWhereNothingIsNear() {
        XCTAssertFalse(OnboardModel.walkFirst(pace: .walk, ranked: [ranked(track: true, distM: 5)]), "one moves with you")
        XCTAssertTrue(OnboardModel.walkFirst(pace: .walk, ranked: [ranked(track: false, distM: 5)]))
        XCTAssertTrue(OnboardModel.walkFirst(pace: .still, ranked: [ranked(track: false, distM: 400)]))
        XCTAssertFalse(OnboardModel.walkFirst(pace: .still, ranked: [ranked(track: false, distM: 100)]), "standing at a stop with a vehicle there")
        XCTAssertFalse(OnboardModel.walkFirst(pace: .vehicle, ranked: []))
    }

    func testTheBoxGrowsWithSpeedBetweenOneAndAHalfAndFourKilometres() {
        XCTAssertEqual(OnboardModel.halfBox(speed: 0), 1500)
        XCTAssertEqual(OnboardModel.halfBox(speed: 10), 1800)
        XCTAssertEqual(OnboardModel.halfBox(speed: 60), 4000)
        let b = OnboardModel.box(around: .init(latitude: 46.95, longitude: 7.44), half: 1500)
        XCTAssertEqual((b.north - b.south) * 111.32, 3, accuracy: 0.01)
        XCTAssertTrue(b.isAskable)
    }

    func testTheWayOnIsSoundWhenItsFirstRideIsThisTripAndGetsOffAheadOfYou() {
        let a = Fx.call(2, "B", id: "st:b", dep: Fx.at(12))
        let b = Fx.call(3, "C", id: "st:c", arr: Fx.at(15))
        let j = Journey(Fx.journey("j", [Fx.ride("t1", line: Fx.tram9, headsign: "Wabern", from: a, to: b)]))
        XCTAssertTrue(OnboardModel.isSound(j, trip: "t1", date: "2026-12-08", fromSeq: 1))
        XCTAssertFalse(OnboardModel.isSound(j, trip: "t1", date: "2026-12-08", fromSeq: 3), "gets off where you have been")
        XCTAssertFalse(OnboardModel.isSound(j, trip: "other", date: "2026-12-08", fromSeq: 1))
        let cancelled = Journey(Fx.journey("c", [Fx.ride("t1", line: Fx.tram9, headsign: "Wabern", from: a, to: b, cancelled: true)]))
        XCTAssertFalse(OnboardModel.isSound(cancelled, trip: "t1", date: "2026-12-08", fromSeq: 1))
    }
}
