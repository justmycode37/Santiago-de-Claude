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
    /// - Parameter glides: the map follows somebody
    func wait(now: Double, glides: Bool = false) -> Double {
        let quiet = lastMoved + Self.quiet - now
        return glides ? min(quiet, began + Self.often - now) : quiet
    }
}
