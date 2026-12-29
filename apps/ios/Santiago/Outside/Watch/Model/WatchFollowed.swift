import Foundation

/// The trip that is followed, for the watch: since when. It decides by that which of two trips was started last, and an ask to end one may come late, when another one
/// is under way.
nonisolated struct WatchFollowed: Codable, Equatable, Sendable {
    /// By the timetable's clock.
    var since: Double
    /// Its rides: the app may be ended on the way, and by them it knows the trip again.
    var rides: String
}

nonisolated struct WatchFollowing: Equatable, Sendable {
    /// Kept on the device.
    private(set) var followed: WatchFollowed?
    /// Whether one is followed, since the app was started; nil: that is not known yet. (One that was followed when the app was ended goes on once it is opened.)
    private(set) var isOn: Bool?

    init(_ kept: WatchFollowed?) {
        followed = kept
    }

    /// - Parameter rides: those of the trip that is followed now; nil: none is
    mutating func follow(_ rides: String?, now: Double) {
        guard let rides else { (followed, isOn) = (nil, false); return }
        // (another way on the same trip has other rides, and is still that trip)
        if isOn == true || followed?.rides == rides { followed?.rides = rides }
        else { followed = WatchFollowed(since: now, rides: rides) }
        isOn = true
    }

    /// Whether an ask to end, sent at `at`, is about the one that is followed, and not about one before it. (Where none is, it only sees to it that the one left off is not
    /// offered again.)
    func isMeant(at: Double) -> Bool {
        followed.map { at >= $0.since } ?? true
    }
}

nonisolated extension WatchAsk {
    /// "Open on iPhone" is for the next minutes, like a place that was shared.
    static func isOld(at: Double, now: Double) -> Bool {
        abs(now - at) > OutsideStore.waitsS
    }
}
