import Foundation
import Observation

/// The trips kept for fare suggestions and the travel profile (apps/web/src/pricing-history.ts), on the device. Trips are kept only
/// while the Fare optimizer add-on is on and its Trip history switch too (`keeping`); what is kept stays when it is off,
/// and Settings can clear it then.
@Observable
final class FareStore {
    static let tripsKey = "santiago.pricing.trips.v1"
    static let profileKey = "santiago.pricing.profile.v1"

    private(set) var trips: [FareTrip]
    private(set) var profile: FareProfile
    /// Says whether trips are kept now; the app sets it (add-on on and Trip history on).
    @ObservationIgnored var keeping: () -> Bool = { false }
    private let defaults: UserDefaults
    /// The trips taken out one by one since the last clearing, by their ids.
    @ObservationIgnored private var canComeBack: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        trips = Stored.readBare(FareTrip.self, defaults: defaults, key: Self.tripsKey).filter { Self.counts($0) }
        profile = Self.readProfile(defaults).cleaned()
    }

    enum Outcome: Equatable { case saved, duplicate, updated, unavailable }

    // MARK: Profile

    /// Saves the travel profile (while trips are kept); false when it is not kept now.
    @discardableResult
    func setProfile(_ new: FareProfile) -> Bool {
        guard keeping() else { return false }
        profile = new.cleaned()
        saveProfile()
        return true
    }

    /// The travelcard: the price a journey shows. It works whether or not trips are kept. nil: nobody has said which.
    func setTravelcard(_ card: Travelcard?) {
        profile.travelcard = card
        saveProfile()
    }

    // MARK: Trips

    /// The id of a trip: where from and to, when, and what it is made of (`signature`: its legs, as the journey says).
    nonisolated static func tripID(from: String, to: String, departure: Date, signature: String = "") -> String {
        [from, to, SwissDate.iso(departure), signature].joined(separator: "|")
    }

    func findConfirmed(id: String) -> FareTrip? {
        keeping() ? trips.first { $0.id == id } : nil
    }

    /// Keeps a trip with the prices paid (CHF, nil = not known).
    @discardableResult
    func confirm(from: String, to: String, departure: Date, signature: String = "", fare: Double?,
                 halfFare: Double?) -> Outcome
    {
        guard keeping(), !from.trimmingCharacters(in: .whitespaces).isEmpty,
              !to.trimmingCharacters(in: .whitespaces).isEmpty else { return .unavailable }
        let id = Self.tripID(from: from, to: to, departure: departure, signature: signature)
        let fare = Self.valid(fare), halfFare = Self.valid(halfFare)
        if let i = trips.firstIndex(where: { $0.id == id }) {
            if trips[i].fare == fare, trips[i].halfFare == halfFare { return .duplicate }
            trips[i].fare = fare
            trips[i].halfFare = halfFare
            saveTrips()
            return .updated
        }
        let trip = FareTrip(
            id: id,
            from: from,
            to: to,
            date: SwissDate.key(departure),
            departure: SwissDate.iso(departure),
            fare: fare,
            halfFare: halfFare
        )
        trips.insert(trip, at: 0)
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
            guard FareRecommender.normalized(trip.from) == origin,
                  FareRecommender.normalized(trip.to) == destination else { continue }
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
        guard keeping(), let i = trips.firstIndex(where: { $0.id == id }) else { return false }
        trips[i].fare = Self.valid(fare)
        trips[i].halfFare = Self.valid(halfFare)
        saveTrips()
        return true
    }

    /// The trip taken out and where it stood, for `restore`.
    @discardableResult
    func remove(id: String) -> (trip: FareTrip, at: Int)? {
        guard let i = trips.firstIndex(where: { $0.id == id }) else { return nil }
        canComeBack.insert(id)
        defer { saveTrips() }
        return (trips.remove(at: i), i)
    }

    /// "Undo". A trip that was kept again meanwhile stays as it is; nothing comes back once all were cleared, nor while none are kept.
    func restore(_ gone: (trip: FareTrip, at: Int)) {
        guard keeping(), canComeBack.remove(gone.trip.id) != nil,
              !trips.contains(where: { $0.id == gone.trip.id }) else { return }
        trips.insert(gone.trip, at: min(gone.at, trips.count))
        saveTrips()
    }

    func clear() {
        (trips, canComeBack) = ([], [])
        saveTrips()
        // (and what was put aside; of a profile only what could be read stays, or the next start would put it aside again)
        if defaults.object(forKey: Stored.damaged(Self.profileKey)) != nil { saveProfile() }
        for key in [Self.tripsKey, Self.profileKey] { defaults.removeObject(forKey: Stored.damaged(key)) }
    }

    /// What the suggestions say for the trips kept.
    func recommendation(now: Date = AppClock.now) -> FareRecommendation {
        FareRecommender.recommend(from: trips, profile: profile, now: now)
    }

    // MARK: Developer options

    /// Without the tools that make them, and take them out again, the dummy trips are none of yours.
    nonisolated static func counts(_ trip: FareTrip,
                                   tools: Bool = TestingTools.areIn) -> Bool
    {
        tools || trip.dummy != true
    }

    var hasDummy: Bool { trips.contains { $0.dummy == true } }

    /// Weekday Bern ↔ Zürich commutes of the past four weeks, marked so they can be removed again; your own trips stay.
    func setDummy(_ on: Bool, now: Date = AppClock.now) {
        let own = trips.filter { $0.dummy != true }
        trips = (on ? own + Self.dummyTrips(now: now) : own).sorted { ($0.departure ?? "") > ($1.departure ?? "") }
        saveTrips()
    }

    nonisolated static func dummyTrips(now: Date) -> [FareTrip] {
        let cal = SwissDate.calendar
        var out: [FareTrip] = []
        for back in 1 ... 28 {
            guard let day = cal.date(byAdding: .day, value: -back, to: now), !cal.isDateInWeekend(day) else { continue }
            for (hour, from, to) in [(17, "Zürich HB", "Bern"), (7, "Bern", "Zürich HB")] {
                guard let at = cal.date(bySettingHour: hour, minute: 32, second: 0, of: day) else { continue }
                let iso = SwissDate.iso(at)
                out.append(FareTrip(
                    id: "[\"\(from)\",\"\(to)\",\"\(iso)\"]",
                    from: from,
                    to: to,
                    date: SwissDate.key(at),
                    departure: iso,
                    fare: 56,
                    halfFare: 28,
                    dummy: true
                ))
            }
        }
        return out
    }

    // MARK: Saving

    nonisolated static func valid(_ v: Double?) -> Double? {
        v.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// What of it can be read; where that is not all, it is put aside as it was.
    private static func readProfile(_ defaults: UserDefaults) -> FareProfile {
        guard let data = defaults.data(forKey: profileKey) else { return FareProfile() }
        if let whole = try? JSONDecoder().decode(FareProfile.self, from: data) { return whole }
        defaults.set(data, forKey: Stored.damaged(profileKey))
        return (try? JSONDecoder().decode(FareProfile.Lossy.self, from: data))?.profile ?? FareProfile()
    }

    private func saveTrips() {
        if trips.isEmpty { defaults.removeObject(forKey: Self.tripsKey); return }
        if let data = try? JSONEncoder().encode(trips) { defaults.set(data, forKey: Self.tripsKey) }
    }

    private func saveProfile() {
        if let data = try? JSONEncoder().encode(profile) { defaults.set(data, forKey: Self.profileKey) }
    }
}
