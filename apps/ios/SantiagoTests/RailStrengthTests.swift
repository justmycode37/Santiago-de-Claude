// LOGIC_TEST
import XCTest
@testable import Santiago

/// The strip beside the steps of a journey (Journey/Model/RailFade.swift): how strong it is where. As it is drawn: RailFadeTests.
final class RailStrengthTests: XCTestCase {
    private let aside = RailFade.aside

    func testTheTwoSidesOfAnEdgeAreOfOneStrength() {
        for own in [1, aside, 0.8] {
            for next in [1, aside, 0.6] { // (also on the way from one to the other)
                let over = RailStrength(RailFade(own: own, above: aside, below: next), isFirst: false, isLast: true)
                let under = RailStrength(RailFade(own: next, above: own, below: aside), isFirst: true, isLast: false)
                XCTAssertEqual(
                    over.at(60, height: 60, over: 60, under: 60),
                    under.at(0, height: 80, over: 80, under: 80),
                    accuracy: 1e-9
                )
            }
        }
    }

    func testItFadesWithinTheStepAsideOnly() {
        let looked = RailStrength(RailFade(own: 1, above: aside, below: aside), isFirst: true, isLast: true)
        XCTAssertTrue(looked.isFull)
        XCTAssertEqual(looked.at(0, height: 60, over: 60, under: 60), 1)
        let a = RailStrength(RailFade(own: aside, above: 1, below: aside), isFirst: true, isLast: true)
        let down = stride(from: 0.0, through: 100, by: 1).map { a.at($0, height: 100, over: 100, under: 100) }
        XCTAssertEqual(down.first!, 1)
        XCTAssertEqual(down[Int(RailFade.length)], aside, accuracy: 1e-9)
        XCTAssertEqual(down.last!, aside)
        XCTAssertTrue(zip(down, down.dropFirst()).allSatisfy { $0 >= $1 && $0 - $1 < 0.03 }, "softly")
        // the rows between, and one that is all there is of a step between two looked at
        XCTAssertEqual(
            RailStrength(RailFade(own: aside, above: 1, below: 1), isFirst: false, isLast: false),
            RailStrength(own: aside, top: aside, bottom: aside)
        )
        let short = RailStrength(own: aside, top: 1, bottom: 1)
        XCTAssertTrue(stride(from: 0.0, through: 20, by: 1).allSatisfy { (aside ... 1).contains(short.at(
            $0,
            height: 20,
            over: 20,
            under: 20
        )) })
    }

    func testARingIsOfOneStrength() {
        let s = RailStrength(own: aside, top: 1, bottom: aside)
        XCTAssertEqual(s.at(12, height: 60, over: 12, under: 20), aside, accuracy: 1e-9)
        let stops = s.stops(height: 60, over: 12, under: 20)
        XCTAssertEqual([stops.first?.y, stops.last?.y], [0, 60])
        XCTAssertTrue(zip(stops, stops.dropFirst()).allSatisfy { $0.y <= $1.y })
    }

    /// A step that is folded away, or an add-on that is not there, is nothing to fade from.
    func testItFadesOnlyFromWhatIsShown() {
        let all = [1, aside, aside, 1]
        XCTAssertEqual(
            RailFade(1, of: all, from: 1, before: nil, after: nil),
            RailFade(own: aside, above: aside, below: aside)
        )
        XCTAssertEqual(
            RailFade(1, of: all, from: 0, before: nil, after: nil),
            RailFade(own: aside, above: 1, below: aside)
        )
        XCTAssertEqual(
            RailFade(2, of: all, from: 1, before: nil, after: nil),
            RailFade(own: aside, above: aside, below: 1)
        )
        XCTAssertEqual(
            RailFade(1, of: all, from: 1, before: 1, after: nil),
            RailFade(own: aside, above: aside, below: aside),
            "the add-on's part is folded away too"
        )
        // the add-ons' parts, and what lies beside them
        XCTAssertEqual(
            RailFade(-1, of: all, from: 0, before: aside, after: nil),
            RailFade(own: aside, above: aside, below: 1)
        )
        XCTAssertEqual(
            RailFade(4, of: all, from: 0, before: nil, after: aside),
            RailFade(own: aside, above: 1, below: aside)
        )
        XCTAssertEqual(RailFade(0, of: [aside, 1], from: 0, before: 1, after: nil).above, 1)
        XCTAssertEqual(RailFade(0, of: [aside, 1], from: 0, before: nil, after: nil).above, aside)
        XCTAssertEqual(RailFade(1, of: [1, aside], from: 0, before: nil, after: 1).below, 1)
        XCTAssertEqual(RailFade(1, of: [1, aside], from: 0, before: nil, after: nil).below, aside)
    }
}
