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
        self[half].amount.map { $0.isFinite && $0 >= 0 } ?? true
    }
    /// A number that is no price (a minus was pasted) and is not on show any more, the other travelcard being chosen: as if it had never been typed. Else it would be
    /// saved as an empty one, and take the price kept before with it.
    mutating func dropUnsound(half: Bool) {
        if !isSound(half: half) { self[half] = Price() }
    }

    func resolved(saved: FareTrip?, quote: FareQuote?) -> FareQuote? {
        struct Entry: Encodable {
            var saved: FareTrip?, quote: FareQuote?, fields: FareQuote
            var editedFull: Bool, editedHalf: Bool, pending = false
        }
        let fields = FareQuote(full: full.amount, halfFare: reduced.amount)
        let entry = Entry(
            saved: saved,
            quote: quote,
            fields: fields,
            editedFull: full.isTyped,
            editedHalf: reduced.isTyped
        )
        return Rules.ask(.fares, ["entry": entry])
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
/// its timetable is asked for the same trains, and only one connection that is exactly these is priced. What it answers is read by the shared rules (docs/fares.md).
nonisolated struct FareQuote: Codable, Hashable, Sendable {
    var full: Double?
    var halfFare: Double?
    private enum CodingKeys: String, CodingKey { case full = "fare", halfFare }

    private static let api = "https://transport.opendata.ch/v1/"
    static let timeoutS = 10.0

    private struct Ride: Encodable {
        var from: String; var to: String; var dep: UInt32; var arr: UInt32; var category: String
    }

    private static func rides(_ j: Journey) -> [Ride]? {
        let legs = j.rides.flatMap(\.legs)
        let out = legs.compactMap { l -> Ride? in
            guard let dep = l.from.timetabledDep ?? l.from.expectedDep,
                  let arr = l.to.timetabledArr ?? l.to.expectedArr,
                  !l.from.uic.isEmpty, !l.to.uic.isEmpty else { return nil }
            return Ride(from: l.from.uic, to: l.to.uic, dep: dep, arr: arr, category: l.line.category)
        }
        return out.isEmpty || out.count != legs.count ? nil : out
    }

    static func connectionsURL(_ j: Journey) -> URL? {
        struct Query: Decodable { var from: String, to: String, date: String, time: String, limit: String }
        guard let rides = rides(j), var c = URLComponents(string: api + "connections"),
              let q = Rules.ask(.fares, ["lookup": ["rides": rides]], as: Query.self) else { return nil }
        c.queryItems = [
            .init(name: "from", value: q.from), .init(name: "to", value: q.to),
            .init(name: "date", value: q.date), .init(name: "time", value: q.time),
            .init(name: "limit", value: q.limit)
        ]
        return c.url
    }

    /// The connection of the answer that is this journey, as it came; nil where none is, or more than one.
    static func match(_ data: Data, _ j: Journey) -> Data? {
        struct Question: Encodable { var answer: String, rides: [Ride] }
        guard let rides = rides(j) else { return nil }
        let question = Question(answer: String(decoding: data, as: UTF8.self), rides: rides)
        return Rules.ask(.fares, ["connection": question], as: String.self).map { Data($0.utf8) }
    }

    init?(answer: Data) {
        guard let read = Rules.ask(
            .fares,
            ["quote": ["answer": String(decoding: answer, as: UTF8.self)]],
            as: Self.self
        )
        else { return nil }
        self = read
    }
    init(full: Double?, halfFare: Double?) {
        (self.full, self.halfFare) = (full, halfFare)
    }

    /// "CHF 12.40", "Half Fare · 2nd class"; nil where that fare is not known.
    func text(halfFare reduced: Bool) -> (price: String, rate: String)? {
        (reduced ? halfFare : full).map { (Self.money($0), Self.rate(halfFare: reduced)) }
    }

    private static func rate(halfFare reduced: Bool) -> String {
        reduced ? String(localized: "Half Fare · 2nd class") : String(localized: "Full fare · 2nd class")
    }

    /// What stands over the ticket button, as the shared rules choose it: "CHF 28", "Half Fare · Saved price". Of whom nobody knows which travelcard they
    /// have both: "CHF 74", "2nd class · CHF 37 with Half Fare"; sbb.ch shows everybody the half. With a GA "GA" where a price would be.
    enum Shown: Decodable, Hashable, Sendable {
        case live(Double, halfFare: Bool), both(full: Double, half: Double), saved(Double, halfFare: Bool), ga

        private enum CodingKeys: String, CodingKey { case kind = "as", rate, amount, full, half }
        private enum Kind: String, Decodable { case live, both, saved, ga }
        private enum Rate: String, Decodable { case full, halfFare = "half-fare" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func amount(_ key: CodingKeys) throws -> Double {
                try c.decode(Double.self, forKey: key)
            }
            func reduced() throws -> Bool {
                try c.decode(Rate.self, forKey: .rate) == .halfFare
            }
            self = switch try c.decode(Kind.self, forKey: .kind) {
            case .live: try .live(amount(.amount), halfFare: reduced())
            case .both: try .both(full: amount(.full), half: amount(.half))
            case .saved: try .saved(amount(.amount), halfFare: reduced())
            case .ga: .ga
            }
        }

        var price: String {
            switch self {
            case let .live(amount, _), let .saved(amount, _), let .both(amount, _): FareQuote.money(amount)
            case .ga: String(localized: "GA")
            }
        }
        var rate: String {
            switch self {
            case let .live(_, halfFare): FareQuote.rate(halfFare: halfFare)
            case let .both(_, half): String(localized: "2nd class · \(FareQuote.money(half)) with Half Fare")
            case let .saved(_, halfFare):
                "\(halfFare ? String(localized: "Half Fare") : String(localized: "Full fare")) · \(String(localized: "Saved price"))"
            case .ga: ""
            }
        }
        var isSaved: Bool { if case .saved = self { true } else { false } }
    }

    /// `last`: what the last trip on this way cost. `card` nil: nobody has said which.
    static func shown(_ quote: FareQuote?, last: LastFare?, card: Travelcard?) -> Shown? {
        struct Question: Encodable { var quote: FareQuote, last: LastFare?, card: Travelcard? }
        let question = Question(quote: quote ?? FareQuote(full: nil, halfFare: nil), last: last, card: card)
        return Rules.ask(.fares, ["shown": question])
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
        guard Rules.isThere, TicketLink.url(for: j) != nil, let url = connectionsURL(j) else { return nil }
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
