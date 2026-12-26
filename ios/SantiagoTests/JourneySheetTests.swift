// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the sheet and the list say (src/app/sheet-content.ts).
final class JourneySheetTests: XCTestCase {
    private let bern = "st:Parentch:1:sloid:7000", olten = "st:Parentch:1:sloid:218", aarau = "st:Parentch:1:sloid:2113", zurich = "st:Parentch:1:sloid:3000"
    private func north(_ metres: Double) -> CLLocationCoordinate2D { .init(latitude: 46.95 + metres / 111_195, longitude: 7.44) }
    private func ctx(_ minute: Int, _ change: (inout SheetContext) -> Void = { _ in }) -> SheetContext {
        var c = SheetContext(now: Double(Fx.at(minute)))
        change(&c)
        return c
    }

    /// Walk, IC 12:10 Bern–Olten 12:40 by Burgdorf, change, S3 12:50 Olten–Aarau 13:10, walk.
    private func api(_ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> Kante_V1_Journey {
        var j = Fx.journey("two", [
            Fx.walk(.access, dep: Fx.at(4), arr: Fx.at(9), from: north(0), to: north(400)),
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", id: bern, label: "7", sectors: "A-D", dep: Fx.at(10), pos: north(400)),
                    to: Fx.call(5, "Olten", id: olten, label: "4", arr: Fx.at(40), pos: north(5000)),
                    via: [Fx.call(3, "Burgdorf", id: "st:b", arr: Fx.at(20), dep: Fx.at(21), pos: north(2000))]),
            Fx.walk(.transfer, dep: Fx.at(40), arr: Fx.at(45), from: north(5000), to: north(5200)),
            Fx.ride("s3", line: Fx.s3, headsign: "Aarau", from: Fx.call(2, "Olten", id: olten, label: "7", dep: Fx.at(50), pos: north(5200)),
                    to: Fx.call(6, "Aarau", id: aarau, label: "1", arr: Fx.at(70), pos: north(9000))),
            Fx.walk(.egress, dep: Fx.at(70), arr: Fx.at(73), from: north(9000), to: north(9300)),
        ])
        change(&j)
        return j
    }
    private func timeline(via: JourneyVia? = nil, extraMin: Int = 0, _ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> JourneyTimeline {
        JourneyTimeline(Journey(api(change)), destination: "Home", via: via, extraMin: extraMin)
    }
    private func names(_ items: [SheetItem]) -> [String] {
        items.map {
            switch $0 {
            case .place(let p): return "\(p.kind) \(p.clock) \(p.name)"
            case .walk(let w): return "\(w.lead) \(w.target)"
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
        XCTAssertEqual(names(timeline().items(ctx(0))), ["from 12:04 Your location", "Walk to Platform 7", "IC 8", "Change to Platform 7", "S3", "Walk to Home", "to 13:13 Home"])
        XCTAssertEqual(timeline().head(ctx(0)).times, "12:04 – 13:13")
        XCTAssertEqual(timeline().head(ctx(0)).summary, "1 h 09 min · 1 change")
    }

    /// Bern 04:35:50 – Zürich HB 06:06:10 is 1 h 30 min 20 s; beside "04:35 – 06:06" it says 1 h 31 min.
    func testALengthAddsUpWithTheTimesBesideIt() {
        let from = Double(Fx.at(0)), t = JourneyTimeline(Journey(Fx.direct("a", dep: 0, mins: 91)), destination: "Home", extraMin: 0)
        XCTAssertEqual(SwissTime.shortDuration(from: from + 50, to: from + 91 * 60 + 10), "1 h 31 min")
        XCTAssertEqual(SwissTime.shortDuration(from: from + 10, to: from + 62 * 60 + 50), "1 h 02 min", "nor a minute too many")
        XCTAssertEqual(SwissTime.shortDuration(from: from + 10, to: from + 50), "< 1 min")
        XCTAssertEqual([SwissTime.shownSeconds(from: from + 10, to: from + 50), SwissTime.shownSeconds(from: from + 50, to: from + 91 * 60 + 10)], [40, 91 * 60], "the tabs over the list too")
        var c = ctx(0)
        c.span = TripSpan(start: from + 50, end: from + 91 * 60 + 10)
        XCTAssertEqual([t.head(c).times, t.head(c).summary, t.row(c).duration], ["12:00 – 13:31", "1 h 31 min · Direct", "1 h 31 min"])
    }

    /// The engine's walk to another platform is the journey's own then, which the map draws; what it was planned with stays known.
    func testTheEnginesWalkIsOnTheMapsJourneyToo() throws {
        var t = timeline(), watch = WalkWatch(t)
        let walk = Kante_V1_Walk.with { $0.durationS = 420; $0.distanceM = 500; $0.geometry = Polyline.encode([north(5000), north(5100), north(5300)]) }
        let change = try XCTUnwrap(t.steps.firstIndex { $0.kind == .change }), planned = try XCTUnwrap(t.journey.parts[2].walk)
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

    /// Over midnight, and in the nights when the clocks change: the time that really passes.
    func testALengthOverMidnightAndTheChangeOfTheClocks() throws {
        func length(_ from: String, _ to: String) throws -> String {
            func at(_ s: String) throws -> Double { try XCTUnwrap(try? Date(s, strategy: .iso8601)).timeIntervalSince1970 }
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
        guard case .aboard(let since) = ride(timeline(), 0, ctx(12) { $0.onboard = true }).board else { return XCTFail() }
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
        XCTAssertEqual([tight.spare?.text, tight.spare?.note], ["5 min to spare", "less than your 8 min extra change time"])
        let missed = walk(timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true }, 1, ctx(0))
        XCTAssertEqual(missed.spare?.text, "Missed change — 2 min too late")
        let long = timeline { $0.alerts = [Fx.alert(.longWalk, leg: 0)] }
        XCTAssertEqual(walk(long, 0, ctx(0)).overMaximum?.text, "Longer than your maximum walk")
        XCTAssertNil(walk(long, 2, ctx(0)).overMaximum)
    }

    func testAChangeAtTheSamePlatform() {
        let l = JourneyTimeline(Journey(Fx.journey("same", [
            Fx.ride("a", line: Fx.ic, headsign: "x", from: Fx.call(1, "Bern", id: bern, label: "3", dep: Fx.at(0)), to: Fx.call(2, "Olten", id: olten, label: "4", arr: Fx.at(20), pos: north(0))),
            Fx.ride("b", line: Fx.s3, headsign: "y", from: Fx.call(1, "Olten", id: olten, label: "4", dep: Fx.at(25), pos: north(0)), to: Fx.call(2, "Aarau", arr: Fx.at(40))),
        ])), destination: "Aarau")
        let w = walk(l, 0, ctx(0))
        XCTAssertTrue(w.samePlatform)
        XCTAssertEqual([w.lead, w.spare?.text], ["Change at the same platform", "5 min to spare"])
        XCTAssertEqual(names(l.items(ctx(0))), ["IC 8", "Change at the same platform ", "S3"], "no walk to or from it: no places")
    }

    func testAChangeWithoutAWalkSaysBothPlatforms() {
        let l = JourneyTimeline(Journey(Fx.journey("across", [
            Fx.ride("a", line: Fx.ic, headsign: "x", from: Fx.call(1, "Bern", id: bern, label: "3", dep: Fx.at(0)), to: Fx.call(2, "Olten", id: olten, label: "4", arr: Fx.at(20), pos: north(0))),
            Fx.ride("b", line: Fx.s3, headsign: "y", from: Fx.call(1, "Olten", id: olten, label: "5", dep: Fx.at(25), pos: north(0)), to: Fx.call(2, "Aarau", arr: Fx.at(40))),
        ])), destination: "Aarau")
        let w = walk(l, 0, ctx(0))
        XCTAssertEqual(w.meta.first, "Platform 4 → 5")
        XCTAssertTrue(w.spoken.contains(", Platform 4 to Platform 5"), w.spoken)
    }

    func testTheViaHasItsOwnRow() {
        let stop = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 0, longitude: 0, kanteID: olten), stayS: 120)
        let items = timeline(via: stop).items(ctx(0))
        XCTAssertEqual(names(items)[3], "via 12:40 Olten")
        if case .place(let p) = items[3] { XCTAssertEqual(p.note, "Via · stay at least 2 min") }
        let through = JourneyVia(place: JourneyEnd(title: "Burgdorf", latitude: 0, longitude: 0, kanteID: "st:b"), stayS: 0)
        XCTAssertEqual(ride(timeline(via: through), 0, ctx(0)).notes.map { [$0.text, $0.name, $0.time] }, [["Via", "Burgdorf", "12:20"]])
        let gone = JourneyVia(place: JourneyEnd(title: "Thun", latitude: 0, longitude: 0, kanteID: "st:t"), stayS: 0)
        XCTAssertEqual(timeline(via: gone).notices().map(\.text), ["No longer goes through"])
    }

    func testStayingOnBoardAsAnotherLine() {
        let l = JourneyTimeline(Journey(Fx.journey("on", [
            Fx.ride("a", line: Fx.ic, headsign: "Olten", from: Fx.call(1, "Bern", id: bern, dep: Fx.at(0)), to: Fx.call(3, "Olten", id: olten, arr: Fx.at(20)), via: [Fx.call(2, "Burgdorf", arr: Fx.at(9), dep: Fx.at(10))]),
            Fx.ride("b", line: Fx.s3, headsign: "Zürich", from: Fx.call(1, "Olten", id: olten, dep: Fx.at(25)), to: Fx.call(2, "Zürich HB", id: zurich, arr: Fx.at(50)), stay: true),
        ])), destination: "x")
        let r = ride(l, 0, ctx(0))
        XCTAssertEqual(r.parts.map(\.summary), ["2 stops · 20 min", "Non-stop · 25 min"])
        XCTAssertEqual([r.parts[1].line.label, r.parts[1].headsign, r.parts[1].turn?.stop, r.parts[1].turn?.text], ["S3", "Zürich", "Olten", "at"])
    }

    func testATrainThatDivides() {
        let l = JourneyTimeline(Journey(Fx.journey("split", [
            Fx.ride("a", line: Fx.line("RE1", category: "RE", mode: .rail), headsign: "Zweisimmen | Brig", from: Fx.call(1, "Bern", id: bern, dep: Fx.at(0)), to: Fx.call(3, "Spiez", id: olten, arr: Fx.at(20))),
            Fx.ride("b", line: Fx.line("RE1", category: "RE", mode: .rail), headsign: "Brig", from: Fx.call(1, "Spiez", id: olten, dep: Fx.at(25)), to: Fx.call(2, "Visp", id: zurich, arr: Fx.at(50)), stay: true),
        ])), destination: "x")
        XCTAssertEqual(ride(l, 0, ctx(0)).split?.text, "Board the section for Brig. Train splits at Spiez.")
        XCTAssertEqual(ride(l, 0, ctx(0) { $0.firstUnboarded = 1 }).split?.text, "Stay in the section for Brig. Train splits at Spiez.")
        XCTAssertEqual(ride(l, 0, ctx(0)).parts[1].turn?.text, "Train splits at")
    }

    // MARK: Other ways, other stops

    private func way(_ dep: Int, _ arr: Int, walk: Int32 = 0) -> Kante_V1_OtherWay {
        .with { w in
            (w.dep, w.arr, w.walkS) = (Fx.at(dep), Fx.at(arr), walk)
            w.ride = .with { $0.line = Fx.line("10", category: "B", mode: .bus); $0.headsign = "Ostermundigen"; $0.board = Fx.call(1, "Bern"); $0.alight = Fx.call(2, "Olten") }
        }
    }

    func testOtherWaysOfARideTogether() {
        let l = timeline { j in
            j.legs[1].ride.otherWays = [self.way(12, 44), self.way(18, 49), .with { $0.walkS = 2400; $0.arr = Fx.at(48) }]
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

    private func change(_ seq: UInt32, _ name: String, arr: Int, dep: Int, spare: Int32, planned: Bool = false, walk: Int32 = 0) -> Kante_V1_ChangeStop {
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
        let a = change(3, "Burgdorf", arr: 20, dep: 30, spare: 600), b = change(5, "Olten", arr: 40, dep: 50, spare: 300, planned: true, walk: 300)
        let c = change(7, "Aarau", arr: 60, dep: 70, spare: 540), no = change(6, "Dulliken", arr: 55, dep: 52, spare: -180)
        XCTAssertNil(ladder([b]))
        XCTAssertEqual(text(ladder([a, b])), ["Burgdorf S3 12:30 10 min to spare", "Olten S3 12:50 5 min to spare"])
        XCTAssertEqual(text(ladder([a, b, c])), ["Olten S3 12:50 5 min to spare", "Also at Burgdorf, Aarau"])
        XCTAssertEqual(text(ladder([a, b, no, c], open: true)).suffix(3), ["no Dulliken S3 leaves first -", "Aarau S3 13:10 9 min to spare", "Fewer stops"])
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
        XCTAssertEqual([r.title, r.arrive, r.duration, r.changes], ["Leave in 4 min", "13:13", "1 h 09 min", "1 change"])
        XCTAssertEqual(r.chain.items, [.walk(minutes: 5, over: false), .ride(timeline().rides[0].line), .walk(minutes: 5, over: false), .ride(timeline().rides[1].line)])
        XCTAssertEqual([r.board?.clock, r.board?.platform.title], ["12:10", "Platform 7"])
        XCTAssertNil(r.flag)
        XCTAssertFalse(r.gone)
        XCTAssertTrue(timeline().row(ctx(6)).gone)
        XCTAssertEqual(timeline().row(ctx(6)).title, "Left 2 min ago")
        XCTAssertEqual(timeline().row(ctx(-90)).title, "12:04")
        XCTAssertEqual(r.leave, "12:04", "the walk comes first")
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
        XCTAssertEqual(timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true }.row(ctx(0)).flagText, "Missed connection")
        XCTAssertTrue(timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true }.isBroken(now: 0))
        XCTAssertNotNil(timeline().row(ctx(0) { $0.lessOutside = true }).outside)
    }

    func testAChainKeepsLongWalksAndCutsTheRest() {
        let l = timeline { $0.alerts = [Fx.alert(.longWalk, leg: 4)] }
        XCTAssertEqual(l.chain(showLong: true).items.last, .walk(minutes: 3, over: true))
        XCTAssertEqual(l.chain().items.count, 4, "a walk of 3 minutes is left out")
        XCTAssertEqual(l.chain(limit: 2).more, 2)
        XCTAssertEqual(l.chain(limit: 3).more, 0, "no +1 in the place of the last")
    }

    /// Before Start, without a position.
    private func headline(_ t: JourneyTimeline, _ c: SheetContext) -> Guidance? { TripFollower(t).headline(c) }

    /// By the timetable alone the head says when to leave, and on a ride under way where to get off.
    func testTheHeadOfAJourneyUnderWay() {
        XCTAssertNil(headline(timeline(), ctx(0)))
        XCTAssertEqual(headline(timeline(), ctx(12))?.title, "Get off at Olten")
        XCTAssertNil(headline(timeline(), ctx(12) { $0.onboard = true }))
    }

    func testWhatToDoFirst() {
        let a = timeline().firstAction(ctx(0))
        XCTAssertEqual([a.text, a.platform?.title], ["Leave in 4 min", "Platform 7"])
        XCTAssertEqual(a.state, .plain)
        let late = timeline { $0.legs[1].ride.from.dep += 180; $0.legs[1].ride.from.live = true }.firstAction(ctx(0))
        XCTAssertEqual(late.state, .late)
        XCTAssertEqual(late.late, 3)
        XCTAssertEqual(timeline().firstAction(ctx(12) { $0.onboard = true }).stop, "Olten")
        XCTAssertEqual(timeline().firstAction(ctx(30)).state, .gone)
        XCTAssertFalse(timeline().hasEnded(now: Double(Fx.at(74))))
        XCTAssertTrue(timeline().hasEnded(now: Double(Fx.at(76))))
    }

    /// The page of a journey that does not run says so first, and it cannot be started.
    func testACancelledJourneyIsNotSetOutOn() {
        let off = timeline { $0.legs[3].ride.cancelled = true }
        XCTAssertEqual(headline(off, ctx(0))?.title, "S3 is cancelled")
        XCTAssertNil(headline(off, ctx(12) { $0.onboard = true }))
        XCTAssertTrue(off.isCancelled(ctx(0)))
        XCTAssertFalse(off.isCancelled(ctx(12) { $0.onboard = true }), "on board the first train the rest is still the trip")
        XCTAssertFalse(timeline().isCancelled(ctx(0)))
        XCTAssertTrue(off.row(ctx(0)).spoken.hasPrefix("Cancelled. "), off.row(ctx(0)).spoken)
    }

    /// The first train is so late that the change is lost: the page says so first, before the journey is followed too, and does not count down to it.
    func testAJourneyWhoseChangeIsLostSaysSo() {
        let t = timeline { $0.legs[1].ride.to.arr = Fx.at(48); $0.legs[1].ride.to.live = true }, g = headline(t, ctx(0))
        XCTAssertEqual(g?.title, "Not enough time to change at Olten")
        XCTAssertEqual(g?.departure, .leaves(Double(Fx.at(50))))
        XCTAssertFalse(t.canBeMade(ctx(0)))
        XCTAssertFalse(t.isCancelled(ctx(0)), "it can still be started, from the menu")
        let row = t.row(ctx(0))
        XCTAssertEqual([row.title, row.flagText], ["12:04", "Missed connection"], "no \"Leave in 4 min\"")
        XCTAssertFalse(row.gone)
        XCTAssertEqual(t.row(ctx(6)).title, "Left 2 min ago")
        XCTAssertEqual(t.firstAction(ctx(51)).state, .gone, "both trains are behind the traveller, however they went on")
        XCTAssertTrue(t.canBeMade(ctx(12) { $0.onboard = true }), "on board the rest is still the trip")
        XCTAssertEqual(t.firstAction(ctx(12) { $0.onboard = true }).stop, "Olten")
    }

    /// In the late first train the button leads back to the trip, not to a journey from the stop they have left.
    func testOnTheWayNoOtherJourneyIsOffered() {
        let late = timeline { $0.legs[1].ride.to.arr = Fx.at(48); $0.legs[1].ride.to.live = true }
        XCTAssertTrue(late.needsAnother(ctx(9), isFollowed: false))
        XCTAssertFalse(late.needsAnother(ctx(9), isFollowed: true), "followed already on the way to the stop")
        XCTAssertFalse(late.needsAnother(ctx(10), isFollowed: false), "it has left")
        XCTAssertEqual([0, 9, 10, 90].map { late.offersStart(ctx($0), isFollowed: false) }, [false, false, true, false], "nor from the list, by a long press")
        XCTAssertTrue(timeline().offersStart(ctx(0), isFollowed: false))
        XCTAssertTrue(late.canStart(ctx(10), isFollowed: false))
        let off = timeline { $0.legs[3].ride.cancelled = true }
        XCTAssertEqual([9, 10].map { off.canStart(ctx($0), isFollowed: false) }, [false, true], "on the way it is started to be planned again")
        XCTAssertTrue(off.canStart(ctx(9), isFollowed: true))
        // a train that never came, or did not stop for them, has not taken them along
        let none = timeline { $0.legs[1].ride.cancelled = true }, past = timeline { $0.legs[1].ride.from.skipped = true }
        for t in [none, past] { XCTAssertTrue(t.needsAnother(ctx(20), isFollowed: false)) }
        XCTAssertFalse(none.canStart(ctx(20), isFollowed: false))
        XCTAssertFalse(timeline().needsAnother(ctx(0), isFollowed: false))
    }

    /// The train that is left at the via is too late for the one after the stay.
    func testARideAfterTheViaThatIsLostSaysSo() {
        let stop = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 0, longitude: 0, kanteID: olten), stayS: 600)
        let t = timeline(via: stop) { $0.legs[1].ride.to.live = true }
        XCTAssertEqual(t.lostChange(now: ctx(0).now), 1, "10 min there and 5 to walk, with 10 between the trains")
        XCTAssertEqual(headline(t, ctx(0))?.action, .noTime)
        XCTAssertNil(timeline(via: JourneyVia(place: stop.place, stayS: 120)) { $0.legs[1].ride.to.live = true }.lostChange(now: ctx(0).now))
    }

    /// The engine offered the change: only what is heard of one of its trains takes it away, as while the trip is followed.
    func testAChangeIsNotLostByTheTimetableAlone() {
        let short = timeline { $0.legs[3].ride.from.dep = Fx.at(43) }
        XCTAssertNil(short.lostChange(now: ctx(0).now))
        XCTAssertTrue(short.canBeMade(ctx(0)))
        XCTAssertNil(headline(short, ctx(0)))
        // the row and the step say the same as the head
        XCTAssertEqual([short.row(ctx(0)).title, short.row(ctx(0)).flagText], ["Leave in 4 min", "Tight connection"])
        let line = walk(short, 1, ctx(0)).spare
        XCTAssertEqual(line?.level, .tight)
        XCTAssertEqual(line?.text, "Tight connection")
        let heard = [timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[1].ride.to.live = true }, timeline { $0.legs[3].ride.from.dep = Fx.at(43); $0.legs[3].ride.from.live = true }]
        XCTAssertEqual(heard.map { $0.lostChange(now: ctx(0).now) }, [1, 1], "of the train they come with, or of the one they change to")
    }

    /// A train leaves out the stop where the traveller gets on or off.
    func testAJourneyWhoseTrainLeavesOutAStopSaysSo() {
        let off = timeline { $0.legs[3].ride.to.skipped = true }, on = timeline { $0.legs[1].ride.from.skipped = true }
        XCTAssertEqual([off, on].map { headline($0, ctx(0))?.title }, ["S3 no longer stops at Aarau", "IC 8 no longer stops at Bern"])
        for t in [off, on] {
            XCTAssertFalse(t.canBeMade(ctx(0)))
            XCTAssertFalse(t.isCancelled(ctx(0)))
            XCTAssertEqual(t.row(ctx(0)).title, "12:04")
            XCTAssertNotNil(t.row(ctx(0)).skipped)
        }
        XCTAssertTrue(on.canBeMade(ctx(0) { $0.riding = [0] }), "they are on it")
        let both = timeline { $0.legs[1].ride.from.skipped = true; $0.legs[3].ride.cancelled = true }
        XCTAssertEqual(headline(both, ctx(0))?.action, .skipped, "the first of them")
    }

    /// Tight is not lost: "Leave in", and Start.
    func testATightChangeThatCanBeMadeKeepsTheJourney() {
        let t = timeline { $0.legs[1].ride.to.arr = Fx.at(44); $0.legs[1].ride.to.live = true }
        XCTAssertEqual(t.row(ctx(0)).flagText, "Tight connection")
        XCTAssertTrue(t.canBeMade(ctx(0)))
        XCTAssertEqual([t.firstAction(ctx(0)).text, t.row(ctx(0)).title], ["Leave in 4 min", "Leave in 4 min"])
        XCTAssertTrue(timeline(extraMin: 8).canBeMade(ctx(0)), "less than the extra change time of Settings")
    }

    /// Its button leads to the next journey of the list that can be made.
    func testWhatIsTakenInsteadOfACancelledJourney() {
        func j(_ id: String, _ dep: Int, _ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> JourneyTimeline {
            var a = Fx.direct(id, dep: dep)
            change(&a)
            return JourneyTimeline(Journey(a), destination: "Home", extraMin: 0)
        }
        let off = j("off", 10) { $0.legs[1].ride.cancelled = true }
        let list = [j("left", 1), off, j("off too", 15) { $0.legs[1].ride.cancelled = true }, j("skipped", 18) { $0.legs[1].ride.to.skipped = true }, j("runs", 20), j("later", 40)]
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
        XCTAssertEqual(JourneyListModel.next(early + [j("runs", 20)], insteadOf: "off", by: off.end, ctx(0))?.id, "before")
        XCTAssertEqual(JourneyListModel.next([off, j("runs", 20)], insteadOf: "off", by: off.end, ctx(0))?.id, "runs")
        // another day
        let morning = j("morning", 17 * 60)
        XCTAssertEqual(JourneyListModel.next([off, morning], insteadOf: "off", ctx(5))?.clock, "\(morning.row(ctx(5)).leave) tomorrow")
        // with an add-on's way before it, it is too late for the first
        XCTAssertEqual(JourneyListModel.next(list, insteadOf: "off", spans: ["runs": TripSpan(start: Double(Fx.at(2)))], ctx(5))?.id, "later")
    }

    func testWhatIsSaidOnceTheJourneysAreThere() {
        func j(_ dep: Int, _ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> JourneyTimeline {
            var a = Fx.direct("\(dep)", dep: dep)
            change(&a)
            return JourneyTimeline(Journey(a), destination: "Home", extraMin: 0)
        }
        func leave(_ t: JourneyTimeline) -> String { t.row(ctx(0)).leave }
        let left = j(1), off = j(20) { $0.legs[1].ride.cancelled = true }, runs = j(30), morning = j(17 * 60)
        XCTAssertNil(JourneyListModel.found([], ctx(10)))
        XCTAssertEqual(JourneyListModel.found([runs], ctx(10)), "1 journey found, at \(leave(runs))")
        XCTAssertEqual(JourneyListModel.found([left, off, runs], ctx(10)), "3 journeys found, the first at \(leave(runs))", "of those that can be made")
        XCTAssertEqual(JourneyListModel.found([left, off], ctx(10)), "2 journeys found, the first at \(leave(left))")
        XCTAssertEqual(JourneyListModel.found([morning], ctx(10)), "1 journey found, at \(leave(morning)) tomorrow")
        XCTAssertEqual([1, 4].map(JourneyListModel.added), ["1 more journey", "4 more journeys"])
    }

    /// Heard as cancelled, and then the signal goes: it stays cancelled until something newer is heard.
    func testACancellationStaysWithoutASignal() {
        var t = timeline()
        let later = ctx(30) // (an answer counts as today's truth for 100 s)
        func hear(cancelled: Bool, at: UInt32) {
            t.take(t.toAsk(now: Double(at)).map { a in (a, .with { ($0.tripID, $0.serviceDate, $0.cancelled) = (a.trip, a.date, cancelled) }) }, at: Date(kante: at))
        }
        hear(cancelled: true, at: Fx.at(0))
        for c in [ctx(0), later] {
            XCTAssertTrue(t.isCancelled(c))
            XCTAssertFalse(t.canBeMade(c))
            XCTAssertEqual(headline(t, c)?.action, .cancelled)
            XCTAssertEqual(t.row(c).title, "Cancelled")
            XCTAssertEqual(ride(t, 0, c).trouble, "Cancelled")
        }
        t.take(t.toAsk(now: Double(Fx.at(1))).map { ($0, nil) }, at: Date(kante: Fx.at(1)))
        XCTAssertTrue(t.isCancelled(later), "no answer is none")
        hear(cancelled: false, at: Fx.at(2))
        XCTAssertFalse(t.isCancelled(ctx(2)))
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
        let m = Meeting(stop: "Olten", at: 0, until: 0, tripID: "x", seq: 1, mineStart: 0, mineEnd: 0, theirsStart: 0, togetherS: 4320, extraS: 840, offered: false)
        XCTAssertEqual(m.text, "1 h 12 min together · +14 min")
        let c = ctx(0)
        XCTAssertEqual(JourneyListModel.rows([a, later], c).rows.map(\.day), [nil, "Tomorrow"])
        XCTAssertEqual(JourneyListModel.rows([a, later], meetings: ["b": m], c).hidden, 1)
        XCTAssertEqual(JourneyListModel.rows([a, later], meetings: ["b": m], open: "b", c).hidden, 0)
        XCTAssertEqual(JourneyListModel.rows([a, later], meetings: ["b": m], all: true, c).rows.count, 2)
    }

    func testTheEndOfTheTimetable() {
        let noon = Date(kante: Fx.noon)
        XCTAssertEqual(JourneyListModel.timetableEnd(last: noon, validTo: "2026-12-08", now: noon), "No later journeys: the timetable ends on today.")
        XCTAssertNil(JourneyListModel.timetableEnd(last: noon, validTo: "2026-12-12", now: noon))
        XCTAssertEqual(JourneyListModel.notCovered(asked: noon.addingTimeInterval(86400), validFrom: "", validTo: "2026-12-08", now: noon),
                       "The timetable for tomorrow isn't available yet — it covers trips until today.")
        XCTAssertEqual(JourneyListModel.notCovered(asked: noon, validFrom: "2026-12-09", validTo: "2027-12-08", now: noon),
                       "The timetable for today isn't available — it covers trips from tomorrow.")
    }
}
