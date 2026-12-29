import CoreGraphics

/// How a card of the Now page follows a finger across, and what comes of it. All ways are along the reading direction: to its end (+) is the
/// pin, to its start (-) the bin.
nonisolated struct SwipeRules: Equatable, Sendable {
    /// So wide is the bin that stays, and so far it is to the pin.
    static let button: CGFloat = 84
    /// So near the edge of the screen a swipe inwards is the side menu's, over a card too.
    static let edge: CGFloat = 24
    static let tapSlop: CGFloat = 10

    /// A busy screen can deliver the first pan event near the end of the swipe.
    static func beyondTap(_ dx: CGFloat) -> CGFloat {
        dx - min(tapSlop, max(-tapSlop, dx))
    }

    /// The card's.
    var width: CGFloat
    /// A long swipe deletes it. (Home and Work are saved addresses: they go only with a tap on the bin.)
    var goesAtOnce: Bool

    enum Rest: Equatable, Sendable { case closed, open, deleted, pinned }

    /// Beyond this it is deleted as the finger lets go.
    var long: CGFloat { max(width * 0.55, Self.button * 1.6) }

    /// Where the card is, `moved` from where it was. An open one closes first, before the pin can be reached. Beyond what there is to reach it gets heavy.
    func at(_ start: CGFloat, moved: CGFloat) -> CGFloat {
        let x = start + moved
        if x >= 0 { return start < 0 ? 0 : Self.heavy(x, beyond: Self.button + 20) }
        return goesAtOnce ? max(x, -width) : -Self.heavy(-x, beyond: Self.button + 8)
    }

    /// How much of the way to the point where something comes of it: 1 is there.
    func share(_ x: CGFloat) -> CGFloat {
        x > 0 ? x / Self.button : goesAtOnce ? -x / long : 0
    }

    /// What comes of it as the finger lets go at `x`, by where it would come to rest: a flick is enough, and one back takes it back.
    /// - Parameter isPast: the point was felt (`HapticPoint`): what trembles there is past it
    func rest(_ x: CGFloat, speed: CGFloat, isPast: Bool) -> Rest {
        let end = x + speed * 0.1
        if x * end > 0, share(end) >= (isPast ? 0.96 : 1) { return x > 0 ? .pinned : .deleted }
        return x < 0 && x + speed * 0.18 < -Self.button / 2 ? .open : .closed
    }

    /// Whether a movement that begins is the card's: clearly across, and not the menu's.
    /// - Parameters:
    ///   - speed: along the screen, as `isRightToLeft` mirrors it
    ///   - from: where the finger came down, from the screen's left edge
    static func begins(_ speed: CGPoint, from: CGFloat, screen: CGFloat, isOpen: Bool, isRightToLeft: Bool) -> Bool {
        guard abs(speed.x) > abs(speed.y) * 1.4 else { return false }
        let isInwards = isRightToLeft ? speed.x < 0 : speed.x > 0
        return isOpen || !isInwards || (isRightToLeft ? screen - from : from) > edge
    }

    private static func heavy(_ x: CGFloat, beyond free: CGFloat) -> CGFloat {
        x <= free ? x : free + (x - free) * 0.2
    }
}
