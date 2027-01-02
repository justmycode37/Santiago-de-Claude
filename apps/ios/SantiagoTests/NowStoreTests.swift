import CoreLocation
import XCTest
@testable import Santiago

/// The Now page's cards from end to end, with an engine that answers from the test: one plan a card, and no more than needed.
@MainActor
final class NowStoreTests: XCTestCase {
    private nonisolated final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [Kante_V1_PlanRequest] = [], _trips: [String] = []
        var trips: [String] { lock.withLock { _trips } }
        var liveTrips: [Kante_V1_Trip] = []
        var asked: [Kante_V1_PlanRequest] {
            get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } }
        }
        var plan: (Kante_V1_PlanRequest) throws -> [Kante_V1_Journey] = { _ in [
            Fx.direct("a", dep: 10),
            Fx.direct("b", dep: 40)
        ] }
        var now = Date(kante: Fx.noon), isOnline = true
        /// Instead of an answer.
        var failure: (any Error)?
        /// Holds back the answers to what is asked from now on.
        var gate: Gate?
        var engine: JourneyEngine {
            JourneyEngine(known: { nil }, ready: { nil }, plan: { r in
                self.lock.withLock { self._asked.append(r) }
                let journeys = (try? self.plan(r)) ?? []
                let failure = self.failure
                await self.gate?.wait()
                if let failure { throw failure }
                return Fx.chosen(.with { $0.journeys = journeys }, for: r)
            }, walk: { _ in throw KanteError(reason: .down) }, trip: { r in
                self.lock.withLock { self._trips.append(r.id) }
                throw KanteError(reason: .refused)
            },
            reverse: { _ in throw KanteError(reason: .down) }, refresh: SaidStandIn.refresh { q in
                self.lock.withLock { self._trips += q.flatMap(\.trips) }
                return SaidStandIn.refresh(q, self.liveTrips)
            })
        }
    }
    private nonisolated struct Down: Error {}

    private var app: AppModel!, search: SearchStore!, defaults: UserDefaults!
    private let answers = Answers(), suite = "now-store-tests"

    override func setUp() async throws {
        try RulesDoor.open()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.location.beExact()
        search = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults))
        search.saved.setRole(.home, place("Home street", 46.9527, 7.4525))
        search.saved.setRole(.work, place("Work street", 46.9466, 7.4641))
        fix(46.9490, 7.4390)
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func place(_ name: String, _ lat: Double, _ lon: Double) -> HistoryPlace {
        HistoryPlace(title: name, sub: "", kind: "address", origin: "address", lat: lat, lon: lon, kanteID: nil)
    }
    private func newStore(
        saved: SavedJourneyStore? = nil,
        looked: @escaping () -> Void = {},
        tell: @escaping (NowKept) -> Void = { _ in }
    ) -> NowStore {
        let answers = answers
        return NowStore(app: app, search: search, engine: answers.engine, defaults: defaults,
                        savedJourneys: saved ?? SavedJourneyStore(defaults: defaults), now: { answers.now },
                        secs: { answers.now.timeIntervalSince1970 }, online: { looked(); return answers.isOnline },
                        tell: tell)
    }
    private func pass(_ minutes: Double) {
        answers.now += minutes * 60
    }
    private func next(_ s: NowStore, _ i: Int = 0) -> NowOption? {
        NowOption.next(
            s.cards[i].options,
            now: answers.now.timeIntervalSince1970
        )
    }

    func testOnePlanACardAndTheWalkCounts() async {
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertEqual(s.cards.map(\.id), ["home", "work"])
        XCTAssertEqual(answers.asked.count, 2)
        XCTAssertFalse(answers.asked[0].hasTime, "leaving now")
        let o = next(s)
        XCTAssertEqual(
            o.flatMap { NowOption.minutes($0.leave, now: answers.now.timeIntervalSince1970) },
            7,
            "the train leaves in ten, the walk to it in seven"
        )
        XCTAssertEqual(o?.line?.category, "IC")
        XCTAssertEqual(o?.quay, .init(kind: .platform, label: "7"))
        XCTAssertEqual(o?.quay?.text, "Platform 7")
    }

    /// The widget "Saved places" is told when to leave for Home and Work as the cards have it, and lets go of it with them.
    func testTheWidgetHasWhenToLeaveOnlyWhileTheCardsDo() async throws {
        var told = NowKept()
        let s = newStore { told = $0 }
        s.update()
        await s.refresh()
        XCTAssertEqual(Set(told.answers.keys), ["home", "work"])
        let way = try XCTUnwrap(told.answers["home"]?.options.first.flatMap { OutsideWay($0) })
        XCTAssertEqual(way.leave, next(s)?.leave)
        XCTAssertEqual(way.ride?.stop, "Bern")
        XCTAssertEqual(way.ride?.dep, answers.now.timeIntervalSince1970 + 600)
        // Home moves: when to leave for where it was says nothing
        search.saved.setRole(.home, place("Other street", 46.98, 7.47))
        s.tellOutside()
        XCTAssertEqual(Set(told.answers.keys), ["work"])
        app.settings.settings.searchHistory = false
        NowKept.forget(defaults)
        s.update()
        s.tellOutside()
        XCTAssertTrue(told.answers.isEmpty)
    }

    /// A saved journey is asked for by its rides, not planned; the place it goes to, searched for often, has no second card, and has one again once it is deleted.
    func testASavedJourneyIsACardOfItsOwn() async {
        let thun = place("Thun", 46.7549, 7.6295), end = JourneyEnd(thun.searchResult.appPlace),
            t = Int(answers.now.timeIntervalSince1970)
        for hours in [3, 2, 1] as [Double] { search.history.record(
            place: thun,
            now: (answers.now.timeIntervalSince1970 - hours * 3600) * 1000
        ) }
        let without = newStore()
        without.update()
        XCTAssertEqual(without.cards.map(\.target.to.title).last, "Thun")
        let line = JourneyTimeline(Journey(Fx.journey("saved", [
            Fx.ride("ic6", line: Fx.ic, headsign: "Thun", from: Fx.call(1, "Bern", dep: Fx.at(20)),
                    to: Fx.call(2, "Thun", arr: Fx.at(40)))
        ])), destination: "Thun")
        let ride = line.rides[0].legs[0]
        answers.liveTrips = [.with {
            ($0.tripID, $0.serviceDate, $0.calls) = (ride.tripID, ride.serviceDate, ride.calls)
            $0.calls[0].live = true
        }]
        let j = SharedJourney(
            from: JourneyEnd(place("Bern", 46.9488, 7.4391).searchResult.appPlace),
            to: end,
            arriveBy: false,
            at: t + 1200,
            rides: line.journey.ridesKey,
            description: "12:20 – 12:40 · IC 6\n12:20 Bern → 12:40 Thun · IC 6"
        )
        let kept = SavedJourneyStore(defaults: defaults)
        XCTAssertNotNil(kept.toggle(line.toKeep(j), now: answers.now))
        let s = newStore(saved: kept)
        s.update()
        await s.refreshAll()
        XCTAssertEqual(s.cards.map(\.id), ["home", "work"])
        XCTAssertEqual(answers.asked.count, 2, "no plan for it")
        XCTAssertEqual(answers.trips, ["ic6|2026-12-08"])
        let shown = s.journeys.placed(now: Double(t))
        XCTAssertEqual(shown.above.map(\.saved.title), ["Bern → Thun"])
        XCTAssertEqual(shown.above.first?.says.when(now: Double(t)), .minutes(20))
        XCTAssertEqual(SavedJourneyLog.read(defaults).items.first?.heard, Double(t))
        await s.journeys.refresh()
        XCTAssertEqual(answers.trips.count, 1, "writing the answer should not trigger another refresh")
        kept.remove(shown.above[0].saved.id, now: answers.now)
        s.update()
        XCTAssertTrue(s.journeys.placed(now: Double(t)).all.isEmpty)
        XCTAssertEqual(s.cards.map(\.target.to.title).last, "Thun")
    }

    func testItIsNotAskedWhileItIsFresh() async {
        let s = newStore()
        s.update()
        await s.refresh()
        pass(1)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 2)
        pass(1)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        await s.refresh(all: true)
        XCTAssertEqual(answers.asked.count, 6, "pulled down: at once")
    }

    func testSomewhereElseOrWithOtherSettingsItIsAskedAgain() async {
        let s = newStore()
        s.update()
        await s.refresh()
        pass(0.5)
        fix(46.9440, 7.4390)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        app.settings.settings.stepFree = true
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 6)
        XCTAssertEqual(answers.asked.last?.options.stairs, .never)
        app.settings.settings.lessWalking = true
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 8)
        app.settings.settings.fewerChanges = true
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 10)
        let by = answers.asked.last?.choose
        XCTAssertEqual([by?.lessWalking, by?.fewerChanges, by?.lessOutside, by?.flatter], [true, true, false, false])
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 10)
        XCTAssertEqual(s.cards.map(\.options.isEmpty), [false, false])
    }

    func testASlowOlderAnswerDoesNotReplaceANewerOne() async {
        let s = newStore(), gate = Gate()
        s.update()
        (answers.gate, answers.plan) = (gate, { _ in [Fx.direct("old", dep: 40)] })
        let older = Task { await s.refresh() }
        await eventually { self.answers.asked.count == 2 }
        (answers.gate, answers.plan) = (nil, { _ in [Fx.direct("new", dep: 10)] })
        await s.refresh(all: true)
        let new = s.cards.map(\.options)
        XCTAssertEqual(new.map(\.count), [1, 1])
        await gate.open()
        await older.value
        XCTAssertEqual(s.cards.map(\.options), new)
    }

    /// What still waits for the engine is answered by itself; each opening counts once, whenever the page hears of it.
    func testWhenTheEngineOpensNothingIsAskedTwice() async {
        let s = newStore(), gate = Gate()
        s.update()
        answers.gate = gate
        let first = Task { await s.refresh() }
        await eventually { self.answers.asked.count == 2 }
        await s.engineOpened(1)
        XCTAssertEqual(answers.asked.count, 2)
        await gate.open()
        await first.value
        XCTAssertEqual(s.cards.map(\.options.isEmpty), [false, false])
        answers.failure = KanteError(reason: .notYet)
        await s.refresh(all: true)
        answers.failure = nil
        XCTAssertEqual(answers.asked.count, 4)
        await s.engineOpened(1)
        XCTAssertEqual(answers.asked.count, 4, "that one was heard of")
        await s.engineOpened(2)
        XCTAssertEqual(answers.asked.count, 6)
    }

    // MARK: Home somewhere else

    /// Home is moved: the card goes there, and nothing of the way to the old address is said under its name.
    func testHomeAtAnotherAddressDropsTheOldWayAndAsksAnew() async {
        let s = newStore()
        s.update()
        await s.refresh()
        search.saved.setRole(.home, place("Home street", 46.95285, 7.4525))
        s.update()
        XCTAssertNotNil(next(s), "17 m: the same house")
        search.saved.setRole(.home, place("New street", 46.9600, 7.4600))
        s.update()
        XCTAssertEqual(s.cards.map(\.id), ["home", "work"])
        XCTAssertEqual(s.cards[0].options, [])
        XCTAssertNil(s.cards[0].asked)
        XCTAssertNotNil(next(s, 1), "Work is where it was")
        XCTAssertEqual(s.shown(s.cards[0], now: answers.now.timeIntervalSince1970), .searching)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 3, "only that one, and at once")
        XCTAssertEqual(answers.asked.last?.to.pos.latE7, 469_600_000)
        XCTAssertNotNil(next(s))
    }

    /// Without a connection, after the app was closed: the kept answer is for the old address.
    func testAKeptAnswerForTheOldAddressIsNotShown() async {
        let s = newStore()
        s.update()
        await s.refresh()
        answers.isOnline = false
        search.saved.setRole(.home, place("New street", 46.9600, 7.4600))
        let later = newStore()
        later.update()
        XCTAssertEqual(later.cards.map { $0.options.isEmpty }, [true, false])
        XCTAssertEqual(later.shown(later.cards[0], now: answers.now.timeIntervalSince1970), .noInternet)
    }

    /// The answer for the old address comes after the move.
    func testAnAnswerOnItsWayToTheOldAddressIsLeftAside() async {
        let s = newStore(), gate = Gate()
        s.update()
        answers.gate = gate
        let asked = Task { await s.refresh() }
        await eventually { self.answers.asked.count == 2 }
        search.saved.setRole(.home, place("New street", 46.9600, 7.4600))
        s.update()
        await gate.open()
        await asked.value
        XCTAssertEqual(s.cards.map { $0.options.isEmpty }, [true, false])
        XCTAssertNil(NowKept.read(defaults).answers["home"])
    }

    /// Taken away in the settings, not on the card: where it was does not stay in what is kept for Now.
    func testWhereHomeWasGoesWithIt() async throws {
        let s = newStore()
        s.update()
        await s.refresh()
        search.saved.remove(try XCTUnwrap(search.saved.get(.home)).id)
        s.update()
        XCTAssertEqual(NowKept.read(defaults).answers.keys.sorted(), ["work"])
    }

    // MARK: No answer

    /// One lost answer: the page waits on and asks again after 2 s, then after 6 s. It is said at the second failure.
    func testALostAnswerIsAskedForAgainBeforeItIsSaid() async {
        let s = newStore(), t = { self.answers.now.timeIntervalSince1970 }
        s.update()
        answers.failure = KanteError(reason: .down)
        await s.refresh()
        XCTAssertEqual(s.shown(s.cards[0], now: t()), .searching)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 2, "not at once")
        answers.now += 2
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        XCTAssertEqual(s.shown(s.cards[0], now: t()), .failed)
        answers.now += 5
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        answers.now += 1
        answers.failure = nil
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 6)
        XCTAssertNotNil(next(s))
        guard case .option(_, note: nil, _) = s.shown(s.cards[0], now: t())
        else { return XCTFail("nothing is said of it") }
    }

    /// With an answer from before: its age is not said for one lost one.
    func testALostAnswerSaysNothingOfTheOneBefore() async {
        let s = newStore()
        s.update()
        await s.refresh()
        answers.failure = KanteError(reason: .down)
        pass(1.5)
        for why in [nil, NowShown.Note.Why.failed] {
            await s.refresh()
            guard case .option(_, let note, _) = s.shown(s.cards[0], now: answers.now.timeIntervalSince1970)
            else { return XCTFail("it stays") }
            XCTAssertEqual(note?.why, why)
            answers.now += 2
        }
    }

    func testARefusalIsSaidAtOnce() async {
        let s = newStore()
        s.update()
        answers.failure = KanteError(reason: .off) // (what it refuses is no failure: there is no way)
        await s.refresh()
        XCTAssertEqual(s.shown(s.cards[0], now: answers.now.timeIntervalSince1970), .failed)
        answers.now += 10
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 2)
    }

    func testTheNextOneWhenTheFirstHasGone() async {
        let s = newStore()
        s.update()
        await s.refresh()
        pass(9)
        XCTAssertEqual(next(s)?.leave, Double(Fx.at(37)))
    }

    func testLateAndCancelled() async {
        answers.plan = { _ in
            var off = Fx.direct("a", dep: 5)
            off.legs[1].ride.cancelled = true
            var late = Fx.direct("b", dep: 10, late: 4)
            late.legs[1].ride.from.live = true
            return [SaidStandIn.said(off), SaidStandIn.said(late)]
        }
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertEqual(next(s)?.late, 4)
        XCTAssertEqual(next(s)?.arrive, Double(Fx.at(70)))
    }

    func testWithoutAConnectionTheLastOnesKnownStay() async {
        let s = newStore()
        s.update()
        await s.refresh()
        answers.isOnline = false
        pass(3)
        let later = newStore() // (the app was closed meanwhile)
        later.update()
        await later.refresh()
        XCTAssertEqual(answers.asked.count, 2, "nothing is asked")
        XCTAssertEqual(later.cards[0].asked, Double(Fx.noon))
        XCTAssertNotNil(next(later))
        // from somewhere else they say nothing
        fix(47.3779, 8.5403)
        let away = newStore()
        away.update()
        XCTAssertEqual(
            away.cards.map { away.shown($0, now: answers.now.timeIntervalSince1970) },
            [.noInternet, .noInternet]
        )
    }

    /// What has gone is not on the device any more once the app was started again; the cards show what they did.
    /// (The store goes by the earlier of its clock and the device's: the day of these answers is over.)
    func testAnswersThatHaveGoneAreNotKept() async {
        let s = newStore()
        s.update()
        await s.refresh()
        answers.isOnline = false
        pass(120)
        let later = newStore()
        later.update()
        XCTAssertEqual(later.cards.map(\.asked), [Double(Fx.noon), Double(Fx.noon)])
        XCTAssertTrue(NowKept.read(defaults).answers.isEmpty)
        let again = newStore()
        again.update()
        XCTAssertEqual(
            again.cards.map { again.shown($0, now: answers.now.timeIntervalSince1970) },
            later.cards.map { later.shown($0, now: answers.now.timeIntervalSince1970) }
        )
    }

    /// A fix as the phone gives it; the simulator's own position is left aside.
    private func fix(_ lat: Double, _ lon: Double, accuracy: Double = 10, age: Double = 0) {
        app.location.pretend(CLLocation(
            coordinate: .init(latitude: lat, longitude: lon),
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: -1,
            timestamp: Date(timeIntervalSinceNow: -age)
        ))
    }

    func testAnOldOrRoughFixIsNoPlaceToLeaveFrom() async {
        let s = newStore()
        for (accuracy, age) in [(10.0, 600.0), (1400, 0)] {
            fix(46.9490, 7.4390, accuracy: accuracy, age: age)
            s.update()
            await s.refresh()
            XCTAssertNil(s.here)
            XCTAssertEqual(answers.asked.count, 0)
            XCTAssertEqual(s.shown(s.cards[0], now: answers.now.timeIntervalSince1970), .finding)
        }
        fix(46.9490, 7.4390)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 2)
    }

    /// "Precise Location" is switched off: neither is anything asked, nor do the answers of before say when to leave.
    func testWithoutPreciseLocationNoCardSaysWhenToLeave() async {
        let s = newStore()
        s.update()
        await s.refresh()
        app.location.changed(.authorizedWhenInUse, isPrecise: false)
        fix(46.9490, 7.4390, accuracy: 4000)
        pass(2)
        s.update()
        await s.refresh()
        XCTAssertNil(s.here)
        XCTAssertEqual(s.cards.map { s.shown($0, now: answers.now.timeIntervalSince1970) }, [.rough, .rough])
        XCTAssertEqual(answers.asked.count, 2)
        app.location.changed(.authorizedWhenInUse, isPrecise: true)
        fix(46.9490, 7.4390)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        guard case .option = s.shown(s.cards[0], now: answers.now.timeIntervalSince1970)
        else { return XCTFail("known again") }
    }

    func testAnswersKeptFromBeforeSayTheirTimeUntilThereIsAFix() async {
        let s = newStore()
        s.update()
        await s.refresh()
        fix(46.9490, 7.4390, age: 600)
        pass(1)
        let later = newStore()
        later.update()
        guard case .option(_, let note, _) = later.shown(later.cards[0], now: answers.now.timeIntervalSince1970)
        else { return XCTFail("the last answer is shown") }
        XCTAssertEqual(note, .init(why: .old, asked: Double(Fx.noon)))
    }

    /// The page was left while the answers were on their way: they are asked for at once when it is back, not after the rest.
    func testWhatWasCancelledIsAskedAgainAtOnce() async {
        let s = newStore()
        s.update()
        let left = Task { await s.refresh() }
        left.cancel()
        await left.value
        answers.asked = []
        pass(0.05)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 2)
        XCTAssertNotNil(next(s))
    }

    /// Back from another tab, the search or the settings: the cards stand as they were, also one without a way there.
    func testComingBackChangesNothing() async {
        var looks = 0
        let s = newStore { looks += 1 }
        func lookOnce() async {
            let before = looks, page = Task { await s.run() }
            await eventually { looks > before && s.cards.count == 2 && s.cards.allSatisfy { $0.asked != nil } }
            page.cancel()
            await page.value
        }
        answers.plan = { r in r.to.pos.lonE7 > 74_600_000 ? [] : [Fx.direct("a", dep: 10)] }
        await lookOnce()
        let shown = { s.cards.map { s.shown($0, now: self.answers.now.timeIntervalSince1970) } }, was = shown()
        XCTAssertEqual(was.last, .noWay)
        let changed = expectation(description: "the cards were touched")
        changed.isInverted = true
        withObservationTracking { _ = s.cards } onChange: { changed.fulfill() }
        defaults.set(Data("{}".utf8), forKey: NowKept.key) // (not read again)
        await lookOnce()
        await fulfillment(of: [changed], timeout: 0)
        XCTAssertEqual(shown(), was)
        XCTAssertEqual(answers.asked.count, 2, "nor is anything asked while it is fresh")
        // but what was deleted meanwhile is gone
        NowKept.forget(defaults)
        s.update(inOrder: true)
        XCTAssertEqual(s.cards.map(\.asked), [nil, nil])
    }

    /// Later in the day another card comes first; what is known of each stays.
    func testComingBackPutsThemInOrder() async {
        let s = newStore()
        s.update()
        await s.refresh()
        let was = s.cards
        pass(20 * 60) // (from noon to the next morning: Work before Home)
        s.update()
        XCTAssertEqual(s.cards.map(\.id), was.map(\.id), "not under your finger")
        s.update(inOrder: true)
        XCTAssertEqual(s.cards.map(\.id), ["work", "home"])
        for c in was { XCTAssertEqual(s.cards.first { $0.id == c.id }?.options, c.options) }
    }

    func testClearingTheHistoryDeletesTheLastAnswers() async {
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertFalse(NowKept.read(defaults).answers.isEmpty)
        NowKept.forget(defaults)
        XCTAssertNil(defaults.data(forKey: NowKept.key))
        // (as the app wires it: on the standard ones)
        let was = UserDefaults.standard.data(forKey: NowKept.key)
        defer { UserDefaults.standard.set(was, forKey: NowKept.key) }
        UserDefaults.standard.set(Data("{}".utf8), forKey: NowKept.key)
        search.attach(app)
        search.history.clear()
        XCTAssertNil(UserDefaults.standard.data(forKey: NowKept.key))
    }

    /// "Remember searches" is off: the cards have their answers, and nothing of them goes on the device, nor stays there from an app of before.
    func testWithTheHistoryOffNoAnswerIsKept() async {
        let before = newStore()
        before.update()
        await before.refresh()
        XCTAssertFalse(NowKept.read(defaults).answers.isEmpty)
        app.settings.settings.searchHistory = false
        let s = newStore()
        XCTAssertNil(defaults.data(forKey: NowKept.key), "what was kept is gone")
        s.update()
        await s.refresh()
        XCTAssertEqual(s.cards.compactMap(\.asked).count, 2)
        XCTAssertNil(defaults.data(forKey: NowKept.key))
        s.forget("work")
        XCTAssertNil(defaults.data(forKey: NowKept.key))
        // on again: only what is asked for from now on
        app.settings.settings.searchHistory = true
        s.pin(s.cards[0].target)
        XCTAssertNil(defaults.data(forKey: NowKept.key))
        await s.refresh(all: true)
        XCTAssertFalse(NowKept.read(defaults).answers.isEmpty)
    }

    /// "Remember searches" is off: the cards are there all the same, and none is written to the device.
    func testWithTheHistoryOffNoneIsWritten() async {
        let s = newStore()
        app.settings.settings.searchHistory = false
        s.update()
        await s.refresh()
        XCTAssertNotNil(next(s))
        XCTAssertNil(defaults.data(forKey: NowKept.key))
        app.settings.settings.searchHistory = true
        await s.refresh(all: true)
        XCTAssertFalse(NowKept.read(defaults).answers.isEmpty)
    }

    /// What is kept for Now tells where you were: the app that may not know that any more does not keep it either (Settings › Privacy says so).
    func testWithoutTheLocationNothingIsKept() {
        let keys = [NowKept.key, NearbyKept.key], was = keys.map { UserDefaults.standard.data(forKey: $0) }
        defer { for (k, v) in zip(keys, was) { UserDefaults.standard.set(v, forKey: k) } }
        for (status, stays) in [(CLAuthorizationStatus.authorizedWhenInUse, true), (.denied, false)] {
            for k in keys { UserDefaults.standard.set(Data("{}".utf8), forKey: k) }
            let l = LocationService()
            l.changed(status, isPrecise: true)
            _ = AppModel(settings: SettingsStore(defaults: defaults), location: l, kante: KanteClient(baseURL: nil))
            for k in keys { XCTAssertEqual(
                UserDefaults.standard.data(forKey: k) != nil,
                stays,
                "\(k), \(status.rawValue)"
            ) }
        }
    }

    /// The history is cleared while the answers are on their way, and the cards are worked out anew before they come.
    func testWhatIsClearedWhileItIsAskedForStaysDeleted() async {
        let s = newStore(), gate = Gate()
        s.update()
        answers.gate = gate
        let asked = Task { await s.refresh() }
        await eventually { self.answers.asked.count == 2 }
        NowKept.forget(defaults)
        s.update()
        await gate.open()
        await asked.value
        XCTAssertNil(defaults.data(forKey: NowKept.key))
        XCTAssertEqual(s.cards.map(\.asked), [nil, nil])
        answers.gate = nil
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4, "asked for anew at once")
        XCTAssertFalse(NowKept.read(defaults).answers.isEmpty)
    }

    /// A card is a trip of its own: from here and now, whatever was planned before.
    func testACardStartsAfresh() {
        search.attach(app)
        (app.from, app.to) = (
            place("Thun", 46.7549, 7.6295).searchResult.appPlace,
            place("Basel", 47.5476, 7.5895).searchResult.appPlace
        )
        app.journeys.query = .init(arriveBy: true, date: Date(kante: Fx.at(300)))
        search.planFromHere(to: place("Home street", 46.9527, 7.4525).searchResult.appPlace)
        XCTAssertNil(app.from)
        XCTAssertEqual(app.to?.name, "Home street")
        XCTAssertEqual(app.journeys.query, JourneyTimeQuery())
        XCTAssertNil(app.journeys.via)
    }

    /// What Explore promised: the same start afresh, at the time that was said; and the same trip again is planned again.
    func testASuggestionStartsAfreshAtItsTime() {
        search.attach(app)
        app.from = place("Thun", 46.7549, 7.6295).searchResult.appPlace
        let there = place("Home street", 46.9527, 7.4525).searchResult.appPlace
        for minutes in [60, 120] {
            let at = JourneyTimeQuery(date: Date(kante: Fx.at(minutes)))
            search.planFromHere(to: there, at: at)
            XCTAssertNil(app.from)
            XCTAssertEqual(app.journeys.query, at)
            XCTAssertEqual(app.path.last, .journeys)
        }
    }

    func testWithoutAPositionNothingIsAsked() async {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.location.beExact()
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertNil(s.here)
        XCTAssertEqual(answers.asked.count, 0)
    }

    func testWhatIsRemovedLeavesNothingBehind() async {
        let s = newStore()
        s.update()
        await s.refresh()
        search.saved.remove(search.saved.list[0].id)
        s.forget("home")
        XCTAssertEqual(s.cards.map(\.id), ["work"])
        s.update()
        XCTAssertEqual(s.cards.map(\.id), ["work"])
        let again = newStore()
        XCTAssertEqual(again.missing, [.home])
        XCTAssertFalse(String(decoding: defaults.data(forKey: NowKept.key) ?? Data(), as: UTF8.self).contains("home"))
    }

    func testUndoBringsTheCardBackAtOnce() async {
        let s = newStore()
        s.update()
        await s.refresh()
        search.removeSaved(search.saved.list[0]) { s.cameBack() }
        s.forget("home")
        XCTAssertEqual(s.cards.map(\.id), ["work"])
        search.undo()
        XCTAssertEqual(s.cards.map(\.id), ["home", "work"], "in its place")
        await eventually { self.answers.asked.count == 3 && s.cards.allSatisfy { !$0.options.isEmpty } }
    }

    // MARK: Pinned

    func testAPinnedCardStaysOnTopAfterAStartAndWithoutTheHistory() async throws {
        for hours in [3, 2, 1] as [Double] { search.history.record(
            place: place("Hauptgasse 1", 46.757, 7.63),
            now: (answers.now.timeIntervalSince1970 - hours * 3600) * 1000
        ) }
        let s = newStore()
        s.update()
        XCTAssertEqual(s.cards.count, 3)
        let thun = try XCTUnwrap(s.cards.last)
        XCTAssertEqual(thun.target.kind, .route)
        s.pin(thun.target)
        XCTAssertEqual(s.cards.map(\.id), [thun.id, "home", "work"])
        search.history.clear()
        NowKept.forget(defaults)
        s.update()
        XCTAssertEqual(s.cards.map(\.id), [thun.id, "home", "work"])
        let again = newStore()
        again.update()
        XCTAssertEqual(again.cards.map(\.id), [thun.id, "home", "work"])
        // nothing but the pin keeps it by now
        let gone = try XCTUnwrap(again.unpin(try XCTUnwrap(again.cards.first).target))
        XCTAssertEqual(again.cards.map(\.id), ["home", "work"])
        again.cameBack(gone)
        XCTAssertEqual(again.cards.map(\.id), [thun.id, "home", "work"])
        await eventually {
            again.cards
                .allSatisfy { !$0.options.isEmpty }
        } // (what is still asked for would be kept for the next test)
    }

    func testUnpinnedItGoesBackAmongTheOthers() {
        let s = newStore()
        s.update()
        s.pin(s.cards[1].target)
        XCTAssertEqual(s.cards.map(\.id), ["work", "home"])
        XCTAssertNil(s.unpin(s.cards[0].target))
        XCTAssertEqual(s.cards.map(\.id), ["home", "work"])
        XCTAssertFalse(s.cards.contains { $0.target.isPinned })
    }

    func testDeletingTakesThePinAndUndoBringsBothBack() async {
        let s = newStore()
        s.update()
        for id in ["home", "work"] { s.pin(s.cards.first { $0.id == id }!.target) }
        XCTAssertEqual(s.cards.map(\.id), ["work", "home"])
        let gone = s.forget("home")
        search.removeSaved(search.saved.list[0]) { s.cameBack(gone) }
        s.update()
        XCTAssertEqual(s.cards.map(\.id), ["work"])
        XCTAssertEqual(NowPins.read(defaults).list.map(\.kind), [.work])
        search.undo()
        XCTAssertEqual(s.cards.map(\.id), ["work", "home"])
        XCTAssertEqual(s.cards.map(\.target.isPinned), [true, true])
        XCTAssertEqual(NowPins.read(defaults).list.map(\.kind), [.work, .home])
        await eventually {
            s.cards.allSatisfy { !$0.options.isEmpty }
        } // (what is still asked for would be kept for the next test)
    }

    func testAPlaceOfTheHistoryComesBackWithItsTrips() {
        let bern = place("Kramgasse 1", 46.948, 7.45), thun = place("Hauptgasse 1", 46.757, 7.63)
        search.history.record(place: thun, now: 1e12)
        search.history.record(.trip(from: bern, to: thun), now: 1e12 + 1)
        let before = search.history.log.list
        search.removeRecent(place: thun)
        XCTAssertTrue(search.history.log.list.isEmpty)
        XCTAssertNotNil(search.notice?.undo)
        search.undo()
        XCTAssertEqual(search.history.log.list, before)
        XCTAssertNil(search.notice)
        search.removeRecent(before[0])
        XCTAssertEqual(search.history.log.list, [before[1]])
        search.undo()
        XCTAssertEqual(search.history.log.list, before)
    }

    func testUndoOfWhatWasSavedAgainSaysNothing() throws {
        let home = try XCTUnwrap(search.saved.get(.home))
        var back = 0
        search.removeSaved(home) { back += 1 }
        search.saved.setRole(.home, home.p)
        search.undo()
        XCTAssertEqual(back, 1)
        XCTAssertNil(search.notice)
        search.removeSaved(try XCTUnwrap(search.saved.get(.home))) { back += 1 }
        search.saved.setRole(.home, place("New street", 46.96, 7.46))
        search.undo()
        XCTAssertEqual(back, 1, "another Home has its place")
        XCTAssertNotNil(search.notice, "that is said")
    }

    // MARK: Where you are

    /// Without a fix the page rests for longer and longer, but one that comes is noticed at once.
    func testAGoodFixEndsTheRest() async {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.location.beExact()
        fix(46.95, 7.44, accuracy: 3000)
        let began = ContinuousClock.now, rest = Task { [app] in await app!.location.rest(20) }
        try? await Task.sleep(for: .milliseconds(200))
        fix(46.95, 7.44, accuracy: 2000)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(app.location.goodFix)
        let last = ContinuousClock.now
        fix(46.95, 7.44)
        await rest.value
        XCTAssertGreaterThan(last - began, .milliseconds(390), "a rough one is no reason")
        XCTAssertLessThan(ContinuousClock.now - last, .seconds(5))
        // it ends by itself where none comes
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.location.beExact()
        fix(46.95, 7.44, accuracy: 3000) // (the simulator's own place is left aside)
        let start = ContinuousClock.now
        await app.location.rest(0.5)
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(490))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        // and the page that is left does not wait for one
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.location.beExact()
        fix(46.95, 7.44, accuracy: 3000)
        let left = Task { [app] in await app!.location.rest(20) }, at = ContinuousClock.now
        try? await Task.sleep(for: .milliseconds(100))
        left.cancel()
        await left.value
        XCTAssertLessThan(ContinuousClock.now - at, .seconds(5))
    }

    func testAGoodFixIsRecentAndClose() {
        func isGood(_ accuracy: Double, _ age: Double) -> Bool {
            fix(46.95, 7.44, accuracy: accuracy, age: age)
            return app.location.goodFix != nil
        }
        XCTAssertTrue(isGood(80, 100))
        XCTAssertFalse(isGood(80, 121))
        XCTAssertFalse(isGood(1400, 1), "the phone mast's place")
        XCTAssertFalse(isGood(-1, 1), "not a place at all")
    }
}
