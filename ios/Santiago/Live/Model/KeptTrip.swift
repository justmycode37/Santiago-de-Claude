import Foundation

/// The followed journey as it is kept on the device, for when iOS (or the traveller) ends the app on the way: it is offered again, and its
/// alarms stay until they have answered.
nonisolated struct KeptTrip: Codable, Sendable, Equatable {
    var journey: SharedJourney
    /// When it is over (Unix seconds).
    var end: Double
    /// The trip it is for, to plan on from; nil in one kept before there was this.
    var trip: FollowedTrip?
    /// The time picked for that trip ("Leave now" is one too); nil where the page was on another trip, and in one kept before there was this.
    var query: JourneyTimeQuery?
    /// All of it as it was followed, with the lines of its walks: it goes on with that, also without a network; nil in one kept before there was this.
    var plan: KeptJourney?

    static let key = "santiago.followed"

    /// Worth going on with.
    func isUnderWay(now: Double) -> Bool { now < end }

    init(journey: SharedJourney, end: Double, trip: FollowedTrip? = nil, query: JourneyTimeQuery? = nil, plan: KeptJourney? = nil) {
        (self.journey, self.end, self.trip, self.query, self.plan) = (journey, end, trip, query, plan)
    }
    /// What is there, with all that was still to be written.
    init?(_ defaults: UserDefaults) {
        guard let data = Self.line.sync(execute: { defaults.data(forKey: Self.key) }), let k = try? JSONDecoder().decode(KeptTrip.self, from: data) else { return nil }
        self = k
    }
    func keep(_ defaults: UserDefaults) { Self.keep(defaults) { self } }
    /// Makes and writes it away from the main thread: with a long journey that takes some milliseconds, and it happens all along the way.
    static func keep(_ defaults: UserDefaults, _ make: @escaping @Sendable () -> KeptTrip) {
        nonisolated(unsafe) let defaults = defaults // (safe from any thread, only not marked so)
        line.async { defaults.set(try? JSONEncoder().encode(make()), forKey: key) }
    }
    static func forget(_ defaults: UserDefaults) { line.sync { defaults.removeObject(forKey: key) } }
    /// Waits until all is written: the app may be ended from now on.
    static func settle() { line.sync {} }
    /// One after the other, in the order it was asked for.
    private static let line = DispatchQueue(label: "santiago.kept-trip", qos: .userInitiated)
}
