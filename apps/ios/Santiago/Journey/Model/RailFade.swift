import Foundation

/// How strongly a step's strip is drawn: in full, or weaker where the map looks at another step or it is behind the traveller. Over the edge between the
/// two it goes softly from one to the other, all of it within the weaker step.
nonisolated struct RailFade: Equatable, Sendable {
    static let aside = 0.5
    /// How long it takes.
    static let length = 36.0

    var own = 1.0
    /// The steps over and under it (their own strength, where there is one).
    var above = 1.0, below = 1.0
}

nonisolated extension RailFade {
    /// The strip of the item `n` of a list. One that is not shown, or not there, is nothing to go over into.
    /// - Parameters:
    ///   - strengths: how strong each item is by itself
    ///   - shown: the first one that is shown
    ///   - before: an add-on's part over the list (-1); it is there only while the list is shown from its start
    ///   - after: and one under it (the count)
    init(_ n: Int, of strengths: [Double], from shown: Int, before: Double?, after: Double?) {
        func own(_ n: Int) -> Double? {
            if n == -1 { return shown == 0 ? before : nil }
            return n == strengths.count ? after : n >= shown && n < strengths.count ? strengths[n] : nil
        }
        let it = own(n) ?? 1
        self.init(own: it, above: own(n - 1) ?? it, below: own(n + 1) ?? it)
    }
}

/// The same along one row of the step.
nonisolated struct RailStrength: Equatable, Sendable {
    var own: Double, top: Double, bottom: Double

    init(own: Double = 1, top: Double = 1, bottom: Double = 1) {
        (self.own, self.top, self.bottom) = (own, top, bottom)
    }
    /// - Parameters:
    ///   - isFirst: the row lies at the step's upper edge
    init(_ fade: RailFade, isFirst: Bool, isLast: Bool) {
        self.init(
            own: fade.own,
            top: isFirst ? max(fade.own, fade.above) : fade.own,
            bottom: isLast ? max(fade.own, fade.below) : fade.own
        )
    }

    var isFull: Bool { own >= 1 }

    /// - Parameters:
    ///   - over: how far it is from the row's upper edge to its ring (the whole row without one): a ring is of one strength
    ///   - under: from the ring to the lower edge
    func at(_ y: Double, height: Double, over: Double, under: Double) -> Double {
        let all = own + (top - own) * Self.soft(y / max(1, min(RailFade.length, over))) + (bottom - own) * Self
            .soft((height - y) / max(
                1,
                min(RailFade.length, under)
            ))
        return min(max(own, top, bottom), all)
    }

    /// Where a gradient down the row has its stops, from 0 to its height.
    func stops(height: Double, over: Double, under: Double) -> [(y: Double, strength: Double)] {
        let parts = 6, a = min(RailFade.length, over, height), b = min(RailFade.length, under, height)
        var ys = [0, height]
        if top != own { ys += (1 ... parts).map { a * Double($0) / Double(parts) } }
        if bottom != own { ys += (1 ... parts).map { height - b * Double($0) / Double(parts) } }
        return ys.sorted().map { ($0, at($0, height: height, over: over, under: under)) }
    }

    /// 1 at the edge, 0 a length away, without a corner at either.
    private static func soft(_ t: Double) -> Double {
        let t = min(1, max(0, t)); return 1 - t * t * (3 - 2 * t)
    }
}
