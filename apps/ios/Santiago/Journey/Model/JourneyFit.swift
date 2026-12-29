import Foundation

/// When the map fits the chosen journey: for a new trip, and when the traveller chooses another journey. Not when a
/// plan only refreshes the times (every 30 s) and not while a step has the camera.
nonisolated enum JourneyFit {
    /// What the camera was last fitted to: the trip, and the rides of the journey (so a live update that moves its
    /// times, and its id, is the same journey).
    static func key(trip: Int, journey: Journey?) -> String? {
        guard let journey else { return nil }
        return "\(trip)|\(journey.ridesKey.isEmpty ? "walk" : journey.ridesKey)"
    }

    static func shouldFit(last: String?, key: String?, focused: Bool) -> Bool {
        key != nil && key != last && !focused
    }

    /// Whether the camera goes to the journey that was just planned.
    /// - Parameters:
    ///   - aimed: how often the map had been moved when it went to the trip's ends (`MapModel.moves`); nil: it did not
    ///   - now: how often by now
    ///   - isSeen: the journey is seen well from where the map is
    static func moves(aimed: Int?, now: Int, isSeen: Bool) -> Bool {
        aimed.map { $0 == now && !isSeen } ?? true
    }
}
