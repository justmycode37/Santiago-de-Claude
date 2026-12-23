import Foundation

/// How often the Live Activity is told something: what is said at once, its distances and times now and then, and an unchanged one again
/// before it counts as old. (iOS slows down an app that tells it too much.)
nonisolated struct ActivityPace: Sendable {
    static let everyS = 5.0, againS = 120.0
    /// Without an update for so long it is marked as old.
    static let staleS = 240.0

    private(set) var shown: TripNow?
    private var at = 0.0

    /// - Parameter now: any clock that goes on evenly
    func isDue(_ state: TripNow, now: Double) -> Bool {
        guard let shown else { return true }
        let isNews = shown.title != state.title || shown.tone != state.tone || shown.isAhead != state.isAhead || shown.warning != state.warning
        return isNews || (state != shown && now - at >= Self.everyS) || now - at >= Self.againS
    }
    mutating func told(_ state: TripNow, now: Double) { (shown, at) = (state, now) }
    /// The next one is told at once.
    mutating func reset() { shown = nil }
}
