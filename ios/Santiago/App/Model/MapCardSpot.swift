import CoreGraphics

/// Where a card of the map stands beside its place, as MapLibre's Popup without a fixed side has it: over the place, under it where there is no
/// room over it, and beside it at the map's edges.
nonisolated enum MapCardSpot {
    /// The card's upper left corner.
    /// - Parameter gap: between the place and the card
    static func corner(of card: CGSize, at p: CGPoint, gap: CGFloat, in map: CGSize) -> CGPoint {
        let isUnder = p.y - gap < card.height, isOver = !isUnder && p.y > map.height - card.height
        let isRight = p.x < card.width / 2, isLeft = !isRight && p.x > map.width - card.width / 2, isBeside = isRight || isLeft
        // (at a corner it is as far away, along the diagonal)
        let gap = isBeside && (isUnder || isOver) ? (gap / 2.squareRoot()).rounded() : gap
        let x = isRight ? p.x + gap : isLeft ? p.x - gap - card.width : p.x - card.width / 2
        let y = isUnder ? p.y + gap : isOver || !isBeside ? p.y - gap - card.height : p.y - card.height / 2
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// How far the map goes so that all of the card is in the free part of it; its upper left corner first where it is larger (`panDelta`).
    static func pan(_ card: CGRect, into free: CGRect) -> CGVector {
        func delta(_ lo: CGFloat, _ hi: CGFloat, _ min: CGFloat, _ max: CGFloat) -> CGFloat { lo < min ? lo - min : hi > max ? Swift.min(hi - max, lo - min) : 0 }
        return CGVector(dx: delta(card.minX, card.maxX, free.minX, free.maxX), dy: delta(card.minY, card.maxY, free.minY, free.maxY))
    }
}
