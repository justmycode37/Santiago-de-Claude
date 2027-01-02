import Foundation

/// How closely GPS is asked for while a journey is followed: as little as the step under way allows, for the battery.
typealias GpsMode = AppWire.Tracking

nonisolated extension AppWire.Tracking {
    /// Between two looks at a trip that has yet to begin, out of sight.
    static let idleS = 15.0
}

nonisolated extension TripFollower {
    /// How long until it is looked at again. The app is awake for up to an hour before the trip, for its sake alone: with the phone in a pocket
    /// that is not every second, but at once when the trip goes live and when an alarm comes.
    func pauseS(isHidden: Bool, alarms: [Double] = [], now: Double) -> Double {
        guard isHidden, let from = liveFrom, now < from else { return 1 }
        return min(GpsMode.idleS, max(0.1, alarms.filter { $0 > now }.reduce(from, min) - now))
    }
}
