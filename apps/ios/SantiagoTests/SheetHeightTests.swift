// LOGIC_TEST
import SwiftUI
import Testing
@testable import Santiago

/// The heights the map's sheet rests at, on the smallest iPhone (667) and a usual one (874).
@MainActor struct SheetHeightTests {
    @Test func hasAHalfOnlyWhereItIsAHeightOfItsOwn() {
        #expect(PresentationDetent.hasHalf(low: 216, top: 700, screen: 874))
        #expect(PresentationDetent.hasHalf(
            low: 76,
            top: PresentationDetent.below(card: 150, screen: 667)!,
            screen: 667
        ))
        #expect(!PresentationDetent.hasHalf(
            low: PresentationDetent.now(400),
            top: 560,
            screen: 667
        )) // as high as half already
        #expect(PresentationDetent.hasHalf(
            low: PresentationDetent.now(400, below: 667),
            top: 560,
            screen: 667
        )) // who reads at half height stays there
        #expect(PresentationDetent.now(130, below: 874) == PresentationDetent.now(130))
        #expect(!PresentationDetent.hasHalf(
            low: 76,
            top: PresentationDetent.below(card: 320, screen: 667)!,
            screen: 667
        )) // a tall card
        #expect(PresentationDetent.hasHalf(low: 216, top: 0, screen: 0)) // (not known yet)
    }

    @Test func restsOnlyAtAHeightItHas() {
        let low = PresentationDetent.height(300), top = PresentationDetent.height(560)
        func rests(_ d: PresentationDetent, hasHalf: Bool = true, isFollowing: Bool = false) -> PresentationDetent {
            .resting(at: d, lowest: low, top: top, hasHalf: hasHalf, isFollowing: isFollowing)
        }
        for isFollowing in [false, true] {
            #expect(rests(.peek, isFollowing: isFollowing) == low && rests(.half, isFollowing: isFollowing) == .half &&
                rests(
                    .large,
                    isFollowing: isFollowing
                ) == top)
            #expect(rests(.peek, hasHalf: false, isFollowing: isFollowing) == low && rests(
                .large,
                hasHalf: false,
                isFollowing: isFollowing
            ) == top)
        }
        #expect(rests(.half, hasHalf: false) == top)
        #expect(rests(.half, hasHalf: false, isFollowing: true) == low)
    }
}
