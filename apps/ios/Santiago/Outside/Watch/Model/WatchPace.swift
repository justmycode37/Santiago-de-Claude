import Foundation

/// When the watch is sent everything anew. iOS hands it over when it suits the two devices, and slows down an app that sends much: so only what is new, what the
/// trip says not at every step, and nothing twice.
nonisolated struct WatchPace: Sendable {
    /// Between two of them at least; where only the trip says something else; and where it says the same, before that counts as old (`WatchTripRules.oldS`).
    static let leastS = 5.0, tripS = 30.0, againS = 200.0

    /// Whether a trip says something else now than before, and not only another number.
    let isNews: @Sendable (_ new: TripNow, _ old: TripNow) -> Bool
    private(set) var told: WatchNews?
    private var at = -Double.infinity
    private var stamped = -Double.infinity

    init(isNews: @escaping @Sendable (_ new: TripNow, _ old: TripNow) -> Bool) {
        self.isNews = isNews
    }

    /// - Parameter now: any clock that goes on evenly
    /// - Returns: in how many seconds it is due, 0: now; nil: the watch knows all of it
    func wait(_ new: WatchNews, now: Double) -> Double? {
        guard let told else { return 0 }
        // (a trip that has begun or is over is said at once)
        if told.trip?.since != new.trip?.since || (told.trip == nil) != (new.trip == nil) { return 0 }
        var rest = told
        (rest.at, rest.trip, rest.heard) = (new.at, new.trip, new.heard)
        if rest != new { return left(Self.leastS, now) }
        guard let old = told.trip, let trip = new.trip, old != trip else { return nil }
        return left(old.words != trip.words || isNews(trip.now, old.now) ? Self.tripS : Self.againS, now)
    }
    private func left(_ s: Double, _ now: Double) -> Double {
        max(0, at + s - now)
    }
    mutating func told(_ news: WatchNews, now: Double) {
        (told, at) = (news, now)
    }
    /// What the system says was sent last, by an earlier start of the app.
    mutating func found(_ news: WatchNews?) {
        (told, at) = (news, -.infinity)
        stamped = max(stamped, news?.at ?? stamped)
    }
    /// The watch may have nothing of what it was told: it gets everything anew.
    mutating func forget() {
        (told, at) = (nil, -.infinity)
    }

    /// The time on what is said next, a letter or a word of the trip: always after the one before, or the watch would take it for an older one once the iPhone's
    /// clock was set back.
    mutating func stamp(_ now: Double) -> Double {
        stamped = max(now, stamped + 0.001)
        return stamped
    }
}
