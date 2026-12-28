import XCTest
@testable import Santiago
// LOGIC_TEST

final class FaresTests: XCTestCase {
    /// 2026-12-08 (before the 2026-12-13 tariff change), a Tuesday, noon Swiss time
    private var now: Date { EventDates.iso("2026-12-08T12:00:00+01:00")! }

    private func trip(
        _ day: String,
        from: String = "Bern",
        to: String = "Zürich HB",
        fare: Double? = 56,
        half: Double? = 28,
        hour: Int = 7
    ) -> FareTrip {
        let departure = "\(day)T\(String(format: "%02d", hour)):32:00+01:00"
        return FareTrip(
            id: "\(from)|\(to)|\(departure)",
            from: from,
            to: to,
            date: day,
            departure: departure,
            fare: fare,
            halfFare: half
        )
    }

    private func tickets(_ o: FareOffer) -> (card: Int?, saver: Bool, estimated: Bool)? {
        if case .tickets(_, let card, let saver, let estimated) = o.basis { return (card, saver, estimated) }
        return nil
    }

    private func commute(days: Int) -> [FareTrip] {
        (1 ... days).flatMap { i -> [FareTrip] in
            let day = String(format: "2026-11-%02d", 30 - i)
            return [trip(day, hour: 7), trip(day, from: "Zürich HB", to: "Bern", hour: 17)]
        }
    }

    func testNoTripsNoSuggestions() {
        let r = FareRecommender.recommend(from: [], now: now)
        XCTAssertTrue(r.ranked.isEmpty)
        XCTAssertEqual(r.dayCount, 0)
    }

    func testPointToPointTicketsForOneDay() {
        let r = FareRecommender.recommend(
            from: [trip("2026-12-07"), trip("2026-12-07", from: "Zürich HB", to: "Bern", hour: 17)],
            now: now
        )
        XCTAssertEqual(r.ranked.count, 1)
        XCTAssertEqual(r.ranked[0].kind, .tickets)
        XCTAssertEqual(r.ranked[0].cost, 112)
        XCTAssertEqual(r.ranked[0].label, "Point-to-point tickets")
        XCTAssertEqual(r.dayCount, 1)
        XCTAssertEqual(r.tripCount, 2)
        XCTAssertEqual(r.monthlySpend, 112)
    }

    func testHalfFareCardBeatsTicketsForAFrequentCommuter() {
        var profile = FareProfile()
        profile.age = 30
        let r = FareRecommender.recommend(from: commute(days: 20), profile: profile, now: now)
        // 20 days × CHF 112 = 2240 in full-fare tickets; with the card (190, tariff before 13 Dec): 190 + 20 × 56 = 1310
        XCTAssertEqual(r.ranked.map(\.kind), [.buyHalfFare, .tickets])
        XCTAssertEqual(r.ranked[0].cost, 1310)
        XCTAssertEqual(r.ranked[1].cost, 2240)
        XCTAssertEqual(tickets(r.ranked[0])?.card, 190)
    }

    func testWhoeverHasTheGAIsAdvisedToBuyNothing() {
        var profile = FareProfile()
        profile.age = 30
        profile.travelcard = .ga
        let r = FareRecommender.recommend(from: commute(days: 20), profile: profile, now: now)
        XCTAssertTrue(r.ranked.isEmpty)
        XCTAssertEqual(r.dayCount, 20)
    }

    func testTheGAFromTheNewTariff() {
        var profile = FareProfile()
        profile.age = 40
        profile.covered = true
        profile.hasHalfFare = true
        let december = EventDates.iso("2026-12-20T12:00:00+01:00")!
        let trips = (1 ... 20).flatMap { i -> [FareTrip] in
            let day = String(format: "2026-12-%02d", i)
            return [trip(day, hour: 7), trip(day, from: "Zürich HB", to: "Bern", hour: 17)]
        }.filter { ($0.departureDate ?? .distantFuture) <= december }
        let r = FareRecommender.recommend(from: trips, profile: profile, now: december)
        let annual = try! XCTUnwrap(r.ranked.first { $0.kind == .annualGA })
        XCTAssertEqual(annual.cost, 4095) // adult, from 2026-12-13
        let monthly = try! XCTUnwrap(r.ranked.first { $0.kind == .monthlyGA })
        XCTAssertEqual(monthly.cost, 365 * 6)
        XCTAssertEqual(r.ranked.first { $0.kind == .oneMonthGA }?.cost, 465)
        XCTAssertEqual(r.ranked, r.ranked.sorted { $0.cost < $1.cost })
    }

    func testOldTariffBeforeThe13th() {
        var profile = FareProfile()
        profile.age = 40
        profile.covered = true
        let r = FareRecommender.recommend(from: commute(days: 5), profile: profile, now: now)
        XCTAssertEqual(r.ranked.first { $0.kind == .annualGA }?.cost, 3995)
        XCTAssertEqual(r.ranked.first { $0.kind == .oneMonthGA }?.cost, 440)
    }

    func testAgeSixtyFourNeedsTheSeniorAnswer() {
        var profile = FareProfile()
        profile.age = 64
        profile.covered = true
        XCTAssertNil(FareRecommender.recommend(from: commute(days: 5), profile: profile, now: now).ranked
            .first { $0.kind == .annualGA })
        profile.seniorEligibility = true
        let r = FareRecommender.recommend(from: commute(days: 5), profile: profile, now: now)
        XCTAssertEqual(r.ranked.first { $0.kind == .annualGA }?.cost, 3040)
        XCTAssertEqual(r.ranked.first { $0.kind == .annualGA }?.label, "GA Travelcard for Seniors, annual payment")
    }

    func testSaverDayPassWinsWhenItIsCheaper() {
        var profile = FareProfile()
        profile.covered = true
        profile.saver = .init(full: 40, half: nil)
        let r = FareRecommender.recommend(
            from: [trip("2026-12-07"), trip("2026-12-07", from: "Zürich HB", to: "Bern", hour: 17)],
            profile: profile,
            now: now
        )
        XCTAssertEqual(r.ranked[0].cost, 40)
        XCTAssertEqual(r.ranked[0].label, "Saver Day Pass")
        XCTAssertEqual(tickets(r.ranked[0])?.saver, true)
    }

    func testHalfFareHolderWithoutReducedFareGetsHalfTheFullFare() {
        var profile = FareProfile()
        profile.hasHalfFare = true
        let r = FareRecommender.recommend(from: [trip("2026-12-07", fare: 56, half: nil)], profile: profile, now: now)
        XCTAssertEqual(r.ranked[0].cost, 28)
        XCTAssertEqual(tickets(r.ranked[0])?.estimated, true)
    }

    func testOnlyTheLastThirtyDaysAndDeparturesAlreadyTaken() {
        let old = trip("2026-10-01")
        let future = trip("2026-12-09")
        let r = FareRecommender.recommend(from: [old, future, trip("2026-12-07")], now: now)
        XCTAssertEqual(r.tripCount, 1)
        XCTAssertEqual(r.dayCount, 1)
    }

    func testADayWithAnUnpricedTripIsMissing() {
        let r = FareRecommender.recommend(
            from: [trip("2026-12-07"), trip("2026-12-07", from: "A", to: "B", fare: nil, half: nil),
                   trip("2026-12-06")],
            now: now
        )
        XCTAssertEqual(r.dayCount, 1)
        XCTAssertEqual(r.missingCount, 1)
    }

    func testTheRepeatedRouteIsFoundInEitherDirection() {
        let r = FareRecommender.recommend(from: commute(days: 4), now: now)
        XCTAssertEqual(r.repeatedRoute?.dayCount, 4)
        let single = FareRecommender.recommend(from: [trip("2026-12-07")], now: now)
        XCTAssertNil(single.repeatedRoute)
    }

    func testTheYouthFriendsPass() {
        var profile = FareProfile()
        profile.age = 20
        profile.covered = true
        profile.groupSize = 4
        profile.allUnder25 = true
        let r = FareRecommender.recommend(from: [trip("2026-12-07", fare: 100, half: 50)], profile: profile, now: now)
        XCTAssertEqual(r.ranked[0].cost, 20)
        XCTAssertEqual(r.ranked[0].label, "Friends Day Pass for Youth")
    }

    // MARK: The store

    private func store(keeping: Bool = true) -> FareStore {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let s = FareStore(defaults: d)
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

    func testRouteFareIsTheLatestTripOnTheRoute() {
        let s = store()
        s.confirm(
            from: "Bern",
            to: "Zürich HB",
            departure: EventDates.iso("2026-12-01T07:32:00+01:00")!,
            fare: 50,
            halfFare: 25
        )
        s.confirm(
            from: "bern ",
            to: "ZÜRICH HB",
            departure: EventDates.iso("2026-12-05T07:32:00+01:00")!,
            fare: 56,
            halfFare: 28
        )
        s.confirm(
            from: "Bern",
            to: "Basel SBB",
            departure: EventDates.iso("2026-12-06T07:32:00+01:00")!,
            fare: 40,
            halfFare: 20
        )
        let found = s.routeFare(from: "Bern", to: "Zürich HB", now: now)
        XCTAssertEqual(found?.0.fare, 56)
        XCTAssertEqual(found?.date, "2026-12-05")
        XCTAssertNil(s.routeFare(from: "Bern", to: "Luzern", now: now))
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
        let own = trip("2026-12-07"), all = FareStore.dummyTrips(now: now) + [own]
        XCTAssertEqual(all.filter { FareStore.counts($0, tools: false) }, [own])
        XCTAssertEqual(all.filter { FareStore.counts($0, tools: true) }, all)
    }

    func testProfileCleaning() {
        var p = FareProfile()
        p.age = 12; p.months = 13; p.groupSize = 2; p.saver = .init(full: 0, half: -3)
        let c = p.cleaned()
        XCTAssertNil(c.age); XCTAssertNil(c.months); XCTAssertEqual(c.groupSize, 2); XCTAssertNil(c.saver)
    }

    func testSpendingByDay() {
        let trips = [
            trip("2026-12-07"),
            trip("2026-12-07", from: "Zürich HB", to: "Bern", half: nil, hour: 17),
            trip("2026-12-04", fare: nil, half: 28),
            trip("2026-12-08", hour: 18),
            trip("2026-10-01")
        ]
        let full = FareRecommender.spending(trips, halfFare: false, now: now), half = FareRecommender.spending(
            trips,
            halfFare: true,
            now: now
        )
        XCTAssertEqual(full.count, 30)
        XCTAssertEqual(SwissDate.key(full[0].day), "2026-11-09")
        XCTAssertEqual(full.last?.trips, 0) // (tonight's has not left)
        XCTAssertEqual(full[28].amount, 112)
        XCTAssertEqual(half[28].amount, 56)
        XCTAssertNil(full[25].amount) // the full fare of the 4th is not known
        XCTAssertEqual(half[25].amount, 28)
    }
}
