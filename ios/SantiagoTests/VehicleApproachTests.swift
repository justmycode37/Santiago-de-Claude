// LOGIC_TEST
import Testing
@testable import Santiago

struct VehicleApproachTests {
    /// From a board in another city: the first move comes to its end, then it goes on evenly, and all the while the zoom that was wanted is.
    @Test func theFirstMoveMayFinish() {
        var a = VehicleApproach(zoom: 16, moves: 3)
        #expect(!a.isOnItsWay(at: 10) && a.next(at: 10) == .first)
        for t in [10.25, 10.5, 11, 11.19] { #expect(a.isOnItsWay(at: t) && a.next(at: t) == nil && a.zoom == 16) }
        #expect(!a.isOnItsWay(at: 11.25) && a.next(at: 11.25) == .even && a.next(at: 11.5) == .even)
        a.moved(3, at: 12)
        #expect(a.zoom == 16)
    }

    @Test func aFingerHasTheLastWordOnTheZoom() {
        var a = VehicleApproach(zoom: 16, moves: 3)
        _ = a.next(at: 0)
        a.moved(4, at: 2)
        #expect(a.zoom == nil)
        // the step of a tap comes to its end before it is taken on
        #expect(a.isOnItsWay(at: 2.25) && a.next(at: 2.25) == nil && a.next(at: 2.5) == .even)
        a.moved(4, at: 2.75)
        #expect(a.next(at: 2.75) == .even)
    }

    @Test func whatNobodySawIsThereAtOnce() {
        var a = VehicleApproach(zoom: 16)
        a.isUnseen = true
        #expect(a.next(at: 0) == .atOnce && a.next(at: 0.25) == .even)
        a.isUnseen = true
        #expect(a.next(at: 60) == .atOnce && a.next(at: 60.25) == .even)
    }

    /// Out of a long tunnel it is somewhere else: not at one pace across the country, but as from a board.
    @Test func foundAgainItIsComeToAsAtFirst() {
        var a = VehicleApproach(zoom: 16)
        _ = a.next(at: 0)
        #expect(a.next(at: 2) == .even)
        a.lose()
        #expect(a.next(at: 300) == .first && a.next(at: 300.25) == nil && a.next(at: 301.5) == .even && a.zoom == 16)
        a.lose()
        a.isUnseen = true
        #expect(a.next(at: 600) == .atOnce)
    }
}
