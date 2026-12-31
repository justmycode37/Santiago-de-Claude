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
        t.calls = [
            Fx.call(1, "A", dep: Fx.at(10)),
            Fx.call(2, "B", id: "st:b", arr: Fx.at(12), dep: Fx.at(12)),
            Fx.call(3, "C", id: "st:c", arr: Fx.at(15))
        ]
        return t
    }

    func testATripIsHandedOverWhole() throws {
        var t = trip(cancelled: true)
        t.calls[1].skipped = true
        t.calls[1].quay.clearPos()
        t.path = "abc"
        t.pathAt = [0, 1, 2]
        let c = OnboardModel.candidate(t), whole = try XCTUnwrap(c.trip)
        XCTAssertEqual(c.key, "t1|2026-12-08")
        XCTAssertFalse(c.live)
        XCTAssertEqual(whole.line, RideOfferText.key(t.line))
        XCTAssertTrue(whole.cancelled)
        XCTAssertEqual(whole.path, "abc")
        XCTAssertEqual(whole.pathAt, [0, 1, 2])
        XCTAssertEqual(whole.calls.map(\.seq), [1, 2, 3])
        XCTAssertEqual(whole.calls.map(\.skipped), [false, true, false])
        XCTAssertEqual(whole.calls.map { $0.ll != nil }, [true, false, true])
        XCTAssertEqual(whole.calls.map(\.arr), [nil, Fx.at(12), Fx.at(15)])
        XCTAssertEqual(whole.calls[1].station, "st:b")
    }

    func testATripNobodyCanBePlacedOnIsFoundOnNoList() throws {
        try RulesDoor.open()
        let now = Double(Fx.at(11)) * 1000, p = trip().calls[0].quay.pos.coordinate
        let fix = LiveFix(coordinate: p, accuracy: 8, time: now)
        XCTAssertNotNil(RideDetect.nearby([fix], OnboardModel.candidate(trip()), now: now, dest: nil))
        XCTAssertNil(RideDetect.nearby([fix], OnboardModel.candidate(trip(cancelled: true)), now: now, dest: nil))
    }

    func testTheNextStopIsNamedAsItsDisplayDoes() {
        let m = RideMatch(key: "t1|2026-12-08", score: 0, boardSeq: 1, lastSeq: 1, nextSeq: 2, km: 0.1)
        XCTAssertEqual(OnboardModel.nextStop(trip(), m), "B")
        XCTAssertNil(OnboardModel.nextStop(
            trip(),
            RideMatch(key: "", score: 0, boardSeq: 1, lastSeq: 3, nextSeq: nil, km: 1)
        ))
    }

    func ranked(track: Bool, distM: Double?) -> RideRanked {
        RideRanked(
            index: 0,
            match: RideMatch(key: "k", score: 0, boardSeq: 1, lastSeq: 1, nextSeq: 2, km: 0),
            score: 0,
            track: track,
            distM: distM,
            turn: nil,
            toward: nil
        )
    }

    func testImWalkingHeadsTheListWhenYouWalkOrStandWhereNothingIsNear() {
        XCTAssertFalse(
            OnboardModel.walkFirst(pace: .walk, ranked: [ranked(track: true, distM: 5)]),
            "one moves with you"
        )
        XCTAssertTrue(OnboardModel.walkFirst(pace: .walk, ranked: [ranked(track: false, distM: 5)]))
        XCTAssertTrue(OnboardModel.walkFirst(pace: .still, ranked: [ranked(track: false, distM: 400)]))
        XCTAssertFalse(
            OnboardModel.walkFirst(pace: .still, ranked: [ranked(track: false, distM: 100)]),
            "standing at a stop with a vehicle there"
        )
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
}
