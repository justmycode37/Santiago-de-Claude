import CoreGraphics
import SwiftUI
import Testing
@testable import Santiago

/// What stands over the map: the round buttons under the trip's card, and the small layout of the cards in the sheet.
struct MapOverlayTests {
    @Test func theButtonsThereIsRoomForStay() {
        func height(_ n: Int) -> CGFloat { CGFloat(n) * MapButtons.size + CGFloat(n - 1) * MapButtons.gap }
        #expect(MapButtons.shown(room: nil, isTurned: false) == [.locate, .layers])
        #expect(MapButtons.shown(room: nil, isTurned: true) == [.locate, .layers, .compass])
        #expect(MapButtons.shown(room: height(3), isTurned: true) == [.locate, .layers, .compass])
        #expect(MapButtons.shown(room: height(3) - 1, isTurned: true) == [.locate, .compass]) // (the way back to north stays)
        #expect(MapButtons.shown(room: height(2), isTurned: false) == [.locate, .layers])
        #expect(MapButtons.shown(room: height(2) - 1, isTurned: false) == [.locate])
        #expect(MapButtons.shown(room: height(1), isTurned: true) == [.locate])
        #expect(MapButtons.shown(room: height(1) - 1, isTurned: true).isEmpty)
        #expect(MapButtons.shown(room: -200, isTurned: false).isEmpty) // (the sheet lies over where they stand)
    }

    @Test func oneLayoutOfACardGoesBeforeTheOtherComes() {
        #expect(CardFade.small(0) == 1 && CardFade.tall(0) == 0)
        #expect(CardFade.small(-300) == 1 && CardFade.tall(-300) == 0) // (pulled away)
        #expect(CardFade.small(200) == 0 && CardFade.tall(200) == 1)
        for above in stride(from: CGFloat(0), through: 200, by: 2) { #expect(min(CardFade.small(above), CardFade.tall(above)) < 0.05) }
    }

    /// Where the glass has its middle, in pictures of an iPhone 17 Pro and an iPhone SE (from the upper edge of the sheet).
    @Test(arguments: [(DynamicTypeSize.large, CGFloat(34), CGFloat(38.6)), (.large, 0, 38.75), (.accessibility3, 34, 78.4), (.accessibility3, 0, 61.5)])
    func aSmallCardStandsInTheMiddleOfItsGlass(size: DynamicTypeSize, foot: CGFloat, middle: CGFloat) {
        #expect(abs(SmallCardPlace.ground(size, foot: foot) / 2 - middle) <= 0.5)
    }
}
