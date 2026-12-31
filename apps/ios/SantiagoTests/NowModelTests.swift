// LOGIC_TEST
import XCTest
@testable import Santiago

/// Which places the Now page has a card for, and which connection a card shows.
final class NowModelTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let bern = LatLon(lat: 46.9490, lon: 7.4390), now = 1_766_484_000_000.0
    private static func place(_ name: String, _ lat: Double, _ lon: Double) -> HistoryPlace {
        HistoryPlace(title: name, sub: "", kind: "station", origin: "kante", lat: lat, lon: lon, kanteID: "st:\(name)")
    }
    private let home = place("Home street", 46.9527, 7.4325), work = place("Work street", 46.9466, 7.4641)
    private let zurich = place("Zürich HB", 47.3779, 8.5403), thun = place("Thun", 46.7549, 7.6295), here = place(
        "Bern",
        46.9488,
        7.4391
    )
    private lazy var saved = [
        SavedPlace(id: "h", role: .home, p: home, name: nil, t: 1),
        SavedPlace(id: "w", role: .work, p: work, name: nil, t: 1),
        SavedPlace(id: "f", role: .fav, p: thun, name: nil, t: 1)
    ]
    private func entry(_ id: String, _ item: HistoryItem, uses: Double,
                       hoursAgo: Double = 1) -> HistoryEntry
    {
        HistoryEntry(
            item: item,
            id: id,
            t: now - hoursAgo * 3_600_000,
            s: uses
        )
    }

    private func targets(
        pins: [NowTarget] = [],
        saved: [SavedPlace]? = nil,
        journeys: [HistoryPlace] = [],
        history: [HistoryEntry] = [],
        at: LatLon? = nil,
        hour: Int = 9
    ) -> [NowTarget] {
        NowTargets.targets(
            pins: pins.map(NowPin.init),
            saved: saved ?? self.saved,
            journeys: journeys,
            history: history,
            here: at ?? bern,
            hour: hour,
            now: now
        ) { [now] t in ((9 - Int((now - t) / 3_600_000)) % 24 + 24) % 24 }
    }

    // MARK: Places

    func testWorkFirstInTheMorningHomeFirstLater() {
        XCTAssertEqual(targets(hour: 8).map(\.kind), [.work, .home])
        XCTAssertEqual(targets(hour: 17).map(\.kind), [.home, .work])
        XCTAssertEqual(targets(hour: 1).map(\.kind), [.home, .work], "late at night it is home")
    }

    func testNoCardForWhereYouAre() {
        XCTAssertEqual(targets(at: work.position).map(\.kind), [.home])
        // Work is where you are: it does not come back as a route either
        XCTAssertEqual(targets(history: [entry("1", .place(work), uses: 9)], at: work.position).map(\.kind), [.home])
    }

    func testWhatIsSearchedMost() {
        let t = targets(history: [entry("1", .place(thun), uses: 5), entry("2", .place(zurich), uses: 9)])
        XCTAssertEqual(t.map(\.id), ["work", "home", "route:st:Zürich HB", "route:st:Thun"])
        XCTAssertEqual(t[3].source, .history("1"))
    }

    /// A saved journey has a card of its own: the place it goes to needs no second one, but for one that was asked for by name.
    func testWhereASavedJourneyGoesHasNoSecondCard() {
        let searched = [entry("1", .place(thun), uses: 5), entry("2", .place(zurich), uses: 9)]
        XCTAssertEqual(targets(journeys: [zurich], history: searched).map(\.id), ["work", "home", "route:st:Thun"])
        XCTAssertEqual(targets(journeys: [home, work]).map(\.kind), [.work, .home])
        XCTAssertEqual(
            targets(pins: [route(zurich)], journeys: [zurich], history: searched).map(\.id),
            ["route:st:Zürich HB", "work", "home", "route:st:Thun"]
        )
    }

    func testAtTheEndOfARouteItIsTheWayBack() {
        let t = targets(saved: [], history: [entry("1", .trip(from: here, to: zurich), uses: 5)], at: zurich.position)
        XCTAssertEqual(t.map(\.to.title), ["Bern"])
    }

    func testOnceIsNotUsualAndACategoryIsNoPlace() {
        let restaurants = HistoryItem.category(.init(key: "restaurants", label: "Restaurants", query: nil))
        XCTAssertEqual(
            targets(saved: [], history: [entry("1", .place(thun), uses: 1), entry("2", restaurants, uses: 9)]).count,
            0
        )
    }

    func testARouteOfThisTimeOfDayGoesFirst() {
        let t = targets(
            saved: [],
            history: [
                entry("1", .place(zurich), uses: 5, hoursAgo: 7),
                entry("2", .trip(from: here, to: thun), uses: 3, hoursAgo: 24)
            ]
        )
        XCTAssertEqual(t.map(\.to.title), ["Thun", "Zürich HB"])
    }

    func testAtMostFourAndEachPlaceOnce() {
        let more = (0 ..< 6).map { entry("\($0)", .place(Self.place("P\($0)", 47, 8 + Double($0) / 10)), uses: 4) }
        let t = targets(history: more + [entry("z", .place(home), uses: 9)])
        XCTAssertEqual(t.count, 4)
        XCTAssertEqual(Set(t.map(\.id)).count, 4)
        XCTAssertEqual(targets(saved: [], history: more, at: nil).count, 4)
    }

    func testTheCardsKeepTheirPlacesWhileLookedAt() {
        let morning = targets(hour: 11), later = targets(history: [entry("1", .place(thun), uses: 5)], hour: 12)
        XCTAssertEqual(later.map(\.id), ["home", "work", "route:st:Thun"])
        XCTAssertEqual(NowTargets.keepingOrder(morning, later).map(\.id), ["work", "home", "route:st:Thun"])
        XCTAssertEqual(NowTargets.keepingOrder(later, targets(saved: [saved[0]])).map(\.id), ["home"])
    }

    // MARK: Pinned

    private func route(_ p: HistoryPlace) -> NowTarget {
        NowTarget(kind: .route, source: .history("1"), to: p)
    }
    private var homeCard: NowTarget { NowTarget(kind: .home, source: .savedPlace("h"), to: home) }

    func testPinnedCardsStandAboveAllOthersAtAnyHour() {
        for hour in [8, 17] {
            let t = targets(
                pins: [route(thun), homeCard],
                history: [entry("1", .place(thun), uses: 5), entry("2", .place(zurich), uses: 9)],
                hour: hour
            )
            XCTAssertEqual(t.map(\.id), ["route:st:Thun", "home", "work", "route:st:Zürich HB"])
            XCTAssertEqual(t.map(\.isPinned), [true, true, false, false])
            XCTAssertEqual(t[0].source, .history("1"))
        }
    }

    /// A place may have more digits after the point than a pin keeps: just at the edge of the fourth.
    func testPinnedItIsTheSameCard() throws {
        let exact = HistoryPlace(
            title: "Weg 1",
            sub: "",
            kind: "address",
            origin: "address",
            lat: 46.7000499,
            lon: 7.6000451
        )
        let was = try XCTUnwrap(targets(saved: [], history: [entry("1", .place(exact), uses: 5)]).first)
        let pinned = try XCTUnwrap(targets(pins: [was], saved: [], history: [entry("1", .place(exact), uses: 5)]).first)
        XCTAssertTrue(pinned.isPinned)
        XCTAssertEqual(pinned.id, was.id)
        XCTAssertEqual(pinned.source, .history("1"))
    }

    func testAPinNeedsNoHistory() {
        XCTAssertEqual(targets(pins: [route(thun)]).map(\.source), [.pin, .savedPlace("w"), .savedPlace("h")])
    }

    func testPinnedOnesCountButAreNeverLeftOut() {
        let places = (0 ..< 6).map { Self.place("P\($0)", 47, 8 + Double($0) / 10) }
        XCTAssertEqual(
            targets(pins: places.prefix(3).map(route)).map(\.id),
            ["route:st:P0", "route:st:P1", "route:st:P2", "work"]
        )
        XCTAssertEqual(targets(pins: places.map(route)).map(\.to), places)
    }

    func testNoPinnedCardForWhereYouAre() {
        XCTAssertEqual(targets(pins: [route(thun), homeCard], at: thun.position).map(\.id), ["home", "work"])
        XCTAssertEqual(targets(pins: [route(thun), homeCard], at: home.position).map(\.id), ["route:st:Thun", "work"])
    }

    func testAPinnedPlaceThatIsHomeByNowIsHomesPin() {
        XCTAssertEqual(targets(pins: [route(home)], hour: 8).map(\.id), ["home", "work"])
        XCTAssertEqual(targets(pins: [route(home)], at: home.position).map(\.id), ["work"])
        XCTAssertEqual(targets(pins: [homeCard], saved: []).count, 0, "no Home: nothing to show")
    }

    func testAPinMovesItsCardUpAlsoWhileLookedAt() {
        let was = targets(hour: 11), now = targets(pins: [homeCard], hour: 11)
        XCTAssertEqual(NowTargets.keepingOrder(was, now).map(\.id), ["home", "work"])
    }

    func testPinsAreKeptInTheirOrder() throws {
        try withDefaults { d in
            var pins = NowPins()
            for t in [route(thun), homeCard, route(zurich)] { pins.add(t) }
            pins.write(d)
            var read = NowPins.read(d)
            XCTAssertEqual(
                read.list,
                [NowPin(route(zurich)), NowPin(homeCard), NowPin(route(thun))],
                "the last one first"
            )
            let gone = read.remove(homeCard)
            XCTAssertEqual(read.list.count, 2)
            read.restore(gone)
            read.restore(gone)
            XCTAssertEqual(read.list, pins.list, "back in its place, and once")
            // the same place under another name, pinned again before "Undo"
            let old = read.remove(route(thun))
            read.add(route(HistoryPlace(
                title: "Thun, Bahnhof",
                sub: "",
                kind: "station",
                origin: "kante",
                lat: thun.lat,
                lon: thun.lon
            )))
            read.restore(old)
            XCTAssertEqual(read.list.compactMap(\.p?.title), ["Thun, Bahnhof", "Zürich HB"], "one place, one pin")
            // what is none is left out, and the others stay
            let place = #""title":"X","sub":"","kind":"station","origin":"kante""#
            d.set(
                Data("""
                {"v":1,"items":[{"kind":"route"},{"kind":"work"},{"kind":"moon"},{"kind":"route","p":{\(place),"ll":[7,999]}},
                 {"kind":"route","p":{\(place),"lat":46,"lon":7}}]}
                """.utf8),
                forKey: NowPins.key
            )
            XCTAssertEqual(NowPins.read(d).list.map(\.kind), [.work])
        }
    }

    // MARK: Swiped

    func testWhatComesOfASwipe() {
        let route = SwipeRules(width: 350, goesAtOnce: true), home = SwipeRules(width: 350, goesAtOnce: false)
        func end(_ r: SwipeRules, _ start: CGFloat = 0, _ moved: CGFloat, _ speed: CGFloat = 0) -> SwipeRules
            .Rest
        {
            r.rest(
                r.at(start, moved: moved),
                speed: speed,
                isPast: false
            )
        }
        XCTAssertEqual([end(route, 0, -20), end(route, 0, -60), end(route, 0, -220)], [.closed, .open, .deleted])
        XCTAssertEqual(end(route, 0, SwipeRules.beyondTap(-80)), .open, "the first pan already crossed the card")
        XCTAssertEqual(SwipeRules.beyondTap(8), 0)
        XCTAssertEqual(SwipeRules.beyondTap(80), 70)
        XCTAssertEqual(
            [end(route, 0, -60, -700), end(route, 0, -60, -1600)],
            [.open, .deleted],
            "a flick, not every quick swipe"
        )
        XCTAssertEqual(
            [end(home, 0, -60), end(home, 0, -340), end(home, 0, -60, -3000)],
            [.open, .open, .open],
            "a saved address goes only with the bin"
        )
        XCTAssertEqual([end(route, 0, 40), end(route, 0, 90), end(route, 0, 40, 700)], [.closed, .pinned, .pinned])
        XCTAssertEqual(
            [end(route, 0, 90, -500), end(route, 0, -220, 900)],
            [.closed, .open],
            "taken back at the last moment"
        )
        // an open one closes first, and goes on to be deleted
        XCTAssertEqual(
            [end(route, -84, 10), end(route, -84, 60), end(route, -84, 300, 900), end(route, -84, -130)],
            [.open, .closed, .closed, .deleted]
        )
        XCTAssertLessThanOrEqual(-home.at(0, moved: -340), 150, "it gets heavy")
    }

    func testWhichMovementsAreTheCards() {
        func begins(_ dx: CGFloat, _ dy: CGFloat = 0, from: CGFloat = 200, isOpen: Bool = false,
                    rtl: Bool = false) -> Bool
        {
            SwipeRules.begins(CGPoint(x: dx, y: dy), from: from, screen: 400, isOpen: isOpen, isRightToLeft: rtl)
        }
        XCTAssertTrue(begins(60) && begins(-60) && begins(-300, 100))
        XCTAssertFalse(begins(60, 60) || begins(10, 300), "the page scrolls")
        XCTAssertFalse(begins(300, from: 23), "from the edge it is the menu's")
        XCTAssertTrue(begins(-300, from: 23) && begins(300, from: 25))
        XCTAssertFalse(begins(-300, from: 380, rtl: true))
        XCTAssertTrue(begins(300, from: 380, rtl: true) && begins(-300, from: 20, rtl: true))
    }

    // MARK: Connections

    private func option(_ leave: Double, _ arrive: Double) -> NowOption {
        NowOption(leave: leave, arrive: arrive, line: .init(category: "B", number: "10", operator: "", to: ""))
    }

    func testTheFirstToArriveOfThoseThatCanBeReached() {
        let all = [option(100, 900), option(200, 800), option(300, 800), option(600, 1500)]
        XCTAssertEqual(NowOption.next(all, now: 0)?.leave, 300, "together there: the later start")
        XCTAssertEqual(NowOption.next(all, now: 320)?.leave, 300, "half a minute late still makes it")
        XCTAssertEqual(NowOption.next(all, now: 330)?.leave, 300)
        XCTAssertEqual(NowOption.next(all, now: 330.05)?.leave, 600)
        XCTAssertEqual(NowOption.next(all, now: 340)?.leave, 600)
        XCTAssertNil(NowOption.next(all, now: 700))
    }

    /// No card counts down to a journey that does not work.
    func testAnEstimatedWalkIsSaid() throws {
        func option(_ approximate: Bool, avoidsStairs: Bool = false) -> NowOption? {
            var j = Fx.journey("one", [
                Fx.walk(.access, dep: Fx.at(4), arr: Fx.at(9)),
                Fx.ride(
                    "ic",
                    line: Fx.ic,
                    headsign: "Zürich HB",
                    from: Fx.call(1, "Bern", dep: Fx.at(10)),
                    to: Fx.call(5, "Olten", id: "st:o", arr: Fx.at(40))
                ),
            ])
            j.legs[0].walk.approximate = approximate
            return NowOption(
                JourneyTimeline(Journey(SaidStandIn.said(j)), destination: "Olten"),
                avoidsStairs: avoidsStairs
            )
        }
        XCTAssertNil(try XCTUnwrap(option(false, avoidsStairs: true)).walkNote)
        XCTAssertEqual(option(true)?.walkNote, "walk estimated")
        let unchecked = try XCTUnwrap(option(true, avoidsStairs: true))
        XCTAssertEqual(unchecked.walkNote, "walk estimated · This walk was not checked for stairs")
        // (as an earlier version kept it)
        let old = try JSONEncoder().encode(self.option(0, 600))
        XCTAssertNil(try JSONDecoder().decode(NowOption.self, from: old).walkNote)
        XCTAssertEqual(try JSONDecoder().decode(NowOption.self, from: JSONEncoder().encode(unchecked)), unchecked)
    }

    func testAJourneyThatCannotBeMadeIsNoOption() {
        func option(_ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> NowOption? {
            var j = Fx.journey("two", [
                Fx.ride(
                    "ic",
                    line: Fx.ic,
                    headsign: "Zürich HB",
                    from: Fx.call(1, "Bern", dep: Fx.at(10)),
                    to: Fx.call(5, "Olten", id: "st:o", arr: Fx.at(40))
                ),
                Fx.walk(.transfer, dep: Fx.at(40), arr: Fx.at(45)),
                Fx.ride(
                    "s3",
                    line: Fx.s3,
                    headsign: "Aarau",
                    from: Fx.call(2, "Olten", id: "st:o", dep: Fx.at(50)),
                    to: Fx.call(6, "Aarau", id: "st:a", arr: Fx.at(70))
                ),
            ])
            change(&j)
            return NowOption(JourneyTimeline(Journey(SaidStandIn.said(j)), destination: "Aarau"))
        }
        XCTAssertEqual(option()?.leave, Double(Fx.at(10)))
        XCTAssertNotNil(option { $0.legs[0].ride.to.arr = Fx.at(44) }, "tight")
        XCTAssertNil(
            option { $0.legs[0].ride.to.arr = Fx.at(48); $0.legs[0].ride.to.live = true },
            "too late for the S3"
        )
        XCTAssertNil(option { $0.legs[2].ride.to.skipped = true })
        XCTAssertNil(option { $0.legs[2].ride.cancelled = true })
    }

    func testMinutesAreRoundedDown() {
        XCTAssertEqual(NowOption.minutes(119, now: 0), 1)
        XCTAssertEqual(NowOption.minutes(59, now: 0), 0)
        XCTAssertEqual(NowOption.minutes(340, now: 60.05), 3, "to 5:00, not 5:40: it steps as the clock does")
        XCTAssertEqual(NowOption.minutes(-20, now: 0), 0)
        XCTAssertNil(NowOption.minutes(3600, now: 0), "the time of day says more")
    }

    func testATimeOfAnotherDaySaysWhichOne() throws {
        let evening = try XCTUnwrap(SwissTime.moment(date: "2027-01-15", time: "22:40")).timeIntervalSince1970
        func at(_ date: String, _ time: String) throws -> Double {
            try XCTUnwrap(SwissTime.moment(
                date: date,
                time: time
            )).timeIntervalSince1970
        }
        XCTAssertNil(NowOption.otherDay(try at("2027-01-15", "23:59"), now: evening))
        XCTAssertEqual(NowOption.otherDay(try at("2027-01-16", "00:01"), now: evening), "tomorrow")
        XCTAssertEqual(NowOption.otherDay(try at("2027-01-16", "05:12"), now: evening), "tomorrow")
        XCTAssertNil(
            NowOption.otherDay(try at("2027-01-16", "05:12"), now: try at("2027-01-16", "00:01")),
            "by now it is today"
        )
        XCTAssertNotNil(NowOption.otherDay(try at("2027-01-17", "05:12"), now: evening))
    }

    // MARK: No answer

    func testADeletedCardAndAnOlderRefreshCannotPublish() throws {
        var flow = NowRetry()
        let old = try XCTUnwrap(flow.begin(at: 0))
        XCTAssertNil(flow.begin(at: 1))
        let latest = try XCTUnwrap(flow.begin(at: 2, force: true))
        XCTAssertFalse(try XCTUnwrap(flow.finish(old, at: 3, allowStore: true)).store)
        let current = try XCTUnwrap(flow.finish(latest, at: 4, allowStore: false))
        XCTAssertTrue(current.replace)
        XCTAssertFalse(current.store)
        let leaving = try XCTUnwrap(flow.begin(at: 5, force: true))
        flow.finish(leaving, at: 5, cancelled: true)
        XCTAssertFalse(try XCTUnwrap(flow.finish(leaving, at: 6, allowStore: true)).accepted)
        XCTAssertNil(flow.begin(at: 7, online: false))
        XCTAssertNotNil(flow.begin(at: 7))
    }

    func testAMissedAnswerIsAskedForTwiceMoreAndSaidTheSecondTime() {
        var r = NowRetry()
        XCTAssertFalse(r.isDue(0) || r.isFailing || r.isSaid(isOnline: false))
        r.miss(KanteError(reason: .down), at: 100)
        XCTAssertTrue(r.isFailing)
        XCTAssertFalse(r.isSaid(), "one answer is easily lost")
        XCTAssertTrue(r.isSaid(isOnline: false), "without a connection there is nothing to wait for")
        XCTAssertFalse(r.isDue(101.9))
        XCTAssertTrue(r.isDue(102))
        r.miss(URLError(.timedOut), at: 103)
        XCTAssertTrue(r.isSaid())
        XCTAssertFalse(r.isDue(108.9))
        XCTAssertTrue(r.isDue(109))
        r.miss(URLError(.timedOut), at: 110)
        XCTAssertTrue(r.isSaid())
        XCTAssertFalse(r.isDue(1000), "from now on in the page's rhythm")
    }

    func testARefusalIsSaidAtOnceAndNotAskedAgain() {
        for reason in [KanteError.Reason.refused, .off] {
            var r = NowRetry()
            r.miss(KanteError(reason: reason), at: 0)
            XCTAssertTrue(r.isSaid())
            XCTAssertFalse(r.isDue(100))
        }
    }

    /// The engine on this device is not open yet: asked again, unless it never will be.
    func testNotReadyYetIsAskedForAgain() {
        var r = NowRetry()
        r.miss(KanteError(reason: .notYet, stand: .loading(0.5)), at: 0)
        XCTAssertFalse(r.isSaid())
        XCTAssertTrue(r.isDue(2))
        r = NowRetry()
        r.miss(KanteError(reason: .missing, stand: .outdated), at: 0)
        XCTAssertTrue(r.isSaid())
        XCTAssertFalse(r.isDue(100))
    }

    func testThePageWaitsForTheFirstOfThem() {
        var a = NowRetry(), b = NowRetry()
        XCTAssertEqual(NowRetry.pause([a, b], at: 0, most: 15), 15)
        for t in [0.0, 3] { a.miss(URLError(.timedOut), at: t) }
        XCTAssertEqual(NowRetry.pause([a, b], at: 4, most: 15), 5)
        b.miss(URLError(.timedOut), at: 4)
        XCTAssertEqual(NowRetry.pause([a, b], at: 4, most: 15), 2)
        XCTAssertEqual(NowRetry.pause([a, b], at: 4, most: 1), 1)
        XCTAssertGreaterThan(NowRetry.pause([a, b], at: 60, most: 15), 0, "never round and round")
    }

    func testWhenItIsAskedAgain() {
        let all = [option(100, 900)]
        XCTAssertTrue(NowOption.isDue([], asked: nil, now: 0))
        XCTAssertFalse(NowOption.isDue(all, asked: 0, now: 60))
        XCTAssertTrue(NowOption.isDue(all, asked: 0, now: 90))
        XCTAssertTrue(NowOption.isDue([option(10, 900)], asked: 0, now: 50), "gone")
        XCTAssertFalse(NowOption.isDue([], asked: 0, now: 50), "no way there: not at every look")
        XCTAssertTrue(NowOption.isDue(all, asked: 500, now: 100), "the clock was set back")
    }

    func testAWalkLeavesWheneverYouDo() {
        let walk = NowOption(leave: 0, arrive: 600)
        let later = NowOption.next([walk], now: 300)
        XCTAssertEqual([later?.leave, later?.arrive], [300, 900])
        XCTAssertEqual(NowOption.next([walk, option(400, 800)], now: 300)?.arrive, 800, "the bus is there first")
        XCTAssertFalse(NowOption.isDue([walk], asked: 0, now: 60), "it has not gone")
    }

    // MARK: What is kept of the answers

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        try body(d)
    }
    private func keep(_ answers: [String: NowKept.Answer], _ d: UserDefaults) throws {
        d.set(
            try JSONEncoder().encode(NowKept(answers: answers)),
            forKey: NowKept.key
        )
    }

    private static func end(_ at: LatLon, _ id: String? = nil) -> NowKept.End {
        .init(HistoryPlace(
            title: "Home",
            sub: "",
            kind: "address",
            origin: "address",
            lat: at.lat,
            lon: at.lon,
            kanteID: id
        ))
    }

    /// Home at another address is another end, one and the same entered a little differently is not.
    func testAnotherEndIsAnotherStopOrTwentyFiveMetresAway() {
        let a = LatLon(lat: 46.95, lon: 7.44), near = LatLon(lat: 46.9502, lon: 7.44), far = LatLon(
            lat: 46.95023,
            lon: 7.44
        )
        XCTAssertTrue(Self.end(a).isSame(Self.end(near)), "22 m")
        XCTAssertFalse(Self.end(a).isSame(Self.end(far)), "26 m")
        XCTAssertFalse(Self.end(a, "st:1").isSame(Self.end(a, "st:2")))
        XCTAssertFalse(Self.end(a, "st:1").isSame(Self.end(a)))
    }

    func testAnAnswerWhoseConnectionsHaveGoneIsNotKept() throws {
        try withDefaults { d in
            let here = LatLon(lat: 46.95, lon: 7.44), to = Self.end(here), walk = NowOption(leave: 0, arrive: 600)
            try keep(
                [
                    "gone": .init(options: [option(100, 900), option(200, 800)], asked: 0, from: here, to: to),
                    "ahead": .init(options: [option(100, 900), option(5000, 6000)], asked: 0, from: here, to: to),
                    "walk": .init(options: [walk], asked: 0, from: here, to: to)
                ],
                d
            )
            NowKept.dropGone(d, now: 220)
            XCTAssertEqual(NowKept.read(d).answers.keys.sorted(), ["ahead", "gone", "walk"], "it can still be reached")
            NowKept.dropGone(d, now: 1000)
            XCTAssertEqual(NowKept.read(d).answers.keys.sorted(), ["ahead", "walk"])
            XCTAssertEqual(
                NowKept.read(d).answers["ahead"]?.options,
                [option(100, 900), option(5000, 6000)],
                "as it was"
            )
            let data = d.data(forKey: NowKept.key)
            NowKept.dropGone(d, now: 1000)
            XCTAssertEqual(d.data(forKey: NowKept.key), data, "nothing to write")
        }
    }

    /// Settings › Privacy says so: twelve hours, a walk too, and where you were only to about 10 metres.
    func testWhatIsKeptIsNeitherOldNorExact() throws {
        try withDefaults { d in
            let walk = NowOption(leave: 0, arrive: 600), here = LatLon(lat: 46.948271, lon: 7.436518)
            var kept = NowKept(answers: ["walk": .init(options: [walk], asked: 0, from: here, to: Self.end(here))])
            kept.write(d, now: 60)
            XCTAssertEqual(NowKept.read(d).answers["walk"]?.from, LatLon(lat: 46.9483, lon: 7.4365))
            NowKept.dropGone(d, now: 11.9 * 3600)
            XCTAssertNotNil(NowKept.read(d).answers["walk"])
            NowKept.dropGone(d, now: 12 * 3600)
            XCTAssertTrue(NowKept.read(d).answers.isEmpty)
        }
    }

    func testAnAnswerWithTimesThatAreNoneIsLeftOut() throws {
        let here = LatLon(lat: 46.95, lon: 7.44), noon = 1_796_727_600.0, last = Double(UInt32.max)
        func answer(_ options: [NowOption], asked: Double? = nil) -> NowKept.Answer {
            .init(
                options: options,
                asked: asked ?? noon,
                from: here,
                to: Self.end(here)
            )
        }
        func with(_ change: (inout NowOption) -> Void)
            -> NowOption
        {
            var o = option(noon + 600, noon + 4000); change(&o); return o
        }
        try withDefaults { d in
            let sound: [String: NowKept.Answer] = [
                "ride": answer([with { $0.late = 4; $0.changes = 2 }, option(noon + 900, noon + 5000)]),
                "walk": answer([NowOption(leave: noon, arrive: noon + 5400.5)]),
                "ends": answer([option(0, last)], asked: 0)
            ]
            let not: [NowKept.Answer] = [
                answer([option(1e300, noon)]),
                answer([option(noon, -5)]),
                answer([option(noon, last + 1)]),
                answer([option(noon + 600, noon + 4000)], asked: -1),
                answer([option(noon, noon + 60)], asked: 1e300),
                answer([NowOption(leave: 0, arrive: last)]),
                answer([NowOption(leave: last, arrive: 0)]),
                answer([with { $0.late = .min }]),
                answer([with { $0.changes = .max }]),
                answer([option(noon + 600, noon + 4000), option(noon, 1e300)])
            ]
            try keep(sound.merging(not.enumerated().map { ("not \($0.offset)", $0.element) }) { a, _ in a }, d)
            let read = NowKept.read(d).answers
            XCTAssertEqual(read.keys.sorted(), ["ends", "ride", "walk"])
            for (id, a) in read {
                XCTAssertEqual(a.options, sound[id]?.options)
                XCTAssertEqual(a.asked, sound[id]?.asked)
                XCTAssertEqual(a.from, here)
            }
        }
    }

    func testMovedGoesBeforeTheRestButNotAtEveryStep() {
        let all = [option(1000, 1900)]
        XCTAssertTrue(
            NowOption.isDue(all, asked: 0, tried: 0, moved: 250, now: 16),
            "somewhere else: not after the 20 seconds only"
        )
        XCTAssertFalse(NowOption.isDue(all, asked: 0, tried: 10, moved: 900, now: 16), "in a train: not again at once")
        XCTAssertFalse(NowOption.isDue([], asked: nil, tried: 0, moved: nil, now: 19), "no answer: it rests")
        XCTAssertTrue(NowOption.isDue([], asked: nil, tried: 0, moved: nil, now: 20))
        XCTAssertFalse(NowOption.isDue(all, asked: 0, tried: 0, moved: 150, now: 60))
    }

    /// The word is not kept with the answer, so it is in the language of today; an answer kept by an older version has no platform.
    func testThePlatformIsKeptWithoutItsWord() throws {
        XCTAssertEqual(NowOption.Quay(kind: .platform, label: "7").text, "Platform 7")
        XCTAssertEqual(NowOption.Quay(kind: .bay, label: "U", planned: "T").text, "Bay U, not T")
        var o = option(100, 900)
        o.quay = .init(kind: .bay, label: "U", planned: "T")
        let data = try JSONEncoder().encode(o)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Bay"))
        XCTAssertEqual(try JSONDecoder().decode(NowOption.self, from: data), o)
        let old = Data(#"{"leave":100,"arrive":900,"platform":"Bay T","late":0,"changes":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(NowOption.self, from: old).quay)
    }

    // MARK: What a card says

    private func shown(
        asked: Double? = 0,
        from: LatLon? = nil,
        failed: Bool = false,
        here: LatLon?? = nil,
        place: HereLook.Place = .looking,
        isPrecise: Bool = true,
        isOnline: Bool = true,
        now: Double = 60,
        none: Bool = false
    ) -> NowShown {
        NowShown.of(
            none ? [] : [option(1000, 1900)],
            asked: asked,
            from: from ?? bern,
            failed: failed,
            here: here ?? bern,
            place: place,
            isPrecise: isPrecise,
            isOnline: isOnline,
            now: now
        )
    }
    private var bus: NowOption { option(1000, 1900) }

    func testAnswersSayTheirAge() {
        XCTAssertEqual(shown(), .option(bus, note: nil, isDim: false))
        XCTAssertEqual(
            shown(now: 200),
            .option(bus, note: .init(why: .old, asked: 0), isDim: false),
            "older than three minutes"
        )
        XCTAssertEqual(
            shown(here: .some(nil)),
            .option(bus, note: .init(why: .old, asked: 0), isDim: false),
            "nobody knows whether you are still there"
        )
        XCTAssertEqual(shown(isOnline: false), .option(bus, note: .init(why: .noInternet, asked: 0), isDim: false))
        XCTAssertEqual(shown(failed: true), .option(bus, note: .init(why: .failed, asked: 0), isDim: false))
    }

    func testAnAnswerForSomewhereElseIsPaleOrGone() {
        XCTAssertEqual(
            shown(from: LatLon(lat: 46.9520, lon: 7.4390)),
            .option(bus, note: nil, isDim: true),
            "300 m from here"
        )
        XCTAssertEqual(shown(from: LatLon(lat: 47.3779, lon: 8.5403)), .searching)
        XCTAssertEqual(shown(from: LatLon(lat: 47.3779, lon: 8.5403), isOnline: false), .noInternet)
    }

    /// Without "Precise Location" nobody knows when to leave: not from an answer of a minute ago either, nor without a network.
    func testFromARoughPlaceNoMinutesArePromised() {
        let rough = HereLook.Place.rough(bern, within: 4000)
        XCTAssertEqual(shown(here: .some(nil), place: rough, isPrecise: false), .rough)
        XCTAssertEqual(shown(here: .some(nil), place: rough, isPrecise: false, isOnline: false), .rough)
        XCTAssertEqual(shown(here: .some(nil), place: .looking, isPrecise: false), .finding)
        XCTAssertEqual(shown(here: .some(nil), place: .missing, isPrecise: false), .notFound)
        XCTAssertEqual(shown(asked: nil, here: .some(nil), place: rough, none: true), .rough)
        XCTAssertEqual(shown(place: rough), .option(bus, note: nil, isDim: false), "known exactly after all")
    }

    /// The exact place was lost in a station's hall: the answer from there stays, pale and with its age, while they can still be where it was asked.
    func testAnAnswerStaysWhileTheCircleHoldsWhereItWasAsked() {
        let zurich = LatLon(lat: 47.3779, lon: 8.5403), pale = NowShown.option(
            bus,
            note: .init(why: .old, asked: 0),
            isDim: true
        )
        XCTAssertEqual(shown(here: .some(nil), place: .rough(bern, within: 800)), pale)
        XCTAssertEqual(shown(here: .some(nil), place: .rough(zurich, within: 800)), .rough, "from another town")
        XCTAssertEqual(shown(here: .some(nil), place: .rough(bern, within: 800), none: true), .rough)
    }

    func testWithoutAnAnswer() {
        XCTAssertEqual(shown(asked: nil, here: .some(nil), place: .missing, none: true), .notFound)
        XCTAssertEqual(shown(asked: nil, here: .some(nil), none: true), .finding)
        XCTAssertEqual(shown(asked: nil, none: true), .searching)
        XCTAssertEqual(shown(asked: nil, failed: true, none: true), .failed)
        XCTAssertEqual(shown(asked: nil, here: .some(nil), isOnline: false, none: true), .noInternet)
        XCTAssertEqual(shown(none: true), .noWay)
        XCTAssertEqual(shown(now: 2000), .searching, "all of them have gone")
    }
}
