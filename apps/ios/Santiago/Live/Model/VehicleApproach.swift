import Foundation

/// How the map comes to a vehicle that is to be followed, before the camera goes along with it: one move that is let finish (from far away a flight), then
/// on with it, evenly. The zoom that was wanted at the start stays wanted, whatever the map shows on the way there, until a finger has moved the map.
nonisolated struct VehicleApproach: Sendable {
    enum Move: Equatable { case atOnce, first, even }

    private(set) var zoom: Double?
    /// Nobody saw the map meanwhile: the next move is none that is seen.
    var isUnseen = false
    private var moves: Int
    private var ends: Double?, holds = 0.0

    /// Seconds the first move has: as long as the map flies.
    static let first = 1.2
    /// …and a step that taps zoom the map by.
    static let step = 0.4

    /// - Parameters:
    ///   - zoom: nil: as near as the map is
    ///   - moves: how often something but the follower has moved the map so far (`MapModel.moves`)
    init(zoom: Double? = nil, moves: Int = 0) {
        (self.zoom, self.moves) = (zoom, moves)
    }

    mutating func moved(_ moves: Int, at now: Double) {
        if moves != self.moves { (self.moves, zoom, holds) = (moves, nil, now + Self.step) }
    }

    /// Nobody knows any more where it is: found again it is come to as at first.
    mutating func lose() {
        ends = nil
    }

    /// The first move is still under way, or the step of a finger.
    func isOnItsWay(at now: Double) -> Bool {
        now < max(ends ?? 0, holds)
    }

    /// What to do next; nil: nothing yet.
    mutating func next(at now: Double) -> Move? {
        if isUnseen {
            (isUnseen, ends) = (false, now)
            return .atOnce
        }
        if isOnItsWay(at: now) { return nil }
        guard ends == nil else { return .even }
        ends = now + Self.first
        return .first
    }
}
