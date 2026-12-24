import Foundation

/// How closely GPS is asked for while a journey is followed: as little as the step under way allows, for the battery.
nonisolated enum GpsMode: Sendable, Equatable {
    /// Not followed, arrived, or long over: only what the app on screen needs.
    case off
    /// The trip starts within the hour and the app is out of sight: a place to about 100 m, looked at now and then. It is asked for
    /// without a break, also of a phone that lies still: that keeps the app running until the trip starts (iOS lets nothing begin in the background).
    case coarse
    /// On board with stops to go, out of sight: ten metres are enough.
    case ride
    /// On foot, at a stop, soon to get off, or with the app on screen.
    case precise

    static let coarseAheadS = 3600.0
    /// A ride counts as long while there is more than this left of it.
    static let rideLeftS = 180.0, rideLeftKm = 1.5
}

nonisolated extension TripFollower {
    /// `isPrecise`: the traveller lets the app know where exactly they are. Without that a fix says nothing of the way: asking for
    /// rough ones keeps the app running, the timetable does the rest.
    func gpsMode(isHidden: Bool, isPrecise: Bool = true, now: Double) -> GpsMode {
        let mode = gpsMode(isHidden: isHidden, now: now)
        return isPrecise || mode == .off ? mode : .coarse
    }
    private func gpsMode(isHidden: Bool, now: Double) -> GpsMode {
        if arrivedForGood || now > trip.end + T.liveS { return .off }
        guard isLive(now: now) else { return trip.start - now <= GpsMode.coarseAheadS ? isHidden ? .coarse : .precise : .off }
        guard isHidden, let t = activeTrack(now: now), isBoarded(t, now: now), let t1 = trip.steps[t.i].t1, t1 - now > GpsMode.rideLeftS,
              layout.lens[t.i] - t.kmIn > GpsMode.rideLeftKm else { return .precise }
        return .ride
    }

    /// Following ends by itself: this long after arriving, or once the trip is long over.
    static let arrivedS = 600.0
    func isOver(arrivedAt: Double?, now: Double) -> Bool { now > trip.end + T.liveS || arrivedAt.map { now - $0 > Self.arrivedS } == true }
    /// The screen stays on until they are there, or shortly after the trip should have ended.
    func keepsScreenOn(now: Double) -> Bool { isLive(now: now) && track?.arrived != true && now <= trip.end + Self.endedS }
}
