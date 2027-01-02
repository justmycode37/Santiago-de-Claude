// LOGIC_TEST
import XCTest
@testable import Santiago

/// The saved journeys on the Now page: which are shown and where, what one says, and when its live times are asked for. The web's cases are the same (apps/web/tests/test_look_now_saved.mts).
final class SavedCardTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// 14:05 on a Sunday, Swiss time.
    private let t = Date(kante: 0).addingTimeInterval(1_798_376_700).timeIntervalSince1970, min = 60.0, h = 3600.0
    private static func end(_ name: String, _ lon: Double) -> JourneyEnd {
        JourneyEnd(HistoryPlace(
            title: name,
            sub: "",
            kind: "station",
            origin: "kante",
            lat: 47,
            lon: lon,
            kanteID: "st:\(name)"
        ).searchResult.appPlace)
    }
    private static let two = "14:05 – 15:10 · IC 8 → 107\n14:05 Bern → 14:32 Olten · IC 8\n14:40 Olten → 15:10 Zürich HB · 107"
    /// Bern 14:05 – Olten 14:32, 14:40 – Zürich HB 15:10.
    private func saved(_ id: String = "a", _ dep: Double? = nil, _ description: String = two) -> SavedJourney {
        let dep = Int(dep ?? t)
        return SavedJourney(
            id: id,
            j: SharedJourney(
                from: Self.end("Bern", 7.4),
                to: Self.end("Zürich HB", 8.5),
                arriveBy: false,
                at: dep,
                rides: "st:be|1|st:ol|IC8 st:ol|2|st:zh|107",
                description: description
            ),
            dep: dep,
            arr: dep + 65 * 60,
            t: 1
        )
    }
    private func plan(_ s: SavedJourney, first: String = "a", walk: Int = 0) -> JourneyTimeline {
        let dep = UInt32(s.dep + walk)
        var legs: [Kante_V1_Leg] = []
        if walk > 0 { legs.append(Fx.walk(.access, dep: UInt32(s.dep), arr: dep)) }
        legs += [
            Fx.ride(first, line: Fx.ic, headsign: "Olten", from: Fx.call(1, "Bern", id: "st:be", dep: dep),
                    to: Fx.call(2, "Olten", id: "st:ol", arr: dep + 1620)),
            Fx.walk(.transfer, dep: dep + 1620, arr: dep + 1800),
            Fx.ride("b", line: Fx.line("107", category: "B", mode: .bus), headsign: "Zürich HB",
                    from: Fx.call(1, "Olten", id: "st:ol", dep: dep + 2100),
                    to: Fx.call(2, "Zürich HB", id: "st:zh", arr: dep + 3900))
        ]
        return JourneyTimeline(Journey(Fx.journey(first, legs)), destination: s.j.to.title)
    }

    private func kept(_ id: String = "a", _ dep: Double? = nil) -> SavedJourney {
        var s = saved(id, dep)
        let t = plan(s)
        s.j.rides = t.journey.ridesKey
        s.plan = KeptJourney(t, withLive: true)
        return s
    }

    private func says(_ now: Double, _ s: SavedJourney? = nil) -> SavedSays {
        let s = s ?? saved()
        return SavedSays(s, timeline: s.timeline, now: now)
    }

    func testItsRidesForTheQuestionsToTheEngine() {
        XCTAssertEqual(saved().j.rideKeys, ["st:be|1|st:ol|IC8", "st:ol|2|st:zh|107"])
    }

    func testLinesStopsAndTimesWithoutAnyAnswer() {
        let v = says(t, kept())
        XCTAssertEqual(v.rides.map(\.label), ["IC 8", "107"])
        XCTAssertEqual(v.rides.map(\.from), ["Bern", "Olten"])
        XCTAssertEqual(v.rides.map(\.dep), [t, t + 35 * min])
        XCTAssertEqual(says(t).written, Self.two)
        XCTAssertTrue(says(t).rides.isEmpty, "a description is never parsed into a timetable")
    }

    func testItReadsWhatTheAppWrites() throws {
        let saved = saved(), line = plan(saved, walk: 600)
        let draft = line.toKeep(line.shown(from: saved.j.from, to: saved.j.to, arriveBy: false))
        let suite = UUID().uuidString, d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: t)
        var log = SavedJourneyLog()
        XCTAssertTrue(log.add(draft.journey, dep: draft.dep, arr: draft.arr, now: now, plan: draft.plan))
        d.set(log.data, forKey: SavedJourneyLog.key)
        let e = try XCTUnwrap(SavedJourneyLog.read(d).list(now: now).first)
        XCTAssertEqual(e.timeline?.asked, line.asked)
        XCTAssertEqual(e.j.rides, draft.journey.rides)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(e.j), as: UTF8.self).contains("\"plan\""))
        var here = saved.j.from
        here.title = JourneyEnd.yourLocation
        let board = line.toKeep(line.shown(from: here, to: saved.j.to, arriveBy: false))
        let copy = try XCTUnwrap(board.plan?.timeline(to: "Zürich HB"))
        XCTAssertEqual(copy.asked.legs, Array(line.asked.legs.dropFirst()))
        XCTAssertEqual(copy.rides.first?.said?.firstLeg, 0)
        XCTAssertEqual(copy.start, t + 600)
    }

    // MARK: What a card says

    func testItsTitleIsTheTwoEndsAndTheViasStandWithTheTimes() {
        var s = saved()
        func via(_ names: [String]) {
            s.j.via = .chain(names.map { JourneyVia(place: Self.end($0, 8), stayS: 0) })
        }
        XCTAssertEqual(s.ends, "Bern →\u{A0}Zürich\u{A0}HB")
        XCTAssertEqual(s.endNames, ["Bern", "Zürich HB"], "with large text a name may break")
        XCTAssertNil(s.viaText)
        via(["Olten", "Aarau"])
        XCTAssertEqual(s.ends, "Bern →\u{A0}Zürich\u{A0}HB")
        XCTAssertEqual(s.viaText, "via\u{A0}Olten, Aarau")
        XCTAssertEqual(s.title, "Bern → Olten → Aarau → Zürich HB")
        via(["Zürich HB"])
        XCTAssertNil(s.viaText, "the end itself is no via")
    }

    func testWhenItLeaves() {
        func when(_ minutes: Double, _ s: SavedJourney? = nil) -> SavedSays
            .When
        {
            let now = t - minutes * min
            return says(now, s).when(now: now)
        }
        XCTAssertEqual(when(12), .minutes(12))
        XCTAssertEqual(when(0), .minutes(0))
        XCTAssertEqual(when(120), .at(t, day: nil))
        XCTAssertEqual(
            when(24 * 60),
            .at(
                t,
                day: SwissTime.dayLabel(
                    Date(timeIntervalSince1970: t),
                    now: Date(timeIntervalSince1970: t - 24 * h),
                    inSentence: true
                )
            )
        )
        var walk = saved("a", t - 10 * min)
        let line = plan(walk, walk: 600)
        walk.j.rides = line.journey.ridesKey
        walk.plan = KeptJourney(line)
        XCTAssertEqual(when(22, walk), .minutes(12), "it begins on foot: it is you who leaves")
        XCTAssertTrue(says(t - h, walk).isWalk)
        XCTAssertEqual(when(-1), .left(t))
        XCTAssertEqual(when(-66), .arrived(t + 65 * min))
    }

    /// A ride that does not run, or left out their stop, has not left.
    func testWhatIsOffHasNotLeft() {
        func says(_ minutes: Double, _ ride: Int, _ change: (inout Kante_V1_RideLeg) -> Void) -> SavedSays {
            let s = saved()
            var api = plan(s).journey.api
            let legs = api.legs.indices.filter { if case .ride? = api.legs[$0].kind { true } else { false } }
            change(&api.legs[legs[ride]].ride)
            return SavedSays(
                s,
                timeline: JourneyTimeline(Journey(SaidStandIn.said(api)), destination: "Zürich HB"),
                now: t + minutes * min
            )
        }
        for change: (inout Kante_V1_RideLeg) -> Void in [{ $0.cancelled = true }, { $0.from.skipped = true }] {
            // (also after it should have arrived in Olten)
            for m in [-5.0, 1, 20, 40] {
                let v = says(m, 0, change)
                XCTAssertEqual(v.stage, .ahead, "\(m)")
                XCTAssertNotNil(v.off, "\(m)")
                XCTAssertEqual(v.when(now: t + m * min), .at(t, day: nil), "\(m)")
            }
        }
        let later = says(50, 1) { $0.cancelled = true }
        XCTAssertEqual(later.off, .ride(.cancelled, later.rides[1]), "its time has passed, it never ran")
        XCTAssertEqual(later.when(now: t + 50 * min), .left(t))
        let past = says(28, 0) { $0.to.skipped = true }
        XCTAssertEqual(past.stage, .gone)
        XCTAssertNil(past.off, "where they got off is behind them")
    }

    func testMissedChangeWasHiddenWhenTheTrainsDidNotOverlap() async throws {
        var s = kept()
        let e = Engine(), now = Date(timeIntervalSince1970: t - 600)
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, new in s = new }, engine: e.engine, now: { now })
        var answer = Engine.live(plan(s).asked)
        answer.said[0].changes[0].level = .missed
        e.response = answer
        await store.refresh()
        let v = try XCTUnwrap(store.cards(now: t - 600).first?.says)
        XCTAssertEqual(v.off, .missed(v.rides[1]))
        XCTAssertEqual(v.when(now: t - 600), .at(t, day: nil))
        answer.said[0].changes[0].level = .tight
        e.response = answer
        await store.refresh(all: true)
        let tight = try XCTUnwrap(store.cards(now: t - 600).first?.says)
        XCTAssertTrue(tight.tight)
        XCTAssertNil(tight.off)
    }

    // MARK: Which are shown, and where

    private func card(_ id: String, _ inHours: Double, pinned: Bool = false) -> SavedCard {
        let s = saved(id, t + inHours * h)
        return SavedCard(saved: s, says: says(t, s), isPinned: pinned)
    }
    private func at(_ cards: [SavedCard], all: Bool = false) -> [String] {
        let p = SavedCard.placed(cards, now: t, all: all)
        return [p.above.map(\.saved.id).joined(), p.below.map(\.saved.id).joined(), "\(p.more)"]
    }

    func testWhatLeavesSoonStandsAboveHomeAndWork() {
        XCTAssertEqual(at([card("a", -0.5), card("b", 2), card("c", 5)]), ["ab", "c", "0"])
        XCTAssertEqual(at([card("b", 20), card("c", 50)]), ["", "bc", "0"])
        XCTAssertEqual(
            at([card("a", -1.5), card("b", 1), card("c", 9)]),
            ["b", "ca", "0"],
            "one that has arrived comes last"
        )
    }

    func testThreeAtMostAndThePinnedFirst() {
        let five = [card("a", 1), card("b", 5), card("c", 6), card("d", 7), card("e", 8)]
        XCTAssertEqual(at(five), ["a", "bc", "2"])
        XCTAssertEqual(at(five, all: true), ["a", "bcde", "0"])
        XCTAssertTrue(SavedCard.placed(five, now: t, all: true).isLong)
        XCTAssertFalse(SavedCard.placed(Array(five.prefix(3)), now: t, all: true).isLong, "nothing to show less of")
        XCTAssertEqual(at([card("a", 1), card("b", 5), card("c", 60, pinned: true), card("d", 70)]), ["ca", "b", "1"])
        XCTAssertEqual(
            at([1, 2, 3, 4].map { card("\($0)", 20 * Double($0), pinned: true) }),
            ["1234", "", "0"],
            "never left out"
        )
    }

    func testPinsAreKeptAndThoseThatAreOverGo() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "saved-card-tests"))
        d.removePersistentDomain(forName: "saved-card-tests")
        defer { d.removePersistentDomain(forName: "saved-card-tests") }
        var pins = JourneyPins.read(d)
        for id in ["a", "b", "a"] { pins.set(id, pinned: true, among: ["a", "b"]) }
        pins.write(d)
        XCTAssertEqual(JourneyPins.read(d).ids, ["a", "b"])
        pins.set("c", pinned: true, among: ["b", "c"])
        XCTAssertEqual(pins.ids, ["c", "b"])
        for id in pins.ids { pins.set(id, pinned: false, among: ["b", "c"]) }
        pins.write(d)
        XCTAssertNil(d.data(forKey: JourneyPins.key))
    }

    // MARK: Asked seldom

    func testHowOftenItIsAsked() {
        XCTAssertEqual([0.5, 3, 20, 100].map { says(t - $0 * h).restS(now: t - $0 * h) }, [90, 600, 3600, .infinity])
        XCTAssertEqual([says(t + 600).restS(now: t + 600), says(t + 2 * h).restS(now: t + 2 * h)], [90, .infinity])
        func due(_ now: Double, _ asked: Double?) -> Bool {
            says(now).isDue(asked: asked, tried: asked, now: now)
        }
        XCTAssertEqual(
            [due(t - h, nil), due(t - 600, t - 640), due(t - 600, t - 700), due(t - 3 * h, t - 3 * h - 100), due(
                t - 90 * h,
                t - 100 * h
            ), due(t + 2 * h, nil)],
            [true, false, true, false, false, false]
        )
        XCTAssertFalse(says(t - h).isDue(asked: nil, tried: t - h - 5, now: t - h), "not twice within 20 s")
        XCTAssertEqual(
            [says(t - 600).isOld(asked: t - 700, now: t - 600), says(t - 600).isOld(asked: t - 800, now: t - 600),
             says(t - 9 * h).isOld(
                 asked: t - 12 * h,
                 now: t - 9 * h
             )],
            [false, true, false]
        )
    }

    // MARK: Asked and changed (the store)

    private actor Gate {
        private var isOpen = false, waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }
        func open() {
            isOpen = true
            for w in waiting { w.resume() }
            waiting = []
        }
    }

    private nonisolated final class Engine: @unchecked Sendable {
        /// Holds back the answers to what is asked from now on.
        var gate: Gate?
        private let lock = NSLock()
        private var _asked: [[Kante_V1_HeldJourney]] = [], _plans: [Kante_V1_PlanRequest] = []
        var asked: [[Kante_V1_HeldJourney]] { lock.withLock { _asked } }
        var plans: [Kante_V1_PlanRequest] { lock.withLock { _plans } }
        var failure: KanteError?
        var planFailure: KanteError?
        var response: Kante_V1_RefreshResponse?
        var offered: [Kante_V1_Journey] = []
        static func live(_ j: Kante_V1_HeldJourney) -> Kante_V1_RefreshResponse {
            let trips = j.legs.compactMap { leg -> Kante_V1_Trip? in
                guard case .ride(let r)? = leg.kind else { return nil }
                return .with {
                    ($0.tripID, $0.serviceDate) = (r.tripID, r.serviceDate)
                    $0.calls = [Fx.call(r.fromSeq, "From", dep: r.dep, live: true),
                                Fx.call(r.toSeq, "To", arr: r.arr, live: true)]
                }
            }
            return SaidStandIn.refresh([j], trips)
        }
        var engine: JourneyEngine {
            JourneyEngine(known: { nil }, ready: { nil }, plan: { r in
                self.lock.withLock { self._plans.append(r) }
                if let failure = self.planFailure { throw failure }
                return Fx.chosen(.with { $0.journeys = self.offered }, for: r)
            }, walk: { _ in throw KanteError(reason: .down) }, trip: { _ in
                XCTFail("A saved card asked for an individual trip")
                throw KanteError(reason: .down)
            }, reverse: { _ in throw KanteError(reason: .down) }, refresh: SaidStandIn.refresh { q in
                let gate = self.gate
                self.lock.withLock { self._asked.append(q) }
                await gate?.wait()
                if let failure = self.failure { throw failure }
                return self.response ?? Self.live(q[0])
            })
        }
    }

    func testPartialRefreshLostTheLastConfirmedDelay() async throws {
        let s = kept(), first = Date(timeIntervalSince1970: t - 120)
        var now = first
        let timeline = plan(s), e = Engine()
        let suite = UUID().uuidString, d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(SavedJourneyLog(items: [s]).data, forKey: SavedJourneyLog.key)
        func reopen() -> SavedCardStore {
            SavedCardStore(list: { SavedJourneyLog.read(d).list(now: $0) }, keep: { old, new in
                XCTAssertEqual(SavedJourneyLog.read(d).items.first, old)
                d.set(SavedJourneyLog(items: [new]).data, forKey: SavedJourneyLog.key)
            }, engine: e.engine, defaults: d, now: { now })
        }
        let trip = Kante_V1_Trip.with {
            $0.tripID = "a"
            $0.serviceDate = "2026-12-08"
            $0.calls = [Fx.call(1, "Bern", label: "7", dep: UInt32(t + 180), aimedDep: UInt32(t),
                                live: true, planned: "4"), timeline.rides[0].to]
        }
        let question = timeline.asked
        var second = Engine.live(question).trips[1]
        e.response = SaidStandIn.refresh([question], [trip, second])
        await reopen().refresh()
        let next = reopen()
        await next.refresh()
        XCTAssertEqual(e.asked.count, 1, "reloading a fresh card asked again")
        now = Date(timeIntervalSince1970: t + 120)
        second.calls[1].arr += 300
        let held = try XCTUnwrap(SavedJourneyLog.read(d).items.first?.timeline?.asked)
        e.response = SaidStandIn.refresh([held], [second])
        await next.refresh(all: true)
        XCTAssertEqual(e.asked.last?.first?.legs.first?.ride.lastDep, UInt32(t + 180))
        let stored = try XCTUnwrap(SavedJourneyLog.read(d).items.first)
        XCTAssertEqual(stored.j, s.j)
        XCTAssertEqual(stored.heard, first.timeIntervalSince1970)
        XCTAssertEqual(stored.checked, now.timeIntervalSince1970)
        XCTAssertEqual(stored.timeline?.rides.map { $0.live[0].at }, [first, now])
        XCTAssertEqual(stored.arr, s.arr + 300)
        let card = try XCTUnwrap(reopen().cards(now: t).first?.says)
        XCTAssertEqual(card.rides.first?.late, 3)
        XCTAssertEqual(card.rides.first?.quay, .init(kind: .platform, label: "7", planned: "4"))
        XCTAssertEqual(card.leave, t + 180)

        now = Date(timeIntervalSince1970: t + 1800)
        await reopen().refresh(all: true)
        XCTAssertEqual(
            SavedJourneyLog.read(d).items.first?.heard, now.timeIntervalSince1970,
            "nothing more is waited for of a ride that is over"
        )
    }

    func testTimetableOrEmptyAnswerWasShownAsFresh() async throws {
        var s = kept()
        s.heard = t - 900
        s.checked = s.heard
        let e = Engine(), now = Date(timeIntervalSince1970: t - 60)
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, _ in XCTFail("No live answer to save") },
                                   engine: e.engine, now: { now })
        let said = plan(s).journey.api.said
        e.response = .with { $0.said = [said] }
        await store.refresh()
        e.response = .with { $0.realtime = true; $0.said = [.init()] }
        await store.refresh(all: true)
        e.response = .with { $0.realtime = true; $0.said = [said] }
        await store.refresh(all: true)
        XCTAssertEqual(store.waiting.count, 1, "A feed without this train still needs a retry")
        var unrelated = Engine.live(plan(s).asked)
        for i in unrelated.trips.indices { unrelated.trips[i].serviceDate = "2026-12-09" }
        e.response = unrelated
        await store.refresh(all: true)
        XCTAssertEqual(e.asked.count, 4)
        let card = try XCTUnwrap(store.cards(now: t - 60).first)
        XCTAssertEqual(store.note(card, now: t - 60, isOnline: true)?.asked, t - 900)
        XCTAssertEqual(card.says.leave, t)
    }

    func testDelayedJourneyExpiredBeforeArrival() async {
        var s = kept()
        let e = Engine(), now = Date(timeIntervalSince1970: t - 60), scheduled = s.arr
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, new in s = new }, engine: e.engine, now: { now })
        let q = plan(s).asked
        var trips = Engine.live(q).trips
        trips[1].calls[1].arr += 10800
        e.response = SaidStandIn.refresh([q], trips)
        await store.refresh()
        let oldExpiry = Date(timeIntervalSince1970: Double(scheduled + SavedJourneyLog.keepAfterS))
        XCTAssertEqual(SavedJourneyLog(items: [s]).list(now: oldExpiry).first?.arr, scheduled + 10800)
        e.response = nil
        await store.refresh(all: true)
        XCTAssertEqual(s.arr, scheduled + 10800)
        XCTAssertEqual(store.cards(now: t).first?.says.arrive, Double(scheduled))
    }

    func testTemporaryPlanFailureStoppedRenewal() async {
        var s = kept(), secs = 0.0
        let e = Engine(), now = Date(timeIntervalSince1970: t - 60)
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, new in s = new }, engine: e.engine,
                                   now: { now }, secs: { secs })
        var partial = Engine.live(plan(s).asked)
        partial.trips.removeLast()
        e.response = partial
        await store.refresh()
        XCTAssertEqual(s.checked, now.timeIntervalSince1970)
        XCTAssertNil(s.heard)
        e.failure = .status(KanteError.notFound, message: nil)
        e.planFailure = KanteError(reason: .down)
        await store.refresh(all: true)
        XCTAssertEqual(store.waiting.count, 1)
        XCTAssertEqual(store.cards(now: t).first?.says.rides.count, 2)
        secs = 3
        e.planFailure = nil
        e.offered = [plan(s, first: "new").journey.api]
        await store.refresh()
        XCTAssertEqual(e.plans.count, 2)
        XCTAssertEqual(s.timeline?.rides.first?.legs.first?.tripID, "new")
        XCTAssertTrue(store.waiting.isEmpty)
    }

    func testRefusedPlanIsNotRetried() async {
        let s = kept(), e = Engine(), now = Date(timeIntervalSince1970: t - 60)
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, _ in XCTFail("Refused plan saved") },
                                   engine: e.engine, now: { now })
        e.failure = .status(KanteError.notFound, message: nil)
        e.planFailure = .status(KanteError.notFound, message: nil)
        await store.refresh()
        await store.refresh(all: true)
        XCTAssertEqual(e.plans.count, 1)
        XCTAssertEqual(store.cards(now: t).first?.says.written, Self.two)
    }

    func testReissuedTripCouldBeReplacedByTheBestTrain() async throws {
        var s = kept()
        let e = Engine(), now = Date(timeIntervalSince1970: t - 60)
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, _ in XCTFail("Another train was saved") },
                                   engine: e.engine, now: { now })
        e.failure = .status(KanteError.notFound, message: nil)
        e.offered = [Fx.direct("other", dep: 10)]
        await store.refresh()
        XCTAssertEqual(e.asked.count, 1)
        XCTAssertEqual(e.plans.count, 1)
        let request = try XCTUnwrap(e.plans.first)
        XCTAssertTrue(request.from.hasPos)
        XCTAssertEqual(request.choose.wanted.rides, s.j.rides)
        XCTAssertEqual(store.cards(now: t).first?.says.written, Self.two)
        await store.refresh(all: true)
        XCTAssertEqual(e.plans.count, 1)
        let restored = SavedCardStore(list: { _ in [s] }, keep: { _, new in s = new }, engine: e.engine, now: { now })
        e.offered.append(plan(s, first: "new").journey.api)
        await restored.refresh()
        XCTAssertEqual(e.plans.count, 2)
        XCTAssertNil(s.heard, "a new timetable is not a live answer")
        XCTAssertEqual(s.timeline?.rides.first?.legs.first?.tripID, "new")
        let renewed = s
        e.failure = nil
        let reopened = SavedCardStore(list: { _ in [s] }, keep: { _, new in s = new }, engine: e.engine, now: { now })
        await reopened.refresh()
        XCTAssertEqual(e.asked.count, 3, "a renewed timetable must not defer the first live check")
        XCTAssertEqual(e.asked.last?.first?.legs.first?.ride.tripID, "new")
        XCTAssertEqual(e.plans.count, 2)
        e.failure = .status(KanteError.notFound, message: nil)
        let refused = SavedCardStore(list: { _ in [renewed] }, keep: { _, _ in XCTFail("Repeated renewal") },
                                     engine: e.engine, now: { now })
        await refused.refresh(all: true)
        XCTAssertEqual(e.plans.count, 2, "one attempt to renew a missing ride")
    }

    func testReplyForAnOlderBookmarkOverwroteTheNewOne() async {
        var s = kept()
        let start = Gate(), finish = Gate(), now = Date(timeIntervalSince1970: t - 60)
        var engine = Engine().engine
        engine.refresh = SaidStandIn.refresh { q in
            await start.open()
            await finish.wait()
            return Engine.live(q[0])
        }
        let store = SavedCardStore(list: { _ in [s] }, keep: { _, _ in XCTFail("An old reply was saved") },
                                   engine: engine, now: { now })
        let pending = Task { await store.refresh() }
        await start.wait()
        s = kept("a", t + 600)
        await finish.open()
        await pending.value
        XCTAssertEqual(store.cards(now: t).first?.says.leave, t + 600)
    }

    func testMissingAndWalkingCopiesWereAskedFor() async {
        let e = Engine(), now = Date(timeIntervalSince1970: t - 60)
        var walk = saved("walk")
        let line = JourneyTimeline(Journey(Fx.journey("walk", [
            Fx.walk(.access, dep: UInt32(t), arr: UInt32(t + 600))
        ])), destination: "Zürich HB")
        walk.plan = KeptJourney(line)
        let list = [saved(), walk]
        let store = SavedCardStore(list: { _ in list }, keep: { _, _ in XCTFail("Unexpected update") },
                                   engine: e.engine, now: { now })
        await store.refresh(all: true)
        XCTAssertTrue(e.asked.isEmpty && e.plans.isEmpty)
        XCTAssertEqual(store.cards(now: t).first?.says.written, Self.two)
    }

    /// It is being tried again as the engine opens: that answer counts, and nothing is asked twice.
    func testWhatIsUnderWayIsNotAskedAgainWhenTheEngineOpens() async {
        let e = Engine(), gate = Gate(), now = Date(timeIntervalSince1970: t - 60)
        var list = [kept()], secs = 0.0, saves = 0
        let store = SavedCardStore(
            list: { _ in list },
            keep: { _, new in list = [new]; saves += 1 },
            engine: e.engine,
            now: { now },
            secs: { secs }
        )
        e.failure = KanteError(reason: .notYet)
        await store.refresh()
        XCTAssertEqual([e.asked.count, store.waiting.count], [1, 1])
        (e.failure, e.gate, secs) = (nil, gate, 3)
        let again = Task { await store.refresh() }
        for _ in 0 ..< 10_000 where e.asked.count < 2 { await Task.yield() }
        XCTAssertEqual(e.asked.count, 2)
        let underWay = store.engineOpened()
        XCTAssertEqual(underWay, [list[0].id])
        await store.refresh(but: underWay)
        XCTAssertEqual(e.asked.count, 2)
        await gate.open()
        await again.value
        XCTAssertEqual([saves, store.waiting.count], [1, 0])
        XCTAssertEqual(store.engineOpened(), [])
        await store.refresh()
        XCTAssertEqual(e.asked.count, 2)
    }

    func testOnlyWhatIsOnShowIsAskedAndSeldom() async throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "saved-card-tests"))
        d.removePersistentDomain(forName: "saved-card-tests")
        defer { d.removePersistentDomain(forName: "saved-card-tests") }
        let engine = Engine()
        var list = (1 ... 4).map { kept("\($0)", t + Double($0) * 4 * h) }
        var now = t, secs = 0.0
        let store = SavedCardStore(
            list: { _ in list },
            keep: { old, new in list[list.firstIndex(of: old)!] = new },
            engine: engine.engine,
            defaults: d,
            now: { Date(timeIntervalSince1970: now) },
            secs: { secs }
        )
        await store.refresh()
        XCTAssertEqual(engine.asked.count, 3, "one refresh per visible card")
        XCTAssertTrue(engine.asked.allSatisfy { $0.count == 1 && $0[0].trips.count == 2 })
        XCTAssertEqual(engine.asked.first?.first?.legs[1].walk.durationS, 180)
        now += 100
        await store.refresh()
        XCTAssertEqual(engine.asked.count, 3)
        store.showsAll = true
        await store.refresh()
        XCTAssertEqual(engine.asked.count, 4, "the fourth is on show now")
        await store.refresh(all: true)
        XCTAssertEqual(engine.asked.count, 8, "pulled down: every one")
        // no answer: again after two seconds
        engine.failure = KanteError(reason: .down)
        await store.refresh(all: true)
        XCTAssertEqual(store.waiting.count, 4)
        secs = 3
        engine.failure = nil
        await store.refresh()
        XCTAssertEqual(store.waiting.count, 0)
        XCTAssertEqual(store.cards(now: now)[0].says.rides.map(\.label), ["IC 8", "107"])
        // the engine opens: no answer just before is no reason to wait, and it is asked once
        engine.failure = KanteError(reason: .notYet)
        await store.refresh(all: true)
        engine.failure = nil
        let asked = engine.asked.count
        await store.refresh()
        XCTAssertEqual(engine.asked.count, asked)
        store.engineOpened()
        await store.refresh()
        XCTAssertEqual(engine.asked.count, asked + 4)
        await store.refresh()
        XCTAssertEqual(engine.asked.count, asked + 4)
        // pinned, it stands on top, also the next time
        store.pin("3", true)
        XCTAssertEqual(store.placed(now: now).above.map(\.saved.id), ["3"])
        let again = SavedCardStore(list: { _ in list }, keep: { _, _ in }, engine: engine.engine, defaults: d)
        XCTAssertTrue(again.isPinned("3"))
        XCTAssertEqual(Set(store.ends(now: now).map(\.title)), ["Zürich HB"])
    }
}
