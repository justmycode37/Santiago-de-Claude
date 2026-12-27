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

/// When iOS is asked for a new Live Activity. It may refuse one, and take seconds for that: it is asked once at a time, and after a refusal
/// again only after a pause, longer each time. Switched off in Settings counts as a refusal: from there they come back to the app (`reset`).
nonisolated struct ActivityAsks: Sendable {
    static let firstS = 10.0, mostS = 600.0

    private var refusals = 0, notBefore = -Double.infinity
    private var asking: Int?, last = 0

    /// The number of the question, to be handed back with its answer. nil: not now.
    /// - Parameter now: any clock that goes on evenly
    mutating func ask(now: Double) -> Int? {
        guard asking == nil, now >= notBefore else { return nil }
        last += 1
        asking = last
        return last
    }
    /// - Returns: whether the answer is still waited for. If not, an activity that has come of it is nobody's any more.
    mutating func answered(_ n: Int, isThere: Bool, now: Double) -> Bool {
        guard asking == n else { return false }
        asking = nil
        if isThere { reset() } else {
            notBefore = now + min(Self.firstS * pow(2, Double(refusals)), Self.mostS)
            refusals += 1
        }
        return true
    }
    /// The app has come to the front: it may be asked at once again.
    mutating func reset() { (refusals, notBefore) = (0, -.infinity) }
    /// The journey is followed no more: what is still being asked for is not wanted.
    mutating func end() {
        asking = nil
        reset()
    }
}

/// How far the trip's clock is ahead of the phone's, by which the Live Activity runs: its times are given in the phone's. It moves only by
/// steps worth it, so that the times stay the same from one update to the next.
nonisolated struct ClockShift: Sendable {
    static let leastS = 2.0
    private var ahead = 0.0

    mutating func ahead(trip: Double, phone: Double) -> Double {
        let now = trip - phone
        if abs(now - ahead) > Self.leastS { ahead = abs(now) > Self.leastS ? now : 0 }
        return ahead
    }
}
