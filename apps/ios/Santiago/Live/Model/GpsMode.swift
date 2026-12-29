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
    /// The screen stays on from this long before the start.
    static let screenAheadS = 300.0
    /// Between two looks at a trip that has yet to begin, out of sight.
    static let idleS = 15.0
}

nonisolated extension TripFollower {
    /// `isPrecise`: the traveller lets the app know where exactly they are. Without that a fix says nothing of the way: asking for
    /// rough ones keeps the app running, the timetable does the rest.
    /// - Parameter askedAt: when its live times were last asked for (`isLongOver`): out of sight the app is kept running until they have been once more
    func gpsMode(isHidden: Bool, isPrecise: Bool = true, askedAt: Double = .infinity, now: Double) -> GpsMode {
        if arrivedForGood || isLongOver(askedAt: askedAt, now: now) { return .off }
        if now > trip.end + T.liveS { return isHidden ? .coarse : .off }
        let mode = gpsMode(isHidden: isHidden, now: now)
        return isPrecise || mode == .off ? mode : .coarse
    }
    private func gpsMode(isHidden: Bool, now: Double) -> GpsMode {
        guard isLive(now: now)
        else { return trip.start - now <= GpsMode.coarseAheadS ? isHidden ? .coarse : .precise : .off }
        return isHidden && activeTrack(now: now).map { hasLongToRide($0, now: now) } == true ? .ride : .precise
    }
    /// On board, with a while to go before they get off.
    private func hasLongToRide(_ t: TrackState, now: Double) -> Bool {
        guard isBoarded(t, now: now), let t1 = trip.steps[t.i].t1 else { return false }
        return t1 - now > GpsMode.rideLeftS && layout.lens[t.i] - t.kmIn > GpsMode.rideLeftKm
    }

    /// How long until it is looked at again. The app is awake for up to an hour before the trip, for its sake alone: with the phone in a pocket
    /// that is not every second, but at once when the trip goes live and when an alarm comes.
    func pauseS(isHidden: Bool, alarms: [Double] = [], now: Double) -> Double {
        guard isHidden, let from = liveFrom, now < from else { return 1 }
        return min(GpsMode.idleS, max(0.1, alarms.filter { $0 > now }.reduce(from, min) - now))
    }

    /// Following ends by itself: this long after arriving, or once the trip is long over.
    static let arrivedS = 600.0
    /// - Parameter askedAt: when its live times were last asked for, with or without an answer. Before that the clock alone does not end it: the train may
    ///   have become later while the app was closed or asleep.
    func isOver(arrivedAt: Double?, askedAt: Double = .infinity, now: Double) -> Bool {
        isLongOver(askedAt: askedAt, now: now) || arrivedAt.map { now - $0 > Self.arrivedS } == true
    }
    /// The trip should have ended half an hour ago, by live times that were asked for until then.
    func isLongOver(askedAt: Double, now: Double) -> Bool {
        let by = trip.end + T.liveS
        return now > by && askedAt > by - 2 * JourneyTimeline.pollS
    }
    /// The screen stays on from five minutes before the start, while they walk, wait, change and are soon to get off, until they are there, or shortly
    /// after the trip should have ended. On a ride with a while to go the phone locks as it always does: it is in a pocket or on the table, and the
    /// alarm for their stop comes there too. (On purpose not as on the web, where the screen stays on all along, from half an hour before the
    /// start: there nothing goes on once it is off.)
    /// - Parameter isSaving: Low Power Mode is on: the phone locks while they wait as well
    func keepsScreenOn(isSaving: Bool = false, now: Double) -> Bool {
        guard now >= trip.start - GpsMode.screenAheadS, isLive(now: now), track?.arrived != true,
              now <= trip.end + Self.endedS else { return false }
        if isSaving, isWaiting(now: now) { return false }
        if hasPosition(now: now), let track { return !hasLongToRide(track, now: now) }
        // (without a position by the clock)
        guard let i = timeProgress(now: now)?.i, trip.steps[i].kind == .ride,
              let t1 = trip.steps[i].t1 else { return true }
        return t1 - now <= GpsMode.rideLeftS
    }
    /// They have yet to set off, or stand where they board next.
    private func isWaiting(now: Double) -> Bool {
        if let t = activeTrack(now: now) {
            let st = trip.steps[t.i]
            if st.kind == .ride { return t.missed == nil && !isBoarded(t, now: now) }
            return (now < trip.start && t.km <= T.atStopKm) || (st.nextRide != nil && layout.lens[t.i] - t.kmIn < 0.03)
        }
        // (without a position by the clock)
        guard let p = timeProgress(now: now) else { return true }
        let st = trip.steps[p.i]
        return st.kind == .ride ? now >= st.t1 ?? .infinity : st.nextRide != nil && layout.lens[p.i] - p.kmIn < 0.001
    }
}
