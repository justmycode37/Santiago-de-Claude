// LOGIC_TEST
import XCTest
@testable import Santiago

final class ChainFitTests: XCTestCase {
    /// "walk 10 › S42 › walk 4 › 3 › walk 6"
    private let widths = [33.33, 52.67, 40.33, 34.0, 40.33]

    func testLegsStayOnTheLineTheyWereMeasuredFor() {
        let needed = widths.reduce(0, +) + 4 * 4
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: needed), [0 ..< 5])
        // the width that comes back from a place on the screen, and one rounded down to whole pixels
        for x in [18.666666666666668, 20, 23.7, 1000.1] { XCTAssertEqual(
            LineBreaks.lines(widths, spacing: 4, in: (x + needed) - x),
            [0 ..< 5]
        ) }
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: (needed * 3).rounded(.down) / 3), [0 ..< 5])
    }

    /// Legs of whole pixels, as text has them at some sizes: the way there and the way back add them up differently in the last digit.
    func testSumsThatDifferInTheirLastDigit() {
        let third = 1.0 / 3
        for a in 0 ..< 24 { for b in 0 ..< 12 { for c in 0 ..< 9 {
            let gap = 4 + Double(c) * third + 4, walk = 11 + Double(b) * third + 1 + 7 + Double(a % 12) * third
            let legs = [
                walk + 8 + third,
                gap + 38 + Double(a) * third,
                gap + walk,
                gap + 24 + Double(b % 5) * third,
                gap + walk
            ]
            var needed = legs[0]
            for w in legs.dropFirst() { needed += 4 + w }
            XCTAssertEqual(LineBreaks.lines(legs, spacing: 4, in: needed), [0 ..< 5])
            XCTAssertEqual(LineBreaks.lines(legs, spacing: 4, in: legs.reduce(16, +)), [0 ..< 5])
        } } }
    }

    func testWhatHasNoRoomGoesOnInTheNextLine() {
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: 180), [0 ..< 4, 4 ..< 5])
        // measured again in the width of its widest line, it breaks at the same places
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: widths[0 ..< 4].reduce(0, +) + 12), [0 ..< 4, 4 ..< 5])
        XCTAssertEqual(LineBreaks.lines(widths, spacing: 4, in: 0), [0 ..< 1, 1 ..< 2, 2 ..< 3, 3 ..< 4, 4 ..< 5])
        XCTAssertEqual(LineBreaks.lines([], spacing: 4, in: 100), [])
    }

    func testTheShortestWalksLoseTheirMinutesFirst() {
        let chain = JourneyChain(items: [
            .walk(minutes: 10, over: false),
            .via("Bern", seated: true),
            .walk(minutes: 4, over: false),
            .walk(minutes: 25, over: true),
            .walk(minutes: 4, over: false)
        ])
        XCTAssertEqual(chain.quietWalks(0), [])
        XCTAssertEqual(chain.quietWalks(1), [4])
        XCTAssertEqual(chain.quietWalks(2), [2, 4])
        XCTAssertEqual(chain.quietWalks(9), [0, 2, 4]) // (a walk that is too long keeps its)
    }
}
