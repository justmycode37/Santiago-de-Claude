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
    /// The way the phone points is shown: the cone of the map's dot.
    case compass
}

/// How the phone's position and compass are asked for: as little as is wanted right now, for the battery.
nonisolated struct LocationPlan: Equatable, Sendable {
    enum Accuracy: Sendable { case best, tenMetres, hundredMetres, kilometre }
    var accuracy = Accuracy.best
    /// Metres between two fixes; nil: each as it comes.
    var filterM: Double?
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
        case .ride: return LocationPlan(accuracy: .tenMetres, filterM: 15, compass: compass)
        case .coarse where !rests: return LocationPlan(accuracy: .kilometre, filterM: 500, compass: compass)
        case .off, .coarse: break
        }
        // (no filter by distance: with one, no fix comes while you stay, and iOS may put the app to sleep before the day's time is up. What
        // comes instead costs next to nothing: `SportStore` looks at one in half a minute.)
        guard isInFront else { return rests ? LocationPlan(accuracy: .hundredMetres) : LocationPlan(runs: false) }
        if !isSettled || !needs.isDisjoint(with: [.map, .way, .camera, .measure]) { return LocationPlan(compass: compass) }
        return LocationPlan(accuracy: .hundredMetres, filterM: 25, compass: compass)
    }

    /// What goes on in the background, each for a reason of its own: a journey that is followed, a day on skis or a bike that is measured.
    static func goesOnUnseen(tracking: GpsMode, needs: Set<LocationNeed>) -> Bool { tracking != .off || !needs.isDisjoint(with: [.record, .recordAtRest]) }

    /// A fix good enough to go on with less, or no better one to be had.
    static func isSettled(accuracy: Double, waited: TimeInterval) -> Bool { (accuracy >= 0 && accuracy <= settledM) || waited > settleS }
    static let settledM = 30.0, settleS = 30.0
}
