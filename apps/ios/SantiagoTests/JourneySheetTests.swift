// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the sheet and the list say (apps/web/src/app/sheet-content.ts).
final class JourneySheetTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let bern = "st:Parentch:1:sloid:7000", olten = "st:Parentch:1:sloid:218",
                aarau = "st:Parentch:1:sloid:2113",
                zurich = "st:Parentch:1:sloid:3000"
    private func north(_ metres: Double) -> CLLocationCoordinate2D {
        .init(
            latitude: 46.95 + metres / 111_195,
            longitude: 7.44
        )
    }
    private func ctx(_ minute: Int, _ change: (inout SheetContext) -> Void = { _ in }) -> SheetContext {
        var c = SheetContext(now: Double(Fx.at(minute)))
        change(&c)
        return c
    }

    /// Walk, IC 12:10 Bern–Olten 12:40 by Burgdorf, change, S3 12:50 Olten–Aarau 13:10, walk.
    private func api(_ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> Kante_V1_Journey {
        var j = Fx.journey("two", [
            Fx.walk(.access, dep: Fx.at(4), arr: Fx.at(9), from: north(0), to: north(400)),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: bern, label: "7", sectors: "A-D", dep: Fx.at(10), pos: north(400)),
                to: Fx.call(5, "Olten", id: olten, label: "4", arr: Fx.at(40), pos: north(5000)),
                via: [Fx.call(3, "Burgdorf", id: "st:b", arr: Fx.at(20), dep: Fx.at(21), pos: north(2000))]
            ),
            Fx.walk(.transfer, dep: Fx.at(40), arr: Fx.at(45), from: north(5000), to: north(5200)),
            Fx.ride(
                "s3",
                line: Fx.s3,
                headsign: "Aarau",
                from: Fx.call(2, "Olten", id: olten, label: "7", dep: Fx.at(50), pos: north(5200)),
                to: Fx.call(6, "Aarau", id: aarau, label: "1", arr: Fx.at(70), pos: north(9000))
            ),
            Fx.walk(.egress, dep: Fx.at(70), arr: Fx.at(73), from: north(9000), to: north(9300)),
        ])
        change(&j)
        return SaidStandIn.said(j)
    }
    private func timeline(
        via: JourneyVia? = nil,
        extraMin: Int = 0,
        stays: [(leg: Int, s: Int)] = [],
        _ change: (inout Kante_V1_Journey) -> Void = { _ in }
    ) -> JourneyTimeline {
        JourneyTimeline(
            Journey(SaidStandIn.said(api(change), stays: stays)),
            destination: "Home",
            via: via,
            extraMin: extraMin
        )
    }
    private func names(_ items: [SheetItem]) -> [String] {
        items.map {
            switch $0 {
            case .place(let p): return "\(p.kind) \(p.clock) \(p.name)"
            case .walk(let w): return w.target.isEmpty ? w.lead : "\(w.lead) \(w.target)"
            case .ladder: return "ladder"
            case .ride(let r): return r.line.label
            }
        }
    }
    private func ride(_ l: JourneyTimeline, _ n: Int, _ c: SheetContext) -> RideItem {
        l.items(c).compactMap { if case .ride(let r) = $0 { return r } else { return nil } }[n]
    }
    private func walk(_ l: JourneyTimeline, _ n: Int, _ c: SheetContext) -> WalkItem {
        l.items(c).compactMap { if case .walk(let r) = $0 { return r } else { return nil } }[n]
    }

    // MARK: The sheet

    /// An add-on's way before the journey: the trip starts with it, in the row, the head and what to do first.
    func testATripThatStartsWithAnAddonsPart() {
        var c = ctx(0)
        c.span = TripSpan(start: Double(Fx.at(-20)), end: Double(Fx.at(90)))
        let t = timeline()
        XCTAssertEqual([t.head(c).times, t.head(c).summary], ["11:40 – 13:30", "1 h 50 min · 1 change"])
        XCTAssertEqual([t.row(c).title, t.row(c).arrive, t.row(c).duration], ["Left 20 min ago", "13:30", "1 h 50 min"])
        XCTAssertEqual(t.firstAction(c).state, .gone)
        XCTAssertFalse(t.hasEnded(now: Double(Fx.at(80)), c.span))
        XCTAssertTrue(t.hasEnded(now: Double(Fx.at(80))))
        XCTAssertEqual(JourneyListModel.rows([t], spans: [t.journey.id: c.span], ctx(0)).rows[0].arrive, "13:30")
    }

    func testTheSheetFromTopToBottom() {
        XCTAssertEqual(
            names(timeline().items(ctx(0))),
            [
                "from 12:04 Your location",
                "Walk to Platform 7",
                "IC 8",
                "Change to Platform 7",
                "S3",
                "Walk to Home",
                "to 13:13 Home"
            ]
        )
        let emptyDest = JourneyTimeline(Journey(api()), destination: "", extraMin: 0)
        let lastWalk = emptyDest.items(ctx(0)).compactMap { if case .walk(let w) = $0 { return w } else { return nil } }
            .last
        XCTAssertEqual(lastWalk?.lead, "Walk to your destination")
        XCTAssertEqual(lastWalk?.target, "")
        XCTAssertEqual(timeline().head(ctx(0)).times, "12:04 – 13:13")
        XCTAssertEqual(timeline().head(ctx(0)).summary, "1 h 09 min · 1 change")
    }

    /// Bern 04:35:50 – Zürich HB 06:06:10 is 1 h 30 min 20 s; beside "04:35 – 06:06" it says 1 h 31 min.
    func testALengthAddsUpWithTheTimesBesideIt() {
        let from = Double(Fx.at(0)), t = JourneyTimeline(
            Journey(Fx.direct("a", dep: 0, mins: 91)),
            destination: "Home",
            extraMin: 0
        )
        XCTAssertEqual(SwissTime.shortDuration(from: from + 50, to: from + 91 * 60 + 10), "1 h 31 min")
        XCTAssertEqual(
            SwissTime.shortDuration(from: from + 10, to: from + 62 * 60 + 50),
            "1 h 02 min",
            "nor a minute too many"
        )
        XCTAssertEqual(SwissTime.shortDuration(from: from + 10, to: from + 50), "< 1 min")
        var c = ctx(0)
        c.span = TripSpan(start: from + 50, end: from + 91 * 60 + 10)
        XCTAssertEqual(
            [t.head(c).times, t.head(c).summary, t.row(c).duration],
            ["12:00 – 13:31", "1 h 31 min · Direct", "1 h 31 min"]
        )
    }

    func testNewQuayIdentityAtTheSameCoordinatesRequestsOneNewWalk() {
        let original = timeline { $0.legs[3].ride.from.quay.id = "old" }
        var watch = WalkWatch(original)
        XCTAssertEqual(watch.due(original), [])
        let updated = timeline { $0.legs[3].ride.from.quay.id = "new" }
        XCTAssertEqual(watch.due(updated), [2])
        XCTAssertEqual(watch.due(updated), [])
    }

    /// The engine's walk to another platform is the journey's own then, which the map draws; what it was planned with stays known.
    func testTheEnginesWalkIsOnTheMapsJourneyToo() throws {
        var t = timeline(), watch = WalkWatch(t)
        let walk = Kante_V1_Walk.with { $0.durationS = 420; $0.distanceM = 500; $0.geometry = Polyline.encode([
            north(5000),
            north(5100),
            north(5300)
        ]) }
        let change = try XCTUnwrap(t.steps.firstIndex { $0.kind == .change }),
            planned = try XCTUnwrap(t.journey.parts[2].walk)
        watch.answered(change, walk, in: &t, speed: 1.2)
        let new = try XCTUnwrap(t.journey.parts[2].walk)
        XCTAssertEqual(new.geometry, walk.geometry)
        XCTAssertEqual([new.dep, new.arr], [Fx.at(40), Fx.at(47)], "it starts where the train arrives")
        XCTAssertEqual(new.kind, .transfer)
        XCTAssertEqual(t.journey.plannedParts[2].walk, planned)
        watch.answered(change, nil, in: &t, speed: 1.2)
        XCTAssertEqual(t.journey.parts[2].walk, new, "no answer changes nothing")
        // to the train: there when it had to be
        watch.answered(0, walk, in: &t, speed: 1.2)
        XCTAssertEqual(t.journey.parts[0].walk.map { [$0.dep, $0.arr] }, [Fx.at(2), Fx.at(9)])
    }

    /// A walk whose way the engine did not know: said so, where it leads to and no turns, until a real one is there.
    func testAnEstimatedWalkSaysSoAndGivesNoTurns() throws {
        func guessed(_ j: inout Kante_V1_Journey) {
            for i in [0, 2, 4] {
                j.legs[i].walk.approximate = true
                j.legs[i].walk.steps = [.with { $0.text = "Turn left" }]
            }
        }
        var t = timeline(guessed)
        // (walk, ride, change, ride, walk, arrival)
        XCTAssertEqual(
            t.steps.map(\.isGuess),
            [true, false, false, false, true, false],
            "a change's time is the timetable's"
        )
        let row = t.row(ctx(0))
        XCTAssertEqual(row.guess, "walk estimated")
        XCTAssertNil(row.stairs)
        XCTAssertTrue(row.spoken.contains("walk estimated"))
        XCTAssertTrue(walk(t, 0, ctx(0)).meta.contains("walk estimated"))
        XCTAssertFalse(walk(t, 1, ctx(0)).meta.contains("walk estimated"))
        let ways = t.directions(0).map(\.text)
        XCTAssertEqual(ways.count, 2)
        XCTAssertEqual(ways[0], "Head north · 100 m", "the engine's distance, also where it draws no line")
        XCTAssertFalse(ways.contains("Turn left"))
        // few stairs, or none: it was not looked at for them
        for c in [ctx(0) { $0.stepFree = true }, ctx(0) { $0.fewerStairs = true }] {
            XCTAssertEqual(t.row(c).stairs, "This walk was not checked for stairs")
            XCTAssertTrue(walk(t, 0, c).notes.contains { $0.text == "This walk was not checked for stairs" })
        }
        XCTAssertFalse(walk(t, 0, ctx(0)).notes.contains { $0.text == "This walk was not checked for stairs" })
        // a real one takes its place
        var watch = WalkWatch(t)
        XCTAssertEqual(watch.due(t), [])
        watch.askGuesses(t)
        XCTAssertEqual(watch.due(t), [0, 4])
        watch.answered(0, nil, in: &t, speed: 1.2)
        XCTAssertEqual(watch.due(t), [], "without one it is asked for again only now and then")
        XCTAssertTrue(t.steps[0].isGuess)
        let real = Kante_V1_Walk.with { $0.durationS = 240; $0.distanceM = 420; $0.geometry = Polyline.encode([
            north(0),
            north(200),
            north(400)
        ]) }
        watch.answered(0, real, in: &t, speed: 1.2)
        XCTAssertFalse(t.steps[0].isGuess)
        XCTAssertFalse(walk(t, 0, ctx(0)).meta.contains("walk estimated"))
    }

    /// Over midnight, and in the nights when the clocks change: the time that really passes.
    func testALengthOverMidnightAndTheChangeOfTheClocks() throws {
        func length(_ from: String, _ to: String) throws -> String {
            func at(_ s: String) throws -> Double {
                try XCTUnwrap(try? Date(s, strategy: .iso8601))
                    .timeIntervalSince1970
            }
            return SwissTime.shortDuration(from: try at(from), to: try at(to))
        }
        XCTAssertEqual(try length("2026-12-08T23:48:50+01:00", "2026-12-09T00:21:10+01:00"), "33 min")
        // (02:00 is 03:00 on 28 March 2027, and 03:00 is 02:00 on 31 October 2027)
        XCTAssertEqual(try length("2027-03-28T01:50:40+01:00", "2027-03-28T03:10:20+02:00"), "20 min", "01:50 – 03:10")
        XCTAssertEqual(try length("2027-10-31T02:50:40+02:00", "2027-10-31T02:10:20+01:00"), "20 min", "02:50 – 02:10")
        XCTAssertEqual(try length("2027-10-31T01:30:00+02:00", "2027-10-31T03:30:00+01:00"), "3 h", "01:30 – 03:30")
    }

    func testARide() {
        let r = ride(timeline(), 0, ctx(0))
        XCTAssertEqual(r.parts.map(\.summary), ["2 stops · 30 min"])
        XCTAssertEqual(r.parts[0].stops.map(\.name), ["Burgdorf"])
        XCTAssertTrue(r.timetableOnly)
        XCTAssertEqual(r.boardingTitle, "Platform & coaches")
        XCTAssertEqual(r.stand?.sectors, "Sectors A–D")
        XCTAssertEqual(r.stand?.next, "Burgdorf")
        XCTAssertEqual(r.stand?.urgent, false)
        guard case .stop(let time, let name, let platform) = r.board else { return XCTFail() }
        XCTAssertEqual([time?.clock, name, platform.title], ["12:10", "Bern", "Platform 7"])
        XCTAssertEqual(r.alight?.platform.title, "Platform 4")
        XCTAssertEqual(ride(timeline(), 1, ctx(0)).parts[0].summary, "Non-stop · 20 min")
    }

    func testAChangedPlatformAndNoStepFreeBoardingAreSaidAtOnce() {
        let l = timeline { $0.legs[1].ride.from.plannedLabel = "4"; $0.legs[3].ride.from.quay.access = .notAccessible }
        let a = ride(l, 0, ctx(0)).stand, b = ride(l, 1, ctx(0) { $0.stepFree = true }).stand
        XCTAssertEqual(a?.changed, "Changed today: Platform 7 (was 4)")
        XCTAssertEqual(a?.urgent, true)
        XCTAssertEqual([b?.access], ["Not wheelchair accessible"])
        XCTAssertEqual(b?.urgent, true)
        XCTAssertNil(ride(l, 1, ctx(0)).stand?.access, "not asked for")
        XCTAssertNil(ride(l, 0, ctx(0) { $0.firstUnboarded = 2 }).stand, "boarded already")
    }

    func testAlreadyOnBoardAndTrouble() {
        guard case .aboard(let since) = ride(timeline(), 0, ctx(12) { $0.onboard = true }).board
        else { return XCTFail() }
        XCTAssertEqual(since, "Bern")
        XCTAssertEqual(ride(timeline { $0.legs[1].ride.cancelled = true }, 0, ctx(0)).trouble, "Cancelled")
        let skipped = timeline { $0.legs[1].ride.from.skipped = true }
        XCTAssertEqual(ride(skipped, 0, ctx(0)).trouble, "No longer stops at Bern")
        XCTAssertNil(ride(skipped, 0, ctx(0) { $0.riding = [0] }).trouble)
    }

    func testAWalkInWords() {
        let w = walk(timeline(), 0, ctx(0))
        XCTAssertEqual(w.duration, "5 min")
        XCTAssertEqual(w.notes.map(\.text), ["Leave by 12:04 to be there 1 min early"])
        let change = walk(timeline(), 1, ctx(0))
        XCTAssertEqual(change.meta.last, "5 min to spare")
        XCTAssertNil(change.spare)
        XCTAssertTrue(change.spoken.hasSuffix(", 5 min to spare"), change.spoken)
        let tight = walk(timeline(extraMin: 8), 1, ctx(0))
        XCTAssertEqual(
            [tight.spare?.text, tight.spare?.note],
            ["5 min to spare", "less than your 8 min extra change time"]
        )
        let missed = walk(
            timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true },
            1,
            ctx(0)
        )
        XCTAssertEqual(missed.spare?.text, "Missed change — 2 min too late")
        let long = timeline { $0.alerts = [Fx.alert(.longWalk, leg: 0)] }
        XCTAssertEqual(walk(long, 0, ctx(0)).overMaximum?.text, "Longer than your maximum walk")
        XCTAssertNil(walk(long, 2, ctx(0)).overMaximum)
    }

    func testAChangeAtTheSamePlatform() {
        let l = JourneyTimeline(Journey(Fx.journey("same", [
            Fx.ride(
                "a",
                line: Fx.ic,
                headsign: "x",
                from: Fx.call(1, "Bern", id: bern, label: "3", dep: Fx.at(0)),
                to: Fx.call(2, "Olten", id: olten, label: "4", arr: Fx.at(20), pos: north(0))
            ),
            Fx.ride(
                "b",
                line: Fx.s3,
                headsign: "y",
                from: Fx.call(1, "Olten", id: olten, label: "4", dep: Fx.at(25), pos: north(0)),
                to: Fx.call(2, "Aarau", arr: Fx.at(40))
            ),
        ])), destination: "Aarau")
        let w = walk(l, 0, ctx(0))
        XCTAssertTrue(w.samePlatform)
        XCTAssertEqual([w.lead, w.spare?.text], ["Change at the same platform", "5 min to spare"])
        XCTAssertEqual(
            names(l.items(ctx(0))),
            ["IC 8", "Change at the same platform", "S3"],
            "no walk to or from it: no places"
        )
    }

    func testAChangeWithoutAWalkSaysBothPlatforms() {
        let l = JourneyTimeline(Journey(Fx.journey("across", [
            Fx.ride(
                "a",
                line: Fx.ic,
                headsign: "x",
                from: Fx.call(1, "Bern", id: bern, label: "3", dep: Fx.at(0)),
                to: Fx.call(2, "Olten", id: olten, label: "4", arr: Fx.at(20), pos: north(0))
            ),
            Fx.ride(
                "b",
                line: Fx.s3,
                headsign: "y",
                from: Fx.call(1, "Olten", id: olten, label: "5", dep: Fx.at(25), pos: north(0)),
                to: Fx.call(2, "Aarau", arr: Fx.at(40))
            ),
        ])), destination: "Aarau")
        let w = walk(l, 0, ctx(0))
        XCTAssertEqual(w.meta.first, "Platform 4 → 5")
        XCTAssertTrue(w.spoken.contains(", Platform 4 to Platform 5"), w.spoken)
    }

    func testWhereTheViaIsSaid() {
        let stop = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 0, longitude: 0, kanteID: olten), stayS: 120)
        let items = timeline(via: stop).items(ctx(0))
        XCTAssertFalse(names(items).contains { $0.hasPrefix("via") }, "the row where they get off says it")
        XCTAssertEqual(ride(timeline(via: stop), 0, ctx(0)).alightVia, "Via · Stay 2 min")
        let through = JourneyVia(
            place: JourneyEnd(title: "Burgdorf", latitude: 0, longitude: 0, kanteID: "st:b"),
            stayS: 0
        )
        XCTAssertEqual(
            ride(timeline(via: through), 0, ctx(0)).notes.map { [$0.text, $0.name, $0.time] },
            [["Via", "Burgdorf", "12:20"]]
        )
        let gone = JourneyVia(place: JourneyEnd(title: "Thun", latitude: 0, longitude: 0, kanteID: "st:t"), stayS: 0)
        XCTAssertEqual(timeline(via: gone).notices().map(\.text), ["No longer goes through"])
    }

    func testStayingOnBoardAsAnotherLine() {
        let l = JourneyTimeline(Journey(Fx.journey("on", [
            Fx.ride(
                "a",
                line: Fx.ic,
                headsign: "Olten",
                from: Fx.call(1, "Bern", id: bern, dep: Fx.at(0)),
                to: Fx.call(3, "Olten", id: olten, arr: Fx.at(20)),
                via: [Fx.call(2, "Burgdorf", arr: Fx.at(9), dep: Fx.at(10))]
            ),
            Fx.ride(
                "b",
                line: Fx.s3,
                headsign: "Zürich",
                from: Fx.call(1, "Olten", id: olten, dep: Fx.at(25)),
                to: Fx.call(2, "Zürich HB", id: zurich, arr: Fx.at(50)),
                stay: true
            ),
        ])), destination: "x")
        let r = ride(l, 0, ctx(0))
        XCTAssertEqual(r.parts.map(\.summary), ["2 stops · 20 min", "Non-stop · 25 min"])
        XCTAssertEqual(
            [r.parts[1].line.label, r.parts[1].headsign, r.parts[1].turn?.stop, r.parts[1].turn?.text],
            ["S3", "Zürich", "Olten", "at"]
        )
    }

    func testATrainThatDivides() {
        let l = JourneyTimeline(Journey(Fx.journey("split", [
            Fx.ride(
                "a",
                line: Fx.line("RE1", category: "RE", mode: .rail),
                headsign: "Zweisimmen | Brig",
                from: Fx.call(1, "Bern", id: bern, dep: Fx.at(0)),
                to: Fx.call(3, "Spiez", id: olten, arr: Fx.at(20))
            ),
            Fx.ride(
                "b",
                line: Fx.line("RE1", category: "RE", mode: .rail),
                headsign: "Brig",
                from: Fx.call(1, "Spiez", id: olten, dep: Fx.at(25)),
                to: Fx.call(2, "Visp", id: zurich, arr: Fx.at(50)),
                stay: true
            ),
        ])), destination: "x")
        XCTAssertEqual(ride(l, 0, ctx(0)).split?.text, "Board the section for Brig. Train splits at Spiez.")
        XCTAssertEqual(
            ride(l, 0, ctx(0) { $0.firstUnboarded = 1 }).split?.text,
            "Stay in the section for Brig. Train splits at Spiez."
        )
        XCTAssertEqual(ride(l, 0, ctx(0)).parts[1].turn?.text, "Train splits at")
    }

    // MARK: Other ways, other stops

    private func way(_ dep: Int, _ arr: Int, walk: Int32 = 0) -> Kante_V1_OtherWay {
        .with { w in
            (w.dep, w.arr, w.walkS) = (Fx.at(dep), Fx.at(arr), walk)
            w
                .ride = .with {
                    $0.line = Fx.line("10", category: "B", mode: .bus); $0.headsign = "Ostermundigen"; $0.board = Fx
                        .call(
                            1,
                            "Bern"
                        ); $0.alight = Fx.call(2, "Olten")
                }
        }
    }

    func testOtherWaysOfARideTogether() {
        let l = timeline { j in
            j.legs[1].ride.otherWays = [
                self.way(12, 44),
                self.way(18, 49),
                .with { $0.walkS = 2400; $0.arr = Fx.at(48) }
            ]
            j.legs[3].ride.otherWays = [self.way(52, 72, walk: 120)]
        }
        let a = l.otherWays(1)!, b = l.otherWays(3)!
        XCTAssertEqual(a.note, "Each still makes the next connection")
        XCTAssertEqual(a.badges.map(\.label), ["10"])
        XCTAssertTrue(a.onFoot)
        XCTAssertEqual(a.ways.map(\.title), ["12:12", "Walk 40 min"])
        XCTAssertEqual(a.ways[0].details, ["Bern → Olten", "6 min to spare", "also 12:18 (1 min to spare)"])
        XCTAssertEqual(b.note, "Each gets you there about as soon")
        XCTAssertEqual(b.ways[0].details, ["Bern → Olten", "2 min on foot", "there 13:12"])
        XCTAssertNil(timeline().otherWays(1))
    }

    private func change(
        _ seq: UInt32,
        _ name: String,
        arr: Int,
        dep: Int,
        spare: Int32,
        planned: Bool = false,
        walk: Int32 = 0
    ) -> Kante_V1_ChangeStop {
        .with { c in
            c.alight = Fx.call(seq, name, arr: Fx.at(arr))
            c.board = Fx.call(seq == 3 ? 1 : seq - 3, name, dep: Fx.at(dep))
            (c.spareS, c.planned, c.walkS) = (spare, planned, walk)
        }
    }

    func testTheLadderOfStopsForAChange() {
        func ladder(_ stops: [Kante_V1_ChangeStop], open: Bool = false) -> LadderItem? {
            let l = timeline { $0.legs[1].ride.changeStops = stops; $0.legs[1].ride.headsign = "Zürich HB" }
            for case .ladder(let x) in l.items(ctx(0), open: open ? [2] : []) { return x }
            return nil
        }
        func text(_ l: LadderItem?) -> [String] {
            (l?.rows ?? []).map {
                switch $0 {
                case .stop(let s): return "\(s.works ? "" : "no ")\(s.name) \(s.next) \(s.spare ?? "-")"
                case .passed(let name, let note): return "\(name) \(note)"
                case .fold(_, let t): return t
                }
            }
        }
        let a = change(3, "Burgdorf", arr: 20, dep: 30, spare: 600), b = change(
            5,
            "Olten",
            arr: 40,
            dep: 50,
            spare: 300,
            planned: true,
            walk: 300
        )
        let c = change(7, "Aarau", arr: 60, dep: 70, spare: 540), no = change(
            6,
            "Dulliken",
            arr: 55,
            dep: 52,
            spare: -180
        )
        XCTAssertNil(ladder([b]))
        XCTAssertEqual(text(ladder([a, b])), ["Burgdorf S3 12:30 10 min to spare", "Olten S3 12:50 5 min to spare"])
        XCTAssertEqual(text(ladder([a, b, c])), ["Olten S3 12:50 5 min to spare", "Also at Burgdorf, Aarau"])
        XCTAssertEqual(
            text(ladder([a, b, no, c], open: true)).suffix(3),
            ["no Dulliken S3 leaves first -", "Aarau S3 13:10 9 min to spare", "Fewer stops"]
        )
        XCTAssertEqual(ladder([a, b])?.tail, "IC 8 goes on to")
        XCTAssertEqual(ladder([a, b])?.tailName, "Zürich HB")
        // the rides beside it leave their ends to the ladder
        let l = timeline { $0.legs[1].ride.changeStops = [a, b] }
        XCTAssertNil(ride(l, 0, ctx(0)).alight)
        guard case .ladder = ride(l, 1, ctx(0)).board else { return XCTFail() }
        XCTAssertEqual(ride(l, 0, ctx(0)).parts[0].summary, "10 min", "up to the first stop of the ladder")
    }

    // MARK: The list

    func testARowOfTheList() {
        let r = timeline().row(ctx(0))
        XCTAssertEqual(
            [r.title, r.arrive, r.duration, r.changes],
            ["Leave in 4 min", "13:13", "1 h 09 min", "1 change"]
        )
        XCTAssertEqual(
            r.chain.items,
            [
                .walk(minutes: 5, over: false),
                .ride(timeline().rides[0].line),
                .walk(minutes: 5, over: false),
                .ride(timeline().rides[1].line)
            ]
        )
        XCTAssertEqual([r.board?.clock, r.board?.platform.title], ["12:10", "Platform 7"])
        XCTAssertNil(r.flag)
        XCTAssertFalse(r.gone)
        XCTAssertTrue(timeline().row(ctx(6)).gone)
        XCTAssertEqual(timeline().row(ctx(6)).title, "Left 2 min ago")
        XCTAssertEqual(timeline().row(ctx(-90)).title, "12:04")
        XCTAssertEqual([r.leave, r.state, r.boards], ["12:04", r.title, r.board.map(\.clock)], "the walk comes first")
        XCTAssertNil(timeline().row(ctx(-90)).state, "the times say it")
        XCTAssertEqual(timeline().row(ctx(12) { $0.onboard = true }).title, "On board")
        let off = timeline { $0.legs[1].ride.cancelled = true }.row(ctx(0))
        XCTAssertEqual(off.title, "Cancelled")
        let skipped = timeline { $0.legs[1].ride.to.skipped = true }.row(ctx(0))
        XCTAssertEqual(skipped.skipped, "No longer stops at Olten")
        XCTAssertTrue(skipped.spoken.contains("No longer stops at Olten"))
        XCTAssertFalse(skipped.cancelled)
        XCTAssertNil(r.skipped)
        XCTAssertNil(off.board)
        XCTAssertEqual(timeline(extraMin: 6).row(ctx(0)).flagText, "Tight connection")
        let missed = timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true }.row(ctx(0))
        XCTAssertEqual(missed.flagText, "Missed connection")
        XCTAssertTrue(r.canRecommend)
        XCTAssertFalse(off.canRecommend)
        XCTAssertFalse(skipped.canRecommend)
        XCTAssertFalse(missed.canRecommend)
        XCTAssertTrue(timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true }
            .isBroken(now: 0))
        let open = timeline { $0.outside.secs = 420 }
        XCTAssertNil(open.row(ctx(0)).outside)
        XCTAssertNotNil(open.row(ctx(0) { $0.lessOutside = true }).outside)
        XCTAssertNil(timeline().row(ctx(0) { $0.lessOutside = true }).outside, "nobody worked it out")
    }

    func testAChainKeepsLongWalksAndCutsTheRest() {
        let l = timeline { $0.alerts = [Fx.alert(.longWalk, leg: 4)] }
        XCTAssertEqual(l.chain(showLong: true).items.last, .walk(minutes: 3, over: true))
        XCTAssertEqual(l.chain().items.count, 4, "a walk of 3 minutes is left out")
        XCTAssertEqual(l.chain(limit: 2).more, 2)
        XCTAssertEqual(l.chain(limit: 3).more, 0, "no +1 in the place of the last")
    }

    func testWhatToDoFirst() {
        let a = timeline().firstAction(ctx(0))
        XCTAssertEqual([a.text, a.platform?.title], ["Leave in 4 min", "Platform 7"])
        XCTAssertEqual(a.state, .plain)
        let late = timeline { $0.legs[1].ride.from.dep += 180; $0.legs[1].ride.from.live = true }.firstAction(ctx(0))
        XCTAssertEqual(late.state, .late)
        XCTAssertEqual(late.late, 3)
        XCTAssertEqual(timeline().firstAction(ctx(12) { $0.onboard = true }).stop, "Olten")
        XCTAssertEqual(timeline().firstAction(ctx(6)).state, .gone, "the train is still to come")
        // the train has left, and they may be on it
        let on = [15, 30].map { timeline().firstAction(ctx($0)) }
        XCTAssertEqual(on.map(\.text), ["IC 8 Get off at Olten · 2 stops · 12:40", "IC 8 Next stop: Olten · 12:40"])
        XCTAssertNil(on[0].platform)
        XCTAssertEqual(timeline().firstAction(ctx(45)).state, .gone, "between the trains")
        XCTAssertFalse(timeline().hasEnded(now: Double(Fx.at(74))))
        XCTAssertTrue(timeline().hasEnded(now: Double(Fx.at(76))))
    }

    /// The page of a journey that does not run says so first, and it cannot be started.
    func testACancelledJourneyIsNotSetOutOn() {
        let off = timeline { $0.legs[3].ride.cancelled = true }
        let a = off.firstAction(ctx(0))
        XCTAssertEqual(a.text, "Cancelled")
        XCTAssertEqual(a.state, .cancelled)
        XCTAssertNil(a.platform)
        XCTAssertTrue(off.isCancelled(ctx(0)))
        XCTAssertFalse(
            off.isCancelled(ctx(12) { $0.onboard = true }),
            "on board the first train the rest is still the trip"
        )
        XCTAssertFalse(timeline().isCancelled(ctx(0)))
        XCTAssertTrue(off.row(ctx(0)).spoken.hasPrefix("Cancelled. "), off.row(ctx(0)).spoken)
        XCTAssertEqual(
            [0, 1].map { ride(off, $0, ctx(0)).isCancelled },
            [false, true],
            "the line of the one that does not run is grey"
        )
    }

    /// The first train is so late that the change is lost: the page says so first, before the journey is followed too, and does not count down to it.
    func testAJourneyWhoseChangeIsLostSaysSo() {
        let t = timeline { $0.legs[1].ride.to.arr = Fx.at(48); $0.legs[1].ride.to.live = true },
            a = t.firstAction(ctx(0))
        XCTAssertEqual(a.text, "Not enough time to change at Olten · S3 leaves 12:50")
        XCTAssertEqual(a.state, .lost)
        XCTAssertNil(a.platform)
        XCTAssertFalse(t.canBeMade(ctx(0)))
        XCTAssertFalse(t.isCancelled(ctx(0)), "it can still be started, from the menu")
        let row = t.row(ctx(0))
        XCTAssertEqual([row.title, row.flagText], ["12:04", "Missed connection"], "no \"Leave in 4 min\"")
        XCTAssertNil(row.state)
        XCTAssertFalse(row.gone)
        XCTAssertEqual(t.row(ctx(6)).title, "Left 2 min ago")
        XCTAssertEqual(
            t.firstAction(ctx(51)).text,
            "S3 Next stop: Aarau · 13:10",
            "both trains are behind the traveller, however they went on"
        )
        XCTAssertTrue(t.canBeMade(ctx(12) { $0.onboard = true }), "on board the rest is still the trip")
        XCTAssertEqual(t.firstAction(ctx(12) { $0.onboard = true }).stop, "Olten")
    }

    /// In the late first train the button leads back to the trip, not to a journey from the stop they have left.
    func testOnTheWayNoOtherJourneyIsOffered() {
        let late = timeline { $0.legs[1].ride.to.arr = Fx.at(48); $0.legs[1].ride.to.live = true }
        XCTAssertTrue(late.needsAnother(ctx(9), isFollowed: false))
        XCTAssertFalse(late.needsAnother(ctx(9), isFollowed: true), "followed already on the way to the stop")
        XCTAssertFalse(late.needsAnother(ctx(10), isFollowed: false), "it has left")
        XCTAssertTrue(late.canStart(ctx(10), isFollowed: false))
        let off = timeline { $0.legs[3].ride.cancelled = true }
        XCTAssertEqual(
            [9, 10].map { off.canStart(ctx($0), isFollowed: false) },
            [false, true],
            "on the way it is started to be planned again"
        )
        XCTAssertTrue(off.canStart(ctx(9), isFollowed: true))
        // a train that never came, or did not stop for them, has not taken them along
        let none = timeline { $0.legs[1].ride.cancelled = true },
            past = timeline { $0.legs[1].ride.from.skipped = true }
        for t in [none, past] { XCTAssertTrue(t.needsAnother(ctx(20), isFollowed: false)) }
        XCTAssertFalse(none.canStart(ctx(20), isFollowed: false))
        XCTAssertFalse(timeline().needsAnother(ctx(0), isFollowed: false))
    }

    /// The train that is left at the via is too late for the one after the stay.
    func testARideAfterTheViaThatIsLostSaysSo() {
        let stop = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 0, longitude: 0, kanteID: olten), stayS: 600)
        let t = timeline(via: stop, stays: [(leg: 3, s: 600)]) { $0.legs[1].ride.to.live = true }
        XCTAssertEqual(t.lostChange(now: ctx(0).now), 1, "10 min there and 5 to walk, with 10 between the trains")
        XCTAssertEqual(t.firstAction(ctx(0)).state, .lost)
        XCTAssertNil(timeline(via: JourneyVia(place: stop.place, stayS: 120)) { $0.legs[1].ride.to.live = true }
            .lostChange(now: ctx(0).now))
    }

    /// Zürich HB 41/42 to 14 as of 28 December 2026: 180 s between the trains (`room`, by the timetable), the engine's walk 180 s, the station's own way 191 s.
    /// - Parameters:
    ///   - first, second: what is heard of the trains, seconds late; nil: nothing
    ///   - engineS: nil: the engine has no walk for the change
    private func change(
        first: Int? = nil,
        second: Int? = nil,
        room: Int = 180,
        engineS: Int? = 180,
        stay: Int = 0,
        _ more: (inout Kante_V1_Journey) -> Void = { _ in }
    ) throws -> JourneyTimeline {
        var t = timeline(stays: [(leg: 3, s: stay)]) { j in
            (j.legs[3].ride.from.aimedDep, j.legs[3].ride.from.dep) = (Fx.at(40, room), Fx.at(40, room + (second ?? 0)))
            (j.legs[1].ride.to.live, j.legs[3].ride.from.live) = (first != nil, second != nil)
            j.legs[1].ride.to.arr = Fx.at(40, first ?? 0)
            (j.legs[2].walk.durationS, j.legs[2].walk.arr) = (Int32(engineS ?? 0), Fx.at(40, engineS ?? 0))
            more(&j)
            if engineS == nil { j.legs.remove(at: 2) }
        }
        if engineS != nil {
            var own = try XCTUnwrap(t.steps[2].walks.last)
            own.durationS = 191
            t.setWalk(own, part: 2)
        }
        (t.steps[2].walkS, t.steps[2].estimated) = (191, false)
        t.applyLiveTimes(now: 0)
        return t
    }
    /// The head, the row, the step and the list say the same.
    private func assertChange(
        _ t: JourneyTimeline,
        isMissed: Bool,
        _ s: Double,
        at c: SheetContext? = nil,
        _ what: String,
        line: UInt = #line
    ) {
        let c = c ?? ctx(0), step = walk(t, 1, c).spare
        XCTAssertEqual(t.spare(at: 2, now: c.now)?.seconds, s, what, line: line)
        XCTAssertEqual(t.lostChange(now: c.now), isMissed ? 1 : nil, what, line: line)
        XCTAssertEqual(t.canBeMade(c), !isMissed, what, line: line)
        XCTAssertEqual(t.row(c).flagText, isMissed ? "Missed connection" : "Tight connection", what, line: line)
        XCTAssertEqual(step?.level, isMissed ? .missed : .tight, what, line: line)
        XCTAssertEqual(step?.text.hasPrefix("Missed change"), isMissed, what, line: line)
    }

    /// The change still fits the engine's own walk, and only ours is some seconds longer: tight.
    func testAChangeAsItWasPlannedIsNotLost() throws {
        assertChange(try change(), isMissed: false, -11, "nothing heard")
        assertChange(try change(first: 0, second: 0), isMissed: false, -11, "both on time")
        assertChange(try change(first: 0), isMissed: false, -11, "one on time")
        assertChange(try change(first: 240, second: 240), isMissed: false, -11, "both as late")
        for s in [1, 5, 30, 59] {
            assertChange(try change(first: s), isMissed: false, -11 - Double(s), "the first some seconds late")
            assertChange(try change(second: -s), isMissed: false, -11 - Double(s), "the second some seconds early")
        }
        assertChange(try change(first: 5, engineS: 120), isMissed: false, -16, "175 s for the engine's walk of 120 s")
        assertChange(try change(first: 119, engineS: 120), isMissed: false, -130, "61 s for it")
        assertChange(try change(first: 120, engineS: 120), isMissed: true, -131, "60 s for it")
        assertChange(try change(first: 300, room: 480), isMissed: false, -11, "offered with the delay it had then")
        assertChange(
            try change(first: 179, engineS: 45),
            isMissed: false,
            -190,
            "a second between them, for a walk of 45 s"
        )
        assertChange(try change(first: 180, engineS: 45), isMissed: true, -191, "none")
        XCTAssertEqual(walk(try change(), 1, ctx(0)).spare?.text, "Tight connection")
        XCTAssertEqual(try change().firstAction(ctx(0)).state, .plain)
    }

    /// A minute less than the engine's own walk takes, or another platform.
    func testAChangeThatIsWorseThanPlannedIsLost() throws {
        assertChange(try change(first: 60), isMissed: true, -71, "the first a minute late")
        assertChange(try change(second: -60), isMissed: true, -71, "the second a minute early")
        assertChange(
            try change { $0.legs[3].ride.from.plannedLabel = "9" },
            isMissed: true,
            -11,
            "another platform to go to"
        )
        assertChange(
            try change { $0.legs[1].ride.to.plannedLabel = "9" },
            isMissed: true,
            -11,
            "another platform to come to"
        )
        assertChange(
            try change { $0.legs[3].ride.from.plannedLabel = "7A-C" },
            isMissed: false,
            -11,
            "another sector of the same one"
        )
        assertChange(try change(engineS: nil), isMissed: true, -11, "no walk of the engine's: our own counts")
    }

    /// Offered only as the second train was late, which then makes up time: more time than by the timetable, and still not enough.
    func testAChangeOfferedByADelayIsLostWithIt() throws {
        XCTAssertNil(try change(second: 480, room: -120).lostChange(now: ctx(0).now), "as it was offered")
        assertChange(try change(second: 180, room: -120), isMissed: true, -131, "a minute for a walk of three")
    }

    /// Four minutes from the platform on another way, a minute before the train leaves: whatever is heard of the trains.
    func testAChangeIsLostToWhoIsTooFarAway() throws {
        for heard in [nil, 0] {
            var t = try change(first: heard, second: heard)
            let c = ctx(42)
            t.steps[2].reroute = .init(eta: c.now + 240, sPerM: 0.75)
            XCTAssertEqual(t.spare(at: 2, now: c.now)?.seconds, -180)
            XCTAssertEqual(t.spare(at: 2, now: c.now)?.level, .missed)
            XCTAssertEqual(t.lostChange(now: c.now), 1)
        }
    }

    /// The stay at the via the change walks to: as planned it is tight; whoever gets there late has too little time.
    func testAStayAtAChangeThatBeginsLateLosesIt() throws {
        let stop = JourneyVia(
            place: JourneyEnd(title: "Olten", latitude: 0, longitude: 0, kanteID: "st:other"),
            stayS: 600
        )
        var t = try change(room: 780, stay: 600) { $0.legs[3].ride.from.quay.stationID = "st:other" }
        t.via = stop
        t.applyLiveTimes(now: 0)
        XCTAssertEqual(t.spare(at: 2, now: 0)?.level, .tight)
        // not there yet, on the way to it or still on the train: as late as it is by now
        for (step, minute, s) in [(2, 47, -240.0), (1, 43, -180)] {
            var late = t
            late.steps[step].seen = Double(Fx.at(minute))
            late.applyLiveTimes(now: 0)
            XCTAssertEqual(late.spare(at: 2, now: 0)?.seconds ?? 0, s, accuracy: 12, "step \(step)")
            XCTAssertEqual(late.spare(at: 2, now: 0)?.level, .missed, "step \(step)")
        }
        t.steps[2].got = .init(at: Double(Fx.at(45)), coordinate: north(5200))
        XCTAssertEqual(t.spare(at: 2, now: 0)?.seconds, -120)
        XCTAssertEqual(t.spare(at: 2, now: 0)?.level, .missed)
        var short = try change(stay: 600) { $0.legs[3].ride.from.quay.stationID = "st:other" }
        short.via = stop
        XCTAssertEqual(short.spare(at: 2, now: 0)?.level, .missed, "the timetable has no time for the stay")
    }

    /// A train leaves out the stop where the traveller gets on or off.
    func testAJourneyWhoseTrainLeavesOutAStopSaysSo() {
        let off = timeline { $0.legs[3].ride.to.skipped = true }, on = timeline { $0.legs[1].ride.from.skipped = true }
        XCTAssertEqual(
            [off, on].map { $0.firstAction(ctx(0)).text },
            ["S3 no longer stops at Aarau", "IC 8 no longer stops at Bern"]
        )
        for t in [off, on] {
            XCTAssertEqual(t.firstAction(ctx(0)).state, .lost)
            XCTAssertFalse(t.canBeMade(ctx(0)))
            XCTAssertFalse(t.isCancelled(ctx(0)))
            XCTAssertEqual(t.row(ctx(0)).title, "12:04")
            XCTAssertNotNil(t.row(ctx(0)).skipped)
        }
        XCTAssertEqual(on.firstAction(ctx(0) { $0.riding = [0] }).state, .plain, "they are on it")
        let both = timeline { $0.legs[1].ride.from.skipped = true; $0.legs[3].ride.cancelled = true }
        XCTAssertEqual(both.firstAction(ctx(0)).text, "Cancelled", "the worst first")
    }

    /// Cancelled already as it was planned, and a newer live answer says that it runs: that one counts, everywhere.
    func testARideThatRunsAfterAllIsNotCancelled() {
        var t = timeline { $0.legs[1].ride.cancelled = true }
        XCTAssertTrue(t.isCancelled(ctx(0)))
        var news = LiveNews(t.rides)
        func hear(_ off: Bool) {
            let leg = t.rides[0].legs[0]
            t.hear(
                .with { ($0.tripID, $0.serviceDate, $0.line, $0.calls, $0.cancelled) = (
                    leg.tripID,
                    leg.serviceDate,
                    leg.line,
                    [leg.from, leg.to],
                    off
                ) },
                ride: 0,
                leg: 0,
                at: Date(timeIntervalSince1970: ctx(0).now)
            )
        }
        hear(true)
        XCTAssertEqual(t.rides[0].trouble(), .cancelled)
        hear(false)
        XCTAssertNil(t.rides[0].trouble())
        XCTAssertFalse(t.isCancelled(ctx(0)))
        XCTAssertFalse(t.row(ctx(0)).cancelled)
        XCTAssertEqual(t.firstAction(ctx(0)).state, .plain)
        XCTAssertEqual(news.changes(t.rides, now: Date(timeIntervalSince1970: ctx(0).now)), [])
        hear(true)
        XCTAssertEqual(news.changes(t.rides, now: Date(timeIntervalSince1970: ctx(0).now)).count, 1, "and again")
    }

    /// Tight is not lost: "Leave in", and Start.
    func testATightChangeThatCanBeMadeKeepsTheJourney() {
        let t = timeline { $0.legs[1].ride.to.arr = Fx.at(44); $0.legs[1].ride.to.live = true }
        XCTAssertEqual(t.row(ctx(0)).flagText, "Tight connection")
        XCTAssertTrue(t.canBeMade(ctx(0)))
        XCTAssertEqual([t.firstAction(ctx(0)).text, t.row(ctx(0)).title], ["Leave in 4 min", "Leave in 4 min"])
        XCTAssertNotNil(t.row(ctx(0)).state)
        XCTAssertTrue(timeline(extraMin: 8).canBeMade(ctx(0)), "less than the extra change time of Settings")
    }

    /// Its button leads to the next journey of the list that can be made.
    func testWhatIsTakenInsteadOfACancelledJourney() {
        func j(_ id: String, _ dep: Int, _ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> JourneyTimeline {
            var a = Fx.direct(id, dep: dep)
            change(&a)
            return JourneyTimeline(Journey(SaidStandIn.said(a)), destination: "Home", extraMin: 0)
        }
        let off = j("off", 10) { $0.legs[1].ride.cancelled = true }
        let list = [
            j("left", 1),
            off,
            j("off too", 15) { $0.legs[1].ride.cancelled = true },
            j("skipped", 18) { $0.legs[1].ride.to.skipped = true },
            j("runs", 20),
            j("later", 40)
        ]
        let next = JourneyListModel.next(list, insteadOf: "off", ctx(5))
        XCTAssertEqual(next?.id, "runs")
        XCTAssertEqual(next?.clock, list[4].row(ctx(5)).leave, "as the list has it")
        XCTAssertEqual(JourneyListModel.next(list, insteadOf: "off", ctx(19))?.id, "later")
        XCTAssertNil(JourneyListModel.next(list, insteadOf: "off", ctx(50)))
        XCTAssertNil(JourneyListModel.next([off], insteadOf: "off", ctx(5)))
        // one before it is taken only where there is none after it, and then the last
        let early = [j("first", 6), j("before", 8), off]
        XCTAssertEqual(JourneyListModel.next(early + [j("runs", 20)], insteadOf: "off", ctx(0))?.id, "runs")
        XCTAssertEqual(JourneyListModel.next(early, insteadOf: "off", ctx(0))?.id, "before")
        // to be there by a time: what is later than that comes last
        XCTAssertEqual(
            JourneyListModel.next(early + [j("runs", 20)], insteadOf: "off", by: off.end, ctx(0))?.id,
            "before"
        )
        XCTAssertEqual(JourneyListModel.next([off, j("runs", 20)], insteadOf: "off", by: off.end, ctx(0))?.id, "runs")
        // another day
        let morning = j("morning", 17 * 60)
        XCTAssertEqual(
            JourneyListModel.next([off, morning], insteadOf: "off", ctx(5))?.clock,
            "\(morning.row(ctx(5)).leave) tomorrow"
        )
        // with an add-on's way before it, it is too late for the first
        XCTAssertEqual(
            JourneyListModel.next(list, insteadOf: "off", spans: ["runs": TripSpan(start: Double(Fx.at(2)))], ctx(5))?
                .id,
            "later"
        )
    }

    func testWhatIsSaidOnceTheJourneysAreThere() {
        func j(_ dep: Int, _ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> JourneyTimeline {
            var a = Fx.direct("\(dep)", dep: dep)
            change(&a)
            return JourneyTimeline(Journey(SaidStandIn.said(a)), destination: "Home", extraMin: 0)
        }
        func leave(_ t: JourneyTimeline) -> String {
            t.row(ctx(0)).leave
        }
        let left = j(1), off = j(20) { $0.legs[1].ride.cancelled = true }, runs = j(30), morning = j(17 * 60)
        XCTAssertNil(JourneyListModel.found([], ctx(10)))
        XCTAssertEqual(JourneyListModel.found([runs], ctx(10)), "1 journey found, at \(leave(runs))")
        XCTAssertEqual(
            JourneyListModel.found([left, off, runs], ctx(10)),
            "3 journeys found, the first at \(leave(runs))",
            "of those that can be made"
        )
        XCTAssertEqual(JourneyListModel.found([left, off], ctx(10)), "2 journeys found, the first at \(leave(left))")
        XCTAssertEqual(JourneyListModel.found([morning], ctx(10)), "1 journey found, at \(leave(morning)) tomorrow")
        XCTAssertEqual([1, 4].map(JourneyListModel.added), ["1 more journey", "4 more journeys"])
    }

    /// Heard as cancelled, and then the signal goes: it stays cancelled until something newer is heard.
    func testACancellationStaysWithoutASignal() {
        var t = timeline()
        let later = ctx(30) // (an answer counts as today's truth for 100 s)
        func hear(cancelled: Bool, at: UInt32) {
            t.hear(
                t.toAsk(now: Double(at)).map { a in
                    .with { ($0.tripID, $0.serviceDate, $0.cancelled) = (a.trip, a.date, cancelled) }
                },
                at: Double(at)
            )
        }
        hear(cancelled: true, at: Fx.at(0))
        for c in [ctx(0), later] {
            XCTAssertTrue(t.isCancelled(c))
            XCTAssertFalse(t.canBeMade(c))
            XCTAssertEqual(t.firstAction(c).state, .cancelled)
            XCTAssertEqual(t.row(c).title, "Cancelled")
            XCTAssertEqual(ride(t, 0, c).trouble, "Cancelled")
        }
        t.hear(nil, at: Double(Fx.at(1)))
        XCTAssertTrue(t.isCancelled(later), "no answer is none")
        hear(cancelled: false, at: Fx.at(2))
        XCTAssertFalse(t.isCancelled(ctx(2)))
    }

    func testTheHeadSaysWhichDayItIs() {
        XCTAssertNil(timeline().head(ctx(0)).day, "today")
        XCTAssertEqual(timeline().head(ctx(-24 * 60)).day, "Tomorrow")
        XCTAssertEqual(timeline().head(ctx(-24 * 60)).times, "12:04 – 13:13")
    }

    /// Without a walk before it the journey starts when its first ride leaves as things are now.
    func testALateFirstRideMovesTheStart() {
        var j = api { $0.legs.removeFirst() }
        j.dep = Fx.at(10)
        j.legs[0].ride.from.aimedDep = Fx.at(10)
        j.legs[0].ride.from.dep = Fx.at(15)
        j.legs[0].ride.from.live = true
        let l = JourneyTimeline(Journey(j), destination: "Home")
        XCTAssertEqual(l.start, Double(Fx.at(15)))
        let row = l.row(ctx(0))
        XCTAssertEqual([row.leave, row.title, row.duration], ["12:15", "Leaves in 15 min", "58 min"])
        XCTAssertEqual(l.head(ctx(0)).times, "12:15 – 13:13")
    }

    func testDaysAndWaysToMeetInTheList() {
        let a = timeline(), later = JourneyTimeline(Journey(Fx.direct("b", dep: 13 * 60)), destination: "Home")
        let m = Meeting(
            stop: "Olten",
            at: 0,
            until: 0,
            tripID: "x",
            seq: 1,
            mineStart: 0,
            mineEnd: 0,
            theirsStart: 0,
            togetherS: 4320,
            extraS: 840,
            offered: false
        )
        XCTAssertEqual(m.text, "1 h 12 min together · +14 min")
        let c = ctx(0)
        XCTAssertEqual(JourneyListModel.rows([a, later], c).rows.map(\.day), [nil, "Tomorrow"])
        XCTAssertEqual(JourneyListModel.rows([a, later], meetings: ["b": m], c).hidden, 1)
        XCTAssertEqual(JourneyListModel.rows([a, later], meetings: ["b": m], open: "b", c).hidden, 0)
        XCTAssertEqual(JourneyListModel.rows([a, later], meetings: ["b": m], all: true, c).rows.count, 2)
    }

    func testTheEndOfTheTimetable() {
        let noon = Date(kante: Fx.noon)
        XCTAssertEqual(
            JourneyListModel.timetableEnd(last: noon, validTo: "2026-12-08", now: noon),
            "No later journeys: the timetable ends on today."
        )
        XCTAssertNil(JourneyListModel.timetableEnd(last: noon, validTo: "2026-12-12", now: noon))
        XCTAssertEqual(
            JourneyListModel.notCovered(
                asked: noon.addingTimeInterval(86400),
                validFrom: "",
                validTo: "2026-12-08",
                now: noon
            ),
            "The timetable for tomorrow isn't available yet — it covers trips until today."
        )
        XCTAssertEqual(
            JourneyListModel.notCovered(asked: noon, validFrom: "2026-12-09", validTo: "2027-12-08", now: noon),
            "The timetable for today isn't available — it covers trips from tomorrow."
        )
    }
}
