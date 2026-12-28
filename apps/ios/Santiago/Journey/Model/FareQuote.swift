import Foundation

/// The prices in the form of a trip, with the Half Fare Travelcard and without: the fare that is known, until the traveller types what they paid. What is
/// typed is for the travelcard they have said by then.
nonisolated struct FareEntry: Equatable, Sendable {
    private struct Price: Equatable { var amount: Double?, isTyped = false }
    private var full = Price(), reduced = Price()
    private subscript(half: Bool) -> Price {
        get { half ? reduced : full }
        set { if half { reduced = newValue } else { full = newValue } }
    }

    func amount(half: Bool) -> Double? {
        self[half].amount
    }
    func isTyped(half: Bool) -> Bool {
        self[half].isTyped
    }

    /// It can be kept as it is: empty, or a price.
    func isSound(half: Bool) -> Bool {
        self[half].amount.map { FareStore.valid($0) != nil } ?? true
    }
    /// A number that is no price (a minus was pasted) and is not on show any more, the other travelcard being chosen: as if it had never been typed. Else it would be
    /// saved as an empty one, and take the price kept before with it.
    mutating func dropUnsound(half: Bool) {
        if !isSound(half: half) { self[half] = Price() }
    }

    /// A fare came: a number that was typed stays.
    mutating func propose(_ fare: Double?, half: Bool) {
        if !self[half].isTyped { self[half].amount = fare }
    }
    /// (the field says its number again as it is left)
    mutating func type(_ new: Double?, half: Bool) {
        if new != self[half].amount
        { self[half] = Price(
            amount: new,
            isTyped: true
        ) }
    }
}

/// The standard second-class fare of a journey, from transport.opendata.ch (`quoteTicket` of apps/web/src/app/journey-actions.ts):
/// its timetable is asked for the same trains, and only one connection that is exactly these is priced.
nonisolated struct FareQuote: Hashable, Sendable {
    var full: Double?
    var halfFare: Double?

    private static let api = "https://transport.opendata.ch/v1/"
    static let timeoutS = 10.0

    private struct Section { var from: String; var to: String; var dep: UInt32; var arr: UInt32; var category: String }

    private static func sections(_ j: Journey) -> [Section]? {
        let legs = j.rides.flatMap(\.legs)
        let out = legs.compactMap { l -> Section? in
            guard let dep = l.from.timetabledDep ?? l.from.expectedDep,
                  let arr = l.to.timetabledArr ?? l.to.expectedArr,
                  !l.from.uic.isEmpty, !l.to.uic.isEmpty else { return nil }
            return Section(from: l.from.uic, to: l.to.uic, dep: dep, arr: arr, category: l.line.category)
        }
        return out.isEmpty || out.count != legs.count ? nil : out
    }

    static func connectionsURL(_ j: Journey) -> URL? {
        guard let s = sections(j), var c = URLComponents(string: api + "connections") else { return nil }
        let (day, time) = TicketLink.swissParts(s[0].dep)
        c.queryItems = [
            .init(name: "from", value: s[0].from),
            .init(name: "to", value: s[s.count - 1].to),
            .init(name: "date", value: day),
            .init(name: "time", value: time.replacingOccurrences(of: "_", with: ":")),
            .init(name: "limit", value: "5")
        ]
        return c.url
    }

    /// The connection of the answer that is this journey, as it came; nil where none is, or more than one.
    static func match(_ data: Data, _ j: Journey) -> Data? {
        guard let want = sections(j), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let all = o["connections"] as? [[String: Any]] else { return nil }
        func same(_ v: Any?, _ station: String, _ t: UInt32, _ key: String) -> Bool {
            guard let p = v as? [String: Any], let s = p["station"] as? [String: Any], let id = s["id"],
                  "\(id)" == station, let iso = p[key] as? String else { return false }
            return date(iso).map { $0.timeIntervalSince1970 == Double(t) } ?? false
        }
        let matches = all.filter { c in
            let rides = (c["sections"] as? [[String: Any]] ?? []).filter { $0["journey"] is [String: Any] }
            return rides.count == want.count && zip(rides, want).allSatisfy { r, w in
                same(r["departure"], w.from, w.dep, "departure") && same(r["arrival"], w.to, w.arr, "arrival")
                    && (w.category.isEmpty || (r["journey"] as? [String: Any])?["category"] as? String == w.category)
            }
        }
        return matches.count == 1 ? try? JSONSerialization.data(withJSONObject: matches[0]) : nil
    }

    /// "2026-12-08T14:05:00+0100".
    private static func date(_ iso: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return f.date(from: iso)
    }

    init?(answer: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              o["currency"] as? String == "CHF",
              let second = (o["fares"] as? [String: Any])?["2nd"] as? [String: Any] else { return nil }
        func amount(_ v: Any?) -> Double? {
            (v as? NSNumber).map(\.doubleValue)
                .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
        (full, halfFare) = (amount(second["full"]), amount(second["halfFare"]))
        if full == nil, halfFare == nil { return nil }
    }
    init(full: Double?, halfFare: Double?) {
        (self.full, self.halfFare) = (full, halfFare)
    }

    /// "CHF 12.40", "Half Fare · 2nd class"; nil where that fare is not known.
    func text(halfFare reduced: Bool) -> (price: String, rate: String)? {
        (reduced ? halfFare : full).map { a in
            (
                Self.money(a),
                reduced ? String(localized: "Half Fare · 2nd class") : String(localized: "Full fare · 2nd class")
            )
        }
    }

    /// What stands over the ticket button: the live fare for whom it is asked, else the live one there is, else `saved`, the price of the last trip on
    /// this way: "CHF 28", "Half Fare · Saved price". Of whom nobody knows which travelcard they have (`card` nil) both:
    /// "CHF 74", "2nd class · CHF 37 with Half Fare"; sbb.ch shows everybody the half. With a GA "GA" where a price would be.
    static func shown(_ quote: FareQuote?, saved: Double?,
                      card: Travelcard?) -> (price: String, rate: String, isSaved: Bool)?
    {
        if card == .ga { return quote == nil && saved == nil ? nil : (String(localized: "GA"), "", false) }
        if card == nil, let full = quote?.full, let half = quote?.halfFare { return (
            money(full),
            String(localized: "2nd class · \(money(half)) with Half Fare"),
            false
        ) }
        let reduced = card == .halfFare
        if let live = quote?.text(halfFare: reduced) ?? quote?.text(halfFare: !reduced) { return (
            live.price,
            live.rate,
            false
        ) }
        return saved.map { (
            money($0),
            "\(reduced ? String(localized: "Half Fare") : String(localized: "Full fare")) · \(String(localized: "Saved price"))",
            true
        ) }
    }

    /// "CHF 12", "CHF 12.40".
    static func money(_ a: Double) -> String {
        Int(exactly: a).map { "CHF \($0)" } ?? String(format: "CHF %.2f", a)
    }

    /// Asks for the fare; nil whenever it is not certain. `fetch` answers a request with its data where it went well; what it throws, no network most
    /// of all, is thrown on: it says nothing of the fare.
    @concurrent static func ask(_ j: Journey,
                                fetch: @Sendable (URLRequest) async throws -> Data?) async throws -> FareQuote?
    {
        guard TicketLink.url(for: j) != nil, let url = connectionsURL(j) else { return nil }
        guard let list = try await fetch(URLRequest(url: url, timeoutInterval: timeoutS)), let connection = match(
            list,
            j
        ), let to = URL(string: api + "fare") else { return nil }
        var r = URLRequest(url: to, timeoutInterval: timeoutS)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = connection
        return try await fetch(r).flatMap(FareQuote.init(answer:))
    }
}
