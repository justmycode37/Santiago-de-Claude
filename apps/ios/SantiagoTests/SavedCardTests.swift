// LOGIC_TEST
import XCTest
@testable import Santiago

/// The saved journeys on the Now page: which are shown and where, what one says, and when its live times are asked for. The web's cases are the same (apps/web/tests/test_look_now_saved.mts).
final class SavedCardTests: XCTestCase {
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
                rides: "x|1:20|2026-12-27|3|5 y|2026-12-27|1|9",
                description: description
            ),
            dep: dep,
            arr: dep + 65 * 60,
            t: 1
        )
    }
    private func ride(
        _ from: String,
        _ to: String,
        _ dep: Double,
        _ arr: Double,
        _ change: (inout SavedRide) -> Void = { _ in }
    ) -> SavedRide {
        var r = SavedRide(label: "IC 8", from: from, to: to, dep: t + dep * min, arr: t + arr * min)
        change(&r)
        return r
    }
    private func both(_ a: (inout SavedRide) -> Void = { _ in }, _ b: (inout SavedRide) -> Void = { _ in
    }) -> SavedHeard {
        SavedHeard(rides: [ride("Bern", "Olten", 0, 27, a), ride("Olten", "Zürich HB", 35, 65, b)], at: t)
    }
    private func says(_ now: Double, _ heard: SavedHeard? = nil, _ s: SavedJourney? = nil) -> SavedSays {
        SavedSays(
            s ?? saved(),
            heard: heard,
            now: now
        )
    }

    // MARK: What was written down with it

    func testItsRidesForTheQuestionsToTheEngine() {
        XCTAssertEqual(
            SavedRide.asks(saved().j.rides),
            [
                .init(trip: "x|1:20", date: "2026-12-27", from: 3, to: 5),
                .init(trip: "y", date: "2026-12-27", from: 1, to: 9)
            ]
        )
        XCTAssertEqual(SavedRide.asks("1k2j3h") + SavedRide.asks(""), [], "one from a short link has only their sum")
    }

    func testLinesStopsAndTimesWithoutAnyAnswer() {
        let w = SavedWritten(saved())
        XCTAssertEqual(w.rides, [ride("Bern", "Olten", 0, 27), ride("Olten", "Zürich HB", 35, 65) { $0.label = "107" }])
        XCTAssertEqual([w.before, w.after], [0, 0])
        let walked = SavedWritten(saved("a", t - 10 * min, "13:55 – 15:16 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8"))
        XCTAssertEqual([walked.before, walked.after, walked.rides[0].dep], [600, 360, t])
        let night = SavedWritten(saved("a", t, "23:50 – 00:20 · S1\n23:58 Bern → 00:20 Thun · S1"))
        XCTAssertEqual([night.before, night.after, night.rides[0].arr - night.rides[0].dep], [480, 0, 22 * min])
        XCTAssertEqual(
            SavedWritten(saved("a", t, "14:04 – 15:10 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8")).before,
            0,
            "a minute is no walk"
        )
        XCTAssertEqual(SavedWritten(saved("a", t, "whatever it was")).rides, [])
    }

    /// What the app itself writes down is what is read here.
    func testItReadsWhatTheAppWrites() {
        let j = Fx.direct("a", dep: 10), line = JourneyTimeline(Journey(j), destination: "")
        let e = SavedJourney(
            id: "a",
            j: SharedJourney(
                from: Self.end("Bern", 7.4),
                to: Self.end("Zürich HB", 8.5),
                arriveBy: false,
                at: Int(line.start),
                rides: line.journey.ridesKey,
                description: line.description
            ),
            dep: Int(line.start),
            arr: Int(line.end),
            t: 1
        )
        let w = SavedWritten(e), r = line.rides[0]
        XCTAssertEqual(w.rides.map(\.dep), [r.from.live(arrival: false)!])
        XCTAssertEqual(w.rides.map(\.arr), [r.to.live(arrival: true)!])
        XCTAssertEqual(w.rides.map(\.label), [r.line.label])
        XCTAssertEqual(SavedRide.asks(e.j.rides).map(\.trip), [r.legs[0].tripID])
    }

    // MARK: What a card says

    func testItsTitleIsTheTwoEndsAndTheViasStandWithTheTimes() {
        var s = saved()
        func via(_ names: [String]) {
            s.j.via = .chain(names.map { JourneyVia(place: Self.end($0, 8), stayS: 0) })
        }
        XCTAssertEqual(s.ends(), "Bern →\u{A0}Zürich\u{A0}HB")
        XCTAssertEqual(s.ends(isRoomy: false), "Bern →\u{A0}Zürich HB", "with large text a name may break")
        XCTAssertNil(s.viaText)
        via(["Olten", "Aarau"])
        XCTAssertEqual(s.ends(), "Bern →\u{A0}Zürich\u{A0}HB")
        XCTAssertEqual(s.viaText, "via\u{A0}Olten, Aarau")
        XCTAssertEqual(s.title, "Bern → Olten → Aarau → Zürich HB")
        via(["Zürich HB"])
        XCTAssertNil(s.viaText, "the end itself is no via")
    }

    func testWhenItLeaves() {
        func when(_ minutes: Double, _ s: SavedJourney? = nil) -> SavedSays
            .When
        {
            let now = t - minutes * min; return says(
                now,
                nil,
                s
            ).when(now: now)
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
        let walk = saved("a", t - 10 * min, "13:55 – 15:10 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8")
        XCTAssertEqual(when(22, walk), .minutes(12), "it begins on foot: it is you who leaves")
        XCTAssertTrue(says(t - h, nil, walk).isWalk)
        XCTAssertEqual(when(-1), .left(t))
        XCTAssertEqual(when(-66), .arrived(t + 65 * min))
    }

    func testLateItLeavesAndArrivesLaterAndTheWalkGoesWithIt() {
        let v = says(t, both({ $0.dep += 240; $0.late = 4 }, { $0.arr += 300 }))
        XCTAssertEqual(v.stage, .ahead)
        XCTAssertEqual([v.leave, v.arrive], [t + 4 * min, t + 70 * min])
        XCTAssertEqual(v.when(now: t), .minutes(4))
        let walk = saved("a", t - 10 * min, "13:55 – 15:16 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8")
        let w = says(t - h, SavedHeard(rides: [ride("Bern", "Zürich HB", 5, 70)], at: t), walk)
        XCTAssertEqual([w.leave, w.arrive], [t - 5 * min, t + 76 * min])
    }

    func testCancelledAStopLeftOutAChangeMissed() {
        func off(_ heard: SavedHeard, _ now: Double? = nil) -> SavedSays {
            says(now ?? t - 12 * min, heard)
        }
        XCTAssertNil(off(both()).off)
        let cancelled = both({ $0.off = .cancelled })
        XCTAssertEqual(off(cancelled).off, .ride(.cancelled, cancelled.rides[0]!))
        XCTAssertEqual(off(cancelled).when(now: t - 12 * min), .at(t, day: nil), "it is not counted down to")
        if case .ride(.to, let r)? = off(both({ _ in }, { $0.off = .to })).off { XCTAssertEqual(r.to, "Zürich HB") }
        else { XCTFail() }
        if case .missed(let r)? = off(both({ $0.arr = self.t + 36 * 60 })).off { XCTAssertEqual(r.from, "Olten") }
        else { XCTFail() }
        XCTAssertNil(off(both({ $0.arr = self.t + 35 * 60 })).off, "to the minute it is still one")
        XCTAssertNil(off(cancelled, t + 10 * min).off, "it has left by now, whatever is said of it")
        XCTAssertNotNil(off(both({ $0.off = .to }), t + 10 * min).off, "on the way there it matters where it stops")
    }

    func testALineKeepsTheNameItWasSavedWith() {
        XCTAssertEqual(says(t, both({ $0.label = "IC" }, { $0.label = "" })).rides.map(\.label), ["IC 8", "107"])
    }

    func testARideTheEngineDoesNotKnowIsToldAsItWasSaved() {
        let v = says(t - h, SavedHeard(rides: [nil, ride("Olten", "Zürich HB", 35, 68)], at: t))
        XCTAssertEqual([v.leave, v.arrive], [t, t + 68 * min])
        XCTAssertEqual(v.rides.map(\.label), ["IC 8", "107"])
    }

    // MARK: Which are shown, and where

    private func card(_ id: String, _ inHours: Double, pinned: Bool = false) -> SavedCard {
        let s = saved(id, t + inHours * h)
        return SavedCard(saved: s, says: says(t, nil, s), isPinned: pinned)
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

    func testAVehiclesTripAsARide() {
        var trip = Kante_V1_Trip()
        trip.line = Fx.line("IC 8", category: "IC", mode: .rail)
        trip.calls = [
            Fx.call(1, "Thun"),
            Fx.call(2, "Bern", label: "7", dep: Fx.at(3), aimedDep: Fx.at(0), live: true, planned: "4"),
            Fx.call(3, "Olten", arr: Fx.at(30))
        ]
        let ask = SavedRide.Ask(trip: "x", date: "", from: 2, to: 3)
        XCTAssertEqual(
            SavedRide(trip, ask),
            SavedRide(
                label: "IC 8",
                from: "Bern",
                to: "Olten",
                dep: Double(Fx.at(3)),
                arr: Double(Fx.at(30)),
                late: 3,
                category: "IC",
                quay: .init(kind: .platform, label: "7", planned: "4")
            )
        )
        XCTAssertNil(SavedRide(trip, .init(trip: "x", date: "", from: 2, to: 9)), "a stop it does not make at all")
        var other = trip
        other.calls[2].skipped = true
        XCTAssertEqual(SavedRide(other, ask)?.off, .to)
        trip.cancelled = true
        XCTAssertEqual(SavedRide(trip, ask)?.off, .cancelled)
    }

    // MARK: Asked and changed (the store)

    private final class Engine: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [String] = []
        var asked: [String] { lock.withLock { _asked } }
        var failure: KanteError?
        func trip(_ r: Kante_V1_TripRequest) throws -> Kante_V1_Trip {
            lock.withLock { _asked.append("\(r.id) \(r.date)") }
            if let failure { throw failure }
            return Kante_V1_Trip()
        }
    }

    func testOnlyWhatIsOnShowIsAskedAndSeldom() async throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "saved-card-tests"))
        d.removePersistentDomain(forName: "saved-card-tests")
        defer { d.removePersistentDomain(forName: "saved-card-tests") }
        let engine = Engine(), list = (1 ... 4).map { saved("\($0)", t + Double($0) * 4 * h) }
        var now = t, secs = 0.0
        let store = SavedCardStore(
            list: { _ in list },
            trip: { try engine.trip($0) },
            defaults: d,
            now: { Date(timeIntervalSince1970: now) },
            secs: { secs }
        )
        await store.refresh()
        XCTAssertEqual(engine.asked.count, 6, "three cards of two rides")
        XCTAssertEqual(Set(engine.asked), ["x|1:20 2026-12-27", "y 2026-12-27"])
        now += 100
        await store.refresh()
        XCTAssertEqual(engine.asked.count, 6)
        store.showsAll = true
        await store.refresh()
        XCTAssertEqual(engine.asked.count, 8, "the fourth is on show now")
        await store.refresh(all: true)
        XCTAssertEqual(engine.asked.count, 16, "pulled down: every one")
        // no answer: again after two seconds; and a ride the engine does not know is no failure
        engine.failure = KanteError(reason: .down)
        await store.refresh(all: true)
        XCTAssertEqual(store.waiting.count, 4)
        secs = 3
        engine.failure = KanteError(reason: .refused)
        await store.refresh()
        XCTAssertEqual(store.waiting.count, 0)
        XCTAssertEqual(store.cards(now: now)[0].says.rides.map(\.label), ["IC 8", "107"])
        // pinned, it stands on top, also the next time
        store.pin("3", true)
        XCTAssertEqual(store.placed(now: now).above.map(\.saved.id), ["3"])
        XCTAssertTrue(SavedCardStore(list: { _ in list }, trip: { try engine.trip($0) }, defaults: d).isPinned("3"))
        XCTAssertEqual(Set(store.ends(now: now).map(\.title)), ["Zürich HB"])
    }
}
