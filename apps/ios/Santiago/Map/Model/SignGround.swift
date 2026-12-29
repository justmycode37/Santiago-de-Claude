import Foundation

/// The ground a sign stands on, metres above the sea: when finer land comes in for the coarse one it may lie some 10 m higher or lower, and the sign goes there
/// softly, and so do the names of the world (`NameMaker`). The height is eased, not the point on the screen: so the sign goes with the map exactly while the camera moves.
nonisolated struct SignGround: Sendable {
    /// As the land has it; nil: not known.
    private(set) var sea: Double?
    /// How far it was off when that came, and when.
    private var off = 0.0, since = 0.0

    /// Seconds it takes.
    static let takes = 0.3
    /// Metres nobody sees.
    static let least = 0.5
    /// The share of the way that is left so many seconds after it began.
    static func left(after seconds: Double) -> Double {
        let t = min(1, max(0, seconds / takes)); return 1 - t * t *
            (3 - 2 * t)
    }

    init(sea: Double?) {
        self.sea = sea
    }

    /// The land has another height here. `softly`: the sign is seen, and may move.
    mutating func set(sea new: Double?, softly: Bool, at now: Double) {
        // (more land has come in, but not here: what is on its way goes on)
        guard new != sea else { return }
        let was = seen(at: now)
        (sea, off) = (new, 0)
        guard softly, let was, let new, abs(was - new) > Self.least else { return }
        (off, since) = (was - new, now)
    }

    func seen(at now: Double) -> Double? {
        guard off != 0, let sea else { return sea }
        return sea + off * Self.left(after: now - since)
    }

    func isMoving(at now: Double) -> Bool {
        off != 0 && now < since + Self.takes
    }
}
