import Foundation
import Observation

/// The trips kept for fare suggestions and the travel profile (src/pricing-history.ts), on the device. Trips are kept only
/// while the Fare optimizer add-on is on and its Trip history switch too (`keeping`); what is kept stays when it is off,
/// and Settings can clear it then.
@Observable
final class FareStore {
    static let tripsKey = "santiago.pricing.trips.v1"
    static let profileKey = "santiago.pricing.profile.v1"

    @ObservationIgnored private var _trips: [FareTrip]?
    @ObservationIgnored private var _profile: FareProfile?
    var trips: [FareTrip] {
        access(keyPath: \.trips)
        return loadTrips()
    }
    var profile: FareProfile {
        access(keyPath: \.profile)
        return loadProfile()
    }
    /// Says whether trips are kept now; the app sets it (add-on on and Trip history on).
    @ObservationIgnored var keeping: () -> Bool = { false }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if PerfFlags.useOld {
            _ = loadTrips()
            _ = loadProfile()
        }
    }

    private func loadTrips() -> [FareTrip] {
        if let _trips { return _trips }
        let loaded = defaults.data(forKey: Self.tripsKey).flatMap { try? JSONDecoder().decode([FareTrip].self, from: $0) } ?? []
        _trips = loaded
        return loaded
    }

    private func loadProfile() -> FareProfile {
        if let _profile { return _profile }
        let loaded = (defaults.data(forKey: Self.profileKey).flatMap { try? JSONDecoder().decode(FareProfile.self, from: $0) } ?? FareProfile()).cleaned()
        _profile = loaded
        return loaded
    }

    private func setTrips(_ new: [FareTrip]) {
        withMutation(keyPath: \.trips) { _trips = new }
    }

    private func mutateTrips(_ body: (inout [FareTrip]) -> Void) {
        var current = loadTrips()
        body(&current)
        withMutation(keyPath: \.trips) { _trips = current }
    }

    enum Outcome: Equatable { case saved, duplicate, updated, unavailable }

    // MARK: Profile

    /// Saves the travel profile (while trips are kept); false when it is not kept now.
    @discardableResult
    func setProfile(_ new: FareProfile) -> Bool {
        guard keeping() else { return false }
        let cleaned = new.cleaned()
        withMutation(keyPath: \.profile) { _profile = cleaned }
        saveProfile()
        return true
    }

    /// The Half Fare Travelcard switch: the price a journey shows. It works whether or not trips are kept.
    func setHalfFare(_ on: Bool) {
        var current = loadProfile()
        current.hasHalfFare = on
        withMutation(keyPath: \.profile) { _profile = current }
        saveProfile()
    }

    // MARK: Trips

    /// The id of a trip: where from and to, when, and what it is made of (`signature`: its legs, as the journey says).
    nonisolated static func tripID(from: String, to: String, departure: Date, signature: String = "") -> String {
        [from, to, SwissDate.iso(departure), signature].joined(separator: "|")
    }

    func findConfirmed(id: String) -> FareTrip? { keeping() ? trips.first { $0.id == id } : nil }

    /// Keeps a trip with the prices paid (CHF, nil = not known).
    @discardableResult
    func confirm(from: String, to: String, departure: Date, signature: String = "", fare: Double?, halfFare: Double?) -> Outcome {
        guard keeping(), !from.trimmingCharacters(in: .whitespaces).isEmpty, !to.trimmingCharacters(in: .whitespaces).isEmpty else { return .unavailable }
        let id = Self.tripID(from: from, to: to, departure: departure, signature: signature)
        let fare = Self.valid(fare), halfFare = Self.valid(halfFare)
        let current = loadTrips()
        if let i = current.firstIndex(where: { $0.id == id }) {
            if current[i].fare == fare, current[i].halfFare == halfFare { return .duplicate }
            mutateTrips {
                $0[i].fare = fare
                $0[i].halfFare = halfFare
            }
            saveTrips()
            return .updated
        }
        let trip = FareTrip(id: id, from: from, to: to, date: SwissDate.key(departure), departure: SwissDate.iso(departure), fare: fare, halfFare: halfFare)
        mutateTrips { $0.insert(trip, at: 0) }
        saveTrips()
        return .saved
    }

    /// The prices of the latest trip already taken on this route (the journey shows them while it has no live price).
    func routeFare(from: String, to: String, now: Date = AppClock.now) -> (TicketFare, date: String)? {
        guard keeping() else { return nil }
        let origin = FareRecommender.normalized(from), destination = FareRecommender.normalized(to)
        let today = SwissDate.key(now)
        var best: (fare: TicketFare, date: String, departure: Date)?
        for trip in trips where trip.date <= today && (trip.departureDate ?? .distantPast) <= now {
            guard FareRecommender.normalized(trip.from) == origin, FareRecommender.normalized(trip.to) == destination else { continue }
            let (fare, half) = (Self.valid(trip.fare), Self.valid(trip.halfFare))
            guard fare != nil || half != nil else { continue }
            let departure = trip.departureDate ?? .distantPast
            if let b = best, b.date > trip.date || (b.date == trip.date && b.departure >= departure) { continue }
            best = (TicketFare(fare: fare, halfFare: half), trip.date, departure)
        }
        return best.map { ($0.fare, $0.date) }
    }

    @discardableResult
    func update(id: String, fare: Double?, halfFare: Double?) -> Bool {
        guard keeping(), let i = loadTrips().firstIndex(where: { $0.id == id }) else { return false }
        mutateTrips {
            $0[i].fare = Self.valid(fare)
            $0[i].halfFare = Self.valid(halfFare)
        }
        saveTrips()
        return true
    }

    func remove(id: String) { mutateTrips { $0.removeAll { $0.id == id } }; saveTrips() }
    func clear() { setTrips([]); saveTrips() }

    /// What the suggestions say for the trips kept.
    func recommendation(now: Date = AppClock.now) -> FareRecommendation {
        FareRecommender.recommend(from: trips, profile: profile, now: now)
    }

    // MARK: Developer options

    var hasDummy: Bool { trips.contains { $0.dummy == true } }

    /// Weekday Bern ↔ Zürich commutes of the past four weeks, marked so they can be removed again; your own trips stay.
    func setDummy(_ on: Bool, now: Date = AppClock.now) {
        let own = loadTrips().filter { $0.dummy != true }
        setTrips((on ? own + Self.dummyTrips(now: now) : own).sorted { ($0.departure ?? "") > ($1.departure ?? "") })
        saveTrips()
    }

    nonisolated static func dummyTrips(now: Date) -> [FareTrip] {
        let cal = SwissDate.calendar
        var out: [FareTrip] = []
        for back in 1...28 {
            guard let day = cal.date(byAdding: .day, value: -back, to: now), !cal.isDateInWeekend(day) else { continue }
            for (hour, from, to) in [(17, "Zürich HB", "Bern"), (7, "Bern", "Zürich HB")] {
                guard let at = cal.date(bySettingHour: hour, minute: 32, second: 0, of: day) else { continue }
                let iso = SwissDate.iso(at)
                out.append(FareTrip(id: "[\"\(from)\",\"\(to)\",\"\(iso)\"]", from: from, to: to, date: SwissDate.key(at), departure: iso,
                                    fare: 56, halfFare: 28, dummy: true))
            }
        }
        return out
    }

    // MARK: Saving

    nonisolated static func valid(_ v: Double?) -> Double? { v.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } }

    private func saveTrips() {
        if trips.isEmpty { defaults.removeObject(forKey: Self.tripsKey); return }
        if let data = try? JSONEncoder().encode(trips) { defaults.set(data, forKey: Self.tripsKey) }
    }

    private func saveProfile() {
        if let data = try? JSONEncoder().encode(profile) { defaults.set(data, forKey: Self.profileKey) }
    }
}
