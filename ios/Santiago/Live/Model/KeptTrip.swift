import Foundation

/// The followed journey as it is kept on the device, for when iOS (or the traveller) ends the app on the way: it is offered again, and its
/// alarms stay until they have answered.
nonisolated struct KeptTrip: Codable, Sendable, Equatable {
    var journey: SharedJourney
    /// When it is over (Unix seconds).
    var end: Double
    /// The trip it is for, to plan on from; nil in one kept before there was this.
    var trip: FollowedTrip?
    /// All of it as it was followed, with the lines of its walks: it goes on with that, also without a network; nil in one kept before there was this.
    var plan: KeptJourney?

    static let key = "santiago.followed"

    /// Worth going on with.
    func isUnderWay(now: Double) -> Bool { now < end }

    init(journey: SharedJourney, end: Double, trip: FollowedTrip? = nil, plan: KeptJourney? = nil) { (self.journey, self.end, self.trip, self.plan) = (journey, end, trip, plan) }
    init?(_ defaults: UserDefaults) {
        guard let data = defaults.data(forKey: Self.key), let k = try? JSONDecoder().decode(KeptTrip.self, from: data) else { return nil }
        self = k
    }
    func keep(_ defaults: UserDefaults) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
    static func forget(_ defaults: UserDefaults) { defaults.removeObject(forKey: key) }
}
