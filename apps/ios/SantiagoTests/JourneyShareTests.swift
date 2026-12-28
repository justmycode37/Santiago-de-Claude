// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Sharing, keeping and finding a journey again, and its fare (apps/web/src/app/journey-actions.ts, `startJourney` of
/// apps/web/src/app/pill.ts, apps/web/tests/test_via_plan.mts, apps/web/tests/test_app_journey.mts).
final class JourneyShareTests: XCTestCase {
    private let me = JourneyEnd(title: "Your location", latitude: 46.94, longitude: 7.43), home = JourneyEnd(
        title: "Home",
        latitude: 47.38,
        longitude: 8.55
    )

    private func timeline(_ j: Kante_V1_Journey? = nil, via: JourneyVia? = nil) -> JourneyTimeline {
        JourneyTimeline(Journey(j ?? Fx.direct("a", dep: 10, late: 3)), destination: "Home", via: via)
    }

    // MARK: Words

    func testItsDescriptionHasALineARide() {
        XCTAssertEqual(timeline().description, "12:07 – 13:09 · IC 8\n12:13 Bern → 13:09 Zürich HB · IC 8")
        let foot = Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20))])
        XCTAssertEqual(timeline(foot).description, "12:00 – 12:20 · On foot")
    }

    func testWhenAndTheTextOfAShare() {
        var s = SharedJourney(
            from: JourneyEnd(title: "Bern", latitude: 46.9, longitude: 7.4),
            to: home,
            arriveBy: true,
            at: Int(Fx.at(60)),
            rides: "x"
        )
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
        var leg = Fx.ride(
            "ic",
            line: Fx.ic,
            headsign: "Zug",
            from: Fx.call(1, "Bern", dep: Fx.at(10)),
            to: Fx.call(2, "Zug", arr: Fx.at(60))
        )
        leg.ride.onboard = true
        let t = JourneyTimeline(Journey(Fx.journey("on", [leg])), destination: "Home")
        let s = t.shown(from: home, to: home, arriveBy: false, options: nil)
        XCTAssertEqual(s.at, Int(Fx.at(5)))
        XCTAssertEqual(
            [s.from.title, s.from.kanteID],
            ["Bern", "st:Parentch:1:sloid:7000"],
            "not from where the trip began"
        )
        XCTAssertEqual(timeline().shown(from: home, to: home, arriveBy: false, options: nil).from, home)
    }

    func testALinkToWhereTheSenderIsEndsAtTheStop() {
        let t = timeline(), all = t.forAll(t.shown(from: home, to: me, arriveBy: true, options: nil))
        XCTAssertEqual([all.to.title, "\(all.at)"], ["Zürich HB", "\(Fx.at(67))"])
    }

    func testAViaAtTheFirstStopKeepsTheStart() {
        let via = JourneyVia(
            place: JourneyEnd(title: "Bern", latitude: 46.96, longitude: 7.44, kanteID: "st:Parentch:1:sloid:7000"),
            stayS: 0
        )
        let t = timeline(via: via), s = t.shown(from: me, to: home, arriveBy: false, options: nil)
        XCTAssertEqual(t.forAll(s).from.title, "Shared start")
        XCTAssertEqual(t.toKeep(s, bySender: false).journey.from.title, "Your location")
    }

    func testWhatIsSaved() {
        let t = timeline(), options = Kante_V1_PlanOptions.with { $0.walkSpeed = 1 }
        let kept = t.toKeep(t.shown(from: me, to: home, arriveBy: false, options: options), bySender: false)
        XCTAssertEqual(
            [kept.journey.from.title, "\(kept.journey.at)", "\(kept.dep)", "\(kept.arr)"],
            ["Bern", "\(Fx.at(9))", "\(Fx.at(13))", "\(Fx.at(69))"]
        )
        XCTAssertNil(kept.journey.options)
        XCTAssertNotNil(t.toKeep(t.shown(from: me, to: home, arriveBy: false, options: options), bySender: true).journey
            .options)
    }

    // MARK: The link

    func testAShortLinkElseTheOneThatHoldsItself() async {
        let engine = URL(string: "https://engine.test")!
        let s = SharedJourney(
            from: home,
            to: home,
            arriveBy: false,
            at: 9,
            rides: "a|1|2",
            options: .with { $0.walkSpeed = 1 }
        )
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
    private actor Counter { var n = 0; func add() {
        n += 1
    } }

    // MARK: Found again

    private actor Engine {
        var asked: [Kante_V1_PlanRequest] = []
        let answer: @Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse
        init(_ answer: @escaping @Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse) {
            self.answer = answer
        }
        func plan(_ r: Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse {
            asked.append(r); return Fx.chosen(try answer(r), for: r)
        }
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
        let e = Engine { r in
            .with { $0.journeys = r.page == "l" ? [a] : [b]; if r.page.isEmpty { $0.later = "l"; $0.earlier = "e" } }
        }
        let f = try await e.planner.find(
            SharedJourney(from: me, to: home, arriveBy: false, at: Int(Fx.at(5)), rides: Journey(a).ridesKey),
            options: own,
            lessOutside: false
        )
        XCTAssertEqual(f.result?.best.id, "a")
        XCTAssertEqual(f.result?.list.map(\.id), ["b", "a"])
        let pages = await e.asked.map(\.page)
        XCTAssertEqual(pages, ["", "l"])
    }

    // MARK: Opened again (apps/web/tests/test_via_plan.mts, group 31)

    /// Among the engine's own choice too: its pages know of the one that joined.
    func testOneThatJoinsTheEnginesChoiceStaysOnItsPages() async throws {
        let its = Fx.direct("its", dep: 243), first = Fx.direct("first", dep: 4), next = Fx.direct("next", dep: 120)
        let e = Engine { r in
            let isIts = r.hasTime, j = r.page.isEmpty ? (isIts ? its : first) : next
            return .with { a in
                a.journeys = [j]
                if r.page.isEmpty { a.later = "l1" }
                a.choice.offers = r.choose.shown
                    .offers + [.with { $0.id = j.id; $0.rides = "h" + j.id; $0.dep = j.dep; $0.arr = j.arr }]
                a.choice.best = r.page.isEmpty ? j.id : r.choose.shown.best
                if isIts { a.choice.wanted = j.id }
                else if r.choose.shown.hasWanted { a.choice.wanted = r.choose.shown.wanted }
            }
        }
        let s = SharedJourney(from: me, to: home, arriveBy: false, at: Int(Fx.at(240)), rides: Journey(its).ridesKey)
        let f = try await e.planner.find(s, at: JourneyTimeQuery(), options: own, lessOutside: false),
            r = try XCTUnwrap(f.result)
        XCTAssertEqual(r.list.map(\.id), ["first", "its"])
        XCTAssertEqual(r.choice?.offers.map(\.id), ["first", "its"])
        let more = try await e.planner.more(r, earlier: false, lessOutside: false)
        XCTAssertEqual(more?.result.best.id, "its")
        XCTAssertEqual(more?.result.shared?.id, "its")
        XCTAssertEqual(more?.result.list.contains { $0.id == "its" }, true)
    }

    /// Found at its own time, which is not taken for one picked: once, in the list of the time picked, wherever it is found.
    func testOneOpenedAgainJoinsTheListOfTheTimePicked() async throws {
        let now = JourneyTimeQuery(), at10 = JourneyTimeQuery(
            arriveBy: true,
            date: SwissTime.moment(date: "2026-12-27", time: "10:00")!
        )
        // (what it is, the minute it leaves, found on the next page of its own time, the time picked)
        for (what, dep, isPageOn, picked) in [
            ("it has left", -16, false, now),
            ("reached with Later", 240, false, now),
            ("arriving by", 240, false, at10),
            ("a saved one, a page on", 20, true, nil)
        ] {
            let its = Fx.direct("its", dep: dep + 3), first = Fx.direct("first", dep: 4), next = Fx.direct(
                "next",
                dep: 120
            )
            let e = Engine { r in
                let isAtIts = r.hasTime && !r.arriveBy && abs(Int(r.time) - Int(Fx.at(dep))) < 60,
                    isPage = !r.page.isEmpty
                return .with {
                    $0.journeys = [(isPageOn ? isPage : !isPage && isAtIts) ? its : isPage ? next : first]; $0
                        .later = "l1"; $0.earlier = "e1"
                }
            }
            let s = SharedJourney(
                from: me,
                to: home,
                arriveBy: false,
                at: Int(Fx.at(isPageOn ? 0 : dep)),
                rides: Journey(its).ridesKey
            )
            let f = try await e.planner.find(s, at: picked ?? s.query(), options: own, lessOutside: false)
            XCTAssertEqual(f.result?.shared?.id, "its", what)
            XCTAssertEqual(f.result?.best.id, "its", what)
            XCTAssertEqual(f.result?.list.map(\.id), dep < 1 ? ["its", "first"] : ["first", "its"], what)
            XCTAssertNil(f.query, "the time picked stays, \(what)")
            XCTAssertFalse(f.bySender, what)
            let asked = await e.asked
            XCTAssertEqual(asked[0].hasTime ? asked[0].time : nil, (picked ?? s.query()).date?.kanteSeconds, what)
            var plain = asked[0]
            plain.clearChoose()
            XCTAssertEqual(f.result?.request, plain, "more journeys are those of the time picked, \(what)")
            // a shared link: at its sender's time, with the journeys of that
            let link = try await e.planner.find(s, options: own, lessOutside: false)
            XCTAssertEqual(link.result?.shared?.id, "its", what)
            if !isPageOn { XCTAssertEqual(link.result?.list.map(\.id), ["its"], what) }
        }
    }

    /// Nothing goes at the time picked: the journeys of its own time are there, and the time stays all the same.
    func testOneOpenedAgainWhereNothingElseGoes() async throws {
        let its = Fx.direct("its", dep: 10), other = Fx.direct("other", dep: 30)
        let e = Engine { r in .with { $0.journeys = r.hasTime ? [its, other] : [] } }
        let f = try await e.planner.find(
            SharedJourney(from: me, to: home, arriveBy: false, at: Int(Fx.at(7)), rides: Journey(its).ridesKey),
            at: JourneyTimeQuery(),
            options: own,
            lessOutside: false
        )
        XCTAssertEqual(f.result?.list.map(\.id), ["its", "other"])
        XCTAssertNil(f.query)
    }

    func testFoundOnlyAsTheSenderWalks() async throws {
        let theirs = Fx.direct("t", dep: 5), mine = Fx.direct("m", dep: 20)
        let e = Engine { r in
            .with {
                $0.journeys = r.options.walkSpeed > 2 ? [theirs, mine] : [mine]; $0.later = r.page.isEmpty ? "l" : ""
            }
        }
        var s = SharedJourney(
            from: me,
            to: home,
            arriveBy: false,
            at: Int(Fx.at(0)),
            rides: Journey(theirs).ridesKey,
            options: .with { $0.walkSpeed = 2.5 }
        )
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
            let f = try? await e.planner.find(
                SharedJourney(from: me, to: home, arriveBy: false, at: Int(first), rides: "x|1|2"),
                options: own,
                lessOutside: false
            )
            XCTAssertEqual(f == nil, thrown)
        }
    }

    func testTheSendersPaceInReasonableBounds() {
        func pace(_ set: (inout Kante_V1_PlanOptions) -> Void)
            -> Kante_V1_PlanOptions?
        {
            var o = Kante_V1_PlanOptions(); set(&o); return JourneyPlanner.pace(
                of: o,
                over: own
            )
        }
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
        let ride = Fx.ride(
            "t",
            line: Fx.tram9,
            headsign: "W",
            from: Fx.call(1, "Bern", label: "A", dep: Fx.at(5)),
            to: Fx.call(2, "Thun", arr: Fx.at(25))
        )
        let c = try XCTUnwrap(JourneyCopy(timeline(Fx.journey("j", [ride])), now: Date(kante: Fx.noon)))
        XCTAssertEqual(
            c.rides,
            [.init(dep: "12:05", line: "Tram 9", from: "Bern", fromAt: "Bay A", arr: "12:25", to: "Thun", toAt: "")]
        )
        XCTAssertEqual(c.title, "Your journey as it was at 12:00")
        func read(_ to: String, _ min: Int) -> JourneyCopy? {
            JourneyCopy(
                data: c.data,
                to: to,
                now: Date(kante: Fx.at(min))
            )
        }
        XCTAssertEqual(read("Home", 54), c)
        XCTAssertNil(read("Bern", 10))
        XCTAssertNil(read("Home", 56), "half an hour after its end")
        XCTAssertNil(JourneyCopy(data: Data("{}".utf8), to: "Home"))
        XCTAssertNil(JourneyCopy(timeline(Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(9))]))))
    }

    // MARK: The fare

    private func fareJourney() -> Journey {
        Journey(Fx.journey(
            "f",
            [Fx.ride(
                "t",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7", dep: Fx.at(5), aimedDep: Fx.at(2)),
                to: Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(58))
            )]
        ))
    }
    private func connection(dep: String = "2026-12-08T12:02:00+0100", category: String = "IC") -> String {
        """
        {"sections":[{"walk":{"duration":60},"journey":null},{"journey":{"category":"\(category)"},"departure":{"station":{"id":"8507000"},"departure":"\(dep)"},
        "arrival":{"station":{"id":"8503000"},"arrival":"2026-12-08T12:58:00+0100"}}]}
        """
    }

    func testTheFareIsAskedForTheSameTrainsOnly() async throws {
        let j = fareJourney(), url = try XCTUnwrap(FareQuote.connectionsURL(j)).absoluteString
        XCTAssertEqual(
            url,
            "https://transport.opendata.ch/v1/connections?from=8507000&to=8503000&date=2026-12-08&time=12:02&limit=5"
        )
        func match(_ c: String...) -> Bool {
            FareQuote.match(
                Data("{\"connections\":[\(c.joined(separator: ","))]}".utf8),
                j
            ) != nil
        }
        XCTAssertTrue(match(connection(), connection(dep: "2026-12-08T12:32:00+0100")))
        XCTAssertFalse(match(connection(category: "IR")))
        XCTAssertFalse(match(connection(dep: "2026-12-08T12:03:00+0100")))
        XCTAssertFalse(match(connection(), connection()), "which of the two is not certain")
        let c = connection()
        let fare = try await FareQuote.ask(j) { r in
            Data((r
                    .httpMethod == "POST" ? #"{"currency":"CHF","fares":{"2nd":{"full":51,"halfFare":25.5}}}"# :
                    "{\"connections\":[\(c)]}").utf8)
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
        e.propose(nil, half: false)
        e.type(nil, half: false)
        XCTAssertFalse(e.isTyped(half: false), "the empty field was only left again")
        e.propose(51, half: false)
        XCTAssertEqual(e.amount(half: false), 51, "the fare came later")
        e.type(19, half: false)
        e.propose(51, half: false)
        XCTAssertEqual(e.amount(half: false), 19)
        // it is for the travelcard it was typed for
        e.propose(25.5, half: true)
        XCTAssertEqual(e.amount(half: true), 25.5, "with the Half Fare Travelcard")
        e.type(9.5, half: true)
        XCTAssertEqual([false, true].map(e.amount(half:)), [19, 9.5])
        e.type(nil, half: true)
        e.propose(25.5, half: true)
        XCTAssertNil(e.amount(half: true), "emptied")
    }

    /// A price with a minus was pasted, and then the other travelcard chosen: it is not saved, nor does it empty the price kept before.
    func testAPriceThatIsNoneNeverReplacesTheOneKept() {
        var e = FareEntry()
        func kept() {
            e.propose(51, half: false); e.propose(25.5, half: true)
        }
        kept()
        for wrong in [-5, -Double.infinity, .nan] {
            e.type(wrong, half: true)
            XCTAssertFalse(e.isSound(half: true), "\(wrong): \"Save\" is off while it is on show")
            XCTAssertTrue(e.isSound(half: false))
            e.dropUnsound(half: true)
            kept()
            XCTAssertEqual([false, true].map(e.amount(half:)), [51, 25.5], "\(wrong)")
        }
        for right in [nil, 0, 19] as [Double?] {
            e.type(right, half: true)
            XCTAssertTrue(e.isSound(half: true))
            e.dropUnsound(half: true)
            kept()
            XCTAssertEqual(e.amount(half: true), right, "typed, or emptied by hand")
        }
    }

    func testAFareAsItIsSaid() {
        let f = FareQuote(full: 51, halfFare: 25.5)
        XCTAssertEqual(f.text(halfFare: false)?.price, "CHF 51")
        XCTAssertEqual(f.text(halfFare: true)?.price, "CHF 25.50")
        XCTAssertEqual(f.text(halfFare: true)?.rate, "Half Fare · 2nd class")
        XCTAssertEqual(f.text(halfFare: false)?.rate, "Full fare · 2nd class")
        XCTAssertNil(FareQuote(full: 9, halfFare: nil).text(halfFare: true))
        // over the ticket button: live before saved
        func shown(_ q: FareQuote?, _ saved: Double?, _ card: Travelcard?) -> [String] {
            FareQuote.shown(
                q,
                saved: saved,
                card: card
            ).map { [$0.price, $0.rate, "\($0.isSaved)"] } ?? []
        }
        XCTAssertEqual(shown(f, 20, .halfFare), ["CHF 25.50", "Half Fare · 2nd class", "false"])
        XCTAssertEqual(shown(nil, 28, .halfFare), ["CHF 28", "Half Fare · Saved price", "true"])
        XCTAssertEqual(shown(nil, 56, Travelcard.none), ["CHF 56", "Full fare · Saved price", "true"])
        XCTAssertEqual(shown(nil, nil, .halfFare), [])
        // whether they have a Half Fare Travelcard nobody has said yet: both
        XCTAssertEqual(shown(f, 20, nil), ["CHF 51", "2nd class · CHF 25.50 with Half Fare", "false"])
        XCTAssertEqual(shown(FareQuote(full: 9, halfFare: nil), nil, nil), ["CHF 9", "Full fare · 2nd class", "false"])
        XCTAssertEqual(shown(nil, 56, nil), ["CHF 56", "Full fare · Saved price", "true"])
        XCTAssertEqual(shown(f, nil, .ga), ["GA", "", "false"], "in place of the price")
        XCTAssertEqual(shown(nil, 56, .ga), ["GA", "", "false"])
        XCTAssertEqual(shown(nil, nil, .ga), [])
        for bad in [
            #"{"currency":"EUR","fares":{"2nd":{"full":5}}}"#,
            #"{"currency":"CHF","fares":{"2nd":{"full":-5}}}"#,
            "x"
        ] { XCTAssertNil(FareQuote(answer: Data(bad.utf8))) }
    }

    func testAnAmountOfAnySizeIsSaid() {
        for (amount, text) in [
            (0, "CHF 0"),
            (-0.0, "CHF 0"),
            (12, "CHF 12"),
            (12.4, "CHF 12.40"),
            (25.5, "CHF 25.50"),
            (19.999, "CHF 20.00"),
            (6520, "CHF 6520")
        ] as [(Double, String)] {
            XCTAssertEqual(FareQuote.money(amount), text)
        }
        for amount in [1e19, 1e300, -1e300, .infinity, .nan] as [Double] { XCTAssertTrue(
            FareQuote.money(amount).hasPrefix("CHF "),
            "\(amount)"
        ) }
        let huge = FareQuote(answer: Data(#"{"currency":"CHF","fares":{"2nd":{"full":1e300}}}"#.utf8))
        XCTAssertEqual(huge?.text(halfFare: false)?.price.hasPrefix("CHF 1"), true)
    }
}
