import CoreLocation
import Foundation
import os

/// The followed journey as it is kept on the device, for when iOS (or the traveller) ends the app on the way: its alarms and live times survive a restart.
nonisolated struct KeptTrip: Codable, Sendable, Equatable {
    var journey: SharedJourney
    /// When it is over (Unix seconds).
    var end: Double
    /// The trip it is for, to plan on from; nil in one kept before there was this.
    var trip: FollowedTrip?
    /// The time that was asked for, for the others of its trip; nil in one kept before there was this.
    var asked: JourneyTimeQuery?
    /// All of it as it was followed, with the lines of its walks: it goes on with that, also without a network; nil in one kept before there was this.
    var plan: KeptJourney?
    /// What the rules knew of it (`TripFollower.kept`). It changes all along the way, and is kept by itself.
    var known: String?

    static let key = "santiago.followed", knownKey = "santiago.followed.known"
    private enum CodingKeys: CodingKey { case journey, end, trip, asked, plan }

    /// Worth going on with.
    func isUnderWay(now: Double) -> Bool {
        now < end
    }

    /// They are clearly somewhere else: a fix of this moment, exact, and far from all of the way. (Nobody waits for one: without it the journey goes on.)
    func elsewhere(_ fix: CLLocation?, at date: Date) -> Bool {
        guard let fix, Self.isGood(fix, at: date), let t = plan?.timeline(to: journey.to.title) else { return false }
        let distances = TripLayout(t).steps.compactMap { $0.line.project(fix.coordinate)?.d }
        return !distances.isEmpty && distances.allSatisfy { $0 > 3000 }
    }

    /// Good enough to say so. (By Wi-Fi alone a place can be kilometres off, and is called exact to 60 m or so.)
    static func isGood(_ fix: CLLocation,
                       at date: Date) -> Bool
    {
        (0 ... 50)
            .contains(fix.horizontalAccuracy) && abs(fix.timestamp.timeIntervalSince(date)) <= 30
    }

    /// Whether they are on the trip that went on by itself: one fix on its way says yes, but only two that agree, some seconds apart, say no.
    struct Check: Sendable {
        enum Answer { case onIt, elsewhere, open }
        static let apartS = 5.0
        let kept: KeptTrip
        private var away: CLLocation?

        init(_ kept: KeptTrip) {
            self.kept = kept
        }
        /// - Parameter isAway: what `elsewhere` says of `fix`
        mutating func take(_ fix: CLLocation, isAway: Bool) -> Answer {
            guard isAway else { return .onIt }
            guard let first = away else { away = fix; return .open }
            let s = fix.timestamp.timeIntervalSince(first.timestamp)
            guard s >= Self.apartS else { return .open }
            // (they may be on the move there, but no faster than a train)
            if fix.distance(from: first) <= first.horizontalAccuracy + fix
                .horizontalAccuracy + 60 * s { return .elsewhere }
            away = fix
            return .open
        }
    }

    init(
        journey: SharedJourney,
        end: Double,
        trip: FollowedTrip? = nil,
        asked: JourneyTimeQuery? = nil,
        plan: KeptJourney? = nil
    ) {
        (self.journey, self.end, self.trip, self.asked, self.plan) = (journey, end, trip, asked, plan)
    }
    /// What is there, with all that was still to be written.
    init?(_ defaults: UserDefaults) {
        Self.line.sync {}
        let made = Self.made.withLock { $0[ObjectIdentifier(defaults)] }
        guard let data = made?.data ?? defaults.data(forKey: Self.key),
              let k = try? JSONDecoder().decode(
                  KeptTrip.self,
                  from: data
              ) else { return nil }
        self = k
        known = made.map(\.known) ?? defaults.string(forKey: Self.knownKey)
    }
    func keep(_ defaults: UserDefaults) {
        Self.keep(defaults) { self }
    }
    /// Makes it away from the main thread: with a long journey that takes some milliseconds, and it happens all along the way.
    ///
    /// Written it is on the main thread, always. `UserDefaults` tells SwiftUI of each change there and then (`@AppStorage`), and SwiftUI waits for its own lock,
    /// which the main thread holds while the app goes to the background. `settle` waited there for this line: neither ever went on, and iOS ended the app.
    static func keep(_ defaults: UserDefaults, _ make: @escaping @Sendable () -> KeptTrip) {
        note(defaults) {
            let k = make()
            return (try? JSONEncoder().encode(k), k.known)
        }
    }
    /// The rules know something else of it, and nothing else has changed.
    static func keep(_ defaults: UserDefaults, known: String?) {
        note(defaults) { (nil, known) }
    }
    private static func note(_ defaults: UserDefaults, _ make: @escaping @Sendable () -> (
        data: Data?,
        known: String?
    )) {
        let to = Made(defaults: defaults, data: nil, known: nil)
        line.async {
            let (data, known) = make()
            made.withLock { m in
                let id = ObjectIdentifier(to.defaults)
                m[id] = Made(defaults: to.defaults, data: data ?? m[id]?.data, known: known)
            }
            DispatchQueue.main.async { write() }
        }
    }
    @MainActor static func forget(_ defaults: UserDefaults) {
        line.sync {}
        let id = ObjectIdentifier(defaults)
        made.withLock { $0[id] = nil }
        for key in [key, knownKey] { defaults.removeObject(forKey: key) }
    }
    /// Waits until all is made, and writes it: the app may be ended from now on.
    @MainActor static func settle() {
        line.sync {}
        write()
    }
    @MainActor private static func write() {
        let all = made.withLock { m in
            defer { m = [:] }
            return m
        }
        for m in all.values { // (not within the lock: whoever hears of it may ask for it)
            if let data = m.data { m.defaults.set(data, forKey: key) }
            if m.defaults.string(forKey: knownKey) != m.known { m.defaults.set(m.known, forKey: knownKey) }
        }
    }

    /// One after the other, in the order it was asked for. The main thread waits for it, so nothing on it may wait for the main thread or tell anybody anything.
    private static let line = DispatchQueue(label: "santiago.kept-trip", qos: .userInitiated)
    /// The last one made for each place it is kept in, until it is written.
    private static let made = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Made]())
    private struct Made: @unchecked Sendable { // (`UserDefaults` is safe from any thread, only not marked so)
        let defaults: UserDefaults
        /// nil: as it was.
        let data: Data?
        let known: String?
    }
}
