// LOGIC_TEST
import CoreGraphics
import Testing
@testable import Santiago

/// What stands over the map: the round buttons under the trip's card, and the small layout of the cards in the sheet.
struct MapOverlayTests {
    @Test func theButtonsThereIsRoomForStay() {
        func height(_ n: Int) -> CGFloat {
            CGFloat(n) * MapButtons.size + CGFloat(n - 1) * MapButtons.gap
        }
        #expect(MapButtons.shown(room: nil, isTurned: false) == [.locate, .layers])
        #expect(MapButtons.shown(room: nil, isTurned: true) == [.locate, .layers, .compass])
        #expect(MapButtons.shown(room: height(3), isTurned: true) == [.locate, .layers, .compass])
        #expect(MapButtons.shown(room: height(3) - 1, isTurned: true) == [
            .locate,
            .compass
        ]) // (the way back to north stays)
        #expect(MapButtons.shown(room: height(2), isTurned: false) == [.locate, .layers])
        #expect(MapButtons.shown(room: height(2) - 1, isTurned: false) == [.locate])
        #expect(MapButtons.shown(room: height(1), isTurned: true) == [.locate])
        #expect(MapButtons.shown(room: height(1) - 1, isTurned: true).isEmpty)
        // at a station with several levels theirs comes last, and goes only before the way to oneself
        #expect(MapButtons.shown(room: nil, isTurned: true, hasLevels: true) == [.locate, .layers, .compass, .levels])
        #expect(MapButtons.shown(room: height(3), isTurned: true, hasLevels: true) == [.locate, .compass, .levels])
        #expect(MapButtons.shown(room: height(2), isTurned: true, hasLevels: true) == [.locate, .levels])
        #expect(MapButtons.shown(room: height(1), isTurned: false, hasLevels: true) == [.locate])
        #expect(MapButtons.shown(room: -200, isTurned: false).isEmpty) // (the sheet lies over where they stand)
    }

    /// The open list of a station's levels ends over the strip or the sheet, and its names have the width beside the buttons, on whichever side those stand.
    @Test func theLevelsEndOverTheStrip() {
        let room = MapButtons.listRoom(screen: 667, covered: 150, top: 26, shown: 3)
        let end = 26 + 3 * (MapButtons.size + MapButtons.gap) + room + MapButtons.gap
        #expect(abs(end - (667 - 150)) < 0.01)
        // (more levels than there is room for: the last one seen is cut in its middle, not between two)
        let line = MapButtons.size + MapButtons.gap
        for room in stride(from: CGFloat(80), through: 500, by: 7) {
            let cut = MapButtons.listEnd(room: room)
            #expect(cut <= room && room - cut < line)
            #expect(abs(cut.truncatingRemainder(dividingBy: line) - MapButtons.size / 2) < 0.01)
        }
        #expect(MapButtons.reach(from: 311, to: 359, screen: 375, isRightToLeft: false) == 359)
        #expect(MapButtons.reach(from: 16, to: 64, screen: 375, isRightToLeft: true) == 359)
    }

    @Test func oneLayoutOfACardGoesBeforeTheOtherComes() {
        #expect(CardFade.small(0) == 1 && CardFade.tall(0) == 0)
        #expect(CardFade.small(-300) == 1 && CardFade.tall(-300) == 0) // (pulled away)
        #expect(CardFade.small(200) == 0 && CardFade.tall(200) == 1)
        for above in stride(from: CGFloat(0), through: 200, by: 2) { #expect(min(
            CardFade.small(above),
            CardFade.tall(above)
        ) < 0.05) }
    }
}
