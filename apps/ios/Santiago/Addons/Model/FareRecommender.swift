import Foundation

// The trips and the traveller as this phone keeps them, and what the shared rules (docs/fares.md) say to them: which is cheapest, point-to-point tickets, a
// Half Fare Travelcard with tickets, or a GA. Asked on the phone, never of a server.

/// A trip kept for the fare suggestions.
nonisolated struct FareTrip: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var from: String
    var to: String
    /// The Swiss calendar date, "2026-11-23".
    var date: String
    /// ISO 8601 instant.
    var departure: String?
    var fare: Double?
    var halfFare: Double?
    var dummy: Bool?

    var departureDate: Date? { departure.flatMap(SwissDate.parse) }
}

/// The travelcard a journey's price is shown for.
nonisolated enum Travelcard: String, Encodable, CaseIterable, Identifiable, Sendable {
    case none, halfFare = "half-fare", ga
    var id: String { rawValue }
}

/// The travel profile (Half Fare, age, group …) the suggestions are worked out for.
nonisolated struct FareProfile: Codable, Equatable, Sendable {
    struct Saver: Codable, Equatable, Sendable { var full: Double?; var half: Double? }
    var age: Int?
    var months: Int?
    var groupSize: Int?
    var hasHalfFare: Bool?
    /// (true or not there; with it `hasHalfFare` is false, which is what an older version of the app reads)
    var hasGA: Bool?
    var covered: Bool?
    var allUnder25: Bool?
    var seniorEligibility: Bool?
    var saver: Saver?

    init() {}

    /// nil: nobody has said which.
    var travelcard: Travelcard? {
        get { hasGA == true ? .ga : hasHalfFare.map { $0 ? .halfFare : .none } }
        set { (hasHalfFare, hasGA) = (newValue.map { $0 == .halfFare }, newValue == .ga ? true : nil) }
    }

    /// Without the numbers that are none, which the form would show again, and could not be saved.
    func cleaned() -> FareProfile {
        func within(_ range: ClosedRange<Int>, _ n: Int?) -> Int? {
            n.flatMap { range.contains($0) ? $0 : nil }
        }
        func price(_ p: Double?) -> Double? {
            FareStore.valid(p).flatMap { $0 > 0 ? $0 : nil }
        }
        var p = self
        (p.age, p.months, p.groupSize) = (within(16 ... 130, age), within(1 ... 12, months), within(1 ... 4, groupSize))
        p.saver = Saver(full: price(saver?.full), half: price(saver?.half))
        if p.saver == Saver() { p.saver = nil }
        return p
    }

    /// One in which a value cannot be read: the others are.
    struct Lossy: Decodable {
        var profile = FareProfile()
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: FareProfile.CodingKeys.self)
            func v<T: Decodable>(_ k: FareProfile.CodingKeys) -> T? {
                try? c.decodeIfPresent(T.self, forKey: k)
            }
            (profile.age, profile.months, profile.groupSize) = (v(.age), v(.months), v(.groupSize))
            (profile.hasHalfFare, profile.covered, profile.allUnder25) = (v(.hasHalfFare), v(.covered), v(.allUnder25))
            (profile.seniorEligibility, profile.saver) = (v(.seniorEligibility), v(.saver))
            profile.hasGA = v(.hasGA)
        }
    }
}

nonisolated enum SwissDate {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }

    /// "2026-11-23" in Swiss time.
    static func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// When the day "2026-11-23" begins in Switzerland.
    static func day(_ key: String) -> Date? {
        let n = key.split(separator: "-").compactMap { Int($0) }
        return n.count == 3 ? calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2])) : nil
    }

    /// Any ISO 8601 instant ("2026-11-23T11:31:00.000Z", "2026-11-23T12:31:00+0100").
    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        let g = DateFormatter()
        g.locale = Locale(identifier: "en_US_POSIX")
        g.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return g.date(from: s)
    }

    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}

/// One way to pay for the travel, with what it costs for the months compared (its words: FareWords.swift).
nonisolated struct FareOffer: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case tickets, buyHalfFare = "buy-half-fare", oneMonthGA = "one-month-ga", annualGA = "annual-ga", monthlyGA = "monthly-ga"
    }
    enum Ticket: String, Codable, Sendable {
        case route = "tickets", halfFareDay = "day-pass", saverDay = "saver-day-pass", friends = "friends-day-pass"
    }
    struct Count: Codable, Hashable, Sendable { var offer: Ticket; var count: Int }

    var kind: Kind
    /// CHF
    var cost: Double
    /// The offer's page on sbb.ch.
    var url: String
    /// Tickets: what is bought on how many days, and whether reduced fares in it are guesses.
    var counts: [Count]?
    var estimated: Bool?
    /// What the Half Fare Travelcard bought for them costs (CHF).
    var card: Int?
    /// A GA: what a month costs (CHF), for how many, and whether it is the one for seniors.
    var price: Int?
    var months: Int?
    var senior: Bool?
    var id: Kind { kind }
}

/// The route travelled on the most days (in either direction), when on more than one.
nonisolated struct RepeatedFareRoute: Codable, Hashable, Sendable {
    var from: String
    var to: String
    var dayCount: Int
    /// SBB's page about travelcards for one route.
    var url: String
}

nonisolated struct FareRecommendation: Codable, Equatable, Sendable {
    /// The cheapest first.
    var ranked: [FareOffer] = []
    var dayCount = 0
    var tripCount = 0
    var repeatedRoute: RepeatedFareRoute?
    var missingCount = 0
    /// CHF, as what the first of `ranked` saves over all the months.
    var monthlySpend = 0.0
    var savings = 0.0
}

nonisolated struct FareSpendingDay: Decodable, Identifiable, Hashable, Sendable {
    var day: Date
    var trips: Int
    /// CHF; nil: a price is missing.
    var amount: Double?
    var id: Date { day }

    private enum CodingKeys: String, CodingKey { case day = "date", trips, amount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let day = try SwissDate.day(c.decode(String.self, forKey: .day))
        else { throw DecodingError.dataCorruptedError(forKey: .day, in: c, debugDescription: "no day") }
        self.day = day
        trips = try c.decode(Int.self, forKey: .trips)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount)
    }
}

/// What a trip cost the last time, and when: "2026-11-23".
nonisolated struct LastFare: Codable, Hashable, Sendable {
    var fare: Double?
    var halfFare: Double?
    var date: String
}

/// The questions about the trips kept. Without the shared rules (`Rules.isThere`) nothing is known.
nonisolated enum FareRecommender {
    private struct Kept: Encodable { var trips: [FareTrip], profile: FareProfile, now: Int64 }
    private struct Way: Encodable { var trips: [FareTrip], from: String, to: String, now: Int64 }

    static func recommend(from trips: [FareTrip], profile: FareProfile = FareProfile(),
                          now: Date = AppClock.now) -> FareRecommendation
    {
        Rules.ask("fares", ["advise": Kept(trips: trips, profile: profile, now: ms(now))]) ?? FareRecommendation()
    }

    /// What the tickets of each of the last 30 days cost at the traveller's rate, the oldest first.
    static func spending(_ trips: [FareTrip], profile: FareProfile, now: Date = AppClock.now) -> [FareSpendingDay] {
        Rules.ask("fares", ["spending": Kept(trips: trips, profile: profile, now: ms(now))]) ?? []
    }

    static func lastPaid(_ trips: [FareTrip], from: String, to: String, now: Date = AppClock.now) -> LastFare? {
        Rules.ask("fares", ["last-paid": Way(trips: trips, from: from, to: to, now: ms(now))])
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
