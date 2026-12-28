import Foundation

// The fare suggestions (apps/web/src/extensions/fares/pricing-panel.ts `recommendFromHistory`): from the trips the traveller
// confirmed in the last 30 days, which is cheapest — point-to-point tickets, a Half Fare Travelcard with tickets, or a GA.
// Prices are the SBB tariff of 2026 and of 2026-12-13 on; they are estimates and the screen says to check with SBB.

nonisolated struct TicketFare: Codable, Hashable, Sendable {
    var fare: Double?
    var halfFare: Double?
}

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

/// The travel profile (Half Fare, age, group …) the suggestions are worked out for.
/// The travelcard a journey's price is shown for.
nonisolated enum Travelcard: String, CaseIterable, Identifiable, Sendable {
    case none, halfFare, ga
    var id: String { rawValue }
}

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

    /// Values that are not valid are left out (as the web app's `cleanProfile`).
    func cleaned() -> FareProfile {
        var p = FareProfile()
        if let a = age, (16 ... 130).contains(a) { p.age = a }
        if let m = months, (1 ... 12).contains(m) { p.months = m }
        if let g = groupSize, (1 ... 4).contains(g) { p.groupSize = g }
        p.hasHalfFare = hasHalfFare; p.hasGA = hasGA; p.covered = covered; p.allUnder25 = allUnder25; p
            .seniorEligibility = seniorEligibility
        let full = saver?.full.flatMap { $0 > 0 ? $0 : nil }, half = saver?.half.flatMap { $0 > 0 ? $0 : nil }
        if full != nil || half != nil { p.saver = Saver(full: full, half: half) }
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

/// One complete travel day: what its tickets cost, in CHF.
nonisolated struct FareDay: Sendable {
    var fare: Double?
    var halfFare: Double?
    /// halfFare has trips in it without a reduced fare of their own, counted at half the full fare.
    var estimatedHalfFare = false
    var groupSize: Int?
    var allUnder25: Bool?
}

/// One way to pay for the travel, with what it costs for the months compared.
nonisolated struct FareOffer: Identifiable, Hashable, Sendable {
    enum Ticket: String, Sendable { case route = "route tickets", halfFareDay = "Half Fare Day Pass", saverDay = "Saver Day Pass"
        case friends = "Friends Day Pass for Youth (CHF 80 per group, shared equally)"
    }
    struct Count: Hashable, Sendable { var ticket: Ticket; var count: Int }
    enum Basis: Hashable, Sendable {
        /// Tickets day by day, with the travelcard bought for them (CHF), quoted day passes, and reduced fares that are guesses.
        case tickets([Count], card: Int?, saver: Bool, estimated: Bool)
        case month(price: Int)
        case yearUpfront(months: Int)
        case monthly(price: Int, months: Int)
    }
    enum Kind: String,
        Sendable
    { case tickets, buyHalfFare = "buy-half-fare", oneMonthGA = "one-month-ga", annualGA = "annual-ga",
           monthlyGA = "monthly-ga"
    }
    var kind: Kind
    var label: String
    /// CHF
    var cost: Double
    /// What it is made of (`detail` puts it into words, Fares/FareWords.swift).
    var basis: Basis
    /// The offer's page on sbb.ch.
    var url: String
    var id: String { kind.rawValue }
}

/// The route travelled on the most days (in either direction), when on more than one.
nonisolated struct RepeatedFareRoute: Hashable, Sendable {
    var from: String
    var to: String
    var dayCount: Int
}

nonisolated struct FareRecommendation: Sendable {
    var ranked: [FareOffer] = []
    var dayCount = 0
    var tripCount = 0
    var repeatedRoute: RepeatedFareRoute?
    var missingCount = 0
    var monthlySpend = 0.0
}

nonisolated struct FareSpendingDay: Identifiable, Hashable, Sendable {
    var day: Date
    var trips: Int
    /// CHF
    var amount: Double?
    var id: Date { day }
}

nonisolated enum FareRecommender {
    static let offers = (
        tickets: "https://www.sbb.ch/en/tickets-offers/tickets.html",
        halfFare: "https://www.sbb.ch/en/offers/half-fare-travelcard",
        regularDay: "https://www.sbb.ch/en/offers/day-pass-for-the-half-fare-travelcard",
        saverDay: "https://www.sbb.ch/en/offers/saver-day-pass",
        friends: "https://www.sbb.ch/en/offers/friends-day-pass-youth",
        month: "https://www.sbb.ch/en/offers/ga-1-month",
        ga: "https://www.sbb.ch/en/offers/ga-travelcard",
        seniorGA: "https://www.sbb.ch/en/offers/ga-travelcard-senior"
    )
    static let regionalURL = "https://www.sbb.ch/en/offers/point-to-point-modular-regional-travelcards"

    private struct DailyOptions {
        var age: Double
        var covered: Bool
        var halfFare: Bool
        var saver: FareProfile.Saver?
        var dayPassPrice: Double
    }

    static func isFare(_ amount: Double?) -> Bool {
        amount.map { $0.isFinite && $0 >= 0 } ?? false
    }

    /// A day's fare at the rate: the reduced fare where it is known, else half the full fare.
    static func routeTicketFare(fare: Double?, halfFare: Double?, reduced: Bool) -> Double {
        if !reduced { return fare ?? .nan }
        if isFare(halfFare) { return halfFare! }
        return (fare ?? .nan) / 2
    }

    private static func bestDailyFare(_ day: FareDay,
                                      _ o: DailyOptions) -> (cost: Double, ticket: FareOffer.Ticket, url: String)
    {
        var choices = [(
            cost: routeTicketFare(fare: day.fare, halfFare: day.halfFare, reduced: o.halfFare),
            ticket: FareOffer.Ticket.route,
            url: offers.tickets
        )]
        if o.covered {
            if o.halfFare, isFare(o.dayPassPrice) { choices.append((o.dayPassPrice, .halfFareDay, offers.regularDay)) }
            let saverPrice = o.halfFare ? o.saver?.half : o.saver?.full
            if isFare(saverPrice), saverPrice! > 0 { choices.append((saverPrice!, .saverDay, offers.saverDay)) }
            if o.age < 25, day.allUnder25 == true, let g = day.groupSize, [2, 3, 4].contains(g) {
                choices.append((80 / Double(g), .friends, offers.friends))
            }
        }
        return choices.reduce(choices[0]) { $1.cost < $0.cost ? $1 : $0 }
    }

    private static func compareTickets(_ days: [FareDay], months: Int, _ options: DailyOptions,
                                       cardCost: Double = 0) -> FareOffer
    {
        var total = 0.0
        var usingEstimatedHalfFare = false
        var counts: [FareOffer.Count] = []
        var links = Set<String>()
        for day in days {
            let best = bestDailyFare(day, options)
            total += best.cost
            if let i = counts.firstIndex(where: { $0.ticket == best.ticket }) { counts[i].count += 1 }
            else { counts.append(.init(
                ticket: best.ticket,
                count: 1
            )) }
            links.insert(best.url)
            if options.halfFare, best.url == offers.tickets,
               !isFare(day.halfFare) || day.estimatedHalfFare { usingEstimatedHalfFare = true }
        }
        let ticketLabel: String
        switch counts.count == 1 ? counts[0].ticket : nil {
        case .route: ticketLabel = "Point-to-point tickets"
        case .halfFareDay: ticketLabel = "Half Fare Day Pass"
        case .saverDay: ticketLabel = "Saver Day Pass"
        case .friends: ticketLabel = "Friends Day Pass for Youth"
        case nil: ticketLabel = "A mix of tickets and day passes"
        }
        return FareOffer(kind: cardCost > 0 ? .buyHalfFare : .tickets,
                         label: cardCost > 0 ? "Half Fare Travelcard + tickets" : ticketLabel,
                         cost: ((total * Double(months) + cardCost) * 100).rounded() / 100,
                         basis: .tickets(
                             counts.map { .init(ticket: $0.ticket, count: $0.count * months) },
                             card: cardCost > 0 ? Int(cardCost) : nil,
                             saver: links.contains(offers.saverDay),
                             estimated: usingEstimatedHalfFare
                         ),
                         url: cardCost > 0 ? offers.halfFare : links.count == 1 ? links.first! : offers.tickets)
    }

    /// Personal second-class costs in CHF for `months`. Each day is one complete travel day of a typical month.
    static func recommend(
        days: [FareDay],
        months: Int = 1,
        age: Int? = nil,
        hasHalfFare: Bool = false,
        saver: FareProfile.Saver? = nil,
        date: String? = nil,
        covered: Bool = false,
        seniorEligibility: Bool? = nil
    ) -> [FareOffer] {
        guard (1 ... 12).contains(months) else { return [] }
        let priced = days.filter { isFare($0.fare) || (hasHalfFare && isFare($0.halfFare)) }
        guard !priced.isEmpty else { return [] }
        let knownAge = age.map { (16 ... 130).contains($0) } ?? false
        let newTariff = (date ?? "") >= "2026-12-13"
        let options = DailyOptions(
            age: knownAge ? Double(age!) : .infinity,
            covered: covered,
            halfFare: hasHalfFare,
            saver: saver,
            dayPassPrice: newTariff ? 81 : 78
        )
        var results = [compareTickets(priced, months: months, options)]
        if !hasHalfFare, knownAge {
            let price: Double = age! < 25 ? 120 : newTariff ? 195 : 190
            var withCard = options
            withCard.halfFare = true
            results.append(compareTickets(priced, months: months, withCard, cardCost: price))
        }
        if covered, knownAge, let age {
            let monthPrice: Double = age < 25 ? (newTariff ? 310 : 295) : (newTariff ? 465 : 440)
            results.append(FareOffer(
                kind: .oneMonthGA,
                label: "1-month GA Travelcard",
                cost: monthPrice * Double(months),
                basis: .month(price: Int(monthPrice)),
                url: offers.month
            ))
            if age != 64 || seniorEligibility != nil {
                let senior = age >= 65 || (age == 64 && seniorEligibility == true)
                let (year, monthly): (Double, Double)
                if newTariff {
                    (year, monthly) = senior ? (3260, 295) : age < 25 ? (2875, 265) : age == 25 ? (3535, 315) : (
                        4095,
                        365
                    )
                } else {
                    (year, monthly) = senior ? (3040, 275) : age < 25 ? (2780, 260) : age == 25 ? (3495, 310) : (
                        3995,
                        355
                    )
                }
                let name = senior ? "GA Travelcard for Seniors" : "GA Travelcard"
                let url = senior ? offers.seniorGA : offers.ga
                results.append(FareOffer(kind: .annualGA, label: "\(name), annual payment", cost: year,
                                         basis: .yearUpfront(months: months), url: url))
                let billed = max(6, months)
                results.append(FareOffer(
                    kind: .monthlyGA,
                    label: "\(name), monthly payment",
                    cost: monthly * Double(billed),
                    basis: .monthly(price: Int(monthly), months: billed),
                    url: url
                ))
            }
        }
        return results.sorted { $0.cost < $1.cost }
    }

    /// Costs from the complete travel days of the last 30 Swiss calendar dates.
    static func recommend(from trips: [FareTrip], profile: FareProfile = FareProfile(),
                          now: Date = AppClock.now) -> FareRecommendation
    {
        let cal = SwissDate.calendar
        let today = SwissDate.key(now)
        let recent = Set((0 ..< 30).compactMap { cal.date(byAdding: .day, value: -$0, to: now) }.map(SwissDate.key))

        var byDate: [String: [FareTrip]] = [:]
        var order: [String] = []
        var routeDays: [String: Set<String>] = [:]
        var repeated: RepeatedFareRoute?
        var seen = Set<String>()
        var tripCount = 0
        for trip in trips {
            guard recent.contains(trip.date) else { continue }
            if let d = trip.departureDate, d > now { continue }
            guard seen.insert(trip.id).inserted else { continue }
            tripCount += 1
            if byDate[trip.date] == nil { order.append(trip.date) }
            byDate[trip.date, default: []].append(trip)
            let stops = [trip.from, trip.to].map(normalized).sorted()
            guard !stops[0].isEmpty, stops[0] != stops[1] else { continue }
            let key = stops.joined(separator: "\u{1}")
            routeDays[key, default: []].insert(trip.date)
            let n = routeDays[key]!.count
            if n > (repeated?.dayCount ?? 1) { repeated = RepeatedFareRoute(from: trip.from, to: trip.to, dayCount: n) }
        }

        let reduced = profile.hasHalfFare == true
        var days: [FareDay] = []
        for date in order {
            let routes = byDate[date]!
            guard routes.allSatisfy({ isFare($0.fare) || (reduced && isFare($0.halfFare)) }) else { continue }
            let fullKnown = routes.allSatisfy { isFare($0.fare) }
            days.append(FareDay(fare: fullKnown ? routes.reduce(0) { $0 + $1.fare! } : nil,
                                halfFare: routes.reduce(0) { $0 + routeTicketFare(
                                    fare: $1.fare,
                                    halfFare: $1.halfFare,
                                    reduced: true
                                ) },
                                estimatedHalfFare: routes.contains { !isFare($0.halfFare) },
                                groupSize: profile.groupSize, allUnder25: profile.allUnder25))
        }
        let spend = days.reduce(0) { $0 + routeTicketFare(fare: $1.fare, halfFare: $1.halfFare, reduced: reduced) }
        return FareRecommendation(
            // (whoever has the GA needs none of them)
            ranked: profile.travelcard == .ga ? [] : recommend(
                days: days,
                months: profile.months ?? 1,
                age: profile.age,
                hasHalfFare: reduced,
                saver: profile.saver,
                date: today,
                covered: profile.covered ?? false,
                seniorEligibility: profile.seniorEligibility
            ),
            dayCount: days.count, tripCount: tripCount, repeatedRoute: repeated,
            missingCount: byDate.count - days.count,
            monthlySpend: (spend * 100).rounded() / 100
        )
    }

    /// What the tickets of each of the last 30 days cost at the traveller's rate, the oldest first; a day without trips is 0, one
    /// with a trip whose price is not known has no amount.
    static func spending(_ trips: [FareTrip], halfFare: Bool, now: Date = AppClock.now) -> [FareSpendingDay] {
        let cal = SwissDate.calendar, today = cal.startOfDay(for: now)
        let taken = Dictionary(grouping: trips.filter { ($0.departureDate ?? .distantPast) <= now }, by: \.date)
        return (0 ..< 30).reversed().compactMap { back in
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { return nil }
            let routes = taken[SwissDate.key(day)] ?? []
            let known = routes.allSatisfy { isFare($0.fare) || (halfFare && isFare($0.halfFare)) }
            return FareSpendingDay(day: day, trips: routes.count,
                                   amount: known ? routes.reduce(0) { $0 + routeTicketFare(
                                       fare: $1.fare,
                                       halfFare: $1.halfFare,
                                       reduced: halfFare
                                   ) } : nil)
        }
    }

    /// A stop name as compared: trimmed, lower case.
    static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            .lowercased(with: Locale(identifier: "de_CH"))
    }
}
