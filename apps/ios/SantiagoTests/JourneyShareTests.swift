// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Sharing and keeping a journey, and its fare (apps/web/src/app/journey-actions.ts, apps/web/tests/test_app_journey.mts).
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
            rides: "st:x"
        )
        let now = Date(kante: Fx.noon)
        XCTAssertEqual(s.when(now: now), "Arrives by 13:00 · Today")
        XCTAssertEqual(s.shareText(now: now), "Bern to Home: Arrives by 13:00 · Today")
        s.arriveBy = false
        s.description = "12:07 – 13:09 · IC 8"
        XCTAssertEqual(s.when(now: now), "Leaves 13:00 · Today")
        XCTAssertEqual(s.shareText(now: now), "Bern to Home: 12:07 – 13:09 · IC 8")
        s.rides = "st:be|\(Fx.at(61))|st:zh|IC8 st:zh|\(Fx.at(90))|st:x|2"
        XCTAssertEqual(s.when(now: now), "Leaves 13:01 · Today", "not when it is looked for from")
    }

    // MARK: For all

    func testALinkStartsAtTheStopItBoardsAt() {
        let t = timeline(), s = t.shown(from: me, to: home, arriveBy: false), all = t.forAll(s)
        XCTAssertEqual(s.at, Int(t.journey.dep))
        XCTAssertEqual([all.from.title, all.from.kanteID, all.to.title], ["Bern", "st:Parentch:1:sloid:7000", "Home"])
        XCTAssertEqual(all.at, Int(Fx.at(9)), "a minute before the timetabled departure")
        XCTAssertEqual(all.description?.hasPrefix("12:13 – 13:09"), true)
        let picked = t.forAll(t.shown(from: home, to: home, arriveBy: false))
        XCTAssertEqual([picked.from.title, "\(picked.at)"], ["Home", "\(t.journey.dep)"], "a start picked is told")
    }

    /// Also one that was to arrive by a time: a link says when one sets out.
    func testOneOnFootIsSharedAsItLeaves() {
        let foot = Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(5), arr: Fx.at(20))]), t = timeline(foot)
        let all = t.forAll(t.shown(from: me, to: home, arriveBy: true))
        XCTAssertEqual([all.at, all.rides.count], [Int(Fx.at(5)), 0])
        XCTAssertFalse(all.arriveBy)
        XCTAssertEqual(all.from.title, "Shared start")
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
        let s = t.shown(from: home, to: home, arriveBy: false)
        XCTAssertEqual(s.at, Int(Fx.at(5)))
        XCTAssertEqual(
            [s.from.title, s.from.kanteID],
            ["Bern", "st:Parentch:1:sloid:7000"],
            "not from where the trip began"
        )
        XCTAssertEqual(timeline().shown(from: home, to: home, arriveBy: false).from, home)
    }

    func testALinkToWhereTheSenderIsEndsAtTheStop() {
        let t = timeline(), all = t.forAll(t.shown(from: home, to: me, arriveBy: true))
        XCTAssertEqual([all.to.title, "\(all.at)"], ["Zürich HB", "\(t.journey.dep)"], "a link says when it leaves")
        XCTAssertFalse(all.arriveBy)
    }

    func testAViaAtTheFirstStopIsWhereALinkBegins() {
        let via = JourneyVia(
            place: JourneyEnd(title: "Bern", latitude: 46.96, longitude: 7.44, kanteID: "st:Parentch:1:sloid:7000"),
            stayS: 600
        )
        let t = timeline(via: via), s = t.shown(from: me, to: home, arriveBy: false), all = t.forAll(s)
        XCTAssertEqual(all.from, via.place)
        XCTAssertNil(all.via)
        XCTAssertEqual(all.rides, s.rides)
        XCTAssertEqual(t.forAll(t.shown(from: home, to: home, arriveBy: false)).via, via, "a start of their own stays")
        let draft = t.toKeep(s)
        XCTAssertTrue(draft.journey.rides.isEmpty, "a via at boarding must not persist the private starting position")
        XCTAssertNil(draft.plan)
    }

    func testWhatIsSaved() {
        let t = timeline(), kept = t.toKeep(t.shown(from: me, to: home, arriveBy: false))
        XCTAssertEqual(
            [kept.journey.from.title, "\(kept.journey.at)", "\(kept.dep)", "\(kept.arr)"],
            ["Bern", "\(Fx.at(9))", "\(Fx.at(13))", "\(Fx.at(69))"]
        )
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
        try RulesDoor.open()
        let j = fareJourney(), url = try XCTUnwrap(FareQuote.connectionsURL(j)).absoluteString
        XCTAssertEqual(
            url,
            "https://transport.opendata.ch/v1/connections?from=8507000&to=8503000&date=2026-12-08&time=12:02&limit=5"
        )
        try XCTSkipUnless(Rules.isThere)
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
    }
}
