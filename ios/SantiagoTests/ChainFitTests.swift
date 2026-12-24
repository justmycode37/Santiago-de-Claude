// LOGIC_TEST
import XCTest
@testable import Santiago

final class ChainFitTests: XCTestCase {
    /// "walk 10 › S42 › walk 4 › 3 › walk 6"
    private let widths = [33.33, 52.67, 40.33, 34.0, 40.33]

    func testLegsStayOnTheLineTheyWereMeasuredFor() {
        let needed = widths.reduce(0, +) + 4 * 4
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: needed), [0..<5])
        // the width that comes back from a place on the screen, and one rounded down to whole pixels
        for x in [18.666666666666668, 20, 23.7, 1000.1] { XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: (x + needed) - x), [0..<5]) }
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: (needed * 3).rounded(.down) / 3), [0..<5])
    }

    func testWhatHasNoRoomGoesOnInTheNextLine() {
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: 180), [0..<4, 4..<5])
        // measured again in the width of its widest line, it breaks at the same places
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: widths[0..<4].reduce(0, +) + 12), [0..<4, 4..<5])
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: 0), [0..<1, 1..<2, 2..<3, 3..<4, 4..<5])
        XCTAssertEqual(LineBreaks.lines([], spacing: 4, in: 100), [])
    }

    func testTheShortestWalksLoseTheirMinutesFirst() {
        let chain = JourneyChain(items: [.walk(minutes: 10, over: false), .via("Bern", seated: true), .walk(minutes: 4, over: false), .walk(minutes: 25, over: true),
                                         .walk(minutes: 4, over: false)])
        XCTAssertEqual(chain.quietWalks(0), [])
        XCTAssertEqual(chain.quietWalks(1), [4])
        XCTAssertEqual(chain.quietWalks(2), [2, 4])
        XCTAssertEqual(chain.quietWalks(9), [0, 2, 4]) // (a walk that is too long keeps its)
    }
}
