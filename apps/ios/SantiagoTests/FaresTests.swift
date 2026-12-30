import XCTest
@testable import Santiago
// LOGIC_TEST

private extension FareStore {
    @discardableResult
    func confirm(from: String, to: String, departure: Date, fare: Double?, halfFare: Double?) -> Outcome {
        let at = SwissDate.iso(departure)
        let trip = FareSubject(from: from, to: to, departure: at, rides: [["IC", from, to, at]])
        return confirm(trip, fare: fare, halfFare: halfFare)
    }
}

final class FaresTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// A Tuesday, noon Swiss time.
    private var now: Date { EventDates.iso("2026-12-08T12:00:00+01:00")! }

    private func store(keeping: Bool = true) -> FareStore {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let s = FareStore(defaults: d, tools: true)
        s.keeping = { keeping }
        return s
    }

    func testConfirmingATrip() {
        let s = store()
        let dep = EventDates.iso("2026-12-07T07:32:00+01:00")!
        XCTAssertEqual(s.confirm(from: "Bern", to: "Zürich HB", departure: dep, fare: 56, halfFare: 28), .saved)
        XCTAssertEqual(s.confirm(from: "Bern", to: "Zürich HB", departure: dep, fare: 56, halfFare: 28), .duplicate)
        XCTAssertEqual(s.confirm(from: "Bern", to: "Zürich HB", departure: dep, fare: 58, halfFare: 29), .updated)
        XCTAssertEqual(s.trips.count, 1)
        XCTAssertEqual(s.trips[0].fare, 58)
        XCTAssertEqual(s.trips[0].date, "2026-12-07")
    }

    func testNothingIsKeptWhileTripHistoryIsOff() {
        let s = store(keeping: false)
        XCTAssertEqual(s.confirm(from: "Bern", to: "Zürich HB", departure: now, fare: 56, halfFare: 28), .unavailable)
        XCTAssertTrue(s.trips.isEmpty)
        XCTAssertFalse(s.setProfile(FareProfile()))
        s.setTravelcard(.halfFare) // the price a journey shows works without it
        XCTAssertEqual(s.profile.hasHalfFare, true)
    }

    func testTripsAndProfileSurviveARestart() {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let s = FareStore(defaults: d)
        s.keeping = { true }
        var p = FareProfile()
        p.age = 33; p.months = 3; p.groupSize = 9 // 9 is not valid: left out
        XCTAssertTrue(s.setProfile(p))
        s.confirm(from: "A", to: "B", departure: EventDates.iso("2026-12-07T07:32:00+01:00")!, fare: 10, halfFare: nil)
        let again = FareStore(defaults: d)
        XCTAssertEqual(again.trips.count, 1)
        XCTAssertEqual(again.profile.age, 33)
        XCTAssertEqual(again.profile.months, 3)
        XCTAssertNil(again.profile.groupSize)
        again.clear()
        XCTAssertTrue(FareStore(defaults: d).trips.isEmpty)
    }

    func testARemovedTripComesBackWhereItWas() throws {
        let s = store()
        for (day, to) in [(1, "Basel SBB"), (2, "Luzern"), (3, "Thun")] {
            s.confirm(
                from: "Bern",
                to: to,
                departure: EventDates.iso("2026-12-0\(day)T07:32:00+01:00")!,
                fare: 40,
                halfFare: 20
            )
        }
        let before = s.trips
        let gone = try XCTUnwrap(s.remove(id: before[1].id))
        XCTAssertEqual(s.trips.map(\.to), ["Thun", "Basel SBB"])
        s.restore(gone)
        XCTAssertEqual(s.trips, before)
        s.restore(gone)
        XCTAssertEqual(s.trips.count, 3, "once is enough")
        XCTAssertNil(s.remove(id: "none"))
    }

    func testWhatWasClearedStaysCleared() throws {
        let s = store()
        for to in ["Basel SBB", "Luzern"] { s.confirm(
            from: "Bern",
            to: to,
            departure: EventDates.iso("2026-12-01T07:32:00+01:00")!,
            fare: 40,
            halfFare: 20
        ) }
        let gone = try XCTUnwrap(s.remove(id: s.trips[0].id))
        s.clear()
        s.restore(gone)
        XCTAssertTrue(s.trips.isEmpty)
    }

    func testNothingComesBackWhileNoTripsAreKept() throws {
        let s = store()
        s.confirm(
            from: "Bern",
            to: "Thun",
            departure: EventDates.iso("2026-12-01T07:32:00+01:00")!,
            fare: 40,
            halfFare: 20
        )
        let gone = try XCTUnwrap(s.remove(id: s.trips[0].id))
        s.keeping = { false }
        s.restore(gone)
        XCTAssertTrue(s.trips.isEmpty)
    }

    func testOneTripThatCannotBeReadLeavesTheOthers() {
        let name = "santiago.tests.\(UUID().uuidString)", d = UserDefaults(suiteName: name)!,
            aside = Stored.damaged(FareStore.tripsKey)
        let old = Data(#"[{"id":"a","from":"Bern","to":"Thun","date":"2026-12-01","fare":10},{"id":7},{"id":"b","from":"Thun","to":"Bern","date":"2026-12-02"}]"#
            .utf8)
        d.set(old, forKey: FareStore.tripsKey)
        let s = FareStore(defaults: d)
        s.keeping = { true }
        XCTAssertEqual(s.trips.map(\.id), ["a", "b"])
        XCTAssertEqual(d.data(forKey: aside), old)
        s.confirm(from: "A", to: "B", departure: EventDates.iso("2026-12-07T07:32:00+01:00")!, fare: 10, halfFare: nil)
        XCTAssertEqual(FareStore(defaults: d).trips.count, 3)
        XCTAssertEqual(d.data(forKey: aside), old)
        s.clear()
        XCTAssertNil(d.data(forKey: aside))
        // an empty list is a good one; what is none is put aside whole
        d.set(Data("[]".utf8), forKey: FareStore.tripsKey)
        XCTAssertTrue(FareStore(defaults: d).trips.isEmpty)
        XCTAssertNil(d.data(forKey: aside))
        d.set(Data("nonsense".utf8), forKey: FareStore.tripsKey)
        XCTAssertTrue(FareStore(defaults: d).trips.isEmpty)
        XCTAssertNotNil(d.data(forKey: aside))
    }

    func testOneValueOfTheProfileThatCannotBeReadLeavesTheOthers() {
        let name = "santiago.tests.\(UUID().uuidString)", d = UserDefaults(suiteName: name)!,
            aside = Stored.damaged(FareStore.profileKey)
        let old = Data(#"{"age":"old","months":3,"hasHalfFare":true,"saver":{"full":800}}"#.utf8)
        d.set(old, forKey: FareStore.profileKey)
        let p = FareStore(defaults: d).profile
        XCTAssertNil(p.age)
        XCTAssertEqual(p.months, 3)
        XCTAssertEqual(p.hasHalfFare, true)
        XCTAssertEqual(p.saver?.full, 800)
        XCTAssertEqual(d.data(forKey: aside), old)
        FareStore(defaults: d).clear()
        XCTAssertEqual(FareStore(defaults: d).profile, p)
        XCTAssertNil(d.data(forKey: aside), "gone, also after the next start")
    }

    func testTheTravelcardIsKeptAndTheOldChoiceStillRead() {
        let name = "santiago.tests.\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        XCTAssertNil(FareStore(defaults: d).profile.travelcard, "nobody has said")
        for (old, card) in [("true", Travelcard.halfFare), ("false", .none)] {
            d.set(Data("{\"months\":3,\"hasHalfFare\":\(old)}".utf8), forKey: FareStore.profileKey)
            XCTAssertEqual(FareStore(defaults: d).profile.travelcard, card)
        }
        for card in Travelcard.allCases {
            FareStore(defaults: d).setTravelcard(card)
            let p = FareStore(defaults: d).profile
            XCTAssertEqual(p.travelcard, card)
            XCTAssertEqual(p.hasHalfFare, card == .halfFare, "what an older version reads")
            XCTAssertEqual(p.months, 3)
        }
        d.set(Data(#"{"age":"old","hasHalfFare":false,"hasGA":true}"#.utf8), forKey: FareStore.profileKey)
        XCTAssertEqual(FareStore(defaults: d).profile.travelcard, .ga, "one value that cannot be read")
        FareStore(defaults: d).setTravelcard(nil)
        XCTAssertNil(FareStore(defaults: d).profile.travelcard)
    }

    func testDummyTripsComeAndGoWithoutTouchingYours() {
        let s = store()
        s.confirm(from: "A", to: "B", departure: EventDates.iso("2026-12-07T07:32:00+01:00")!, fare: 10, halfFare: 5)
        s.setDummy(true, now: now)
        XCTAssertTrue(s.hasDummy)
        XCTAssertGreaterThan(s.trips.count, 30)
        s.setDummy(false, now: now)
        XCTAssertFalse(s.hasDummy)
        XCTAssertEqual(s.trips.count, 1)
    }

    /// The app of the App Store over a build for developing.
    func testDummyTripsAreLeftOutWithoutTheTools() {
        let defaults = UserDefaults(suiteName: "santiago.tests.\(UUID().uuidString)")!
        let debug = FareStore(defaults: defaults, tools: true)
        debug.keeping = { true }
        debug.confirm(from: "Bern", to: "Thun", departure: now, fare: 10, halfFare: nil)
        debug.setDummy(true, now: now)
        XCTAssertEqual(FareStore(defaults: defaults, tools: false).trips.map(\.to), ["Thun"])
        XCTAssertEqual(FareStore(defaults: defaults, tools: true).trips, debug.trips)
    }

    func testProfileCleaning() {
        var p = FareProfile()
        p.age = 12; p.months = 13; p.groupSize = 2; p.saver = .init(full: 0, half: -3)
        let ledger = store()
        XCTAssertTrue(ledger.setProfile(p))
        let c = ledger.profile
        XCTAssertNil(c.age); XCTAssertNil(c.months); XCTAssertEqual(c.groupSize, 2); XCTAssertNil(c.saver)
    }

    /// An app that was built without the engine's library (docs/engine.md) has no prices, and goes on.
    func testWithoutTheRulesNothingIsSuggested() throws {
        #if os(iOS)
            throw XCTSkip("they are always there in the app")
        #else
            Rules.$isShut.withValue(true) {
                let s = store()
                s.setDummy(true, now: now)
                XCTAssertEqual(s.recommendation(now: now), FareRecommendation())
                XCTAssertEqual(FareRecommender.spending(s.trips, profile: s.profile, now: now), [])
                XCTAssertNil(s.routeFare(from: "Bern", to: "Zürich HB", now: now))
                XCTAssertNil(FareQuote.shown(FareQuote(full: 56, halfFare: 28), last: nil, card: .halfFare))
            }
        #endif
    }
}
