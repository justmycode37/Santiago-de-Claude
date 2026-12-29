import CoreGraphics

/// How a card in the map's sheet passes from its small layout, one line at the lowest height, to the tall one, by the sheet's height: the
/// line goes first and only then the card comes, so that neither is seen through the other.
nonisolated enum CardFade {
    /// - Parameter above: points over the lowest height
    static func small(_ above: CGFloat) -> CGFloat {
        1 - EdgeReach.part(above, from: 8, to: 44)
    }
    static func tall(_ above: CGFloat) -> CGFloat {
        EdgeReach.part(above, from: 40, to: 110)
    }
}
