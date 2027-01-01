import SwiftUI

/// The heights the sheet rests at: only the search field, about half the screen, all of it, and up to the trip's card.
extension PresentationDetent {
    static let peek = PresentationDetent.height(76)
    static let halfShare = 0.52, half = PresentationDetent.fraction(halfShare)
    /// Under way: what to do now (so high) with the buttons under it.
    /// - Parameter screen: how high it is, where half of it has to stay a height of its own over this one
    static func now(_ content: CGFloat, below screen: CGFloat? = nil) -> CGFloat {
        min(
            nowMost,
            max(216, (content / 12).rounded(.up) * 12 + nowFoot),
            screen.map { $0 * halfShare - 44 } ?? .infinity
        )
    }
    /// As high as that gets, and what of it the buttons and the edges take.
    static let nowMost: CGFloat = 360, nowFoot: CGFloat = 100
    /// Up to the trip's card: a strip of the map with the route stays in sight below it, a narrower one where the card is tall.
    /// - Parameters:
    ///   - card: its lower edge (`AppModel.topCard`), 0 while it is not known yet
    ///   - free: the share of the screen above the sheet at least; none under way, where every step counts
    static func below(card: CGFloat, screen: CGFloat, free: CGFloat = 0.35) -> CGFloat? {
        guard card > 0, screen > 0 else { return nil }
        let edge = max(card + 14, screen * free)
        return (screen - edge - 18).rounded() // (a sheet is 18 points taller than it is asked to be, for the safe area)
    }
    /// Whether half the screen is a height of its own between these two: on a small iPhone the lowest may be as high, or the highest as low.
    static func hasHalf(low: CGFloat, top: CGFloat, screen: CGFloat) -> Bool {
        screen <= 0 || (low + 40 < screen * halfShare && top - 40 > screen * halfShare)
    }
    /// Where the sheet rests for one of the three heights the rest of the app knows. Without a half of its own that is the lowest under
    /// way, where the map matters more, else the top one.
    static func resting(
        at detent: PresentationDetent,
        lowest: PresentationDetent,
        top: PresentationDetent,
        hasHalf: Bool,
        isFollowing: Bool
    ) -> PresentationDetent {
        switch detent {
        case .large: top
        case .peek: lowest
        case .half where !hasHalf: isFollowing ? lowest : top
        default: detent
        }
    }
}
