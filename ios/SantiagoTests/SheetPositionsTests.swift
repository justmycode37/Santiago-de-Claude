// LOGIC_TEST
import CoreGraphics
import Testing
@testable import Santiago

/// The heights and the pull of the sheets, with the numbers the web app gives on the same screen (src/app/home.ts, sheet.ts, place-sheet.ts).
struct SheetPositionsTests {
    /// An iPhone 17 Pro.
    private let space = SheetSpace(screen: CGSize(width: 402, height: 874), safeTop: 62, safeBottom: 34)

    @Test func theHomeSheet() {
        let p = SheetPositions(.home, in: space)
        #expect(p.full == 126)
        #expect(abs(p.mid - (874 - 874 * 0.56)) < 0.01)
        #expect(p.low == 742, "874 less the grip, 68 points and the home indicator")
        // in a low window what is there is shared out
        let low = SheetPositions(.home, in: SheetSpace(screen: CGSize(width: 800, height: 300), safeTop: 0))
        #expect(low.full <= low.mid && low.mid <= low.low)
    }

    @Test func theJourneys() {
        var s = space
        (s.topBar, s.topBarStart, s.menu, s.head) = (220, 70, 118, 48)
        let list = SheetPositions(.journey(isOne: false), in: s), one = SheetPositions(.journey(isOne: true), in: s)
        #expect([list.full, list.mid, list.low] == [228, 393, 800])
        #expect(one.full == 70, "over the trip's card")
        #expect(list.hides == 276)
        // hardly any way between the middle and the lowest: there are two heights
        s.foot = 380
        let two = SheetPositions(.journey(isOne: false), in: s)
        #expect(two.mid == two.low)
        #expect(two.there(.mid) == .low)
        // under way with the bottom bar there is nothing at the top: it stays under the clock
        #expect(SheetPositions(.journey(isOne: false), in: space).full == 70)
    }

    @Test func aPlace() {
        let p = SheetPositions(.place, in: space)
        #expect([p.full, p.mid, p.low] == [10, 472, 706])
        #expect(p.hides == 176)
    }

    @Test func theHikes() {
        var s = space
        s.head = 48
        #expect(SheetPositions(.hikes, in: s).mid == 874 - 874 * 0.6, "until it is known how much there is")
        s.content = 240
        let p = SheetPositions(.hikes, in: s)
        #expect([p.full, p.mid, p.low] == [10, 874 - 348, 706], "as high as what it shows")
        #expect(SheetDetent.allCases.map { p.tapped(.hikes, at: $0) } == [.full, .full, .mid])
        s.content = 60
        #expect(SheetPositions(.hikes, in: s).low == 706, "and no lower than that")
    }

    @Test func aTapOnTheGrip() {
        let p = SheetPositions(full: 100, mid: 400, low: 700, hides: 150), two = SheetPositions(full: 100, mid: 700, low: 700, hides: 150)
        #expect(SheetDetent.allCases.map { p.tapped(.home, at: $0) } == [.mid, .full, .low])
        #expect(two.tapped(.journey(isOne: false), at: .low) == .full)
    }

    @Test func beyondItsEndsItGivesWayALittle() {
        let p = SheetPositions(full: 100, mid: 400, low: 700, hides: 150)
        #expect(p.held(300) == 300)
        #expect(p.held(91) == 97)
        #expect(p.held(-900) == 84)
        #expect(p.held(740) == 710)
        #expect(p.held(1000) == 732)
    }

    @Test func whereItGoesWhenTheFingerLetsGo() {
        let p = SheetPositions(full: 100, mid: 400, low: 700, hides: 150)
        #expect(p.rest(at: 240, speed: 0, from: .mid) == .full, "the nearest")
        #expect(p.rest(at: 390, speed: -0.6, from: .mid) == .full, "a flick goes one on")
        #expect(p.rest(at: 390, speed: -0.5, from: .mid) == .mid, "but only a quick one")
        #expect(p.rest(at: 410, speed: 0.6, from: .mid) == .low)
        #expect(p.rest(at: 240, speed: 2, from: .mid) == .full, "it is another one's by now")
        #expect(p.rest(at: 110, speed: -2, from: .full) == .full, "there is none beyond")
        let two = SheetPositions(full: 100, mid: 700, low: 700, hides: 150)
        #expect(two.rest(at: 120, speed: 1, from: .full) == .low)
    }

    @Test func whoseTheFingerIs() {
        func turn(_ dx: CGFloat, _ dy: CGFloat, _ d: SheetDetent = .full, inList: Bool = true, scrolled: CGFloat = 0) -> SheetDrag.Turn {
            SheetDrag.turn(dx: dx, dy: dy, at: d, inList: inList, scrolled: scrolled)
        }
        #expect(turn(3, 7) == .wait)
        #expect(turn(12, 9, .mid) == .notMine, "sideways")
        #expect(turn(0, 12) == .mine, "the list is at its top, and is pulled down")
        #expect(turn(0, 12, scrolled: 40) == .notMine)
        #expect(turn(0, -12) == .notMine, "the list scrolls")
        #expect(turn(0, -12, inList: false) == .mine)
        #expect(turn(0, -12, .mid, scrolled: 40) == .mine, "below its full height the sheet comes first")
    }

    @Test func howFastTheFingerWas() {
        var d = SheetDrag(time: 0, y: 500)
        #expect(d.speed(at: 0.01) == 0)
        for i in 1...10 { d.moved(time: Double(i) * 0.02, y: 500 - CGFloat(i) * 20) }
        #expect(abs(d.speed(at: 0.21) + 1) < 0.001, "of the last 110 ms")
        #expect(d.speed(at: 0.31) == 0, "it rested before it was lifted")
    }
}
