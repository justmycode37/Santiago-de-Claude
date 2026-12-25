// LOGIC_TEST
import Testing
@testable import Santiago

/// Where the list of a followed journey is, and when it goes there by itself.
struct TripListTests {
    private typealias Ask = TripList.Ask

    @Test func opensAtTheStepUnderWay() {
        #expect(Ask(height: .half, current: 3).place == .step(3))
        #expect(Ask(height: .whole, current: 3).place == .step(3))
        #expect(Ask(height: .low, current: 3).place == .step(3), "pulled up it is there already")
        #expect(Ask(height: .half, focus: 5, current: 3).place == .step(5), "the one that was tapped")
        #expect(Ask(height: .half, focus: 0, current: 3).place == .step(0))
    }

    @Test func keepsItsHeadingAtBothEnds() {
        #expect(Ask(height: .half, current: nil).place == .top)
        #expect(Ask(height: .half, current: 0).place == .top)
        #expect(Ask(height: .half, current: 6, isArrived: true).place == .top)
    }

    /// Very large text: what to do now is at the top of the list, and is what one sees first; as far up as it goes it is not there.
    @Test func beginsWithWhatToDoNowWhereThatIsNotPinned() {
        #expect(Ask(height: .half, current: 3, isPinned: false).place == .top)
        #expect(Ask(height: .half, focus: 5, current: 3, isPinned: false).place == .step(5))
        #expect(Ask(height: .whole, current: 3, isPinned: false).place == .step(3))
        #expect(TripList.pins(head: 120, sheet: 440))
        #expect(!TripList.pins(head: 190, sheet: 440))
        #expect(TripList.fits(head: 110, hint: 110, lowest: 260))
        #expect(!TripList.fits(head: 110, hint: 150, lowest: 260), "nothing scrolls there: what does not fit comes after the journey")
    }

    @Test func followsTheTripButNotOutOfAHand() {
        var now = 0.0
        let list = TripListKeeper { now }
        var ask = Ask(height: .half, current: 1)
        #expect(list.wait(for: ask) == 0)
        list.went(to: ask)

        ask.current = 2
        #expect(list.wait(for: ask) == 0, "nobody has touched it")
        list.went(to: ask)

        list.isHeld = true
        ask.current = 3
        #expect(list.wait(for: ask) == TripListKeeper.pause, "a finger is on it")
        now = 100
        list.isHeld = false
        now = 110
        #expect(list.wait(for: ask) == TripListKeeper.pause - 10, "they may still read")
        now = 131
        #expect(list.wait(for: ask) == 0)
        list.went(to: ask)
    }

    /// Pulled up or down, the sheet has the list where they were reading.
    @Test func keepsWhatTheyReadWhenTheSheetChangesItsHeight() {
        var now = 0.0
        let list = TripListKeeper { now }
        var ask = Ask(height: .half, current: 2)
        list.went(to: ask)
        ask.height = .whole
        #expect(list.wait(for: ask) == 0, "nobody has moved it")
        list.went(to: ask)

        (list.isHeld, now) = (true, 1)
        (list.isHeld, now) = (false, 2)
        ask.height = .half
        #expect(list.wait(for: ask) == nil)
        ask.current = 3
        #expect(list.wait(for: ask).map { $0 > 0 } == true, "the trip has gone on meanwhile")

        // (at the lowest height the list is not seen: from there it opens where they are)
        ask.height = .low
        #expect(list.wait(for: ask) == 0)
        list.went(to: ask)
        ask.height = .half
        #expect(list.wait(for: ask) == 0)
    }

    @Test func goesAtOnceWhereItIsCalled() {
        var now = 0.0
        let list = TripListKeeper { now }
        var ask = Ask(height: .half, current: 2)
        list.went(to: ask)
        list.isHeld = true
        ask.focus = 4
        #expect(list.wait(for: ask).map { $0 > 0 && $0 < 1 } == true, "as soon as the finger is off it")
        list.isHeld = false
        #expect(list.wait(for: ask) == 0, "a step was tapped")
        list.went(to: ask)

        now = 5
        (list.isHeld, list.isHeld) = (true, false)
        (ask.focus, ask.recenters) = (nil, 1)
        #expect(list.wait(for: ask) == 0, "Recenter")
        list.went(to: ask)
        #expect(list.wait(for: ask) == 0)
    }
}
