import SwiftUI
import Testing
@testable import Santiago

/// The heights the map's sheet rests at, on the smallest iPhone (667) and a usual one (874).
@MainActor struct SheetHeightTests {
    @Test func hasAHalfOnlyWhereItIsAHeightOfItsOwn() {
        #expect(PresentationDetent.hasHalf(low: 216, top: 700, screen: 874))
        #expect(PresentationDetent.hasHalf(low: 76, top: PresentationDetent.below(card: 150, screen: 667)!, screen: 667))
        #expect(!PresentationDetent.hasHalf(low: PresentationDetent.now(400), top: 560, screen: 667)) // as high as half already
        #expect(!PresentationDetent.hasHalf(low: 76, top: PresentationDetent.below(card: 320, screen: 667)!, screen: 667)) // a tall card
        #expect(PresentationDetent.hasHalf(low: 216, top: 0, screen: 0)) // (not known yet)
    }
}
