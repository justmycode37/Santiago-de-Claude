import Foundation

/// What the Now page goes by while it looks for the traveller: how long it looks, how often, and what it makes of a place that is only rough.
nonisolated struct HereLook: Sendable {
    /// The phone's last fix, good or not.
    struct Fix: Sendable {
        var at: LatLon
        /// Metres; negative: no place at all.
        var accuracy: Double
        /// Seconds.
        var age: Double
    }

    enum Place: Equatable, Sendable {
        case looking
        /// Known well enough (`LocationService.goodFix`).
        case exact
        /// Somewhere in a circle of so many metres: enough for the stops in it, not for when to leave.
        case rough(LatLon, within: Double)
        /// Looked for long enough: it is said, and looked for now and then.
        case missing

        var isRough: Bool { if case .rough = self { true } else { false } }
    }

    /// So long it is looked for before that is said, and how often: every second, and later every 15.
    static let patienceS = 30.0, lookS = 1.0, restS = 15.0
    /// A circle wider than this says nothing about stops.
    static let widestM = 30_000.0
    /// Without "Precise Location" iOS sends a place a few times an hour only.
    static let roughFreshS = 1200.0

    private var since: Double?

    /// The page is on show again, or was pulled down: the half minute begins anew.
    mutating func begin() {
        since = nil
    }

    /// - Parameters:
    ///   - isGood: there is a `goodFix`
    ///   - isPrecise: "Precise Location" is on; without it nothing better than a rough place will come
    ///   - now: Unix seconds
    mutating func look(isGood: Bool, _ fix: Fix?, isPrecise: Bool, now: Double) -> Place {
        if isGood { since = nil; return .exact }
        let from = since ?? now
        since = from
        let rough = fix.flatMap { f -> Place? in
            guard (0 ... Self.widestM).contains(f.accuracy),
                  abs(f.age) < (isPrecise ? StartPosition.freshS : Self.roughFreshS) else { return nil }
            // (the last exact fix is where they were, not where they are)
            return .rough(f.at, within: isPrecise ? f.accuracy : max(f.accuracy, StartPosition.nearM))
        }
        if !isPrecise,
           let rough
        {
            since = nil; return rough
        } // (once it is too old, or exact ones may come, the half minute begins anew)
        // (`abs`: the clock may have been set, and then the time counts as passed)
        return abs(now - from) < Self.patienceS ? .looking : rough ?? .missing
    }

    /// Seconds until the next look. (A good place is noticed at once all the same: `LocationService.rest`.)
    static func pauseS(_ p: Place) -> Double {
        p == .looking ? lookS : restS
    }
}

/// What the page says above its cards about where the traveller is: once, and only where "From here" below does not say it.
nonisolated enum HereNote: Equatable, Sendable {
    case finding, rough, missing

    /// - Parameters:
    ///   - isKnown: the cards have a good place
    ///   - stopsAreRough, stopsAreSought: the departures below are those of a rough place, or wait for one
    static func of(isKnown: Bool, _ place: HereLook.Place, stopsAreRough: Bool, stopsAreSought: Bool,
                   isOnline: Bool) -> HereNote?
    {
        guard !isKnown else { return nil }
        return switch place {
        case .exact: nil
        case .looking: isOnline ? .finding : nil
        case .rough: stopsAreRough ? nil : .rough
        case .missing: stopsAreSought ? nil : .missing
        }
    }
}
