import XCTest
@testable import Santiago
// LOGIC_TEST

/// What the iPhone app makes of the example fares, which the shared calculation (engine/rust/crates/fares) and the two other apps answer the same way.
/// What to do when it fails: shared/example-fares/README.md.
final class ExampleFaresTests: XCTestCase {
    private typealias Object = [String: Any]

    func testWhatToBuy() throws {
        try each("advice") { x, must in
            let trips = try Self.trips(x), now = try Self.now(x)
            let profile = try JSONDecoder().decode(FareProfile.self, from: Self.data(x["profile"])).cleaned()
            let r = FareRecommender.recommend(from: trips, profile: profile, now: now)
            let spending = FareRecommender.spending(trips, halfFare: profile.hasHalfFare == true, now: now)
            var got: Object = [
                "ranked": r.ranked.map(Self.way), "tripCount": r.tripCount, "dayCount": r.dayCount,
                "missingCount": r.missingCount, "monthlySpend": r.monthlySpend,
                "spending": spending.filter { $0.trips > 0 }.map { d -> Object in
                    ["date": SwissDate.key(d.day), "trips": d.trips, "amount": Self.orNull(d.amount.map(Self.rappen))]
                }
            ]
            got["repeatedRoute"] = Self
                .orNull(r.repeatedRoute.map { [
                    "from": $0.from, "to": $0.to, "dayCount": $0.dayCount, "url": FareRecommender.regionalURL
                ] as Object })
            var must = try XCTUnwrap(must as? Object)
            must["savings"] = nil // (the screen works it out)
            return (got, must)
        }
    }

    func testWhatTheLastTripCost() throws {
        try each("lastPaid") { x, must in
            let name = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { d.removePersistentDomain(forName: name) }
            try d.set(JSONEncoder().encode(Self.trips(x)), forKey: FareStore.tripsKey)
            let store = FareStore(defaults: d)
            store.keeping = { true }
            let found = try store.routeFare(
                from: XCTUnwrap(x["from"] as? String),
                to: XCTUnwrap(x["to"] as? String),
                now: Self.now(x)
            )
            return (Self.orNull(found.map { fare, date in
                ["fare": Self.orNull(fare.fare), "halfFare": Self.orNull(fare.halfFare), "date": date] as Object
            }), must)
        }
    }

    func testWhichPriceAJourneyShows() throws {
        try each("shown") { x, must in
            let q = x["quote"] as? Object ?? [:], last = x["last"] as? Object
            let quote = q.isEmpty ? nil : FareQuote(full: q["fare"] as? Double, halfFare: q["halfFare"] as? Double)
            let card = (x["travelcard"] as? String)
                .map { $0 == "ga" ? Travelcard.ga : $0 == "none" ? .none : .halfFare }
            let saved = last?[card == .halfFare ? "halfFare" : "fare"] as? Double
            let shown = FareQuote.shown(quote, saved: saved, card: card)
            guard let must = must as? Object, let kind = must["as"] as? String else { return (
                Self.orNull(shown?.price),
                must
            ) }
            let money = { (key: String) in try FareQuote.money(XCTUnwrap(must[key] as? Double)) }
            let rate = must["rate"] as? String == "half-fare" ? "Half Fare" : "Full fare"
            let words: [String] = switch kind {
            case "ga": ["GA", ""]
            case "both": try [money("full"), "2nd class · \(money("half")) with Half Fare"]
            case "saved": try [money("amount"), "\(rate) · Saved price"]
            default: try [money("amount"), "\(rate) · 2nd class"]
            }
            return (shown.map { [$0.price, $0.rate] } ?? [], words)
        }
    }

    // MARK: The examples

    /// Every example: what the app answers, and what it has to: what everybody must, but for its known differences.
    private func each(_ kind: String, _ answer: (Object, Any) throws -> (got: Any, must: Any)) throws {
        let all = try XCTUnwrap(JSONSerialization
            .jsonObject(with: RepoFiles.data("shared/example-fares/examples.json")) as? [String: [Object]])
        let examples = try XCTUnwrap(all[kind])
        XCTAssertGreaterThan(examples.count, 5)
        for x in examples {
            var must = x["is"] ?? NSNull()
            for d in x["differs"] as? [Object] ?? [] where (d["apps"] as? [String])?.contains("ios") == true {
                // (of an advice only what is different is written down)
                let its = d["is"] ?? NSNull()
                must = kind == "advice" ? try XCTUnwrap(must as? Object).merging(XCTUnwrap(its as? Object)) { $1 } : its
            }
            let (got, wanted) = try answer(x, must)
            XCTAssertEqual(try Self.text(got), try Self.text(wanted), "\(x["name"] ?? "")")
        }
    }

    private static func now(_ x: Object) throws -> Date {
        try XCTUnwrap((x["now"] as? String).flatMap(SwissDate.parse))
    }

    private static func trips(_ x: Object) throws -> [FareTrip] {
        try JSONDecoder().decode([FareTrip].self, from: data(x["trips"]))
    }

    private static func data(_ json: Any?) throws -> Data {
        try JSONSerialization.data(withJSONObject: XCTUnwrap(json))
    }

    private static func text(_ json: Any) throws -> String {
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        return try String(decoding: JSONSerialization.data(withJSONObject: json, options: options), as: UTF8.self)
    }

    private static func orNull(_ value: Any?) -> Any {
        value ?? NSNull()
    }

    private static func rappen(_ chf: Double) -> Double {
        (chf * 100).rounded() / 100
    }

    private static func way(_ o: FareOffer) -> Object {
        var w: Object = ["kind": o.kind.rawValue, "cost": o.cost, "url": o.url]
        switch o.basis {
        case let .tickets(counts, card, _, estimated):
            w["counts"] = counts.map { ["offer": offer($0.ticket), "count": $0.count] as Object }
            w["estimated"] = estimated
            w["card"] = card
        case let .month(price): w["price"] = price
        case let .yearUpfront(months): w["months"] = months
        case let .monthly(price, months): (w["price"], w["months"]) = (price, months)
        }
        if o.kind == .annualGA || o.kind == .monthlyGA { w["senior"] = o.label.contains("Seniors") }
        return w
    }

    private static func offer(_ t: FareOffer.Ticket) -> String {
        switch t {
        case .route: "tickets"
        case .halfFareDay: "day-pass"
        case .saverDay: "saver-day-pass"
        case .friends: "friends-day-pass"
        }
    }
}
