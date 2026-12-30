import XCTest
@testable import Santiago
// LOGIC_TEST

/// The example fares, which the shared rules answer (shared/example-fares/README.md, docs/fares.md): what the app reads of an answer and says of it. In the
/// simulator, where the rules are in the app (`Rules.isThere`), it asks them too, with what it keeps itself.
final class ExampleFaresTests: XCTestCase {
    private typealias Object = [String: Any]

    func testWhatToBuy() throws {
        for x in try examples("advice") {
            var must = try XCTUnwrap(x["is"] as? Object)
            let spent = must.removeValue(forKey: "spending")
            let advice = try Self.read(FareRecommendation.self, must)
            XCTAssertEqual(
                try Self.text(JSONEncoder().encode(advice)),
                try Self.text(must),
                "\(name(x)): all of it is read"
            )
            let days = try Self.read([FareSpendingDay].self, spent)
            guard Rules.isThere else { continue }
            let trips = try Self.read([FareTrip].self, x["trips"]), profile = try Self.read(
                FareProfile.self,
                x["profile"]
            )
            // (as it is kept, and as the store has it)
            let suite = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { d.removePersistentDomain(forName: suite) }
            let store = FareStore(defaults: d)
            store.keeping = { true }
            XCTAssertTrue(store.setProfile(profile))
            for profile in [profile, store.profile] {
                XCTAssertEqual(
                    try FareRecommender.recommend(from: trips, profile: profile, now: now(x)),
                    advice,
                    name(x)
                )
                let all = try FareRecommender.spending(trips, profile: profile, now: now(x))
                XCTAssertEqual(all.count, 30, name(x))
                XCTAssertEqual(all.filter { $0.trips > 0 }, days, name(x))
                XCTAssertTrue(all.allSatisfy { $0.trips > 0 || $0.amount == 0 }, name(x))
            }
        }
    }

    func testWhatTheLastTripCost() throws {
        for x in try examples("lastPaid") {
            let must = try Self.read(LastFare?.self, x["is"])
            guard Rules.isThere else { continue }
            let suite = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { d.removePersistentDomain(forName: suite) }
            try d.set(JSONEncoder().encode(Self.read([FareTrip].self, x["trips"])), forKey: FareStore.tripsKey)
            let store = FareStore(defaults: d), (from, to) = try (
                Self.read(String.self, x["from"]),
                Self.read(String.self, x["to"])
            )
            XCTAssertNil(try store.routeFare(from: from, to: to, now: now(x)), "\(name(x)): Trip history is off")
            store.keeping = { true }
            XCTAssertEqual(try store.routeFare(from: from, to: to, now: now(x)), must, name(x))
        }
    }

    func testWhichPriceAJourneyShows() throws {
        for x in try examples("shown") {
            let shown = try Self.read(FareQuote.Shown?.self, x["is"])
            XCTAssertEqual(shown.map { [$0.price, $0.rate] }, try words(x["is"] as? Object), name(x))
            XCTAssertEqual(shown?.isSaved ?? false, (x["is"] as? Object)?["as"] as? String == "saved", name(x))
            guard Rules.isThere else { continue }
            let quote = try Self.read(FareQuote.self, x["quote"]), last = try Self.read(LastFare?.self, x["last"])
            let card = try (x["travelcard"] as? String).map { try XCTUnwrap(Travelcard(rawValue: $0)) }
            XCTAssertEqual(FareQuote.shown(quote, last: last, card: card), shown, name(x))
            if quote == FareQuote(full: nil, halfFare: nil) {
                XCTAssertEqual(FareQuote.shown(nil, last: last, card: card), shown, name(x))
            }
        }
    }

    /// Every offer the examples have, in words.
    func testTheOffersInWords() throws {
        var said: [String: Set<String>] = [:]
        for x in try examples("advice") {
            for way in try Self.read(FareRecommendation.self, x["is"])
                .ranked { said[way.title, default: []].insert(way.detail) }
        }
        XCTAssertEqual(said.keys.sorted(), [
            "1-month GA Travelcard", "A mix of tickets and day passes", "Friends Day Pass for Youth",
            "GA Travelcard for Seniors, annual payment", "GA Travelcard for Seniors, monthly payment",
            "GA Travelcard, annual payment", "GA Travelcard, monthly payment",
            "Half Fare Day Pass", "Half Fare Travelcard + tickets", "Point-to-point tickets", "Saver Day Pass"
        ])
        for (title, detail) in [
            ("1-month GA Travelcard", "CHF 465 per month of travel, purchased separately for each month."),
            (
                "GA Travelcard, annual payment",
                "Full year paid upfront, including the one month of travel compared here."
            ),
            (
                "GA Travelcard, annual payment",
                "Full year paid upfront, including the 12 months of travel compared here."
            ),
            ("GA Travelcard, monthly payment",
             "CHF 365 per month for 6 months. Six-month minimum term. Check SBB’s cancellation deadline."),
            (
                "Half Fare Travelcard + tickets",
                "6 × Half Fare Day Pass. Includes CHF 195 for the annual Half Fare Travelcard."
            ),
            ("Friends Day Pass for Youth", "6 × Friends Day Pass for Youth (CHF 80 per group, shared equally).")
        ] { XCTAssertEqual(said[title]?.contains(detail), true, "\(title): \(said[title] ?? [])") }
        XCTAssertEqual(said["Saver Day Pass"]?.allSatisfy {
            $0.hasSuffix(" × Saver Day Pass. Saver Day Pass prices assume the quoted fare is available each time.")
        }, true)
        XCTAssertEqual(said["Point-to-point tickets"]?.contains {
            $0.hasSuffix(" × route tickets. Missing discounted fares are estimated at 50% of the full fare.")
        }, true)
    }

    // MARK: The examples

    private func words(_ shown: Object?) throws -> [String]? {
        guard let shown else { return nil }
        let money = { (key: String) in try FareQuote.money(XCTUnwrap(shown[key] as? Double)) }
        let rate = shown["rate"] as? String == "half-fare" ? "Half Fare" : "Full fare"
        return switch shown["as"] as? String {
        case "ga": ["GA", ""]
        case "both": try [money("full"), "2nd class · \(money("half")) with Half Fare"]
        case "saved": try [money("amount"), "\(rate) · Saved price"]
        default: try [money("amount"), "\(rate) · 2nd class"]
        }
    }

    private func examples(_ kind: String) throws -> [Object] {
        let all = try JSONSerialization.jsonObject(with: RepoFiles.data("shared/example-fares/examples.json"))
        let examples = try XCTUnwrap((all as? [String: [Object]])?[kind])
        XCTAssertGreaterThan(examples.count, 5)
        return examples
    }

    private func name(_ x: Object) -> String {
        x["name"] as? String ?? ""
    }

    private func now(_ x: Object) throws -> Date {
        try XCTUnwrap((x["now"] as? String).flatMap(SwissDate.parse))
    }

    private static func read<T: Decodable>(_: T.Type, _ json: Any?) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: json ?? NSNull(), options: .fragmentsAllowed)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Without what is null: Swift leaves it out.
    private static func text(_ json: Object) throws -> String {
        let said = json.filter { !($0.value is NSNull) }
        return try String(decoding: JSONSerialization.data(withJSONObject: said, options: .sortedKeys), as: UTF8.self)
    }

    private static func text(_ data: Data) throws -> String {
        try text(XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object))
    }
}
