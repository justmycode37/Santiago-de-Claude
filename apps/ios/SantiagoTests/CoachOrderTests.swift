import XCTest
@testable import Santiago

final class CoachOrderTests: XCTestCase {
    private func query() throws -> CoachQuery {
        let t = JourneyTimeline(Journey(Fx.direct("ic", dep: 10)), destination: "Zürich HB")
        return try XCTUnwrap(CoachQuery(t, ride: 0))
    }

    func testBothViewsTakeFormationPermissionFromThisTimeline() throws {
        var j = Journey(Fx.direct("ic", dep: 10))
        j.fromPublicPlan = true
        var t = JourneyTimeline(j, destination: "Zürich HB")
        XCTAssertFalse(try XCTUnwrap(CoachQuery(t, ride: 0)).fromPublicPlan)
        XCTAssertFalse(try XCTUnwrap(JourneyStations(t).ride(0, .board)).fromPublicPlan)
        XCTAssertTrue(try XCTUnwrap(CoachQuery(t, ride: 0, allowsFormation: true)).fromPublicPlan)
        XCTAssertTrue(try XCTUnwrap(JourneyStations(t, allowsFormation: true).ride(0, .board)).fromPublicPlan)
        t.keepPrivate()
        XCTAssertFalse(try XCTUnwrap(CoachQuery(t, ride: 0, allowsFormation: true)).fromPublicPlan)
        XCTAssertFalse(try XCTUnwrap(JourneyStations(t, allowsFormation: true).ride(0, .alight)).fromPublicPlan)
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
