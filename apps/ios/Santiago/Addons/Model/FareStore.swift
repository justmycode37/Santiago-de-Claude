import Foundation
import Observation

/// The public stops, lines and schedule of a journey, without private endpoints.
nonisolated struct FareSubject: Encodable, Equatable, Sendable {
    var from: String, to: String, departure: String, rides: [[String?]]

    var id: String? {
        struct Identity: Decodable { var id: String }
        return Rules.ask(.fares, ["identify": self], as: Identity.self)?.id
    }
}

/// The fare ledger is local. Rust reads the stored bytes, applies one action and returns
/// the new display values and the exact records to write.
@Observable
final class FareStore {
    static let tripsKey = "santiago.pricing.trips.v1"
    static let profileKey = "santiago.pricing.profile.v1"

    private(set) var trips: [FareTrip] = []
    private(set) var profile = FareProfile()
    private(set) var hasDummy = false
    @ObservationIgnored var keeping: () -> Bool = { false }
    @ObservationIgnored private var undo: [String] = []
    private let defaults: UserDefaults
    private let tools: Bool

    init(defaults: UserDefaults = .standard, tools: Bool = TestingTools.areIn) {
        self.defaults = defaults
        self.tools = tools
        apply(Action(op: "read"))
    }

    nonisolated enum Outcome: String, Decodable { case saved, duplicate, updated, unavailable }
    private nonisolated struct Action: Encodable {
        var op: String
        var value: FareProfile?
        var card: Travelcard?
        var trip: FareSubject?
        var prices: FareQuote?
        var id: String?
        var removed: String?
        var on: Bool?
        var now: Int64?
    }
    private nonisolated struct Request: Encodable {
        var trips: String?, profile: String?, keeping: Bool, tools: Bool, undo: [String], action: Action
    }
    private nonisolated struct Reply: Decodable {
        struct Write: Decodable {
            enum Target: String, Decodable { case trips, profile }
            var target: Target, data: String?
        }
        var trips: [FareTrip], profile: FareProfile, card: Travelcard?, hasDummy: Bool
        var outcome: Outcome, found: FareTrip?, removed: String?, undo: [String]
        var writes: [Write], damagedTrips: Bool, damagedProfile: Bool, clearDamage: Bool
    }

    private func ask(_ action: Action) -> Reply? {
        func raw(_ key: String) -> String? {
            defaults.data(forKey: key).map { String(decoding: $0, as: UTF8.self) }
        }
        let request = Request(trips: raw(Self.tripsKey), profile: raw(Self.profileKey),
                              keeping: keeping(), tools: tools, undo: undo, action: action)
        return Rules.ask(.fares, ["ledger": request])
    }

    @discardableResult
    private func apply(_ action: Action) -> Reply? {
        guard let result = ask(action) else { return nil }
        for (key, damaged) in [(Self.tripsKey, result.damagedTrips), (Self.profileKey, result.damagedProfile)] {
            if damaged, !result.clearDamage, let original = defaults.data(forKey: key) {
                defaults.set(original, forKey: Stored.damaged(key))
            }
        }
        for write in result.writes {
            let key = write.target == .trips ? Self.tripsKey : Self.profileKey
            if let text = write.data { defaults.set(Data(text.utf8), forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        if result.clearDamage {
            for key in [Self.tripsKey, Self.profileKey] { defaults.removeObject(forKey: Stored.damaged(key)) }
        }
        trips = result.trips
        profile = result.profile
        profile.travelcard = result.card
        hasDummy = result.hasDummy
        undo = result.undo
        return result
    }

    @discardableResult
    func setProfile(_ new: FareProfile) -> Bool {
        apply(Action(op: "profile", value: new)) != nil
    }

    func setTravelcard(_ card: Travelcard?) {
        apply(Action(op: "card", card: card))
    }

    func findConfirmed(id: String) -> FareTrip? {
        // Observe changes to the ledger when a sheet remains open.
        _ = trips
        return ask(Action(op: "find", id: id))?.found
    }

    @discardableResult
    func confirm(_ trip: FareSubject, fare: Double?, halfFare: Double?) -> Outcome {
        let prices = FareQuote(full: fare, halfFare: halfFare)
        return apply(Action(op: "confirm", trip: trip, prices: prices))?.outcome ?? .unavailable
    }

    func routeFare(from: String, to: String, now: Date = AppClock.now) -> LastFare? {
        keeping() ? FareRecommender.lastPaid(trips, from: from, to: to, now: now) : nil
    }

    @discardableResult
    func update(id: String, fare: Double?, halfFare: Double?) -> Bool {
        apply(Action(op: "update", prices: FareQuote(full: fare, halfFare: halfFare), id: id)) != nil
    }

    @discardableResult
    func remove(id: String) -> String? {
        apply(Action(op: "remove", id: id))?.removed
    }

    func restore(_ gone: String) {
        apply(Action(op: "restore", removed: gone))
    }

    func clear() {
        apply(Action(op: "clear"))
    }

    func recommendation(now: Date = AppClock.now) -> FareRecommendation {
        FareRecommender.recommend(from: trips, profile: profile, now: now)
    }

    func setDummy(_ on: Bool, now: Date = AppClock.now) {
        apply(Action(op: "dummy", on: on, now: Int64((now.timeIntervalSince1970 * 1000).rounded())))
    }
}
