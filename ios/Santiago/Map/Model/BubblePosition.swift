import CoreGraphics

/// Where a card that stands on a place of the map goes, as MapLibre's popup with the web's distance: over the place where there is room, else
/// under it, and beside it near the edges.
nonisolated enum BubblePosition {
    static let gap: CGFloat = 16
    /// How near it comes to what lies around the map.
    static let margin: CGFloat = 8

    /// The card's upper left corner.
    /// - Parameter p: the place, in a map of this size
    static func corner(of card: CGSize, at p: CGPoint, in map: CGSize) -> CGPoint {
        let isUnder = p.y - gap < card.height, isOver = !isUnder && p.y > map.height - card.height
        let isRight = p.x < card.width / 2, isLeft = !isRight && p.x > map.width - card.width / 2
        // (at a corner the distance is the same, aslant)
        let aslant = (gap / 2.0.squareRoot()).rounded(), across = isUnder || isOver ? aslant : gap, down = isRight || isLeft ? aslant : gap
        let x = isRight ? p.x + across : isLeft ? p.x - across - card.width : p.x - card.width / 2
        let y = isUnder ? p.y + down : isOver || !(isRight || isLeft) ? p.y - down - card.height : p.y - card.height / 2
        return CGPoint(x: x, y: y)
    }

    /// How far the map has to go for the card to be seen whole (the web's `panBy`): right and down are more than nothing.
    static func pan(_ card: CGRect, into free: CGRect) -> CGVector {
        func delta(_ lo: CGFloat, _ hi: CGFloat, _ least: CGFloat, _ most: CGFloat) -> CGFloat { lo < least ? lo - least : hi > most ? min(hi - most, lo - least) : 0 }
        return CGVector(dx: delta(card.minX, card.maxX, free.minX + margin, free.maxX - margin), dy: delta(card.minY, card.maxY, free.minY + margin, free.maxY - margin))
    }
}
