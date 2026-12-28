// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyFitTests: XCTestCase {
    private func ride(_ id: String, dep: Int, late: Int = 0, trip: String? = nil) -> Journey {
        var api = Fx.direct(id, dep: dep, late: late)
        if let trip { api.legs[1].ride.tripID = trip }
        return Journey(api)
    }

    func testARefreshOfTheTimesDoesNotFitTheMapAgain() {
        let first = JourneyFit.key(trip: 1, journey: ride("a", dep: 10, trip: "t"))
        let refreshed = JourneyFit.key(trip: 1, journey: ride("b", dep: 10, late: 2, trip: "t")) // new id, same rides
        XCTAssertTrue(JourneyFit.shouldFit(last: nil, key: first, focused: false))
        XCTAssertFalse(JourneyFit.shouldFit(last: first, key: refreshed, focused: false))
    }

    func testANewTripAndAnotherJourneyFitTheMap() {
        let a = JourneyFit.key(trip: 1, journey: ride("a", dep: 10))
        XCTAssertTrue(JourneyFit.shouldFit(
            last: a,
            key: JourneyFit.key(trip: 2, journey: ride("a", dep: 10)),
            focused: false
        ))
        XCTAssertTrue(JourneyFit.shouldFit(
            last: a,
            key: JourneyFit.key(trip: 1, journey: ride("c", dep: 40)),
            focused: false
        ))
    }

    func testAfterTheTripsEndsTheMapMovesOnlyWhereItMust() {
        XCTAssertTrue(JourneyFit.moves(aimed: nil, now: 4, isSeen: true), "it did not go to the ends")
        XCTAssertTrue(JourneyFit.moves(aimed: 4, now: 4, isSeen: false), "the way goes out of sight")
        XCTAssertFalse(JourneyFit.moves(aimed: 4, now: 4, isSeen: true))
        XCTAssertFalse(JourneyFit.moves(aimed: 4, now: 5, isSeen: false), "the traveller has moved it")
    }

    func testAFocusedStepKeepsTheCameraAndNothingChosenFitsNothing() {
        let a = JourneyFit.key(trip: 1, journey: ride("a", dep: 10))
        XCTAssertFalse(JourneyFit.shouldFit(last: nil, key: a, focused: true))
        XCTAssertFalse(JourneyFit.shouldFit(last: nil, key: JourneyFit.key(trip: 1, journey: nil), focused: false))
    }
}
