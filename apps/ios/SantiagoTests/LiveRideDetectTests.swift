// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class LiveRideDetectTests: XCTestCase {
    func testSwappedCoordinatesOrSecondsLostTheRideAtItsOriginalIndex() throws {
        try RulesDoor.open()
        let start = Town.noon, now = (start + 60) * 1000
        let fixes = (0 ... 6).map { i in
            LiveFix(coordinate: Town.at(0, Double(i) * 100), accuracy: 8, time: (start + Double(i) * 10) * 1000)
        }
        let dest = Town.at(0, 2000)
        let ride = RideCandidate(key: "bus|2026-12-08", line: "12", live: true, path: LiveLine([Town.origin, dest]),
                                 stops: [.init(seq: 3, km: 0, dep: start), .init(seq: 7, km: 2, arr: start + 200)])
        var other = ride
        other.key = "other|2026-12-08"
        other.planned = true
        other.path = LiveLine([Town.at(3000, 0), Town.at(3000, 2000)])
        let seen = RideDetect.Seen(key: ride.key, at: now - 20_000, n: 1)
        let answer = try XCTUnwrap(RideDetect.detect(fixes, [other, ride], now: now, seen: seen))
        XCTAssertEqual(try XCTUnwrap(answer.heading), 0, accuracy: 1)
        XCTAssertEqual(answer.decision.index, 1)
        XCTAssertEqual(answer.decision.match?.nextSeq, 7)
        XCTAssertEqual(answer.seen?.key, ride.key)
        XCTAssertTrue(answer.sure)
        let ranking = try XCTUnwrap(RideDetect.rank(fixes, [other, ride], now: now, dest: dest))
        XCTAssertEqual(ranking.ranked.first?.index, 1)
        XCTAssertEqual(RideDetect.snapshot(fixes, ride, now: now)?.match.key, ride.key)
        XCTAssertEqual(RideDetect.nearby(fixes, ride, now: now, dest: dest)?.match.nextSeq, 7)
    }
}
