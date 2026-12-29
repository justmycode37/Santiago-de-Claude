import XCTest
@testable import Santiago

/// The coaches of a train at its platform (apps/web/src/train-formation.ts): the second service's answers, and what is said without them.
final class CoachOrderTests: XCTestCase {
    private func answer(_ json: String, status: Int = 200) -> CoachOrder.Found {
        CoachOrderModel.read(
            Data(json.utf8),
            status: status
        )
    }

    func testTheAnswersOfTheService() {
        XCTAssertEqual(answer("", status: 404).missing, CoachOrder.Missing.none)
        XCTAssertEqual(answer("", status: 500).missing, .failed)
        XCTAssertEqual(answer("{}").missing, .failed)
        XCTAssertNil(answer(#"{"status":"unknown"}"#).missing)
        let pending = answer(#"{"status":"pending","availableFrom":"2026-12-08T09:00:00Z"}"#)
        XCTAssertEqual(pending.missing, .pending)
        XCTAssertNotNil(pending.availableFrom)
    }

    func testCoachesAndWhichOfThemGoThere() throws {
        let found = answer(#"""
        {"status":"available","stops":[
          {"station":{"id":"8507000"},"coaches":[
            {"position":1,"sector":"A","number":"1","type":"coach","classes":[1]},
            {"position":2,"sector":"A,B","number":2,"type":"coach","classes":[2],"offers":["bicycle"]},
            {"position":3,"sector":"C","number":"3","type":"coach","classes":[2],"closed":true},
            {"position":4,"sector":"C","type":"locomotive"}]},
          {"station":{"id":8503000},"coaches":[{"number":"1"},{"number":"2"}]}]}
        """#)
        let coaches = try XCTUnwrap(TripFormation.coaches(try XCTUnwrap(found.trip), at: "8507000", toUic: "8503000"))
        XCTAssertEqual(coaches.map(\.pos), [1, 2, 3, 4])
        XCTAssertEqual(coaches.map(\.sectors), [["A"], ["A", "B"], ["C"], ["C"]])
        XCTAssertEqual(coaches.prefix(3).map(\.reaches), [true, true, false])
        XCTAssertTrue(coaches[1].bike)
        XCTAssertTrue(coaches[2].closed)
        XCTAssertNil(TripFormation.coaches(try XCTUnwrap(found.trip), at: "8500000", toUic: "8503000"))
    }

    func testWhatIsSaidWithoutCoaches() {
        let now = Date(timeIntervalSince1970: 1_796_727_600)
        var order = CoachOrder()
        order.missing = .failed
        XCTAssertTrue(order.retries(now: now))
        XCTAssertEqual(order.caption(now: now, retrying: true), "Loading coach order…")
        XCTAssertEqual(order.caption(now: now, retrying: false), "Coach order couldn’t be loaded")
        order.missing = .pending
        order.availableFrom = now.addingTimeInterval(3600)
        XCTAssertFalse(order.retries(now: now))
        XCTAssertTrue(order.caption(now: now, retrying: false).hasSuffix("(from 13:00)"))
        order.missing = CoachOrder.Missing.none
        XCTAssertTrue(order.isNothing(now: now))
    }

    func testWhyThereIsNone() {
        XCTAssertEqual(CoachOrderModel.merged(own: .failed, other: .pending), .pending)
        XCTAssertEqual(CoachOrderModel.merged(own: .failed, other: CoachOrder.Missing.none), CoachOrder.Missing.none)
        XCTAssertEqual(CoachOrderModel.merged(own: .failed, other: nil), .failed)
        XCTAssertEqual(CoachOrderModel.merged(own: .operatorUnknown, other: .failed), .operatorUnknown)
        XCTAssertEqual(CoachOrderModel.merged(own: .noKey, other: .operatorUnknown), .operatorUnknown)
    }

    func testAPublishingTimeADayLateIsReadEarlier() {
        let dep = Date(timeIntervalSince1970: 1_796_727_600)
        XCTAssertEqual(
            CoachOrder.published(dep.addingTimeInterval(-4 * 3600), departure: dep),
            dep.addingTimeInterval(-4 * 3600)
        )
        XCTAssertEqual(
            CoachOrder.published(dep.addingTimeInterval(2 * 3600), departure: dep),
            dep.addingTimeInterval(-4 * 3600)
        )
        XCTAssertNil(CoachOrder.published(dep.addingTimeInterval(9 * 3600), departure: dep))
    }
}
