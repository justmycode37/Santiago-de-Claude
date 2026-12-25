// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Sharing, keeping and finding a journey again, and its fare (src/app/journey-actions.ts, `startJourney` of
/// src/app/pill.ts, tools/test_via_plan.mts, tools/test_app_journey.mts).
final class JourneyShareTests: XCTestCase {
    private let me = JourneyEnd(title: "Your location", latitude: 46.94, longitude: 7.43), home = JourneyEnd(title: "Home", latitude: 47.38, longitude: 8.55)

    private func timeline(_ j: Kante_V1_Journey? = nil, via: JourneyVia? = nil) -> JourneyTimeline {
        JourneyTimeline(Journey(j ?? Fx.direct("a", dep: 10, late: 3)), destination: "Home", via: via)
    }

    // MARK: Words

    func testItsDescriptionHasALineARide() {
        XCTAssertEqual(timeline().description, "12:07 – 13:09 · IC 8\n12:13 Bern → 13:09 Zürich HB · IC 8")
        let foot = Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20))])
        XCTAssertEqual(timeline(foot).description, "12:00 – 12:20 · On foot")
    }

    /// The last second the engine can say is on 7 February 2106, at 07:28: a walk after it ends later than that.
    func testAJourneyAtTheEndOfAllTimesHasADescription() {
        let last = UInt32.max
        let late = Fx.journey("z", [
            Fx.ride("t", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", dep: last - 3600), to: Fx.call(2, "Zürich HB", arr: last)),
            Fx.walk(.egress, dep: last - 600, arr: last),
        ])
        let t = timeline(late)
        XCTAssertGreaterThan(t.end, Double(last))
        XCTAssertEqual(t.description, "06:28 – 07:28 · IC 8\n06:28 Bern → 07:28 Zürich HB · IC 8")
        XCTAssertEqual(JourneyCopy(t, now: Date(kante: Fx.noon))?.rides.first?.arr, "07:28")
    }

    func testWhenAndTheTextOfAShare() {
        var s = SharedJourney(from: JourneyEnd(title: "Bern", latitude: 46.9, longitude: 7.4), to: home, arriveBy: true, at: Int(Fx.at(60)), rides: "x")
        let now = Date(kante: Fx.noon)
        XCTAssertEqual(s.when(now: now), "Arrives by 13:00 · Today")
        XCTAssertEqual(s.shareText(now: now), "Bern to Home: Arrives by 13:00 · Today")
        s.arriveBy = false
        s.description = "12:07 – 13:09 · IC 8"
        XCTAssertEqual(s.when(now: now), "Leaves 13:00 · Today")
        XCTAssertEqual(s.shareText(now: now), "Bern to Home: 12:07 – 13:09 · IC 8")
    }

    // MARK: For all

    func testALinkStartsAtTheStopItBoardsAt() {
        let t = timeline(), s = t.shown(from: me, to: home, arriveBy: false, options: nil), all = t.forAll(s)
        XCTAssertEqual(s.at, Int(t.journey.dep))
        XCTAssertEqual([all.from.title, all.from.kanteID, all.to.title], ["Bern", "st:Parentch:1:sloid:7000", "Home"])
        XCTAssertEqual(all.at, Int(Fx.at(9)), "a minute before the timetabled departure")
        XCTAssertEqual(all.description?.hasPrefix("12:13 – 13:09"), true)
        let picked = t.forAll(t.shown(from: home, to: home, arriveBy: false, options: nil))
        XCTAssertEqual([picked.from.title, "\(picked.at)"], ["Home", "\(t.journey.dep)"], "a start picked is told")
    }

    /// From on board it is looked for early enough to walk to the platform of the stop passed last.
    func testAJourneyFromOnBoardIsFoundAgain() {
        var leg = Fx.ride("ic", line: Fx.ic, headsign: "Zug", from: Fx.call(1, "Bern", dep: Fx.at(10)), to: Fx.call(2, "Zug", arr: Fx.at(60)))
        leg.ride.onboard = true
        let t = JourneyTimeline(Journey(Fx.journey("on", [leg])), destination: "Home")
        let s = t.shown(from: home, to: home, arriveBy: false, options: nil)
        XCTAssertEqual(s.at, Int(Fx.at(5)))
        XCTAssertEqual([s.from.title, s.from.kanteID], ["Bern", "st:Parentch:1:sloid:7000"], "not from where the trip began")
        XCTAssertEqual(timeline().shown(from: home, to: home, arriveBy: false, options: nil).from, home)
    }

    func testALinkToWhereTheSenderIsEndsAtTheStop() {
        let t = timeline(), all = t.forAll(t.shown(from: home, to: me, arriveBy: true, options: nil))
        XCTAssertEqual([all.to.title, "\(all.at)"], ["Zürich HB", "\(Fx.at(67))"])
    }

    func testAViaAtTheFirstStopKeepsTheStart() {
        let via = JourneyVia(place: JourneyEnd(title: "Bern", latitude: 46.96, longitude: 7.44, kanteID: "st:Parentch:1:sloid:7000"), stayS: 0)
        let t = timeline(via: via), s = t.shown(from: me, to: home, arriveBy: false, options: nil)
        XCTAssertEqual(t.forAll(s).from.title, "Shared start")
        XCTAssertEqual(t.toKeep(s, bySender: false).journey.from.title, "Your location")
    }

    func testWhatIsSaved() {
        let t = timeline(), options = Kante_V1_PlanOptions.with { $0.walkSpeed = 1 }
        let kept = t.toKeep(t.shown(from: me, to: home, arriveBy: false, options: options), bySender: false)
        XCTAssertEqual([kept.journey.from.title, "\(kept.journey.at)", "\(kept.dep)", "\(kept.arr)"], ["Bern", "\(Fx.at(9))", "\(Fx.at(13))", "\(Fx.at(69))"])
        XCTAssertNil(kept.journey.options)
        XCTAssertNotNil(t.toKeep(t.shown(from: me, to: home, arriveBy: false, options: options), bySender: true).journey.options)
    }

    // MARK: The link

    func testAShortLinkElseTheOneThatHoldsItself() async {
        let engine = URL(string: "https://engine.test")!
        let s = SharedJourney(from: home, to: home, arriveBy: false, at: 9, rides: "a|1|2", options: .with { $0.walkSpeed = 1 })
        let refusing = Counter()
        let short = await s.shareLink(save: { r in
            await refusing.add()
            if r.hasOptions { throw KanteError(reason: .refused, code: 3) }
            return .with { $0.id = "Ab3dE6fG9h" }
        }, engine: engine)
        XCTAssertEqual(short?.url.absoluteString, "https://engine.test/s/Ab3dE6fG9h")
        let asked = await refusing.n
        XCTAssertEqual(asked, 2, "asked again without the options")
        for answer in ["nope", nil] {
            let long = await s.shareLink(save: { _ in
                guard let answer else { throw KanteError(reason: .down) }
                return .with { $0.id = answer }
            }, engine: engine)
            XCTAssertEqual(long?.short, false)
            XCTAssertEqual(long?.url.fragment?.hasPrefix("r=d9~"), true)
        }
    }
    private actor Counter { var n = 0; func add() { n += 1 } }

    // MARK: Found again

    private actor Engine {
        var asked: [Kante_V1_PlanRequest] = []
        let answer: @Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse
        init(_ answer: @escaping @Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse) { self.answer = answer }
        func plan(_ r: Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse { asked.append(r); return try answer(r) }
        nonisolated var planner: JourneyPlanner { JourneyPlanner(plan: { try await self.plan($0) }) }
    }
    private let own = Kante_V1_PlanOptions.with { $0.maxWalkMin = 20; $0.walkSpeed = 1.3 }

    func testFoundALittleEarlier() async throws {
        let a = Fx.direct("a", dep: 10), b = Fx.direct("b", dep: 40), early = Fx.at(30) - 20 * 60
        let e = Engine { r in .with { $0.journeys = r.time == early ? [a, b] : [b] } }
        let s = SharedJourney(from: me, to: home, arriveBy: false, at: Int(Fx.at(30)), rides: Journey(a).ridesKey)
        let f = try await e.planner.find(s, options: own, lessOutside: false)
        XCTAssertEqual(f.result?.shared?.id, "a")
        XCTAssertEqual(f.query?.date, Date(kante: early))
        XCTAssertFalse(f.bySender)
        let times = await e.asked.map(\.time)
        XCTAssertEqual(times, [Fx.at(30), early], "the first plan is not made twice")
    }

    func testFoundOnTheNextPage() async throws {
        let a = Fx.direct("a", dep: 40), b = Fx.direct("b", dep: 10)
        let e = Engine { r in .with { $0.journeys = r.page == "l" ? [a] : [b]; if r.page.isEmpty { $0.later = "l"; $0.earlier = "e" } } }
        let f = try await e.planner.find(SharedJourney(from: me, to: home, arriveBy: false, at: Int(Fx.at(5)), rides: Journey(a).ridesKey), options: own, lessOutside: false)
        XCTAssertEqual(f.result?.best.id, "a")
        XCTAssertEqual(f.result?.list.map(\.id), ["b", "a"])
        let pages = await e.asked.map(\.page)
        XCTAssertEqual(pages, ["", "l"])
    }

    func testFoundOnlyAsTheSenderWalks() async throws {
        let theirs = Fx.direct("t", dep: 5), mine = Fx.direct("m", dep: 20)
        let e = Engine { r in .with { $0.journeys = r.options.walkSpeed > 2 ? [theirs, mine] : [mine]; $0.later = r.page.isEmpty ? "l" : "" } }
        var s = SharedJourney(from: me, to: home, arriveBy: false, at: Int(Fx.at(0)), rides: Journey(theirs).ridesKey, options: .with { $0.walkSpeed = 2.5 })
        let f = try await e.planner.find(s, options: own, lessOutside: true)
        XCTAssertTrue(f.bySender)
        XCTAssertEqual(f.result?.list.map(\.id), ["t", "m"], "among the reader's own")
        XCTAssertEqual(f.result?.best.id, "t")
        s.options = nil
        let none = try await e.planner.find(s, options: own, lessOutside: false)
        XCTAssertNil(none.result?.shared)
        XCTAssertEqual(none.result?.best.id, "m")
    }

    func testOnlyADayOutsideTheTimetableCountsAsNothingFound() async {
        let b = Fx.direct("b", dep: 10), first = Fx.at(30)
        for (code, thrown) in [(11, false), (14, true)] {
            let e = Engine { r in
                if r.time != first { throw KanteError(reason: code == 11 ? .refused : .down, code: code) }
                return .with { $0.journeys = [b] }
            }
            let f = try? await e.planner.find(SharedJourney(from: me, to: home, arriveBy: false, at: Int(first), rides: "x|1|2"), options: own, lessOutside: false)
            XCTAssertEqual(f == nil, thrown)
        }
    }

    func testTheSendersPaceInReasonableBounds() {
        func pace(_ set: (inout Kante_V1_PlanOptions) -> Void) -> Kante_V1_PlanOptions? { var o = Kante_V1_PlanOptions(); set(&o); return JourneyPlanner.pace(of: o, over: own) }
        XCTAssertNil(JourneyPlanner.pace(of: nil, over: own))
        XCTAssertNil(pace { $0.walkSpeed = 9 })
        XCTAssertNil(pace { $0.maxWalkMin = 500 })
        XCTAssertNil(pace { $0.transferMarginS = -3600 })
        let p = pace { $0.transferMarginS = 120; $0.modes = [.rail] }
        XCTAssertEqual([Int(p?.transferMarginS ?? 0), Int(p?.maxWalkMin ?? 0), p?.modes.count ?? 0], [120, 20, 1])
    }

    func testATimeFarAwayIsNoJourney() throws {
        XCTAssertNil(SharedJourney(fragment: "r=a1z141z3~~A~~B~~~7~47~8~47.5"))
        let s = SharedJourney(from: me, to: home, arriveBy: true, at: Int(Fx.at(0)), rides: "")
        XCTAssertNotNil(SharedJourney(record: s.record))
        var far = s.record
        far.at = .max
        XCTAssertNil(SharedJourney(record: far))
        XCTAssertEqual(Date(timeIntervalSince1970: 1e12).kanteSeconds, .max)
        XCTAssertEqual(Date(timeIntervalSince1970: -5).kanteSeconds, 0)
        XCTAssertEqual(Date(timeIntervalSince1970: .nan).kanteSeconds, 0)
    }

    // MARK: The copy kept

    func testTheCopyHelpsForItsOwnTripWhileItLasts() throws {
        let ride = Fx.ride("t", line: Fx.tram9, headsign: "W", from: Fx.call(1, "Bern", label: "A", dep: Fx.at(5)), to: Fx.call(2, "Thun", arr: Fx.at(25)))
        let c = try XCTUnwrap(JourneyCopy(timeline(Fx.journey("j", [ride])), now: Date(kante: Fx.noon)))
        XCTAssertEqual(c.rides, [.init(dep: "12:05", line: "Tram 9", from: "Bern", fromAt: "Bay A", arr: "12:25", to: "Thun", toAt: "")])
        XCTAssertEqual(c.title, "Your journey as it was at 12:00")
        func read(_ to: String, _ min: Int) -> JourneyCopy? { JourneyCopy(data: c.data, to: to, now: Date(kante: Fx.at(min))) }
        XCTAssertEqual(read("Home", 54), c)
        XCTAssertNil(read("Bern", 10))
        XCTAssertNil(read("Home", 56), "half an hour after its end")
        XCTAssertNil(JourneyCopy(data: Data("{}".utf8), to: "Home"))
        XCTAssertNil(JourneyCopy(timeline(Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(9))]))))
    }

    func testTheCopyLeavesTheDeviceOnceItIsOver() throws {
        let name = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name)), day = 24 * 60
        defer { d.removePersistentDomain(forName: name) }
        func copy(rides min: Int) throws -> Data {
            let ride = Fx.ride("t", line: Fx.tram9, headsign: "W", from: Fx.call(1, "Bern", label: "A", dep: Fx.at(5)), to: Fx.call(2, "Thun", arr: Fx.at(min)))
            return try XCTUnwrap(JourneyCopy(timeline(Fx.journey("j", [ride])), now: Date(kante: Fx.noon))?.data)
        }
        /// What is there after a start so many minutes after it was kept.
        func left(_ data: Data, _ min: Int) -> Data? {
            d.set(data, forKey: JourneyCopy.key)
            JourneyCopy.dropGone(d, now: Date(kante: Fx.at(min)))
            return d.data(forKey: JourneyCopy.key)
        }
        let short = try copy(rides: 25), long = try copy(rides: 20 * 60)
        for min in [0, 54, 56, day + 54] { XCTAssertEqual(left(short, min), short, "\(min)") }
        XCTAssertNil(left(short, day + 56), "half an hour after its end, by any clock")
        for min in [12 * 60, day + 12 * 60] { XCTAssertEqual(left(long, min), long, "\(min)") }
        XCTAssertNil(left(long, day + 12 * 60 + 1), "12 hours after it was kept")
        XCTAssertNil(left(Data("{}".utf8), 0), "nobody can read it")
        d.removeObject(forKey: JourneyCopy.key)
        JourneyCopy.dropGone(d, now: Date(kante: Fx.noon))
        XCTAssertNil(d.object(forKey: JourneyCopy.key))
    }

    // MARK: The fare

    private func fareJourney() -> Journey {
        Journey(Fx.journey("f", [Fx.ride("t", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7", dep: Fx.at(5), aimedDep: Fx.at(2)),
                                         to: Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(58)))]))
    }
    private func connection(dep: String = "2026-12-08T12:02:00+0100", category: String = "IC") -> String {
        """
        {"sections":[{"walk":{"duration":60},"journey":null},{"journey":{"category":"\(category)"},"departure":{"station":{"id":"8507000"},"departure":"\(dep)"},
        "arrival":{"station":{"id":"8503000"},"arrival":"2026-12-08T12:58:00+0100"}}]}
        """
    }

    func testTheFareIsAskedForTheSameTrainsOnly() async throws {
        let j = fareJourney(), url = try XCTUnwrap(FareQuote.connectionsURL(j)).absoluteString
        XCTAssertEqual(url, "https://transport.opendata.ch/v1/connections?from=8507000&to=8503000&date=2026-12-08&time=12:02&limit=5")
        func match(_ c: String...) -> Bool { FareQuote.match(Data("{\"connections\":[\(c.joined(separator: ","))]}".utf8), j) != nil }
        XCTAssertTrue(match(connection(), connection(dep: "2026-12-08T12:32:00+0100")))
        XCTAssertFalse(match(connection(category: "IR")))
        XCTAssertFalse(match(connection(dep: "2026-12-08T12:03:00+0100")))
        XCTAssertFalse(match(connection(), connection()), "which of the two is not certain")
        let c = connection()
        let fare = try await FareQuote.ask(j) { r in
            Data((r.httpMethod == "POST" ? #"{"currency":"CHF","fares":{"2nd":{"full":51,"halfFare":25.5}}}"# : "{\"connections\":[\(c)]}").utf8)
        }
        XCTAssertEqual(fare, FareQuote(full: 51, halfFare: 25.5))
        let none = try await FareQuote.ask(j) { _ in nil }
        XCTAssertNil(none)
        do {
            _ = try await FareQuote.ask(j) { _ in throw URLError(.timedOut) }
            XCTFail("no network is no answer")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    }

    /// What was typed is what they paid, whatever comes later.
    func testATypedPriceStays() {
        var e = FareEntry()
        e.propose(nil)
        e.type(nil)
        XCTAssertFalse(e.isTyped, "the empty field was only left again")
        e.propose(51)
        XCTAssertEqual(e.amount, 51, "the fare came later")
        e.propose(25.5)
        XCTAssertEqual(e.amount, 25.5, "with the Half Fare Travelcard")
        e.type(19)
        e.propose(51)
        XCTAssertEqual(e.amount, 19)
    }

    func testAFareAsItIsSaid() {
        let f = FareQuote(full: 51, halfFare: 25.5)
        XCTAssertEqual(f.text(halfFare: false)?.price, "CHF 51")
        XCTAssertEqual(f.text(halfFare: true)?.price, "CHF 25.50")
        XCTAssertEqual(f.text(halfFare: true)?.rate, "Half Fare · 2nd class")
        XCTAssertEqual(f.text(halfFare: false)?.rate, "Full fare · 2nd class")
        XCTAssertNil(FareQuote(full: 9, halfFare: nil).text(halfFare: true))
        // over the ticket button: live before saved
        func shown(_ q: FareQuote?, _ saved: Double?, _ half: Bool?) -> [String] { FareQuote.shown(q, saved: saved, halfFare: half).map { [$0.price, $0.rate, "\($0.isSaved)"] } ?? [] }
        XCTAssertEqual(shown(f, 20, true), ["CHF 25.50", "Half Fare · 2nd class", "false"])
        XCTAssertEqual(shown(nil, 28, true), ["CHF 28", "Half Fare · Saved price", "true"])
        XCTAssertEqual(shown(nil, 56, false), ["CHF 56", "Full fare · Saved price", "true"])
        XCTAssertEqual(shown(nil, nil, true), [])
        // whether they have a Half Fare Travelcard nobody has said yet: both
        XCTAssertEqual(shown(f, 20, nil), ["CHF 51", "2nd class · CHF 25.50 with Half Fare", "false"])
        XCTAssertEqual(shown(FareQuote(full: 9, halfFare: nil), nil, nil), ["CHF 9", "Full fare · 2nd class", "false"])
        XCTAssertEqual(shown(nil, 56, nil), ["CHF 56", "Full fare · Saved price", "true"])
        for bad in [#"{"currency":"EUR","fares":{"2nd":{"full":5}}}"#, #"{"currency":"CHF","fares":{"2nd":{"full":-5}}}"#, "x"] { XCTAssertNil(FareQuote(answer: Data(bad.utf8))) }
    }

    func testAnAmountOfAnySizeIsSaid() {
        for (amount, text) in [(0, "CHF 0"), (-0.0, "CHF 0"), (12, "CHF 12"), (12.4, "CHF 12.40"), (25.5, "CHF 25.50"), (19.999, "CHF 20.00"), (6520, "CHF 6520")] as [(Double, String)] {
            XCTAssertEqual(FareQuote.money(amount), text)
        }
        for amount in [1e19, 1e300, -1e300, .infinity, .nan] as [Double] { XCTAssertTrue(FareQuote.money(amount).hasPrefix("CHF "), "\(amount)") }
        let huge = FareQuote(answer: Data(#"{"currency":"CHF","fares":{"2nd":{"full":1e300}}}"#.utf8))
        XCTAssertEqual(huge?.text(halfFare: false)?.price.hasPrefix("CHF 1"), true)
    }
}
