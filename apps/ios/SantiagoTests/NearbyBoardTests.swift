// LOGIC_TEST
import XCTest
@testable import Santiago

/// What the page shows of a stop's board as time goes by: nothing that has left, and nothing old as if it were live.
final class NearbyBoardTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let read = Date(kante: Fx.noon)

    /// Without the timetable on this device no stop near you has departures: the page says so once, above, and no stop offers to try again.
    func testAStopOffersToTryAgainOnlyWhereThatCanHelp() {
        let without: [EngineStand] = [
            .offline, .heldBack, .noStorage, .closed, .leftAlone, .outdated, .nothingThere, .unfit
        ]
        for s in without {
            XCTAssertEqual(NearbyBoard.gap(s, isOnline: true), .saidAbove, "\(s)")
            let said = [s.text, s.lacks].compactMap(\.self).joined(separator: " ")
            XCTAssertTrue(said.localizedCaseInsensitiveContains("departures near you"), "\(s): \(said)")
        }
        for s in [EngineStand.opening, .loading(nil), .loading(0.4)] {
            XCTAssertEqual(NearbyBoard.gap(s, isOnline: true), .coming, "\(s)")
            XCTAssertNotNil(s.text)
        }
        XCTAssertEqual(NearbyBoard.gap(.ready, isOnline: true), .tryAgain, "this one alone had no answer")
        for s in without + [.ready, .loading(nil)] {
            XCTAssertEqual(NearbyBoard.gap(s, isOnline: false), .noConnection)
        }
    }

    private func board(_ minutes: Double...) -> NearbyBoard {
        var res = Kante_V1_DeparturesResponse()
        res.departures = minutes.enumerated().map { i, m in
            var d = Kante_V1_Departure()
            (d.tripID, d.serviceDate, d.headsign, d.live) = ("t\(i)", "20260101", "To \(i)", true)
            d.line = Fx.s3
            d.dep = UInt32(Double(Fx.noon) + m * 60)
            return d
        }
        return NearbyBoard(departures: DepartureBoard.board(res), at: read)
    }
    private func shown(_ b: NearbyBoard?, failed: Bool = false, after s: Double = 0) -> String {
        switch NearbyBoard.shown(b, failed: failed, now: read.addingTimeInterval(s)) {
        case .loading: "loading"
        case .unavailable: "unavailable"
        case .none: "none"
        case .departures(let d, let asOf): d.map(\.headsign)
            .joined(separator: ", ") + (asOf.map { $0 == read ? " as of then" : " as of ?" } ?? "")
        }
    }

    func testADepartureGoesHalfAMinuteAfterItHasLeft() {
        let b = board(0.5, 1, 2, 3, 4, 5)
        XCTAssertEqual(shown(b), "To 0, To 1, To 2, To 3")
        XCTAssertEqual(shown(b, after: 59), "To 0, To 1, To 2, To 3", "29 seconds ago")
        XCTAssertEqual(
            shown(b, after: 60.5),
            "To 1, To 2, To 3, To 4 as of then",
            "the next one moves up, without asking"
        )
    }

    func testAnOldBoardSaysSoUntilAFreshOneIsThere() {
        let b = board(10, 20)
        XCTAssertEqual(shown(b, after: 45), "To 0, To 1", "asked again, the answer is on its way")
        XCTAssertEqual(shown(b, after: 180), "To 0, To 1 as of then")
        XCTAssertEqual(shown(b, after: -180), "To 0, To 1 as of then", "the clock was set back")
        XCTAssertEqual(shown(b, failed: true, after: 5), "To 0, To 1 as of then", "no answer: at once")
    }

    func testInLowPowerModeABoardIsLiveForLonger() {
        func asOf(_ every: Double) -> Bool {
            guard case .departures(_, let asOf) = NearbyBoard.shown(
                board(10),
                failed: false,
                every: every,
                now: read.addingTimeInterval(75)
            ) else { return false }
            return asOf != nil
        }
        XCTAssertTrue(asOf(NearbyBoard.everyS))
        XCTAssertFalse(asOf(NearbyBoard.savingS), "it is asked for once a minute only")
    }

    func testWhatChangesAndWhen() {
        XCTAssertTrue(board(1, 2).looksLike(board(1, 2), now: read))
        XCTAssertFalse(board(1, 2).looksLike(board(1, 3), now: read))
        XCTAssertFalse(board(1, 2).looksLike(board(1), now: read))
        XCTAssertTrue(board(1, 2, 3, 4, 5).looksLike(board(1, 2, 3, 4, 9), now: read), "the fifth is not on the page")
        XCTAssertEqual(board(1, 2).goes(after: read.addingTimeInterval(95)).map { $0.timeIntervalSince(read) }, [150])
    }

    func testWithoutADepartureLeft() {
        XCTAssertEqual(shown(nil), "loading")
        XCTAssertEqual(shown(nil, failed: true), "unavailable")
        XCTAssertEqual(shown(board()), "none")
        XCTAssertEqual(
            shown(board(1), after: 600),
            "loading",
            "an old one that has run out does not say that nothing leaves"
        )
        XCTAssertEqual(shown(board(1), failed: true, after: 600), "unavailable")
    }
}
