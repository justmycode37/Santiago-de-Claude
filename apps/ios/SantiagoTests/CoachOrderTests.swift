// LOGIC_TEST
import XCTest
@testable import Santiago

final class CoachOrderTests: XCTestCase {
    private func query() throws -> CoachQuery {
        let t = JourneyTimeline(Journey(Fx.direct("ic", dep: 10)), destination: "Zürich HB")
        return try XCTUnwrap(CoachQuery(t, ride: 0))
    }

    func testOnlyTransientErrorsRetry() throws {
        let q = try query()
        let failed = CoachOrder(.init(missing: .failed), for: q)
        XCTAssertTrue(failed.retries)
        XCTAssertEqual(failed.caption(retrying: true), "Loading coach order…")
        XCTAssertEqual(failed.caption(retrying: false), "Coach order couldn’t be loaded")
        let absent = CoachOrder(.init(missing: .noFormation), for: q)
        XCTAssertFalse(absent.retries)
        XCTAssertTrue(absent.isNothing)
    }

    func testAnUnavailableFormationKeepsTheLocalForecast() throws {
        var q = try query()
        q.crowd = TrainCrowd(first: nil, second: 2)
        let order = CoachOrder(.init(missing: .nokey), for: q)
        XCTAssertFalse(order.retries)
        XCTAssertFalse(order.isNothing)
        XCTAssertEqual(order.crowd, q.crowd)
    }
}
