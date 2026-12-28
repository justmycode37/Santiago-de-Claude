// LOGIC_TEST
import XCTest
@testable import Santiago

/// "Good for today": what is suggested, when and to whom.
final class ExploreTests: XCTestCase {
    private let bern = SportPoint(7.4391, 46.9489)
    private func at(_ s: String) -> Date {
        AppClock.parse(s)!
    }
    private var winter: Date { at("2027-01-14T09:00") } // (a Thursday)
    private var summer: Date { at("2027-07-15T09:00") }

    /// A point so many kilometres north of Bern.
    private func north(_ km: Double) -> SportPoint {
        SportPoint(bern.lon, bern.lat + km * 1000 / SportGeo.mPerDeg)
    }

    private func area(_ id: String, _ lifts: Int, km: Double, slopes: Int = 50) -> ExploreData.Area {
        .init(
            id: id,
            name: id,
            lifts: lifts,
            km: slopes,
            door: north(km)
        )
    }
    private func hike(
        _ id: String,
        minutes: Int = 120,
        top: Int = 700,
        km: Double,
        level: Int = 0,
        free: Bool = false,
        stops: Bool = true
    ) -> ExploreData.Hike {
        .init(
            id: id,
            name: "Way \(id)",
            from: "A\(id)",
            to: "B",
            km: 8,
            up: 100,
            minutes: minutes,
            top: top,
            level: level,
            isBarrierFree: free,
            hasStops: stops,
            start: north(km)
        )
    }
    private func trip(_ id: String, _ hours: String = "Tu-Su 10:00-17:00", km: Double,
                      chair: String = "") -> ExploreData.Trip
    {
        .init(id: id, kind: "museum", name: id, town: "", hours: hours, website: "", wheelchair: chair, at: north(km))
    }
    private func event(
        _ id: String,
        _ when: String,
        km: Double,
        title: String? = nil,
        tags: [String] = [],
        through: String? = nil
    ) throws -> CommunityEvent {
        let p = north(km)
        var json: [String: Any] = [
            "id": id,
            "cat": "community",
            "title": title ?? id,
            "lat": p.lat,
            "lon": p.lon,
            "city": "Bern",
            "venue": "Hall, Street 1",
            "when": when,
            "url": "",
            "cost": "",
            "attendance": "",
            "about": "",
            "audience": "",
            "tags": tags
        ]
        json["through"] = through
        return try JSONDecoder().decode(CommunityEvent.self, from: JSONSerialization.data(withJSONObject: json))
    }
    private func question(_ now: Date, _ fill: (inout ExploreQuestion) throws -> Void) rethrows -> ExploreQuestion {
        var q = ExploreQuestion(now: now, here: bern)
        try fill(&q)
        return q
    }
    private func ids(_ q: ExploreQuestion) -> [String] {
        q.choose().map(\.id)
    }

    // MARK: The mix

    func testOneOfEachKind() throws {
        let q = try question(winter) { q in
            q.events = try (1 ... 4).map { try event("e\($0)", "14 Jan 2027 · 14:00–16:00", km: Double($0)) }
            q.data.ski = [area("big", 24, km: 50), area("other", 20, km: 60), area("third", 20, km: 61)]
            q.data.hikes = (1 ... 4).map { hike("\($0).01", km: Double($0) * 3) }
            q.data.trips = (1 ... 4).map { trip("t\($0)", km: 10 + Double($0)) }
        }
        let list = q.choose()
        XCTAssertEqual(list.map(\.kind), [.ski, .event, .hike, .trip])
        XCTAssertEqual(list[1].id, "event:e1", "the nearest")
        XCTAssertEqual(q.choose().map(\.id), list.map(\.id))
        // a second one only where another kind has nothing
        var less = q
        less.data.trips = []
        XCTAssertEqual(less.choose().map(\.kind), [.ski, .event, .hike, .ski])
        var next = q
        next.last = [.ski, .event]
        XCTAssertEqual(next.choose(2).map(\.kind), [.hike, .trip], "Sunday: other kinds than Saturday")
    }

    /// Further down what has a photo of its very own comes first, of each kind and among the kinds; what is shown already stays, whatever it has.
    func testWithAPhotoOfItsOwnFirst() {
        var q = question(winter) { q in
            q.data.ski = [area("big", 24, km: 50), area("other", 20, km: 60)]
            q.data.hikes = (1 ... 3).map { hike("\($0).01", km: Double($0) * 3) }
            q.data.trips = (1 ... 6).map { trip("t\($0)", km: 10 + Double($0)) }
        }
        let usual = ids(q)
        q.own = Set(usual).union(["ski:other", "hike:3.01", "trip:t6"])
        XCTAssertEqual(ids(q), usual, "all of them have one")
        q.own = ["hike:3.01", "trip:t6"]
        XCTAssertEqual(q.choose(3).map(\.id), ["hike:3.01", "trip:t6", "ski:big"])
        XCTAssertEqual(q.choose(2).map(\.id), ["hike:3.01", "trip:t6"])
        q.kept = ["trip:t2"]
        XCTAssertEqual(q.choose(2).map(\.id), ["hike:3.01", "trip:t2"])
        // no more of a kind than else
        (q.kept, q.own) = ([], Set((1 ... 6).map { "trip:t\($0)" }))
        XCTAssertEqual(q.choose(4).map(\.kind), [.trip, .trip, .ski, .hike])
        // for its photo one goes a little further
        var far = question(winter) { q in q.data.trips = [trip("far", km: 70)] }
        far.travel = ["trip:far": .takes(minutes: 110, arrival: winter + 6600, by: .train)]
        XCTAssertEqual(ids(far), [])
        far.isFar = true
        XCTAssertEqual(ids(far), ["trip:far"])
    }

    func testOnlyWhatIsOn() {
        var q = question(winter) { q in
            q.data.ski = [area("a", 24, km: 50)]
            q.data.hikes = [hike("1.01", km: 5)]
        }
        XCTAssertEqual(ids(q), ["ski:a", "hike:1.01"])
        q.kinds = [.hike]
        XCTAssertEqual(ids(q), ["hike:1.01"])
        q.without = ["hike:1.01"]
        XCTAssertEqual(ids(q), [])
    }

    func testTheSameAllDayAnotherTheNext() {
        let make = { [self] (now: Date) in question(now) { q in q.data.trips = (0 ..< 30).map { trip(
            "t\($0)",
            "Mo-Su 08:00-20:00",
            km: 10 + Double($0)
        ) } } }
        let morning = ids(make(at("2027-01-14T08:00")))
        XCTAssertEqual(ids(make(at("2027-01-14T13:00"))), morning)
        let days = Set((15 ... 24).map { ids(make(at("2027-01-\($0)T08:00"))) })
        XCTAssertGreaterThan(days.count, 5)
        // one shown stays when others come nearer
        var moved = make(at("2027-01-14T13:00"))
        moved.here = north(50)
        moved.kept = morning
        XCTAssertEqual(Set(ids(moved)), Set(morning))
    }

    // MARK: Is it true now

    func testEvents() throws {
        let list = try [
            event("later", "14 Jan 2027 · 14:00–16:00", km: 1), event("over", "14 Jan 2027 · 07:00–08:00", km: 1.1),
            event(
                "tomorrow",
                "15 Jan 2027 · 14:00–16:00",
                km: 1.2
            ),
            event("weekly", "Thursdays, 14:00–16:00", km: 1.3), event("far", "14 Jan 2027 · 14:00–16:00", km: 60),
            event(
                "on",
                "14 Jan 2027 · 08:00–12:00",
                km: 1.4
            ),
        ]
        XCTAssertEqual(
            ids(question(winter) { $0.events = list }),
            ["event:on", "event:later"],
            "the one that is on first"
        )
        XCTAssertEqual(
            ids(question(at("2027-01-14T11:30")) { $0.events = list }),
            ["event:later"],
            "half an hour is too little"
        )
        XCTAssertEqual(ids(question(at("2027-01-14T15:30")) { $0.events = list }), [])
        // listed until the day ends, but over at 11:00 by its own text
        let morning = try event("morning", "14 Jan 2027 · 10:30–11:00", km: 1, through: "2027-01-14T23:59:59+01:00")
        XCTAssertEqual(ids(question(winter) { $0.events = [morning] }), ["event:morning"])
        XCTAssertEqual(ids(question(at("2027-01-14T19:41")) { $0.events = [morning] }), [])
        // what many go to before what is for a few
        let mixed = try [
            event("wool", "14 Jan 2027 · 14:00–16:00", km: 1),
            event("group", "14 Jan 2027 · 14:00–16:00", km: 0.5, tags: ["women"]),
            event("market", "14 Jan 2027 · 10:00–18:00", km: 15, title: "Berner Wochenmarkt")
        ]
        XCTAssertEqual(ids(question(winter) { $0.events = mixed }), ["event:market", "event:wool", "event:group"])
        XCTAssertEqual(
            ids(question(winter) { $0.events = mixed; $0.tags = ["women"] }).first,
            "event:group",
            "chosen in the settings"
        )
        // a series, and two at one door, are one
        let series = try [
            event("a", "14 Jan 2027 · 14:00–16:00", km: 1, title: "Café"),
            event("b", "14 Jan 2027 · 17:00–18:00", km: 2, title: "Café"),
            event("c", "14 Jan 2027 · 18:00–19:00", km: 1)
        ]
        XCTAssertEqual(ids(question(winter) { $0.events = series }), ["event:a"])
    }

    func testSkiing() {
        let areas = [
            area("large", 24, km: 60),
            area("small", 2, km: 60),
            area("one", 1, km: 5),
            .init(id: "nostop", name: "", lifts: 30, km: 90, door: nil)
        ]
        XCTAssertEqual(
            ids(question(winter) { $0.data.ski = areas }),
            ["ski:large"],
            "an hour and a half for two lifts is not worth it"
        )
        XCTAssertEqual(ids(question(summer) { $0.data.ski = areas }), [])
        XCTAssertEqual(ids(question(at("2027-01-14T14:00")) { $0.data.ski = areas }), [], "the lifts stop soon after")
        XCTAssertEqual(ids(question(at("2027-01-14T06:00")) { $0.data.ski = areas }), ["ski:large"])
        XCTAssertEqual(ids(question(winter) { $0.data.ski = areas; $0.openLifts = ["large": 0] }), [], "closed")
        let open = question(winter) { $0.data.ski = areas; $0.openLifts = ["large": 13] }.choose()
        XCTAssertEqual(open.first?.why, .lifts(open: 13, all: 24))
    }

    func testBikingInSummer() {
        let trails = [area("trails", 3, km: 40, slopes: 80), area("few", 0, km: 3, slopes: 4)]
        XCTAssertEqual(ids(question(summer) { $0.data.mtb = trails }), ["bike:trails"])
        XCTAssertEqual(ids(question(winter) { $0.data.mtb = trails }), [])
        XCTAssertEqual(ids(question(at("2027-07-15T19:30")) { $0.data.mtb = trails }), [], "dark before one is back")
    }

    func testHikes() {
        func only(_ h: ExploreData.Hike, _ now: Date) -> Bool {
            !question(now) { $0.data.hikes = [h] }.choose().isEmpty
        }
        XCTAssertTrue(only(hike("1.01", km: 5), winter))
        XCTAssertFalse(only(hike("1.01", top: 1800, km: 5), winter), "snow")
        XCTAssertTrue(only(hike("1.01", top: 1800, km: 5), summer))
        XCTAssertFalse(only(hike("1.01", minutes: 270, km: 5), at("2027-01-14T13:00")), "dark on the way")
        XCTAssertTrue(only(hike("1.01", minutes: 270, km: 5), at("2027-07-15T13:00")))
        XCTAssertFalse(only(hike("1.01", minutes: 60, km: 60), winter), "longer there than on it")
        XCTAssertFalse(only(hike("1.01", minutes: 420, km: 5), summer), "a very long day")
        XCTAssertFalse(only(hike("1.01", km: 5, level: 2), summer))
        XCTAssertFalse(only(hike("1.01", km: 5, stops: false), summer), "no way back")
        // two stages of one route are one suggestion
        XCTAssertEqual(ids(question(winter) { $0.data.hikes = [hike("38.01", km: 5), hike("38.02", km: 6)] }).count, 1)
        // nor two routes between the same places
        var there = hike("1.01", km: 5), back = hike("2.01", km: 5.1)
        (there.from, there.to, back.from, back.to) = ("Lugano", "Morcote", "Morcote", "Lugano")
        XCTAssertEqual(ids(question(winter) { $0.data.hikes = [there, back] }).count, 1)
    }

    func testVisits() {
        func only(_ hours: String, _ now: Date, km: Double = 20) -> Suggestion
            .Why?
        {
            question(now) { $0.data.trips = [trip(
                "t",
                hours,
                km: km
            )] }.choose().first?.why
        }
        XCTAssertEqual(
            only("Tu-Su 10:00-17:00", at("2027-01-14T11:00")),
            .visit(kind: "museum", from: nil, until: "17:00")
        )
        XCTAssertEqual(
            only("Tu-Su 10:00-17:00", at("2027-01-14T08:00")),
            .visit(kind: "museum", from: "10:00", until: "17:00")
        )
        XCTAssertEqual(only("24/7", at("2027-01-14T08:00")), .visit(kind: "museum", from: nil, until: nil))
        XCTAssertNil(only("Tu-Su 10:00-17:00", at("2027-01-14T15:45")), "shut soon after one is there")
        XCTAssertNil(only("Tu-Su 10:00-17:00", at("2027-01-11T11:00")), "a Monday")
        XCTAssertNil(only("Th 16:00-20:00", at("2027-01-14T08:00")), "hours at the door")
        XCTAssertNil(only("Apr-Oct: Mo-Su 10:00-17:00", winter), "out of its season")
        XCTAssertEqual(
            only("Apr-Oct: 10:00-18:00; Nov-Mar: 10:00-16:00", winter),
            .visit(kind: "museum", from: "10:00", until: "16:00")
        )
        XCTAssertEqual(
            only("Mo-Su 10:00-17:00", at("2026-12-25T11:00")),
            .check(kind: "museum"),
            "a public holiday it says nothing about"
        )
        XCTAssertNil(only("Tu-Su 10:00-17:00", at("2027-03-29T11:00")), "Easter Monday: shut on Mondays anyway")
        XCTAssertEqual(only("Mo-Su 10:00-sunset", winter), .check(kind: "museum"))
        XCTAssertNil(only("Mo-Su 10:00-sunset", at("2027-01-14T16:00")), "too late to go and see")
        XCTAssertNil(only("Tu-Su 10:00-17:00", at("2027-01-14T11:00"), km: 3), "around the corner is no trip")
    }

    // MARK: Who asks

    func testWithoutBarriers() {
        let q = question(winter) { q in
            q.isBarrierFree = true
            q.data.ski = [area("a", 24, km: 50)]
            q.data.hikes = [hike("1.01", km: 5), hike("145.00", minutes: 85, km: 6, level: 1, free: true)]
            q.data.trips = [
                trip("no", km: 10),
                trip("yes", km: 12, chair: "yes"),
                trip("limited", km: 13, chair: "limited")
            ]
        }
        XCTAssertEqual(ids(q), ["hike:145.00", "trip:yes"])
        var free = q
        free.isBarrierFree = false
        XCTAssertFalse(ids(free).contains("hike:145.00"), "ways for wheelchairs are short streets to others")
    }

    // MARK: How long it takes

    func testWhatTheEngineSays() {
        let base = question(winter) { q in q.data.ski = [
            area("a", 24, km: 50),
            area("b", 20, km: 52),
            area("c", 20, km: 54)
        ] }
        XCTAssertEqual(ids(base), ["ski:a", "ski:b", "ski:c"], "more of a kind where there is no other")
        var q = base
        q.travel = ["ski:a": .none, "ski:b": .takes(minutes: 200, arrival: winter + 200 * 60, by: .train)]
        XCTAssertEqual(ids(q), ["ski:c"], "no way there, and too long a way")
        q.travel = ["ski:a": .takes(minutes: 80, arrival: at("2027-01-14T15:00"), by: .train)]
        XCTAssertFalse(ids(q).contains("ski:a"), "the next train is too late")
        q.travel = ["ski:a": .takes(minutes: 80, arrival: at("2027-01-14T10:30"), by: .train)]
        XCTAssertEqual(q.choose().first?.travel?.minutes, 80)
    }

    func testDaylight() throws {
        // (noon by the longitude and the equation of time, half a day's length at 47° north on both sides of it)
        for (day, rise, set) in [
            ("2027-01-14", "08:11", "17:06"),
            ("2027-06-21", "05:33", "21:29"),
            ("2027-03-20", "06:33", "18:42")
        ] {
            let light = try XCTUnwrap(Daylight(on: at("\(day)T09:00"), at: bern))
            XCTAssertEqual(light.rise.timeIntervalSince(at("\(day)T\(rise)")), 0, accuracy: 240, day)
            XCTAssertEqual(light.set.timeIntervalSince(at("\(day)T\(set)")), 0, accuracy: 240, day)
        }
        XCTAssertNil(Daylight(on: winter, at: SportPoint(20, 78)))
    }

    // MARK: The store

    private var data: ExploreData {
        var d = ExploreData()
        d.ski = [area("a", 24, km: 50), area("b", 20, km: 52), area("c", 20, km: 54)]
        d.trips = [trip("t", km: 12)]
        return d
    }
    private func circumstances(_ km: Double = 0, kinds: Set<Suggestion.Kind> = [.ski, .trip]) -> ExploreStore
        .Circumstances
    {
        .init(here: north(km), isPosition: true, kinds: kinds, isBarrierFree: false, events: [])
    }

    /// Today only: no weekend to come.
    private var sunday: Date { at("2027-01-17T09:00") }

    func testAsksOnlyForWhatIsShownAndOnce() async {
        let store = ExploreStore { [data] in data }
        var asked: [String] = []
        let ask: ExploreStore.Ask = { s, _, _ in asked.append(s.id); return s.id == "ski:a" ? .none : .takes(
            minutes: 40,
            arrival: self.sunday + 2400,
            by: .train
        ) }
        await store.update(circumstances(), now: sunday, ask: ask)
        XCTAssertEqual(Set(store.today.map(\.id)), ["trip:t", "ski:b", "ski:c"], "a has no way there: the next one")
        XCTAssertEqual(asked.sorted(), ["ski:a", "ski:b", "ski:c", "trip:t"])
        XCTAssertTrue(store.today.allSatisfy { $0.travel?.minutes == 40 })
        XCTAssertFalse(store.isUnanswered)
        // a few steps on, and a moment later: known
        await store.update(circumstances(0.1), now: sunday + 60, ask: ask)
        XCTAssertEqual(asked.count, 4, "\(asked)")
        // in another town: asked anew
        await store.update(circumstances(6), now: sunday + 120, ask: ask)
        XCTAssertGreaterThan(asked.count, 4)
    }

    /// What may still go is a grey row; what stays keeps its place, and the next one comes where one has gone.
    func testNothingGoesAwayUnderAFinger() async {
        let store = ExploreStore { [data] in data }
        var rows: [[String]] = [], asked: Set<String> = []
        let ask: ExploreStore.Ask = { s, _, _ in
            if asked.isEmpty || rows.last != store.today.map(\.id) { rows.append(store.today.map(\.id)) }
            XCTAssertEqual(store.today.first { $0.id == s.id }?.isAsked, true, s.id)
            XCTAssertTrue(
                store.today.filter { $0.travel != nil }.allSatisfy { !$0.isAsked },
                "what is answered can be read"
            )
            asked.insert(s.id)
            return s.id == "ski:a" ? .none : .takes(minutes: 40, arrival: self.sunday + 2400, by: .train)
        }
        await store.update(circumstances(), now: sunday, ask: ask)
        rows.append(store.today.map(\.id))
        XCTAssertTrue(store.today.allSatisfy { !$0.isAsked })
        XCTAssertGreaterThan(rows.count, 1)
        for (a, b) in zip(rows, rows.dropFirst()) { for (i, id) in a.enumerated() where b.contains(id) { XCTAssertEqual(
            b.firstIndex(of: id),
            i,
            "\(rows)"
        ) } }
        // what has been read is not grey again, and offline all can be read
        await store.update(circumstances(6), now: sunday + 120) { s, _, _ in throw KanteError(reason: .down) }
        XCTAssertFalse(store.today.isEmpty)
        XCTAssertTrue((store.today + store.later).allSatisfy { !$0.isAsked })
    }

    /// A photo over the whole screen promises a journey. Les Prés-d'Orvin stood there with "29 km away": its answer was slower than the four seconds
    /// a card waits in grey, and said that there is no way.
    func testACoverNeedsAJourney() async {
        let store = ExploreStore(patience: .seconds(3600)) { [data] in data }
        var covers: [[String]] = [], isOver = false
        func look() {
            if covers.last != store.cover.map(\.id) { covers.append(store.cover.map(\.id)) }
        }
        store.wait = { _ in
            while store.cover.first(where: { $0.id == "trip:t" })?.isAsked != false,
                  !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            isOver = true
        }
        let ask: ExploreStore.Ask = { s, _, _ in
            if ["ski:a", "ski:b"].contains(s.id) {
                look()
                while !isOver || store.cover.contains(where: \.isAsked) { try await Task.sleep(for: .milliseconds(5)) }
                look()
            }
            return s.id == "ski:a" ? .none : .takes(
                minutes: s.id == "ski:b" ? 300 : 40,
                arrival: self.sunday + 2400,
                by: .train
            )
        }
        await store.update(circumstances(), now: sunday, ask: ask)
        look()
        XCTAssertEqual(covers.first?.count, 3, "three cards, grey at first: \(covers)")
        XCTAssertTrue(
            covers.contains(["trip:t"]),
            "a quick answer waits for no slow one, and then the others go: \(covers)"
        )
        XCTAssertEqual(covers.last, ["trip:t", "ski:c"], "no way there, and too long a one: another one comes, behind")
        XCTAssertTrue(store.cover.allSatisfy { $0.travel?.minutes == 40 })
        XCTAssertEqual(Set(store.today.map(\.id)), Set(store.cover.map(\.id)))
    }

    func testTheCover() {
        func s(_ id: String, _ minutes: Int? = nil, asked: Bool = false) -> Suggestion {
            .init(
                id: id,
                kind: .trip,
                name: id,
                why: .sight(kind: "town"),
                at: bern,
                km: 1,
                travel: minutes.map { .takes(minutes: $0, arrival: winter, by: .train) },
                isAsked: asked
            )
        }
        func cover(_ list: [Suggestion], _ before: [String] = [], front: String? = nil,
                   readable: Set<String> = []) -> [String]
        {
            ExploreStore.cover(
                list,
                before: before,
                inFront: front,
                readable: readable
            ).map(\.id)
        }
        XCTAssertEqual(cover([s("a", asked: true), s("b", 40), s("c")]), ["a", "b", "c"], "still waiting")
        XCTAssertEqual(cover([s("a"), s("b")]), ["a", "b"], "no network: how far away they are")
        XCTAssertEqual(cover([s("a"), s("b", 40), s("c")]), ["b"])
        XCTAssertEqual(cover([s("a"), s("b", 40)], ["a", "b"]), ["b"], "what was grey till now, though it is in front")
        // a late answer
        let read: Set = ["a", "b", "c", "d"], before = ["a", "b", "c", "d"]
        XCTAssertEqual(
            cover([s("a"), s("b"), s("c"), s("d", 40)], before, front: "b", readable: read),
            ["a", "b", "d"],
            "up to the one in front they stay"
        )
        XCTAssertEqual(
            cover([s("a"), s("c"), s("d", 40)], before, front: "b", readable: read),
            ["d"],
            "no way there: that one goes"
        )
        XCTAssertEqual(
            cover([s("a", 40), s("e", 40), s("c", 40), s("d", 40)], before, front: "c", readable: read),
            ["a", "e", "c", "d"],
            "each in its place"
        )
        XCTAssertEqual(
            cover([s("e", 40), s("d", 40), s("b", 40)], ["b"], readable: ["b"]),
            ["b", "e", "d"],
            "new ones behind"
        )
    }

    /// The days to come, further down: what can be read there stays while the page is in front, with its distance.
    func testALateAnswerLeavesTheRow() async {
        let store = ExploreStore(patience: .seconds(3600)) { [data] in data }
        var wasGrey = false, slow = ""
        store
            .wait = { _ in
                while !wasGrey,
                      !Task
                          .isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            } // (over once the grey card has been seen)
        let takes = ExploreTravel.takes(minutes: 40, arrival: winter + 2400, by: .train)
        let ask: ExploreStore.Ask = { s, _, q in
            // (the first one of the weekend)
            if slow.isEmpty, let date = q.date, date > self.winter + 86400 { slow = s.id }
            guard s.id == slow else { return takes }
            wasGrey = wasGrey || store.later.contains(where: \.isAsked)
            while store.later.contains(where: \.isAsked) { try await Task.sleep(for: .milliseconds(5)) }
            return .none
        }
        await store.update(circumstances(), now: winter, ask: ask)
        XCTAssertTrue(wasGrey, "grey at first")
        XCTAssertEqual(
            store.later.filter { $0.id == slow }.map(\.travel),
            [nil],
            "no way there: the row stays, without a time"
        )
        // a minute later too, without being asked again
        await store
            .update(circumstances(), now: winter + 60) { s, _, _ in if s.id == slow { XCTFail(s.id) }; return takes }
        XCTAssertTrue(store.later.contains { $0.id == slow })
        // when one comes back to the page it is gone (and the other day, which may try it now, hears it in time)
        store.leave()
        store.wait = { _ in while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
        await store.update(circumstances(), now: winter + 120) { s, _, _ in s.id == slow ? .none : takes }
        XCTAssertFalse(store.later.contains { $0.id == slow })
    }

    func testClosedLiftsHeardOfLate() async {
        let store = ExploreStore(patience: .milliseconds(50)) { [data] in data }
        let ask: ExploreStore
            .Ask = { _, _, q in .takes(minutes: 40, arrival: (q.date ?? self.winter) + 2400, by: .train) }
        let lifts: (String) async -> Int? = { _ in
            while store.today.contains(where: \.isAsked) { try? await Task.sleep(for: .milliseconds(5)) }
            return 0
        }
        await store.update(circumstances(kinds: [.ski]), now: winter, openLifts: lifts, ask: ask)
        XCTAssertEqual(store.today, [], "nobody is sent to lifts that stand still")
        XCTAssertEqual(store.cover.map(\.id), ["ski:a", "ski:b", "ski:c"], "tomorrow's")
        XCTAssertTrue(
            store.cover.allSatisfy { $0.day != nil && ExploreText.note($0) == nil },
            "whether they run then nobody knows"
        )
    }

    /// Whoever leaves the page while the lifts are still asked about: nothing is shown after that.
    func testNothingComesAfterOneHasLeft() async {
        let store = ExploreStore(patience: .seconds(3600)) { [data] in data }
        var isPatienceOver = false, isLeft = false, isWaiting = false
        store.wait = { _ in
            isWaiting = true
            while !isPatienceOver {
                try? await Task.sleep(for: .milliseconds(5)); if Task.isCancelled { await Task.yield() }
            }
        }
        let page = Task {
            await store.update(
                circumstances(kinds: [.ski]),
                now: winter,
                openLifts: { _ in while !isLeft { await Task.yield() }; return 3 }
            ) { _, _, _ in .takes(minutes: 40, arrival: self.winter + 2400, by: .train) }
        }
        while !isWaiting || !store.today.contains(where: \.isAsked) { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(50)) // (the journeys are known, the lifts not)
        page.cancel()
        let was = store.today
        isPatienceOver = true
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.today, was)
        isLeft = true
        await page.value
    }

    /// Left open over night: nothing is "today" any more until it has been chosen anew.
    func testAnotherDay() async {
        let store = ExploreStore { [data] in data }
        store.turnDay(winter)
        await store.update(circumstances(), now: winter) { _, _, _ in .takes(
            minutes: 40,
            arrival: self.winter + 2400,
            by: .train
        ) }
        XCTAssertFalse(store.cover.isEmpty)
        store.turnDay(winter + 3600)
        XCTAssertFalse(store.cover.isEmpty, "the same day")
        store.turnDay(winter + 86400)
        XCTAssertEqual(store.cover + store.today, [])
        XCTAssertFalse(store.isReady)
        XCTAssertFalse(store.later.isEmpty, "the weekend is still to come")
        store.turnDay(winter + 5 * 86400)
        XCTAssertEqual(store.later, [])
    }

    func testRowsKeepTheirPlace() {
        func s(_ id: String) -> Suggestion {
            .init(
                id: id,
                kind: .trip,
                name: id,
                why: .sight(kind: "town"),
                at: bern,
                km: 1
            )
        }
        func rows(_ list: [String],
                  _ before: [String]) -> [String]
        {
            ExploreStore.inPlace(list.map(s), before).map(\.id)
        }
        XCTAssertEqual(rows(["a", "c", "d", "e"], ["a", "b", "c", "d"]), ["a", "e", "c", "d"])
        XCTAssertEqual(rows(["a", "d"], ["a", "b", "c", "d"]), ["a", "d"])
        XCTAssertEqual(rows(["b", "a", "c"], []), ["b", "a", "c"])
        XCTAssertEqual(rows([], ["a"]), [])
    }

    func testOffline() async {
        let store = ExploreStore { [data] in data }
        var asked = 0, isUp = false
        let ask: ExploreStore.Ask = { _, _, _ in
            asked += 1
            guard isUp else { throw KanteError(reason: .down) }
            return .takes(minutes: 40, arrival: self.sunday + 2400, by: .train)
        }
        await store.update(circumstances(), now: sunday, ask: ask)
        XCTAssertTrue(store.isUnanswered)
        XCTAssertEqual(store.today.count, 3)
        XCTAssertTrue(store.today.allSatisfy { $0.travel == nil })
        let first = asked
        await store.update(circumstances(), now: sunday + 60, ask: ask)
        XCTAssertEqual(asked, first + 1, "one try, not all of them")
        isUp = true
        await store.update(circumstances(), now: sunday + 120, ask: ask)
        XCTAssertFalse(store.isUnanswered)
        XCTAssertTrue(store.today.allSatisfy { $0.travel != nil })
    }

    func testClosedLiftsAndTheEvening() async {
        let store = ExploreStore { [data] in data }
        let ask: ExploreStore
            .Ask = { _, _, q in .takes(minutes: 40, arrival: (q.date ?? self.winter) + 2400, by: .train) }
        await store.update(circumstances(), now: winter, openLifts: { $0 == "a" ? 0 : $0 == "b" ? 7 : nil }, ask: ask)
        XCTAssertEqual(Set(store.today.map(\.id)), ["trip:t", "ski:b", "ski:c"])
        XCTAssertEqual(store.today.first { $0.id == "ski:b" }?.why, .lifts(open: 7, all: 20))
        await store.update(circumstances(), now: at("2027-01-17T18:00"), ask: ask)
        XCTAssertEqual(store.today, [])
        XCTAssertEqual(
            Set(store.cover.map(\.kind)),
            [.ski],
            "Sunday evening: tomorrow's, a Monday with the museum closed"
        )
        XCTAssertEqual(
            store.cover.map { ExploreText.when($0.day, now: at("2027-01-17T18:00")) },
            ["tomorrow", "tomorrow", "tomorrow"]
        )
        XCTAssertEqual(store.later, [], "tomorrow's are on the cover already")
    }

    // MARK: The evening

    /// Enough for four days.
    private var plenty: ExploreData {
        var d = data
        d.trips += (0 ..< 8).map { trip("t\($0)", "Mo-Su 10:00-17:00", km: 14 + Double($0)) }
        d.ski += (0 ..< 4).map { area("s\($0)", 24, km: 56 + Double($0)) }
        return d
    }
    private func evening(_ events: [CommunityEvent] = []) -> ExploreStore.Circumstances {
        var c = circumstances(kinds: [.ski, .trip, .event])
        c.events = events
        return c
    }
    /// 40 minutes, whenever.
    private func train(_ q: JourneyTimeQuery, _ now: Date) -> ExploreTravel {
        let there = q.arriveBy ? q.date! : (q.date ?? now) + 2400
        return .takes(minutes: 40, arrival: there, by: .train, leave: there - 2400)
    }
    private func days(_ list: [Suggestion]) -> [Int?] {
        list.map { $0.day.map { SwissTime.calendar.component(
            .day,
            from: $0
        ) } }
    }

    func testOneLeftForToday() async throws {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T17:30"), concert = try event(
            "e",
            "14 Jan 2027 · 19:30–22:00",
            km: 5
        )
        var asked: [JourneyTimeQuery] = [], lifts: [String] = []
        await store
            .update(evening([concert]), now: now, openLifts: { lifts.append($0); return 0 }) { _, _, q in
                asked.append(q); return self.train(
                    q,
                    now
                )
            }
        XCTAssertEqual(store.today.map(\.id), ["event:e"])
        XCTAssertEqual(store.cover.first?.id, "event:e", "today's first")
        XCTAssertEqual(days(store.cover), [nil, 15, 15, 15])
        XCTAssertEqual(
            store.cover.map { ExploreText.kicker($0, now: now) }.prefix(2),
            ["Event · today", "Skiing · tomorrow"]
        )
        XCTAssertEqual(ExploreText.promise(store.cover[1], now: now)?.leave, "Leave 08:00")
        XCTAssertEqual(lifts, [], "which lifts run tomorrow nobody knows")
        XCTAssertNil(store.lack)
        XCTAssertEqual(Set(days(store.later)), [16, 17])
        XCTAssertEqual(
            Set((store.cover + store.later).map(\.id)).count,
            store.cover.count + store.later.count,
            "nothing twice"
        )
        XCTAssertLessThanOrEqual(asked.count, ExploreStore.mostAsks)
        // with two left tomorrow can wait
        let two = ExploreStore { [plenty] in plenty }, other = try event("f", "14 Jan 2027 · 20:00–22:00", km: 4)
        await two.update(evening([concert, other]), now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(days(two.cover), [nil, nil])
    }

    func testNothingLeftForToday() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T23:50")
        var asked = 0
        let ask: ExploreStore.Ask = { _, _, q in
            asked += 1
            XCTAssertNil(store.lack, "nobody says there is nothing while tomorrow is being asked about")
            return self.train(q, now)
        }
        await store.update(evening(), now: now, ask: ask)
        XCTAssertEqual(store.today, [])
        XCTAssertEqual(days(store.cover), [15, 15, 15, 15])
        XCTAssertEqual(Set(store.cover.map(\.kind)), [.ski, .trip])
        XCTAssertTrue(store.cover.allSatisfy { !$0.isAsked && $0.travel?.minutes == 40 })
        let first = asked
        await store.update(evening(), now: now + 60, ask: ask)
        XCTAssertEqual(asked, first)

        // midnight: the same ones, and they are today's
        let shown = store.cover, later = at("2027-01-15T00:10")
        store.turnDay(later)
        XCTAssertEqual(store.cover.map(\.id), shown.map(\.id))
        XCTAssertEqual(store.today.map(\.id), shown.map(\.id))
        await store.update(evening(), now: later, ask: ask)
        XCTAssertEqual(store.cover.map(\.id), shown.map(\.id))
        XCTAssertEqual(Set(store.cover.map { ExploreText.when($0.day, now: later) }), ["today"])
        XCTAssertEqual(store.cover.map(\.travel), shown.map(\.travel))
    }

    /// First seen in the middle of the day after: of what was for "tomorrow" some may be over.
    func testTomorrowsAreNotShownLateOnTheirDay() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T22:00")
        await store.update(evening(), now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(store.cover.count, 4)
        store.turnDay(at("2027-01-15T14:00"))
        XCTAssertEqual(store.cover, [])
        XCTAssertFalse(store.isReady)
    }

    func testJustAfterMidnight() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-15T00:10")
        var asked: [JourneyTimeQuery] = []
        await store.update(evening(), now: now) { _, _, q in asked.append(q); return self.train(q, now) }
        XCTAssertEqual(days(store.cover), [nil, nil, nil, nil], "today's, as of the morning")
        XCTAssertTrue(asked.allSatisfy { $0.date.map { $0 >= at("2027-01-15T07:00") } == true }, "\(asked)")
    }

    func testTheWeekendAndTheCover() async {
        func shown(_ s: String) async -> ExploreStore {
            let store = ExploreStore { [plenty] in plenty }, now = at(s)
            await store.update(evening(), now: now) { _, _, q in self.train(q, now) }
            XCTAssertEqual(store.cover.count, 4, s)
            XCTAssertEqual(Set(store.cover.map(\.id)).intersection(store.later.map(\.id)), [], s)
            return store
        }
        let friday = await shown("2027-01-15T21:00")
        XCTAssertEqual(days(friday.cover), [16, 16, 16, 16])
        XCTAssertEqual(days(friday.later), [17, 17, 17], "Saturday is on the cover: Sunday is left")
        XCTAssertTrue(friday.isLaterWeekend)
        let saturday = await shown("2027-01-16T21:00")
        XCTAssertEqual(days(saturday.cover), [17, 17, 17, 17])
        XCTAssertEqual(saturday.later, [])
        let sunday = await shown("2027-01-17T21:00")
        XCTAssertEqual(days(sunday.cover), [18, 18, 18, 18])
        XCTAssertEqual(sunday.later, [])
    }

    /// Tomorrow needs an answer; without one the page says that there is nothing more today, and does not change with each new try.
    func testTheEveningOffline() async throws {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-16T21:00")
        var isUp = false, covers: [Int] = []
        let ask: ExploreStore.Ask = { _, _, q in
            covers.append(store.cover.count)
            guard isUp else { throw KanteError(reason: .down) }
            return self.train(q, now)
        }
        await store.update(evening(), now: now, ask: ask)
        XCTAssertEqual(store.cover, [])
        XCTAssertEqual(store.lack, .ideas)
        XCTAssertTrue(store.isUnanswered)
        XCTAssertEqual(Set(days(store.later)), [17], "further down with how far away it is")
        covers = []
        await store.update(evening(), now: now + 60, ask: ask)
        XCTAssertEqual(Set(covers), [0], "no card that goes again")
        isUp = true
        await store.update(evening(), now: now + 120, ask: ask)
        XCTAssertEqual(days(store.cover), [17, 17, 17, 17])
        XCTAssertNil(store.lack)
        XCTAssertEqual(store.later, [])

        // what is left for today is there without an answer, alone
        let one = ExploreStore { [plenty] in plenty }, concert = try event("e", "16 Jan 2027 · 21:30–23:00", km: 2)
        await one.update(evening([concert]), now: now) { _, _, _ in throw KanteError(reason: .down) }
        XCTAssertEqual(one.cover.map(\.id), ["event:e"])
        XCTAssertNil(one.lack)
    }

    func testNothingTomorrowEither() async {
        let store = ExploreStore { [data] in data }, now = at("2027-01-17T21:00")
        await store.update(circumstances(kinds: [.trip]), now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(store.cover + store.later, [], "the museum is closed on Mondays")
        XCTAssertEqual(store.lack, .ideas)
        XCTAssertTrue(store.isTodayOver)
    }

    /// First seen shortly before eight: what one had to leave for already is not promised.
    func testTheMorningAfter() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T22:00"), morning = at("2027-01-15T07:50")
        await store.update(evening(), now: now) { s, _, q in
            guard s.kind == .ski else { return self.train(q, now) }
            return .takes(
                minutes: 40,
                arrival: self.at("2027-01-15T08:00"),
                by: .train,
                leave: self.at("2027-01-15T07:20")
            )
        }
        XCTAssertEqual(Set(store.cover.map(\.kind)), [.ski, .trip])
        store.turnDay(morning)
        XCTAssertEqual(Set(store.cover.map(\.kind)), [.trip])
        XCTAssertTrue(store.cover.allSatisfy { $0.travel?.isGone(morning) == false })
    }

    /// Nobody answers: one round shows that, whatever is still to be asked; then one question each time, and not always the same one.
    func testNobodyAnswers() async {
        let store = ExploreStore { [plenty] in plenty }
        var asked: [String] = []
        let ask: ExploreStore.Ask = { s, _, _ in asked.append(s.id); throw KanteError(reason: .down) }
        await store.update(pictured(["t3", "t5"]), now: winter, ask: ask)
        XCTAssertEqual(asked.count, 2, "\(asked)")
        for i in 1 ... 2 { await store.update(pictured(["t3", "t5"]), now: winter + 60 * Double(i), ask: ask) }
        XCTAssertEqual(asked.count, 4, "\(asked)")
        XCTAssertNotEqual(asked[2], asked[3])
        // one of them alone holds nothing up
        let other = ExploreStore { [plenty] in plenty }
        await other.update(evening(), now: at("2027-01-14T22:00")) { s, _, q in
            if s.id == "ski:a" { throw KanteError(reason: .down) }
            return self.train(q, self.winter)
        }
        XCTAssertFalse(other.later.isEmpty)
    }

    /// One of today's never has an answer: the first time it still counts as left, then the evening goes on to tomorrow and the weekend, and stays there.
    func testOneThatAlwaysFails() async throws {
        let now = at("2027-01-14T17:30"), events = try [
            event("e", "14 Jan 2027 · 19:30–22:00", km: 5),
            event("f", "14 Jan 2027 · 20:00–22:00", km: 4)
        ]
        func look(_ store: ExploreStore, _ i: Int, fails: @escaping (String, Date?) -> Bool) async {
            let now = now + Double(i) * 60
            await store.update(evening(events), now: now) { s, _, q in
                if fails(s.id, q.date) { throw KanteError(reason: .down) }
                return self.train(q, now)
            }
        }
        let store = ExploreStore { [plenty] in plenty }
        await look(store, 0) { id, _ in id == "event:f" }
        XCTAssertEqual(days(store.cover), [nil])
        var shown: [String] = []
        for i in 1 ... 4 {
            await look(store, i) { id, _ in id == "event:f" }
            XCTAssertEqual(days(store.cover), [nil, 15, 15, 15], "minute \(i)")
            XCTAssertEqual(Set(days(store.later)), [16, 17], "minute \(i)")
            if i > 1 { XCTAssertEqual(store.cover.map(\.id), shown, "minute \(i)") }
            shown = store.cover.map(\.id)
        }
        await look(store, 5) { _, _ in false }
        XCTAssertEqual(Set(store.cover.map(\.id)), ["event:e", "event:f"], "it has an answer after all")

        // nor do two of them hold anything up, the other one on Saturday
        let two = ExploreStore { [plenty] in plenty }, saturday = at("2027-01-16T00:00") ... at("2027-01-17T00:00")
        var other: String?
        for i in 0 ... 5 {
            await look(two, i) { id, date in
                if other == nil, date.map(saturday.contains) == true { other = id }
                return id == "event:f" || id == other
            }
            guard i > 1 else { continue }
            XCTAssertGreaterThan(two.cover.count, 2, "minute \(i)")
            XCTAssertEqual(Set(days(two.cover).dropFirst()), [15], "minute \(i)")
        }
        XCTAssertNotNil(other)
        XCTAssertEqual(Set(days(two.later)), [16, 17])
        XCTAssertTrue(two.later.allSatisfy { $0.travel?.minutes != nil || $0.id == other })
    }

    /// Three of today's have no answer for a moment: today is not over, and no card of tomorrow's comes for a minute.
    func testAShortFailureInTheMorning() async {
        let store = ExploreStore { [plenty] in plenty }
        var isUp = false, answered = 0, seen: [Int?] = []
        let ask: ExploreStore.Ask = { _, _, q in
            seen += self.days(store.cover)
            answered += 1
            // (tomorrow's would have an answer)
            guard isUp || answered == 1 || q.date.map({ $0 > self.at("2027-01-15T00:00") }) == true
            else { throw KanteError(reason: .down) }
            return self.train(q, self.winter)
        }
        await store.update(evening(), now: winter, ask: ask)
        XCTAssertEqual(days(store.cover), [nil])
        XCTAssertFalse(store.isTodayOver)
        isUp = true
        await store.update(evening(), now: winter + 60, ask: ask)
        XCTAssertEqual(days(store.cover), [nil, nil, nil, nil])
        XCTAssertEqual(Set(seen), [nil])
        XCTAssertEqual(Set(days(store.later)), [16, 17])
    }

    /// Much of today's turns out to be too far: some questions are left for tomorrow's. Where they do not suffice nobody says that there is nothing.
    func testTomorrowsShareOfTheQuestions() async {
        var d = ExploreData()
        d.trips = (0 ..< 30).map { trip("t\($0)", "Mo-Su 10:00-22:00", km: 14 + Double($0)) }
        let now = at("2027-01-14T17:30"), store = ExploreStore { [d] in d }
        var asked: [Bool] = []
        await store.update(circumstances(kinds: [.trip]), now: now) { _, _, q in
            let isToday = q.date.map { $0 < self.at("2027-01-15T00:00") } ?? true
            asked.append(isToday)
            return isToday ? .none : self.train(q, now)
        }
        XCTAssertLessThanOrEqual(asked.count, ExploreStore.mostAsks)
        XCTAssertGreaterThanOrEqual(asked.filter { !$0 }.count, 3, "\(asked)")
        XCTAssertFalse(store.cover.contains { $0.day != nil && $0.travel?.minutes == nil })

        let late = at("2027-01-14T23:00"), none = ExploreStore { [d] in d }
        var lacks: [ExploreStore.Lack?] = []
        for i in 0 ..< 6 {
            await none.update(circumstances(kinds: [.trip]), now: late + Double(i) * 60) { _, _, _ in .none }
            lacks.append(none.lack)
            XCTAssertEqual(none.cover, [])
        }
        XCTAssertNil(lacks[0], "the rest is asked the next time")
        XCTAssertEqual(lacks.last, .ideas)
    }

    /// The page is left while tomorrow's are being asked about: nobody comes back to grey cards.
    func testLeavingInTheEvening() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T22:00")
        let task = Task { await store.update(evening(), now: now) { _, _, _ in
            try await Task.sleep(for: .seconds(60)); return .none
        } }
        while store.cover.isEmpty { await Task.yield() }
        XCTAssertTrue(store.isTodayOver)
        XCTAssertTrue(store.cover.allSatisfy { $0.day != nil && $0.travel == nil })
        task.cancel()
        store.leave()
        await task.value
        XCTAssertEqual(store.cover + store.more, [])
        XCTAssertNil(store.lack)
        // the one that was opened stays, without a time too: its photo shrinks back into it
        for i in 0 ... 1 {
            let opened = ExploreStore(patience: .zero) { [plenty] in plenty }
            let task = Task { await opened.update(evening(), now: now) { _, _, _ in
                try await Task.sleep(for: .seconds(60)); return .none
            } }
            while opened.cover.count < 2 { await Task.yield() }
            XCTAssertTrue(opened.cover.allSatisfy { !$0.isAsked && $0.travel == nil })
            let id = opened.cover[i].id
            opened.inFront = i == 0 ? nil : id
            task.cancel()
            opened.leave()
            await task.value
            XCTAssertEqual(opened.cover.map(\.id), [id])
        }
        // those with a time stay
        await store.update(evening(), now: now + 60) { _, _, q in self.train(q, now) }
        store.leave()
        XCTAssertEqual(days(store.cover), [15, 15, 15, 15])
    }

    /// Something comes up for today: tomorrow's go at once, not only when all is asked.
    func testTodayComesBack() async throws {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T17:30")
        await store.update(evening(), now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(days(store.cover), [15, 15, 15, 15])
        let events = try (0 ..< 3).map { try event(
            "e\($0)",
            "14 Jan 2027 · 19:30–22:00",
            km: 5 + Double($0),
            title: "Concert \($0)"
        ) }
        var seen: [[Int?]] = []
        await store
            .update(evening(events), now: now + 60) { _, _, q in seen.append(self.days(store.cover)); return self.train(
                q,
                now
            ) }
        XCTAssertFalse(seen.isEmpty)
        XCTAssertTrue(seen.allSatisfy { !$0.contains(15) }, "\(seen)")
        XCTAssertFalse(store.isTodayOver)
    }

    // MARK: With a photo first

    /// Day trips only, of which these have a photo.
    private func pictured(_ ids: Set<String>) -> ExploreStore.Circumstances {
        var c = circumstances(kinds: [.trip])
        c.pictured = { _ in Set(ids.map { "trip:\($0)" }) }
        return c
    }

    func testThoseWithAPhotoAreOnTheCover() async {
        let store = ExploreStore { [plenty] in plenty }
        await store.update(pictured(["t3", "t5", "t7"]), now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(Set(store.cover.map(\.key)), ["t3", "t5", "t7"])
        XCTAssertEqual(store.more.count, ExploreStore.row, "a full row")
        XCTAssertEqual(days(store.cover + store.more), [nil, nil, nil, nil, nil, nil])
        XCTAssertEqual(
            Set((store.cover + store.more + store.later).map(\.id)).count,
            store.cover.count + store.more.count + store.later.count,
            "nothing twice"
        )
        XCTAssertNil(store.lack)
        // the order among them is the one it would be without the others
        let alone = question(winter) { [plenty] q in
            q.kinds = [.trip]
            q.data.trips = plenty.trips.filter { ["t3", "t5", "t7"].contains($0.id) }
        }
        XCTAssertEqual(store.cover.map(\.id), ids(alone))
        // with two one is enough: no plain card between photos
        let two = ExploreStore { [plenty] in plenty }
        await two.update(pictured(["t3", "t5"]), now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(Set(two.cover.map(\.key)), ["t3", "t5"])
        XCTAssertEqual(two.more.count, ExploreStore.row)
        // what one does there always has one
        let ski = ExploreStore { [plenty] in plenty }
        var c = pictured([])
        c.kinds = [.trip, .ski]
        await ski.update(c, now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(Set(ski.cover.map(\.kind)), [.ski])
        XCTAssertEqual(Set(ski.more.map(\.kind)), [.ski], "an example is better than none")
    }

    /// More photos than the cover has room for: they come first further down, and plain ones fill the row.
    func testPhotosComeFirstFurtherDown() async {
        let store = ExploreStore { [plenty] in plenty }, photos: Set = ["t0", "t1", "t2", "t3", "t4", "t5"]
        var c = pictured(photos)
        c.own = c.pictured
        await store.update(c, now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(store.cover.count, ExploreQuestion.most)
        XCTAssertTrue(photos.isSuperset(of: store.cover.map(\.key)))
        XCTAssertEqual(store.more.count, ExploreStore.row)
        XCTAssertEqual(Set(store.more.prefix(2).map(\.key)), photos.subtracting(store.cover.map(\.key)))
        XCTAssertFalse(photos.contains(store.more[2].key))
        let was = store.more.map(\.id)
        // (a photo that comes later moves none of them)
        c = pictured(photos.union(["t6", "t7", "t"]))
        await store.update(c, now: winter + 60) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(store.more.map(\.id), was)

        // in the evening the same for tomorrow, and it stays over midnight
        let late = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T22:00")
        c = pictured(photos)
        await late.update(c, now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(Set(days(late.cover + late.more)), [15])
        XCTAssertEqual(late.more.count, ExploreStore.row)
        XCTAssertEqual(late.more.map { photos.contains($0.key) }, [true, true, false])
        let shown = late.more.map(\.id)
        late.turnDay(at("2027-01-15T00:10"))
        XCTAssertEqual(late.more.map(\.id), shown)

        // the weekend's too
        let weekend = ExploreStore { [plenty] in plenty }
        c = circumstances(kinds: [.trip])
        c.own = { _ in ["trip:t7"] }
        await weekend.update(c, now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(weekend.later.first?.key, "t7")
    }

    func testASinglePhotoAndNone() async {
        let one = ExploreStore { [plenty] in plenty }
        await one.update(pictured(["t5"]), now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(one.cover.count, 2)
        XCTAssertEqual(one.cover.first?.key, "t5", "never one without a photo first")
        XCTAssertEqual(one.more.count, 3)
        XCTAssertFalse(one.more.contains { $0.id == one.cover.last?.id })
        let was = one.cover.map(\.id)
        await one.update(pictured(["t5"]), now: winter + 60) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(one.cover.map(\.id), was)

        let none = ExploreStore { [plenty] in plenty }
        await none.update(pictured([]), now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(none.cover, [])
        XCTAssertEqual(none.more.count, 4)
        XCTAssertEqual(none.lack, .photos, "the page says where they are, not that there are none")
    }

    /// Whether there is a photo is decided when a card is put on show.
    func testAPhotoThatFailsMovesNothing() async {
        let store = ExploreStore { [plenty] in plenty }
        func look(_ ids: Set<String>, after s: Double) async -> [[String]] {
            await store.update(pictured(ids), now: winter + s) { _, _, q in self.train(q, self.winter + s) }
            return [store.cover.map(\.id), store.more.map(\.id)]
        }
        let first = await look(["t3", "t5", "t7"], after: 0), failed = await look(["t5"], after: 60), more = await look(
            ["t0", "t1", "t2", "t3", "t5", "t7"],
            after: 120
        )
        XCTAssertEqual(first[0].count, 3)
        XCTAssertEqual(failed, first, "their photos did not come")
        XCTAssertEqual(more[1], first[1], "photos of those further down can be had now")
        XCTAssertEqual(more[0].prefix(3), first[0].prefix(3))
        let back = await look(["t5", "t7"], after: 1200)
        XCTAssertEqual(Set(back[0]), ["trip:t5", "trip:t7"], "one was away for a while")
    }

    /// At no moment, also not while it is being asked, is anything on the cover twice, too much, or a plain one in grey or beside two photos.
    private func check(_ store: ExploreStore, _ photos: Set<String>, _ where_: String) {
        let cover = store.cover, plain = cover.filter { !photos.contains($0.key) }
        XCTAssertEqual(Set(cover.map(\.id)).count, cover.count, "\(where_): \(cover.map(\.id))")
        XCTAssertLessThanOrEqual(cover.count, ExploreQuestion.most, where_)
        XCTAssertEqual(Set(cover.map(\.id)).intersection(store.more.map(\.id)), [], where_)
        guard let guest = plain.first else { return }
        XCTAssertEqual(cover.map(\.id), [cover[0].id, guest.id], where_)
        XCTAssertTrue(!guest.isAsked && guest.travel?.minutes != nil, where_)
    }

    /// The plain one on the cover has a photo when one comes back after a while: it is there once, as one of those with a photo.
    func testThePlainOneGetsItsPhoto() async throws {
        let store = ExploreStore { [plenty] in plenty }
        func look(_ ids: Set<String>, after s: Double) async {
            await store.update(pictured(ids), now: winter + s) { _, _, q in self.check(
                store,
                ids,
                "asked after \(s)"
            ); return self.train(q, self.winter + s) }
            check(store, ids, "after \(s)")
        }
        await look(["t5"], after: 0)
        let guest = try XCTUnwrap(store.cover.last?.key)
        XCTAssertNotEqual(guest, "t5")
        let four = Set(["t5", guest] + ["t0", "t1", "t2", "t3", "t4", "t6", "t7"].filter { $0 != guest }.suffix(2))
        await look(four, after: 400)
        XCTAssertEqual(Set(store.cover.map(\.key)), four)
        XCTAssertEqual(store.cover.prefix(1).map(\.key), ["t5"])
        // and with only itself besides
        let two = ExploreStore { [plenty] in plenty }
        for (ids, s) in [(["t5"], 0.0), (["t5", guest], 400)] as [(Set<String>, Double)] {
            await two
                .update(pictured(ids), now: winter + s) { _, _, q in self.check(two, ids, "two"); return self.train(
                    q,
                    self.winter + s
                ) }
        }
        XCTAssertEqual(two.cover.map(\.key), ["t5", guest])
    }

    /// Whoever looks at the plain one keeps it while more photos come; over midnight and in another town it is no fifth and no grey one.
    func testThePlainOneStaysOnlyWhereItBelongs() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T22:00"), night = at("2027-01-15T00:10")
        await store
            .update(pictured(["t5"]), now: now) { _, _, q in self.check(store, ["t5"], "evening"); return self.train(
                q,
                now
            ) }
        XCTAssertEqual(days(store.cover), [15, 15])
        let shown = store.cover.map(\.id)
        store.turnDay(night)
        XCTAssertEqual(store.cover.map(\.id), shown)
        check(store, ["t5"], "midnight")
        // 12 km on all is asked anew
        var c = pictured(["t5"])
        c.here = north(12)
        await store.update(c, now: night + 60) { _, _, q in self.check(store, ["t5"], "elsewhere"); return self.train(
            q,
            night
        ) }

        let looked = ExploreStore { [plenty] in plenty }
        await looked.update(pictured(["t5"]), now: winter) { _, _, q in self.train(q, self.winter) }
        let guest = looked.cover[1].id
        looked.inFront = guest
        let more = Set(["t5"] + ["t0", "t1"].filter { "trip:\($0)" != guest }.prefix(1))
        await looked.update(pictured(more), now: winter + 400) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(looked.cover.count, 3)
        XCTAssertEqual(looked.cover.last?.id, guest, "it does not go away under a finger")
        looked.inFront = nil
        await looked.update(pictured(more), now: winter + 460) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(Set(looked.cover.map(\.key)), more)

        // and with four photos it is the fourth
        let full = ExploreStore { [plenty] in plenty }
        await full.update(pictured(["t5"]), now: winter) { _, _, q in self.train(q, self.winter) }
        full.inFront = full.cover[1].id
        let four = Set(["t5"] + ["t0", "t1", "t2", "t3"].filter { "trip:\($0)" != full.inFront }.prefix(3))
        await full.update(pictured(four), now: winter + 400) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(full.cover.count, 4)
        XCTAssertEqual(full.cover.last?.id, full.inFront)
        XCTAssertTrue(four.isSuperset(of: full.cover.prefix(3).map(\.key)))
        full.inFront = nil
        await full.update(pictured(four), now: winter + 460) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(Set(full.cover.map(\.key)), four)
    }

    /// Nothing is left today, and what there is tomorrow has no photo: the page says so of tomorrow, and after midnight of today.
    func testIdeasForTomorrowWithoutAPhoto() async {
        let store = ExploreStore { [plenty] in plenty }, now = at("2027-01-14T22:00")
        XCTAssertFalse(store.isTodayOver, "nobody knows yet")
        await store.update(pictured([]), now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(store.cover, [])
        XCTAssertEqual(Set(days(store.more)), [15])
        XCTAssertEqual(store.lack, .photos)
        XCTAssertTrue(store.isTodayOver)
        store.turnDay(at("2027-01-15T00:10"))
        XCTAssertFalse(store.more.isEmpty)
        XCTAssertEqual(store.lack, .photos)
        XCTAssertFalse(store.isTodayOver)
        let morning = ExploreStore { [plenty] in plenty }
        await morning.update(pictured([]), now: winter) { _, _, q in self.train(q, self.winter) }
        XCTAssertEqual(morning.lack, .photos)
        XCTAssertFalse(morning.isTodayOver)
    }

    /// A castle with a photo and the museum in it without: one way, one suggestion, today and tomorrow.
    func testAPlaceWithTwoEntries() async {
        var d = ExploreData()
        d.trips = [
            trip("castle", "Mo-Su 10:00-17:00", km: 14),
            trip("museum", "Mo-Su 10:00-17:00", km: 14.01),
            trip("other", "Mo-Su 10:00-17:00", km: 20)
        ]
        for now in [winter, at("2027-01-14T22:00")] {
            let store = ExploreStore { [d] in d }
            await store.update(pictured(["castle"]), now: now) { _, _, q in self.train(q, now) }
            XCTAssertEqual((store.cover + store.more + store.later).map(\.key), ["castle", "other"], "\(now)")
        }
    }

    /// Something plain is left for today: tomorrow's photos are on the cover, and it is further down.
    func testAPhotoInTheEvening() async {
        var d = plenty
        d.trips.append(trip("late", "Mo-Su 10:00-22:00", km: 11))
        let store = ExploreStore { [d] in d }, now = at("2027-01-14T17:30")
        await store.update(pictured(["t3", "t5", "t7"]), now: now) { _, _, q in self.train(q, now) }
        XCTAssertEqual(Set(store.cover.map(\.key)), ["t3", "t5", "t7"])
        XCTAssertEqual(days(store.cover), [15, 15, 15])
        XCTAssertEqual(store.more.first?.key, "late")
        XCTAssertEqual(days(store.more).first, .some(nil))
        XCTAssertEqual(Set(days(store.more).dropFirst()), [15])
    }

    /// What is opened belongs to the day it is for.
    func testTheDayOfASuggestion() {
        let evening = at("2027-01-14T22:00"), night = at("2027-01-15T00:10"), noon = at("2027-01-15T12:00"),
            next = at("2027-01-16T00:01"), leave = at("2027-01-15T08:12")
        var s = Suggestion(
            id: "ski:a",
            kind: .ski,
            name: "A",
            why: .lifts(open: nil, all: 4),
            at: bern,
            km: 50,
            travel: .takes(minutes: 86, arrival: leave + 5160, by: .train, leave: leave)
        )
        XCTAssertFalse(ExploreText.isOver(s, opened: evening, now: evening + 3600))
        XCTAssertTrue(
            ExploreText.isOver(s, opened: evening, now: night),
            "today's: \u{201C}today\u{201D} would be yesterday"
        )
        s.day = at("2027-01-15T08:00")
        XCTAssertEqual(
            [evening, night, noon, next].map { ExploreText.isOver(s, opened: evening, now: $0) },
            [false, false, false, true]
        )
        XCTAssertEqual([evening, night].map { ExploreText.kicker(s, now: $0) }, ["Skiing · tomorrow", "Skiing · today"])
        func headline(_ now: Date) -> String? {
            ExploreText.promise(s, now: now).map { ExploreText.headline(
                $0,
                of: s,
                now: now
            ) }
        }
        XCTAssertEqual([evening, night].map(headline), ["Tomorrow, Leave 08:12", "Leave 08:12"])
        XCTAssertEqual(ExploreText.leave(s, now: evening)?.word, "Fri")
        XCTAssertEqual(ExploreText.leave(s, now: night)?.word, "leave")
        XCTAssertTrue(ExploreText.spoken(s, now: night).hasSuffix("Leave 08:12"), ExploreText.spoken(s, now: night))
        // "Directions"
        XCTAssertEqual(
            [evening, night].map { s.directions(now: $0) },
            [JourneyTimeQuery(date: leave), JourneyTimeQuery(date: leave)]
        )
        XCTAssertEqual(s.directions(now: noon), JourneyTimeQuery(), "that one has left: now")
        // a museum that opens at ten, and the card was left open over night
        let visit = Suggestion.Why.visit(kind: "museum", from: "10:00", until: "17:00"), gone = at("2027-01-15T09:30")
        let museum = Suggestion(
            id: "trip:m",
            kind: .trip,
            name: "M",
            why: visit,
            at: bern,
            km: 20,
            travel: .takes(minutes: 40, arrival: at("2027-01-15T10:00"), by: .train, leave: at("2027-01-15T09:20")),
            day: at("2027-01-15T08:00")
        )
        XCTAssertEqual(museum.directions(now: gone), JourneyTimeQuery())
        var timeless = museum
        timeless.travel = museum.travel?.withoutTime
        XCTAssertEqual(timeless.directions(now: gone), JourneyTimeQuery())
        // on foot, before the day begins
        let walk = Suggestion(
            id: "trip:w",
            kind: .trip,
            name: "W",
            why: .sight(kind: "park"),
            at: bern,
            km: 1,
            travel: .takes(minutes: 15, arrival: at("2027-01-15T07:15"), by: nil, leave: at("2027-01-15T07:00"))
        )
        XCTAssertEqual(walk.directions(now: at("2027-01-15T03:00")), JourneyTimeQuery(date: at("2027-01-15T07:00")))
        s.travel = nil
        XCTAssertEqual(s.directions(now: evening), JourneyTimeQuery(date: s.day))
        s.why = .visit(kind: "museum", from: "10:00", until: "17:00")
        XCTAssertEqual(s.directions(now: evening), JourneyTimeQuery(arriveBy: true, date: at("2027-01-15T10:00")))
        XCTAssertEqual(s.directions(now: noon), JourneyTimeQuery())
    }

    func testTheWeekend() async throws {
        func days(_ s: String) -> [String] {
            ExploreStore.weekend(after: at(s)).map { SwissTime.calendar.dateComponents(
                [.day, .hour],
                from: $0
            ) }.map { "\($0.day!) \($0.hour!)" }
        }
        XCTAssertEqual(days("2027-01-14T18:00"), ["16 8", "17 8"], "a Thursday")
        XCTAssertEqual(days("2027-01-16T09:00"), ["17 8"], "Saturday")
        XCTAssertEqual(days("2027-01-17T09:00"), [], "Sunday")

        var d = data
        d.trips += (0 ..< 6).map { trip("t\($0)", km: 14 + Double($0)) }
        d.ski += [area("d", 24, km: 56), area("e", 24, km: 58)]
        let store = ExploreStore { [d] in d }
        var asked: [JourneyTimeQuery] = []
        await store.update(circumstances(), now: winter) { _, _, q in
            asked.append(q)
            let there = q.arriveBy ? q.date! : (q.date ?? self.winter) + 2400
            return .takes(minutes: 40, arrival: there, by: .train, leave: there - 2400)
        }
        XCTAssertTrue(store.isLaterWeekend)
        XCTAssertEqual(store.later.map { SwissTime.calendar.component(.day, from: $0.day!) }, [16, 16, 17, 17])
        XCTAssertEqual(
            Set(store.later.map(\.id)).intersection(store.today.map(\.id)),
            [],
            "not what is suggested for today"
        )
        XCTAssertEqual(Set(store.later.map(\.id)).count, 4)
        XCTAssertLessThanOrEqual(asked.count, ExploreStore.mostAsks)
        XCTAssertTrue(asked.contains { $0.arriveBy && $0.date == at("2027-01-14T10:00") }, "at the museum as it opens")
        let ski = try XCTUnwrap(store.later.first { $0.kind == .ski })
        XCTAssertEqual(ExploreText.way(ski), "40 min away")
        XCTAssertEqual(ExploreText.leave(ski, now: winter)?.time, "08:00")
        XCTAssertEqual(ExploreText.leave(ski, now: winter)?.word.first, "S", "which day")
        XCTAssertTrue(ExploreText.spoken(ski, now: winter).hasSuffix(" 08:00"), ExploreText.spoken(ski, now: winter))
    }

    func testATimeThatHasGoneByIsAskedAgain() async {
        var d = ExploreData()
        d.ski = [area("a", 24, km: 50)]
        let store = ExploreStore { [d] in d }
        var asked = 0
        let ask: ExploreStore.Ask = { _, _, q in asked += 1; return .takes(
            minutes: 40,
            arrival: self.winter + 3000,
            by: .train,
            leave: self.winter + 600
        ) }
        await store.update(circumstances(kinds: [.ski]), now: winter, ask: ask)
        let first = asked
        await store.update(circumstances(kinds: [.ski]), now: winter + 120, ask: ask)
        XCTAssertEqual(asked, first)
        await store.update(circumstances(0.2, kinds: [.ski]), now: winter + 180, ask: ask)
        XCTAssertEqual(asked, first + 1, "one has walked on")
        await store.update(circumstances(0.2, kinds: [.ski]), now: winter + 420, ask: ask)
        XCTAssertEqual(asked, first + 2, "one leaves soon: the times may have changed")
        await store.update(
            circumstances(kinds: [.ski]),
            now: winter + 700,
            ask: { _, _, _ in throw KanteError(reason: .down) }
        )
        XCTAssertEqual(
            store.today.first?.travel,
            .takes(minutes: 40, arrival: winter + 3000, by: .train),
            "how long it takes stays, when to leave goes"
        )
    }

    /// Before nine no lift is open yet, and an area's lifts are several downloads.
    func testLiftsAreAskedSparingly() async {
        var d = ExploreData()
        d.ski = (0 ..< 9).map { area("a\($0)", 24, km: 50 + Double($0)) }
        let store = ExploreStore { [d] in d }
        let ask: ExploreStore.Ask = { _, _, q in .takes(
            minutes: 40,
            arrival: (q.date ?? self.winter) + 2400,
            by: .train,
            leave: self.at("2027-01-14T11:00")
        ) }
        var asked: [String] = []
        let lifts: (String) async -> Int? = { asked.append($0); return 0 }
        await store.update(circumstances(kinds: [.ski]), now: at("2027-01-14T08:45"), openLifts: lifts, ask: ask)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(store.today.count, 4, "closed for the night is not closed for the day")
        store.leave() // (what can be read stays while the page is in front)
        await store.update(circumstances(kinds: [.ski]), now: at("2027-01-14T09:05"), openLifts: lifts, ask: ask)
        XCTAssertEqual(asked.count, ExploreStore.mostAreas, "\(asked)")
        XCTAssertEqual(Set(store.today.map(\.key)).intersection(asked), [])
        XCTAssertFalse(store.today.isEmpty)
    }

    /// 26 December is a holiday in some cantons.
    func testAHolidayOfSomeCantons() {
        let day = at("2026-12-26T11:00")
        XCTAssertEqual(Visit.ask("Mo-Su 10:00-17:00", from: day), .unknown)
        XCTAssertEqual(Visit.ask("Mo-Su 10:00-17:00", from: at("2026-12-26T09:00")), .unknown)
        XCTAssertEqual(Visit.ask("Mo-Su 10:00-17:00", from: at("2026-12-27T11:00")), .open(Visit(until: "17:00")))
        XCTAssertEqual(Visit.ask("Mo-Su,PH 10:00-17:00", from: day), .open(Visit(until: "17:00")))
        XCTAssertEqual(Visit.ask("Mo-Su 10:00-17:00; PH off", from: day), .unknown, "open or shut, by the canton")
        XCTAssertEqual(Visit.ask("24/7", from: day), .open(Visit()))
        // Christmas Eve is a holiday nowhere, and many museums are shut
        let eve = at("2026-12-24T11:00")
        XCTAssertEqual(Visit.ask("Tu-Su 10:00-17:00", from: eve), .unknown)
        XCTAssertEqual(Visit.ask("Tu-Su 10:00-17:00; PH off", from: eve), .unknown)
        XCTAssertEqual(Visit.ask("Fr-Su 10:00-17:00", from: eve), .closed, "a Thursday")
        XCTAssertEqual(Visit.ask("Tu-Su,PH 10:00-17:00; Dec 24 off", from: eve), .closed)
        XCTAssertEqual(Visit.ask("Tu-Su,PH 10:00-17:00", from: eve), .open(Visit(until: "17:00")))
        XCTAssertEqual(Visit.ask("Tu-Su 10:00-17:00; Dec 24 10:00-14:00", from: eve), .open(Visit(until: "14:00")))
        XCTAssertEqual(Visit.ask("24/7", from: eve), .open(Visit()))
    }

    /// What the engine plans is a way only where one can still go it.
    func testAWayOneCanGo() async throws {
        let now = Date(kante: Fx.noon), opens = JourneyTimeQuery(arriveBy: true, date: now + 3600)
        var asked: [JourneyTimeQuery] = []
        func ask(_ query: JourneyTimeQuery, _ plans: Journey?...) async throws -> ExploreTravel {
            asked = []
            return try await ExploreTravel.ask(query, now: now) { asked.append($0); return plans[min(
                asked.count,
                plans.count
            ) - 1] }
        }
        let a = Fx.call(1, "A", dep: Fx.at(10)), b = Fx.call(2, "B", arr: Fx.at(40))
        let ok = Journey(Fx.direct("ok", dep: 10, mins: 30))
        var got = try await ask(JourneyTimeQuery(), ok)
        XCTAssertEqual(
            got,
            .takes(minutes: 33, arrival: now + 2400, by: .train, leave: now + 420),
            "with the three minutes' walk to the train"
        )
        got = try await ask(
            JourneyTimeQuery(),
            Journey(Fx.journey("off", [Fx.ride("t", line: Fx.ic, headsign: "B", from: a, to: b, cancelled: true)]))
        )
        XCTAssertEqual(got, .none, "cancelled")
        got = try await ask(
            JourneyTimeQuery(),
            Journey(Fx.journey(
                "miss",
                [Fx.ride("t", line: Fx.ic, headsign: "B", from: a, to: b)],
                alerts: [Fx.alert(.missedConnection)]
            ))
        )
        XCTAssertEqual(got, .none, "a change that is missed")
        got = try await ask(JourneyTimeQuery(), nil)
        XCTAssertEqual(got, .none)
        // the one that is there as it opens has left: the next one
        let gone = Journey(Fx.direct("gone", dep: -5, mins: 60))
        got = try await ask(opens, gone, ok)
        XCTAssertEqual(got.minutes, 33)
        XCTAssertEqual(asked, [opens, JourneyTimeQuery()])
        got = try await ask(opens, gone, gone)
        XCTAssertEqual(got, .none)
        XCTAssertEqual(asked.count, 2)
        got = try await ask(opens, ok)
        XCTAssertEqual(asked, [opens])
        // on foot one sets out in time for it, or now
        let walk = Journey(Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20))]))
        got = try await ask(opens, walk)
        XCTAssertEqual(got, .takes(minutes: 20, arrival: walk.arrival, by: nil, leave: now + 2400))
        got = try await ask(JourneyTimeQuery(arriveBy: true, date: now + 600), walk)
        XCTAssertEqual(got, .takes(minutes: 20, arrival: walk.arrival, by: nil))
    }

    func testLeavingThePageStopsIt() async {
        let store = ExploreStore { [data] in data }
        let task = Task { await store.update(circumstances(), now: winter) { _, _, _ in
            try await Task.sleep(for: .seconds(60)); return .none
        } }
        while store.today.isEmpty { await Task.yield() }
        let started = Date()
        task.cancel()
        await task.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(store.today.count, 3, "what was chosen stays")
        XCTAssertFalse(store.isUnanswered)
    }

    // MARK: The files

    private static let real = ExploreData { name in
        try? Data(contentsOf: RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Explore/\(name).json"))
    }

    func testTheAppsOwnData() {
        let d = Self.real
        XCTAssertGreaterThan(d.ski.count, 200)
        XCTAssertGreaterThan(d.mtb.count, 100)
        XCTAssertGreaterThan(d.hikes.count, 900)
        XCTAssertGreaterThan(d.trips.count, 400)
        for kind in ["town", "viewpoint", "park", "bridge", "fountain"] { XCTAssertTrue(
            d.trips.contains { $0.isOutside && $0.kind == kind },
            kind
        ) }
        XCTAssertTrue(
            d.trips.allSatisfy { $0.hours.isEmpty ? $0.isOutside || $0.isOpenAir : !$0.isOutside },
            "without hours only what lies in the open"
        )
        XCTAssertTrue(d.trips.allSatisfy { !["viewpoint", "tower"].contains($0.kind) || $0.isOutside || $0.isOpenAir })
        for p in (d.ski + d.mtb).compactMap(\.door) + d.hikes.map(\.start) + d.trips.map(\.at) { XCTAssertTrue(
            (45.7 ... 47.9).contains(p.lat) && (5.8 ... 10.6).contains(p.lon),
            "\(p)"
        ) }
        XCTAssertNotNil(HikeRow.Sign(d.hikes[0].pageID))
    }

    /// A winter's and a summer's morning in four towns: something to suggest, varied, and quick to find.
    func testRealHikesHaveANameToLookForwardTo() {
        let hikes = Self.real.hikes
        XCTAssertGreaterThan(hikes.count { $0.isWhole }, 100)
        XCTAssertGreaterThan(hikes.count { !$0.isWhole }, 100)
        for h in hikes {
            XCTAssertFalse(h.invitation.isEmpty, h.id)
            if !h.isWhole, !h.isRound, h.invitation != h.title { XCTAssertNil(
                h.invitation.firstMatch(of: #/[,(]/#),
                h.invitation
            ) }
        }
    }

    func testRealDays() {
        let started = Date()
        for (town, p) in [
            ("Bern", bern),
            ("Zürich", SportPoint(8.5402, 47.3782)),
            ("Lugano", SportPoint(8.9470, 46.0055)),
            ("Genève", SportPoint(6.1426, 46.2102))
        ] {
            for now in [winter, summer] {
                var q = ExploreQuestion(now: now, here: p)
                q.data = Self.real
                let list = q.choose()
                XCTAssertGreaterThanOrEqual(list.count, 3, "\(town) \(now)")
                XCTAssertGreaterThanOrEqual(Set(list.map(\.kind)).count, 2, "\(town) \(now)")
                if ProcessInfo.processInfo.environment["SHOW_EXPLORE"] != nil {
                    print("\(town) \(SwissTime.clock(now))"); list
                        .forEach {
                            print("  \($0.name) | \(ExploreText.facts($0, now: now)) | \(ExploreText.away($0.km))")
                        }
                }
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testTripsOfSeveralKindsFirst() {
        let castle = ExploreData.Trip(
            id: "castle",
            kind: "castle",
            name: "castle",
            town: "",
            hours: "Mo-Su 10:00-17:00",
            website: "",
            wheelchair: "",
            at: north(15)
        )
        for day in 11 ... 24 {
            let list = question(at("2027-01-\(day)T09:00")) { $0.kinds = [.trip]; $0.data.trips = (0 ..< 6).map { trip(
                "m\($0)",
                "Mo-Su 10:00-17:00",
                km: 10 + Double($0)
            ) } + [castle] }.choose()
            XCTAssertEqual(list.count, 4)
            XCTAssertTrue(list.prefix(2).contains { $0.id == "trip:castle" }, "\(day) Jan: \(list.map(\.id))")
        }
    }

    private func sight(_ id: String, _ kind: String, km: Double, top: Int = 0) -> ExploreData.Trip {
        .init(
            id: id,
            kind: kind,
            name: id,
            town: "",
            hours: "",
            website: "",
            wheelchair: "",
            at: north(km),
            isOutside: true,
            top: top
        )
    }

    /// What has no door is there by day, and is never said to be open.
    func testSightsInTheOpen() {
        func only(_ t: ExploreData.Trip,
                  _ now: Date) -> Suggestion?
        {
            question(now) { $0.data.trips = [t] }.choose().first
        }
        let town = sight("Murten", "town", km: 20)
        XCTAssertEqual(only(town, winter)?.why, .sight(kind: "town"))
        XCTAssertNil(only(town, at("2027-01-14T16:30")), "dark an hour after one is there")
        XCTAssertNotNil(only(town, at("2027-07-15T19:00")))
        XCTAssertNil(only(sight("here", "town", km: 0.1), winter), "one is there")
        XCTAssertNotNil(only(sight("bridge", "bridge", km: 2), winter))
        XCTAssertNil(only(sight("bridge", "bridge", km: 25), winter), "too far for a bridge")
        let top = sight("top", "viewpoint", km: 12, top: 1885)
        XCTAssertNil(only(top, winter), "up in the snow")
        XCTAssertNotNil(only(top, summer))
        let early = at("2027-07-15T06:30")
        XCTAssertEqual(
            only(sight("near", "town", km: 5), early)?.query(leaving: nil, now: early),
            JourneyTimeQuery(arriveBy: true, date: at("2027-07-15T09:00"))
        )
        XCTAssertEqual(
            only(town, early)?.query(leaving: nil, now: early),
            JourneyTimeQuery(date: at("2027-07-15T08:00")),
            "not off at seven for what is far"
        )
        let saturday = at("2027-01-16T08:00")
        XCTAssertEqual(only(town, saturday)?.query(leaving: saturday, now: winter), JourneyTimeQuery(date: saturday))
        XCTAssertNil(only(town, winter).map { ExploreText.facts($0, now: winter) }?.range(of: "open"))
    }

    /// What has hours but lies in the open: nobody goes there in the dark.
    func testInTheOpenWithHours() {
        func why(_ hours: String, _ now: Date, open: Bool = true) -> Suggestion.Why? {
            question(now) { q in
                q.data.trips = [trip("a", hours, km: 20)]
                q.data.trips[0].isOpenAir = open
            }.choose().first?.why
        }
        func until(_ w: Suggestion.Why?) -> String? {
            if case .visit(_, _, let until) = w { until } else { nil }
        }
        let dusk = SwissTime.clock(Daylight(on: winter, at: north(20))!.set)
        XCTAssertEqual(until(why("Mo-Su 08:00-20:00", winter)), dusk)
        XCTAssertEqual(until(why("Mo-Su 08:00-02:00", winter)), dusk, "until after midnight")
        XCTAssertEqual(until(why("Mo-Su 08:00-20:00", winter, open: false)), "20:00")
        XCTAssertEqual(until(why("Mo-Su 08:00-16:00", winter)), "16:00")
        XCTAssertEqual(until(why("Mo-Su 08:00-20:00", summer)), "20:00")
        XCTAssertNil(why("Mo-Su 08:00-20:00", at("2027-01-14T16:15")), "it is dark soon after one is there")
        XCTAssertNotNil(why("Mo-Su 08:00-20:00", at("2027-01-14T16:15"), open: false))
        // nobody shuts it: it only says what it is
        XCTAssertEqual(why("24/7", winter), .sight(kind: "museum"))
        XCTAssertEqual(why("", winter), .sight(kind: "museum"))
        XCTAssertNil(why("24/7", at("2027-01-14T20:00")))
    }

    /// Where the hours have to be looked up comes after those that are open, and before a second one of the same.
    func testTheMixOfPlaces() {
        for day in 12 ... 22 {
            let q = question(at("2027-01-\(day)T09:00")) { q in
                q.kinds = [.trip]
                q.data.trips = (0 ..< 6).map { trip("m\($0)", "Mo-Su 10:00-17:00", km: 10 + Double($0)) } + [
                    sight("town", "town", km: 12.5),
                    sight("fountain", "fountain", km: 1),
                    sight("park", "park", km: 1.2)
                ]
                    + [ExploreData.Trip(
                        id: "castle",
                        kind: "castle",
                        name: "castle",
                        town: "",
                        hours: "10:00-sunset",
                        website: "",
                        wheelchair: "",
                        at: north(9)
                    )]
            }
            let list = q.choose()
            XCTAssertEqual(
                Set(list.map { data in q.data.trips.first { $0.id == data.key }.map(ExploreQuestion.Sort.init) }).count,
                4,
                "\(day) Jan: \(list.map(\.id))"
            )
            XCTAssertEqual(list.last?.why, .check(kind: "castle"))
        }
    }

    func testOneOfTwoBesideEachOther() {
        let q = question(at("2027-01-14T11:00")) { q in
            q.data.trips = [trip("pit", "24/7", km: 12), sight("park", "town", km: 12.1), sight("town", "town", km: 14)]
        }
        XCTAssertEqual(q.choose().count, 2, "\(ids(q))")
    }

    /// The first day in Bern and in Thun, in winter, with no add-on on: a mix, all of it reached in the day.
    func testAFirstDay() {
        for p in [bern, SportPoint(7.6280, 46.7580)] {
            for day in 11 ... 24 {
                var q = ExploreQuestion(now: at("2027-01-\(day)T09:00"), here: p)
                (q.data, q.kinds) = (Self.real, [.trip])
                let list = q.choose(),
                    sorts = list
                    .compactMap { s in q.data.trips.first { $0.id == s.key }.map(ExploreQuestion.Sort.init) }
                XCTAssertEqual(list.count, 4)
                XCTAssertGreaterThanOrEqual(Set(sorts).count, 3, "\(day) Jan: \(list.map(\.name))")
                if ProcessInfo.processInfo
                    .environment["SHOW_EXPLORE"] !=
                    nil
                {
                    print("\(day) Jan"); list
                        .forEach {
                            print("  \($0.name) | \(ExploreText.facts($0, now: q.now)) | \(ExploreText.away($0.km))")
                        }
                }
            }
        }
    }

    // MARK: The lists

    func testLists() async {
        var d = ExploreData()
        d.ski = [
            area("Far", 4, km: 60),
            area("Near", 4, km: 20),
            .init(id: "nostop", name: "Nostop", lifts: 1, km: 2, door: nil)
        ]
        d.hikes = [hike("1.01", km: 5), hike("145.00", km: 2, free: true)]
        d.trips = [trip("Castle", km: 9), trip("Zoo", km: 2, chair: "yes")]
        func ids(_ l: ExploreList, _ q: String = "", free: Bool = false) async -> [String] {
            await ExploreRow.find(
                l,
                in: d,
                query: q,
                isBarrierFree: free,
                here: bern
            ).map(\.id)
        }
        var got = await ids(.ski)
        XCTAssertEqual(got, ["Near", "Far", "nostop"])
        got = await ids(.ski, " fa ")
        XCTAssertEqual(got, ["Far"])
        got = await ids(.skiDay)
        XCTAssertEqual(got, ["Near", "Far", "nostop"])
        got = await ids(.hikes)
        XCTAssertEqual(got, ["s:1.01"])
        got = await ids(.hikes, free: true)
        XCTAssertEqual(got, ["s:145.00"])
        got = await ids(.trips)
        XCTAssertEqual(got, ["Zoo", "Castle"])
        got = await ids(.trips, free: true)
        XCTAssertEqual(got, ["Zoo"])
        d.trips += [sight("Murten", "town", km: 25), sight("Mosesbrunnen", "fountain", km: 1)]
        got = await ids(.trips)
        XCTAssertEqual(got, ["Zoo", "Castle", "Murten"], "a fountain is no day trip")
        got = await ids(.trips, "moses")
        XCTAssertEqual(got, ["Mosesbrunnen"])
    }

    /// Davos has five areas and none of its name; and nobody types the hyphens.
    func testAreasByVillageAndWithoutHyphens() async {
        func names(_ q: String, _ l: ExploreList = .ski) async -> Set<String> {
            Set(await ExploreRow.find(
                l,
                in: Self.real,
                query: q,
                here: bern
            ).map(\.id))
        }
        let davos = await names("davos")
        XCTAssertTrue(
            davos.isSuperset(of: ["parsenn", "jakobshorn", "pischa", "rinerhorn", "schatzalp-strela-davos-klosters"]),
            "\(davos)"
        )
        for (q, id) in [
            ("hochybrig", "hoch-ybrig"),
            ("Hoch Ybrig", "hoch-ybrig"),
            ("st moritz", "st-moritz-zuoz"),
            ("Engadin", "scuol-motta-naluns"),
            ("pontresina", "diavolezza-lagalb"),
            ("Nendaz", "4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon"),
            ("verbier 4", "4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon"),
            ("Zürs", "")
        ] {
            let found = await names(q, .skiDay)
            XCTAssertTrue(id.isEmpty ? found.isEmpty : found.contains(id), "\(q): \(found)")
        }
        let none = await names("..."), short = await names("da"), all = await names("")
        XCTAssertTrue(none.isEmpty)
        XCTAssertFalse(short.contains("jakobshorn"), "two letters say little of a village")
        XCTAssertEqual(all.count, Self.real.ski.count)
    }

    /// Who wants a day on skis looks for a large area, not for the village lift around the corner.
    func testSkiAreasWorthADay() async {
        var d = ExploreData()
        d.ski = [
            area("Village", 1, km: 20),
            area("Small", 4, km: 15),
            area("Middle", 10, km: 38),
            area("Large", 24, km: 54),
            area("Larger", 60, km: 56),
            area("Middle, too far", 10, km: 70),
            area("Large, too far", 24, km: 120),
            .init(id: "nostop", name: "Nostop", lifts: 30, km: 90, door: nil)
        ]
        var got = await ExploreRow.worthADay(in: d, here: bern)
        XCTAssertEqual(
            got.map(\.id),
            ["Large", "Larger", "Middle"],
            "size against the way; from twenty lifts on more of them make no difference"
        )
        XCTAssertEqual(got.first?.km ?? 0, 54, accuracy: 1)
        d.ski += (1 ... 6).map { area("L\($0)", 24, km: 60 + Double($0)) }
        got = await ExploreRow.worthADay(in: d, here: bern)
        XCTAssertEqual(got.map(\.id), ["Large", "Larger", "Middle", "L1", "L2"])
        // the same order as on Explore, which has a small one close by too
        let said = ExploreQuestion(now: winter, here: bern, kinds: [.ski], data: d).choose(4).map(\.key)
        XCTAssertEqual(said, ["Small", "Large", "Larger", "Middle"])
    }

    func testTheWords() {
        func facts(_ why: Suggestion.Why) -> String {
            ExploreText.facts(
                Suggestion(id: "ski:a", kind: .ski, name: "", why: why, at: bern, km: 1),
                now: winter
            )
        }
        XCTAssertEqual(facts(.lifts(open: 42, all: 60)), "42 lifts open")
        XCTAssertEqual(facts(.lifts(open: nil, all: 24)), "Ski area · 24 ski lifts")
        XCTAssertEqual(
            facts(.event(start: at("2027-01-14T14:00"), end: nil, venue: "Hall")),
            "Hall",
            "its start is at the end of the row"
        )
        XCTAssertEqual(
            facts(.event(start: at("2027-01-14T08:00"), end: at("2027-01-14T12:00"), venue: "Hall")),
            "until 12:00 · Hall"
        )
        XCTAssertEqual(facts(.hike(minutes: 195, light: at("2027-01-14T17:06"))), "Hike of 3 h 15 min")
        XCTAssertEqual(facts(.visit(kind: "zoo", from: nil, until: "17:00")), "Zoo · until 17:00")
        XCTAssertEqual(facts(.visit(kind: "zoo", from: "10:00", until: "17:00")), "Zoo · opens 10:00")
        XCTAssertEqual(facts(.visit(kind: "viewpoint", from: nil, until: nil)), "Viewpoint")
        XCTAssertEqual(facts(.check(kind: "castle")), "Castle · check the opening hours")
        XCTAssertEqual(facts(.sight(kind: "town")), "Historic town")
        func way(_ kind: Suggestion.Kind, _ t: ExploreTravel?) -> String? {
            ExploreText.way(Suggestion(
                id: "\(kind.rawValue):a",
                kind: kind,
                name: "",
                why: .lifts(open: nil, all: 2),
                at: bern,
                km: 12.4,
                travel: t
            ))
        }
        XCTAssertEqual(way(.ski, .takes(minutes: 84, arrival: winter, by: .train)), "1 h 24 min away")
        XCTAssertEqual(way(.hike, .takes(minutes: 29, arrival: winter, by: .train)), "29 min away")
        XCTAssertEqual(way(.event, .takes(minutes: 8, arrival: winter, by: nil)), "8 min walk")
        XCTAssertEqual(way(.trip, nil), "12 km away")
    }

    func testTheNames() {
        func title(_ from: String, _ to: String) -> String {
            ExploreData.Hike.title(from, to)
        }
        XCTAssertEqual(title("Schwarzwasserbrücke", "Schwarzenburg"), "Schwarzwasserbrücke – Schwarzenburg")
        XCTAssertEqual(title("Frauenkappelen", "Bern, Bärenpark"), "Frauenkappelen – Bern, Bärenpark")
        XCTAssertEqual(title("Zermatt, Blauherd", "Zermatt, Sunnegga"), "Zermatt, Blauherd – Sunnegga")
        XCTAssertEqual(
            title("Grindelwald (Eigergletscher)", "Grindelwald (Alpiglen)"),
            "Grindelwald, Eigergletscher – Alpiglen"
        )
        XCTAssertEqual(title("Zermatt, Furi", "Zermatt"), "Furi – Zermatt")
        XCTAssertEqual(title("Luzern", "Luzern, Seeburg"), "Luzern – Seeburg")
        XCTAssertEqual(title("Bremgarten (AG)", "Muri (AG)"), "Bremgarten – Muri")
        // on a photo: what one looks forward to, not the stop's name
        func towns(_ from: String, _ to: String) -> String {
            ExploreData.Hike.towns(from, to)
        }
        XCTAssertEqual(towns("Bern, Bärenpark", "Münsingen, Schützenfahrbrügg"), "Bern – Münsingen")
        XCTAssertEqual(towns("Vaduz (Gaflei, FL)", "Sargans"), "Vaduz – Sargans")
        XCTAssertEqual(towns("Rapperswil SG", "Stäfa"), "Rapperswil – Stäfa")
        XCTAssertEqual(
            towns("Zermatt, Blauherd", "Zermatt, Sunnegga"),
            "Zermatt, Blauherd – Sunnegga",
            "in one town the places in it say more"
        )
        var h = hike("1.01", km: 1)
        XCTAssertEqual(h.invitation, "A1.01 – B")
        h.isWhole = true
        XCTAssertEqual(h.invitation, "Way 1.01", "all of a route: its own name")
        func bike(_ name: String, _ lifts: Int) -> [String] {
            let s = Suggestion(
                id: "bike:a",
                kind: .bike,
                name: name,
                why: .trails(km: 133, lifts: lifts),
                at: bern,
                km: 1
            )
            return [ExploreText.name(s), ExploreText.facts(s, now: winter)]
        }
        XCTAssertEqual(bike("Bern", 1), ["Mountain biking around Bern", "133 km of trails"])
        XCTAssertEqual(bike("Aletsch Arena", 5), ["Aletsch Arena", "Mountain biking · 133 km"])
        XCTAssertEqual(bike("Airolo – Pesciüm", 2), ["Airolo – Pesciüm", "Mountain biking · 133 km"])
    }

    /// Every row says at its end when to go.
    func testWhenToLeave() {
        let begins = at("2027-01-14T15:00"), tour = at("2027-01-14T08:00")
        func row(_ start: Date, _ t: ExploreTravel?, day: Date? = nil) -> [String?] {
            let s = Suggestion(
                id: "event:a",
                kind: .event,
                name: "Market",
                why: .event(start: start, end: at("2027-01-14T18:00"), venue: "Hall"),
                at: bern,
                km: 1,
                travel: t,
                day: day
            )
            let end = ExploreText.leave(s, now: winter)
            return [ExploreText.facts(s, now: winter), end?.time, end?.word]
        }
        let walk = ExploreTravel.walk(13 * 60, JourneyTimeQuery(arriveBy: true, date: begins))
        XCTAssertEqual(
            row(begins, .takes(minutes: 13, arrival: begins, by: nil, leave: walk)),
            ["15:00 · Hall", "14:47", "leave"]
        )
        XCTAssertEqual(
            row(tour, .takes(
                minutes: 13,
                arrival: winter,
                by: nil,
                leave: ExploreTravel.walk(13 * 60, JourneyTimeQuery())
            )),
            ["until 18:00 · Hall", "now", "leave"]
        )
        XCTAssertEqual(row(begins, nil), ["Hall", "15:00", "starts"], "nobody has said the way yet")
        XCTAssertEqual(row(begins + 86400, nil, day: begins + 86400), ["15:00 · Hall", nil, "Fri"])
        XCTAssertEqual(row(begins, nil, day: begins), ["Hall", "15:00", "starts"], "its day has come")
        XCTAssertEqual(ExploreTravel.walk(600, JourneyTimeQuery(date: tour)), tour, "not before the day begins")
    }
}
