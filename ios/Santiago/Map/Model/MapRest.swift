import Foundation

/// When a map that moves counts as having come to rest: then what it shows is asked for (stops, places, vehicles).
nonisolated struct MapRest {
    /// This long after the last frame that moved it.
    static let quiet = 0.06
    /// A map that glides along with something never stands still: it is asked for anew this often.
    static let often = 1.0

    /// When the map began to move, or was last taken for resting.
    var began: Double
    var lastMoved: Double

    /// Seconds to wait before the next look; 0 or less: it rests now.
    /// - Parameters:
    ///   - arrives: when a move to somewhere is over; nil: there is none. It is not at rest on its way.
    ///   - glides: the map follows somebody
    func wait(now: Double, arrives: Double? = nil, glides: Bool = false) -> Double {
        if let arrives, arrives > now { return min(arrives - now, 0.03) }
        let quiet = lastMoved + Self.quiet - now
        return glides ? min(quiet, began + Self.often - now) : quiet
    }
}
