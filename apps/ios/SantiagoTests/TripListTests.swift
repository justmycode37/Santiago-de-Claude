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
        #expect(
            Ask(height: .low, focus: 5, current: 3, isPinned: false).place == .top,
            "at the lowest height there is nothing else"
        )
        #expect(Ask(height: .low, focus: 5, current: 3).place == .step(5))
        #expect(TripList.pins(head: 120, sheet: 440))
        #expect(!TripList.pins(head: 230, sheet: 440))
        #expect(TripList.pins(head: 230, sheet: 440, was: true), "a line more does not unpin it while they read")
        #expect(!TripList.pins(head: 300, sheet: 440, was: true), "but it does where no list would be left")
        #expect(!TripList.pins(head: 120, sheet: 440, was: false))
        #expect(TripList.fits(head: 110, hint: 110, lowest: 260))
        #expect(
            !TripList.fits(head: 110, hint: 150, lowest: 260),
            "nothing scrolls there: what does not fit comes after the journey"
        )
    }

    /// Going to its step it would come to rest in the middle of the heading.
    @Test func staysAtTheTopWhereNearlyAllIsSeen() {
        #expect(TripList.isWhole(over: 14, heading: 58))
        #expect(TripList.isWhole(over: -120, heading: 58), "all of it")
        #expect(!TripList.isWhole(over: 58, heading: 58), "the heading is gone, whole")
        #expect(!TripList.isWhole(over: .infinity, heading: 58), "not known yet")
    }

    @Test func unfoldsWhatIsBehindThemForAStepOfIt() {
        #expect(Ask(height: .half, current: 3).folds(true))
        #expect(Ask(height: .half, focus: 4, current: 3).folds(true))
        #expect(!Ask(height: .half, focus: 1, current: 3).folds(true), "the one that was tapped is behind them")
        #expect(!Ask(height: .whole, current: 3).folds(true))
        #expect(!Ask(height: .half, current: 3).folds(false))
    }

    /// The smallest half height there is over the lowest: 44 points less the 18 that a sheet is taller than asked.
    @Test func comesUpWithTheSheet() {
        #expect(TripList.share(above: 0) == 0)
        #expect(TripList.share(above: 26) > 0.7)
        #expect(TripList.share(above: 36) == 1)
    }

    /// Opened and swiped up at once: the list was where it belongs from the first, and who takes it then has it.
    @Test func isTheirsRightAfterItWasOpened() {
        let list = TripListKeeper { 0 }
        var ask = Ask(height: .low, current: 2)
        list.went(to: ask)
        ask.height = .half
        list.isHeld = true
        #expect(list.wait(for: ask) == nil)
        list.isHeld = false
        #expect(list.wait(for: ask) == nil)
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

    /// Pulled up or down, the sheet has the list where they were reading, however long ago they scrolled there.
    @Test(arguments: [2.0, 40, 4000]) func keepsWhatTheyReadWhenTheSheetChangesItsHeight(after seconds: Double) {
        var now = 0.0
        let list = TripListKeeper { now }
        var ask = Ask(height: .half, current: 2)
        list.went(to: ask)
        ask.height = .whole
        #expect(list.wait(for: ask) == 0, "nobody has moved it")
        list.went(to: ask)

        list.isHeld = true
        list.isHeld = false
        now += seconds
        ask.height = .half
        #expect(list.wait(for: ask) == nil)
        list.stays(at: ask)
        now += 100
        ask.height = .whole
        #expect(list.wait(for: ask) == nil, "and not the next time either")
        list.stays(at: ask)
        ask.current = 3
        #expect(list.wait(for: ask) == 0, "the trip has gone on, and nobody has touched it for long")
        list.went(to: ask)
        ask.height = .half
        #expect(list.wait(for: ask) == 0, "it is where it went by itself")
        list.went(to: ask)

        // (at the lowest height the list is not seen: from there it opens where they are)
        list.isHeld = true
        list.isHeld = false
        ask.height = .low
        #expect(list.wait(for: ask) == 0)
        list.went(to: ask)
        ask.height = .half
        #expect(list.wait(for: ask) == 0)
    }

    /// Where what to do now is not pinned the list has another place at each height: that is no reason to go there either.
    @Test func keepsWhatTheyReadWhereNothingIsPinned() {
        var now = 0.0
        let list = TripListKeeper { now }
        var ask = Ask(height: .half, current: 2, isPinned: false)
        list.went(to: ask)
        list.isHeld = true
        list.isHeld = false
        now = 5
        ask.height = .whole
        #expect(list.wait(for: ask) == nil)
        list.stays(at: ask)
        now = 60
        ask.isPinned = true
        #expect(list.wait(for: ask) == nil)
    }

    @Test func leavesRoomForTheFadeOverItsStep() {
        #expect(abs(TripList.top(seen: 200) * 200 - TripList.room) < 0.001)
        #expect(TripList.top(seen: 0) == 0 && TripList.top(seen: 4) == 0, "nothing of the list is seen")
    }

    @Test func staysAtItsStepWhileNobodyHasTouchedIt() {
        var now = 0.0
        let list = TripListKeeper { now }
        var ask = Ask(height: .half, current: 2)
        #expect(!list.stands(at: ask), "it has not gone there yet")
        list.went(to: ask)
        #expect(list.stands(at: ask))
        ask.height = .whole
        #expect(!list.stands(at: ask), "it has still to go")
        list.went(to: ask)
        list.isHeld = true
        #expect(!list.stands(at: ask), "a finger is on it")
        list.isHeld = false
        now = 100
        #expect(!list.stands(at: ask), "they have moved it")
        ask.recenters = 1
        list.went(to: ask)
        #expect(list.stands(at: ask))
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
