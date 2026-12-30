import Foundation

/// What wants to know where the traveller is right now.
nonisolated enum LocationNeed: String, Sendable, Hashable {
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
    typealias Accuracy = AppWire.Accuracy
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
        let plan = request(tracking, needs, isInFront, isSettled)
        return LocationPlan(accuracy: plan.accuracy, filterM: plan.filterM.map(Double.init),
                            spacing: plan.spacing.map { $0 == .ride ? .ride : .coarse },
                            runs: plan.runs, compass: plan.compass)
    }

    private static func request(_ tracking: GpsMode, _ needs: Set<LocationNeed>, _ front: Bool,
                                _ settled: Bool) -> AppWire.Subscription
    {
        let demand = AppWire.Demand(
            foreground: front,
            needs: needs.map(\.rawValue),
            settled: settled,
            tracking: tracking
        )
        return Rules.ask(.application, ["location": demand])!
    }

    static func goesOnUnseen(tracking: GpsMode, needs: Set<LocationNeed>) -> Bool {
        request(tracking, needs, false, false).background
    }

    /// A fix good enough to go on with less, or no better one to be had.
    static func isSettled(accuracy: Double,
                          waited: TimeInterval) -> Bool
    {
        (accuracy >= 0 && accuracy <= settledM) || waited > settleS
    }
    static let settledM = Double(StartupPolicy.settleM), settleS = Double(StartupPolicy.settleMs) / 1000
}

/// Which fixes are worth looking at: one so far from the last one, or so long after it.
nonisolated struct FixSpacing: Equatable, Sendable {
    var metres: Double
    var seconds: Double

    /// On a train. While it stands one still comes before the trip goes on by the timetable (`TrackTuning.rideStaleMs`).
    static let ride = FixSpacing(metres: Double(StartupPolicy.rideFixM), seconds: Double(StartupPolicy.rideFixS))
    /// Before the trip, and without "Precise Location".
    static let coarse = FixSpacing(metres: Double(StartupPolicy.coarseFixM), seconds: Double(StartupPolicy.coarseFixS))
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
