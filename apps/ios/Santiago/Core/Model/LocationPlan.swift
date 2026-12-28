import Foundation

/// What wants to know where the traveller is right now.
nonisolated enum LocationNeed: Sendable, Hashable {
    /// The map goes with them.
    case map
    /// A journey is looked for or on show, or something is searched for: the next tap may start a way from here.
    case way
    /// The AR camera or a station in 3D is open.
    case camera
    /// Something is measured from the fixes: the walking pace, a day on skis or a bike.
    case measure
    /// A day on skis or a bike is measured, also with the phone locked.
    case record
    /// The same while you stay where you are, in a hut perhaps: enough to notice that you go on.
    case recordAtRest
    /// They go in a vehicle, or as fast as one: which one, and where it is, is told from the fixes (`OwnTracker`).
    case vehicle
    /// The way the phone points is shown: the cone of the map's dot.
    case compass
}

/// How the phone's position and compass are asked for: as little as is wanted right now, for the battery.
nonisolated struct LocationPlan: Equatable, Sendable {
    /// (nothing coarser: iOS may put the app to sleep then)
    enum Accuracy: Sendable { case best, tenMetres, hundredMetres }
    var accuracy = Accuracy.best
    /// iOS sends a fix only this many metres from the last one; nil: each as it comes. Only for the app in sight: out of sight a phone that lies
    /// still would get none, and iOS may put the app to sleep, also in the middle of a trip (docs/live.md, "GPS and the battery").
    var filterM: Double?
    /// iOS sends each fix, and the app itself leaves out those too close to the last one.
    var spacing: FixSpacing?
    var runs = true
    var compass = false

    /// - Parameters:
    ///   - tracking: how closely the journey that is followed wants it
    ///   - isSettled: a good fix has come since the app is in sight. Until then the best one is asked for, whatever is on show.
    static func of(tracking: GpsMode, needs: Set<LocationNeed>, isInFront: Bool, isSettled: Bool) -> LocationPlan {
        let compass = isInFront && !needs.isDisjoint(with: [.compass, .camera])
        // (on a train that is followed nobody skis or rides, and what it asks for shows that you left the area)
        if needs.contains(.record), tracking != .ride { return LocationPlan(compass: compass) }
        let rests = needs.contains(.recordAtRest)
        switch tracking {
        case .precise: return LocationPlan(compass: compass)
        case .ride: return LocationPlan(accuracy: .tenMetres, spacing: .ride, compass: compass)
        case .coarse where !rests: return LocationPlan(accuracy: .hundredMetres, spacing: .coarse, compass: compass)
        case .off, .coarse: break
        }
        // (`SportStore` has a spacing of its own: it looks at one in half a minute)
        guard isInFront else { return rests ? LocationPlan(accuracy: .hundredMetres) : LocationPlan(runs: false) }
        if !isSettled || !needs
            .isDisjoint(with: [.map, .way, .camera, .measure]) { return LocationPlan(compass: compass) }
        // (each as it comes, also from a train that stands: how it halts and goes on tells which one it is)
        if needs.contains(.vehicle) { return LocationPlan(accuracy: .tenMetres, compass: compass) }
        return LocationPlan(accuracy: .hundredMetres, filterM: 25, compass: compass)
    }

    /// What goes on in the background, each for a reason of its own: a journey that is followed, a day on skis or a bike that is measured.
    static func goesOnUnseen(tracking: GpsMode,
                             needs: Set<LocationNeed>) -> Bool
    {
        tracking != .off || !needs.isDisjoint(with: [
            .record,
            .recordAtRest
        ])
    }

    /// A fix good enough to go on with less, or no better one to be had.
    static func isSettled(accuracy: Double,
                          waited: TimeInterval) -> Bool
    {
        (accuracy >= 0 && accuracy <= settledM) || waited > settleS
    }
    static let settledM = 30.0, settleS = 30.0
}

/// Which fixes are worth looking at: one so far from the last one, or so long after it.
nonisolated struct FixSpacing: Equatable, Sendable {
    var metres: Double
    var seconds: Double

    /// On a train. While it stands one still comes before the trip goes on by the timetable (`TrackTuning.rideStaleMs`).
    static let ride = FixSpacing(metres: 15, seconds: 10)
    /// Before the trip, and without "Precise Location".
    static let coarse = FixSpacing(metres: 500, seconds: 60)
}

/// Leaves out the fixes nobody needs, so that they cost no more than with a filter of iOS's.
nonisolated struct FixSieve: Sendable {
    private var last: (at: LatLon, time: Double)?

    /// - Parameter time: when it was taken, in seconds
    mutating func passes(_ at: LatLon, time: Double, _ spacing: FixSpacing?) -> Bool {
        if let spacing, let last, (0 ..< spacing.seconds).contains(time - last.time),
           last.at.metres(to: at) < spacing.metres { return false }
        last = (at, time)
        return true
    }
}
