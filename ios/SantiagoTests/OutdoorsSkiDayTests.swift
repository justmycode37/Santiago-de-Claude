// LOGIC_TEST
import XCTest
@testable import Santiago

/// "Ski day": which valley station and which journey there, against the web's cases (tools/test_extensions.mts), and its store.
final class OutdoorsSkiDayTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var defaults = UserDefaults.standard
    private let suite = "ski-day-tests"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ski-day-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Which station

    private func real(_ id: String) throws -> SportArea { try SportParsing.area(RepoFiles.data("ski/\(id).json"), id: id, sport: .ski) }
    private static let verbier = "4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon"

    func testValleysOfRealAreas() throws {
        func names(_ id: String, max: Int = SkiDay.maxPlans) throws -> [String] { try SkiDay.valleys(real(id), max: max) { _ in nil }.map(\.name) }
        let adelboden = try names("adelboden-lenk", max: 99)
        XCTAssertEqual(adelboden.first, "Oey-Bergläger")
        XCTAssertFalse(adelboden.contains { $0.contains("Tschenten") }, "\(adelboden)")
        XCTAssertLessThanOrEqual(try names("adelboden-lenk").count, SkiDay.maxPlans)
        // (a village's walk between two lifts, and a side that reaches 39 % of the area, are not cut off)
        XCTAssertTrue(try names("flumserberg").contains { $0.contains("Unterterzen") })
        XCTAssertTrue(try names("hoch-ybrig").contains { $0.contains("Weglosen") })
        // no stop near any lift, as in Braunwald, up a funicular: all are compared
        XCTAssertFalse(try SkiDay.valleys(real("braunwald")) { _ in SkiDay.Stop(metres: SkiDay.stopM + 1, isTrain: false) }.isEmpty)
    }

    /// The station by the train comes first; and it is closed only when no gondola there is open: Le Châble has two.
    func testTwoGondolasAtOneStation() throws {
        let area = try real(Self.verbier), foot = try XCTUnwrap(area.lifts.first { $0.name?.hasPrefix("Châble") == true }).bottom
        let first = try XCTUnwrap(SkiDay.valleys(area) { SkiDay.Stop(metres: 50, isTrain: SportGeo.distM($0, foot) < 300) }.first)
        XCTAssertLessThan(SportGeo.distM(first.at, foot), 300, first.name)
        let other = try XCTUnwrap(area.lifts.firstIndex { $0.name == "Châble - Verbier" })
        for (open, isShut) in [(true, false), (false, true), (nil, true)] as [(Bool?, Bool)] {
            let says = area.lifts.indices.map { $0 == first.lift ? false : $0 == other ? open : nil }
            XCTAssertEqual(SkiDay.isShut(area, first, open: says), isShut, "\(String(describing: open))")
        }
    }

    // MARK: Which journey

    private func choice(_ name: String, km: Double, dep: Double, arr: Double, changes: Int = 0) -> SkiDay.Choice {
        SkiDay.Choice(valley: .init(lift: name.hashValue, name: name, at: Out.p(8, 46), km: km), trip: .init(dep: dep * 60, arr: arr * 60, changes: changes))
    }

    func testTheBestStation() {
        func order(_ list: SkiDay.Choice..., soonest: Bool = false) -> [String] { SkiDay.ranked(list, soonest: soonest).map(\.valley.name) }
        XCTAssertEqual(order(choice("far", km: 80, dep: 0, arr: 90), choice("near", km: 80, dep: 60, arr: 90)), ["near", "far"])
        XCTAssertEqual(order(choice("small", km: 20, dep: 61, arr: 90), choice("big", km: 80, dep: 60, arr: 90)), ["big", "small"])
        XCTAssertEqual(order(choice("small", km: 20, dep: 75, arr: 90), choice("big", km: 80, dep: 60, arr: 90)), ["small", "big"])
        XCTAssertEqual(order(choice("two", km: 80, dep: 61, arr: 90, changes: 2), choice("one", km: 80, dep: 60, arr: 90, changes: 1)), ["one", "two"])
        XCTAssertEqual(order(choice("late", km: 80, dep: 60, arr: 120), choice("soon", km: 80, dep: 50, arr: 100), soonest: true), ["soon", "late"])
        XCTAssertEqual(order(), [])
    }

    func testTheJourneyToTake() {
        func j(_ dep: UInt32, _ arr: UInt32) -> Journey {
            var a = Kante_V1_Journey()
            (a.id, a.dep, a.arr, a.transfers) = ("\(dep)", dep, arr, 1)
            return Journey(a)
        }
        func pick(_ list: [Journey], walk: Double? = nil, from: Double = 0, by: Double, soonest: Bool = false) -> [Double]? {
            SkiDay.pick(list, walkS: walk, from: from, by: by, soonest: soonest).map { [$0.dep, $0.arr, $0.journey == nil ? 0 : 1] }
        }
        XCTAssertEqual(pick([j(100, 200), j(150, 260), j(250, 310)], by: 300), [150, 260, 1])
        XCTAssertNil(pick([j(100, 200)], from: 120, by: 300))
        XCTAssertEqual(pick([j(100, 200)], walk: 50, by: 300), [250, 300, 0])
        XCTAssertEqual(pick([j(100, 200), j(150, 190)], by: 500, soonest: true), [150, 190, 1])
        XCTAssertEqual(pick([j(100, 200)], walk: 60, by: 500, soonest: true), [0, 60, 0])
        XCTAssertNil(pick([j(600, 700)], by: 500, soonest: true))
    }

    func testTheTimeAskedFor() {
        func usual(_ hour: Double) -> Double { SkiDay.usualTime(now: Self.noon + (hour - 12) * 3600).timeIntervalSince(Self.noon) / 3600 }
        XCTAssertEqual(usual(7.9), -3, "by nine today")
        XCTAssertEqual(usual(8), 21, "by nine tomorrow")
        XCTAssertEqual(usual(23.5), 21)
        XCTAssertEqual(SkiDay.morning(of: Self.noon).timeIntervalSince(Self.noon), -9 * 3600)
        XCTAssertEqual(SkiDay.dayAfter(Self.noon).timeIntervalSince(Self.noon), 12 * 3600)
        // before the lifts run, all are closed: that says nothing of the day, nor does yesterday
        let s = LiftRadar.Status(open: [false, true, true, nil], at: [Self.noon - 5 * 3600, Self.noon - 3600, Self.noon - 86_400, nil], updated: Self.noon)
        XCTAssertEqual(SkiDay.openToday(s, now: Self.noon), [nil, true, nil, nil])
    }

    func testTheAreasToChooseFrom() {
        func area(_ name: String, _ lon: Double, size: Double) -> SportAreaInfo { SportAreaInfo(id: name, name: name, box: SportBox(lon, 46, lon + size, 46 + size)) }
        let all = [area("Zermatt", 8, size: 0.1), area("Übungslift", 7, size: 0.01), area("Engelberg", 7.1, size: 0.1)]
        XCTAssertEqual(SkiDay.areas(all, named: "", near: Out.p(7, 46)).map(\.area.name), ["Engelberg", "Zermatt"])
        XCTAssertEqual(SkiDay.areas(all, named: " ubung", near: Out.p(7, 46)).map(\.area.name), ["Übungslift"])
        XCTAssertEqual(SkiDay.areas(all, named: "x", near: Out.p(7, 46)).count, 0)
    }

    // MARK: The store

    /// 2026-12-08 12:00 in Switzerland.
    private static let noon = Date(kante: Fx.noon)
    private static let bern = SportTripPlace(title: "Bern", point: SportPoint(7.44, 46.95), id: "st:Bern")
    /// A gondola and a chair lift, up from two villages to one top; a run down to each.
    private static let files = [
        "ski/areas.json": #"[{"id":"test","n":"Test","b":[7.99,46,8.04,46.02]}]"#, "ski/maps.json": "{}",
        "ski/test.json": """
        {"n":"Test","b":[7.99,46,8.04,46.02],"places":[],
         "lifts":[{"n":"West","k":"gondola","c":[[8,46],[8,46.0178]]},{"n":"East","k":"chair_lift","c":[[8.03,46],[8.0003,46.0178]]}],
         "pistes":[{"n":"1","d":"easy","c":[[8.0003,46.018],[8.0003,46.0001]]},{"n":"2","d":"intermediate","c":[[8.0003,46.018],[8.03,46.0001]]}]}
        """,
    ]

    private final class World {
        var now = OutdoorsSkiDayTests.noon
        var you: SportPoint?
        /// Minutes after noon: leaving and arriving, by the station's name.
        var trips: [String: (Int, Int)] = [:]
        var errors: [String: KanteError] = [:]
        var asked: [(from: SportTripPlace, to: String, q: JourneyTimeQuery)] = []
        var lastHome: Result<Int?, KanteError> = .success(nil)
        var isWalkHome = false
        var homes = 0
        var lifts = ["West": "open", "East": "closed"]
        var radar = 0
    }

    private static func ride(_ id: String, _ from: String, _ to: String, _ times: (Int, Int)) -> Journey {
        Journey(Fx.journey(id, [Fx.ride(id, line: Fx.ic, headsign: to, from: Fx.call(1, from, dep: Fx.at(times.0)), to: Fx.call(2, to, arr: Fx.at(times.1)))]))
    }

    private func day(_ w: World) async -> SkiDayStore {
        let files = Self.files
        let lifts = LiftStates(defaults: defaults, now: { w.now }) { url in
            let path = url.absoluteString.dropFirst(LiftRadar.home.absoluteString.count)
            return try await MainActor.run {
                w.radar += 1
                switch path {
                case "json/index.json": return Data(#"{"resorts":[{"id":"r","country":"ch","location":{"lat":46.01,"lon":8.0}}]}"#.utf8)
                case "json/ch/r.json": return Data(#"{"details":"details.json"}"#.utf8)
                case "details.json":
                    let list = w.lifts.map { #"{"name":"\#($0)","type":"","status":"\#($1)"}"# }.joined(separator: ",")
                    return Data(#"{"updated_at":"2026-12-08T08:10:00Z","lifts":[\#(list)]}"#.utf8)
                default: throw URLError(.badURL)
                }
            }
        }
        let ski = SportStore(.ski, recorder: SportRecorder(.ski, defaults: defaults, folder: folder), lifts: lifts, files: SiteFiles { files[$0].map { Data($0.utf8) } }, now: { w.now }, you: { w.you })
        ski.setOn(true)
        await ski.ready()
        return SkiDayStore(store: ski, lifts: lifts, you: { w.you }, locate: {}, stops: { { _ in SkiDay.Stop(metres: 100, isTrain: false) } }, journeys: { from, to, q in
            w.asked.append((from, to.title, q))
            if let e = w.errors[to.title] { throw e }
            guard let t = w.trips[to.title] else { return nil }
            let j = Self.ride(to.title, from.title, to.title, t)
            return SportPlans(journeys: [j], walk: nil, best: j)
        }, lastHome: { from, to, _ in
            w.homes += 1
            let walk = w.isWalkHome ? Self.ride("walk", from.title, to.title, (0, 10)) : nil
            return LastConnection(last: try w.lastHome.get().map { Self.ride("home", from.title, to.title, ($0, $0 + 60)) }, walk: walk)
        }, maxWalkMin: { 20 }, now: { w.now })
    }

    private func settled(_ s: SkiDayStore) async {
        for _ in 0..<500 {
            if s.phase != .comparing, s.phase != .idle { return s.lookUpHome() }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still comparing")
    }
    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<500 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still waiting: \(what)")
    }
    private func test(_ s: SkiDayStore) throws -> SportAreaInfo { try XCTUnwrap(s.areas(mapCentre: Out.p(8, 46)).first).area }

    func testADayTomorrow() async throws {
        let w = World(), s = await day(w), hour = 60
        w.trips = ["West": (19 * hour + 30, 20 * hour + 50), "East": (19 * hour + 45, 20 * hour + 55)]
        w.lastHome = .success(30 * hour)
        s.open(from: Self.bern)
        s.show(try test(s))
        XCTAssertEqual(s.phase, .comparing)
        await settled(s)
        XCTAssertEqual(s.phase, .planned)
        XCTAssertEqual(Set(w.asked.map(\.to)), ["West", "East"])
        XCTAssertTrue(w.asked.allSatisfy { $0.from == Self.bern && $0.q == JourneyTimeQuery(arriveBy: true, date: Self.noon + 21 * 3600) })
        XCTAssertEqual(s.ranked.map(\.valley.name), ["East", "West"], "a quarter of an hour longer in bed")
        let c = try XCTUnwrap(s.shown), times = s.times(c)
        XCTAssertEqual([times.leave, times.arrive], [19 * hour + 45, 20 * hour + 55].map { Double(Fx.at($0)) })
        XCTAssertEqual(s.lifts, .ask)
        XCTAssertEqual(w.radar, 0, "nothing is asked before you want it")
        await wait("the way home") { if case .last = s.home { true } else { false } }
        XCTAssertEqual(s.journeyHome?.at, Int(Fx.at(30 * hour)))
        XCTAssertEqual(s.journeyHome?.to.kanteID, "st:Bern")
        XCTAssertEqual(s.journeyThere?.arriveBy, true)
        XCTAssertEqual(s.journeyThere?.rides, c.trip.journey?.ridesKey)
        // another station has a last way home of its own; the first one's is known
        s.pick(s.ranked[1])
        XCTAssertEqual(s.shown?.valley.name, "West")
        s.lookUpHome()
        await wait("its way home") { w.homes == 2 }
        s.pick(s.ranked[0])
        s.lookUpHome()
        XCTAssertEqual(w.homes, 2)
        // today's lifts say nothing of tomorrow
        w.now = Self.noon - 2 * 3600
        s.checkLifts()
        await wait("the lifts") { if case .known = s.lifts { true } else { false } }
        XCTAssertEqual(s.lifts, .known(open: ["West"], closed: ["East"], isThatDay: false, source: "infosnow via LiftRadar · 09:10"))
        XCTAssertNil(s.closedSince(c))
        s.close()
        XCTAssertNil(s.plan)
        XCTAssertEqual(s.phase, .idle)
    }

    func testAClosedLiftToday() async throws {
        let w = World(), s = await day(w)
        w.now = Self.noon - 2 * 3600
        w.trips = ["West": (-60, 20), "East": (-30, 30)]
        s.open(from: Self.bern)
        s.show(try test(s))
        s.setBy(Self.noon + 3600 + 25)
        await settled(s)
        XCTAssertEqual(w.asked.last?.q.date, Self.noon + 3600)
        XCTAssertEqual(s.shown?.valley.name, "East")
        s.checkLifts()
        await wait("the closed lift") { s.shown?.valley.name == "West" }
        let east = try XCTUnwrap(s.ranked.last)
        XCTAssertEqual(s.closedSince(east), Self.noon - 170 * 60)
        guard case .known(_, _, true, _) = s.lifts else { return XCTFail("\(s.lifts)") }
        // no connection goes home from there that evening
        s.lookUpHome()
        await wait("no way home") { if case .noneFound = s.home { true } else { false } }
        // "Lift busyness" switched on and off again: what was asked for here is forgotten too
        s.states(on: true)
        s.states(on: false)
        XCTAssertEqual(s.lifts, .ask)
        XCTAssertEqual(s.shown?.valley.name, "East")
    }

    func testWhereYouAre() async throws {
        let w = World(), s = await day(w)
        w.trips = ["West": (19 * 60, 20 * 60)]
        s.open(from: nil)
        s.show(try test(s))
        await settled(s)
        XCTAssertEqual(s.phase, .said("Enter where you start from."))
        s.located()
        XCTAssertEqual(s.phase, .said("Enter where you start from."), "still not known")
        w.you = Self.bern.point
        s.isTypingStart = true
        s.located()
        XCTAssertEqual(s.phase, .said("Enter where you start from."), "a start is being typed")
        s.isTypingStart = false
        s.located()
        await settled(s)
        XCTAssertEqual(s.phase, .planned)
        XCTAssertEqual(s.plan?.from.title, JourneyEnd.yourLocation)
        let asked = w.asked.count
        s.located()
        XCTAssertEqual(w.asked.count, asked, "the plan stays where it was made")
    }

    func testNoWayInTime() async throws {
        let w = World(), s = await day(w)
        s.open(from: Self.bern)
        s.show(try test(s))
        await settled(s)
        XCTAssertEqual(s.phase, .said("You cannot be there by then. Try a later time."))
        // today: from now perhaps
        s.setBy(Self.noon + 3600)
        await settled(s)
        XCTAssertEqual(s.phase, .said("You cannot be there by then. Try a later time.", canLeaveNow: true))
        w.trips = ["West": (30, 150), "East": (20, 160)]
        s.compare(soonest: true)
        await settled(s)
        XCTAssertEqual(w.asked.last?.q, JourneyTimeQuery(arriveBy: false, date: Self.noon))
        XCTAssertEqual(s.shown?.valley.name, "West", "there first")
        XCTAssertEqual(s.journeyThere?.arriveBy, false)
        // a time that is over: nothing is asked
        let asked = w.asked.count
        s.setBy(Self.noon - 3600)
        await settled(s)
        XCTAssertEqual(s.phase, .said("You cannot be there by then. Try a later time.", canLeaveNow: true))
        XCTAssertEqual(w.asked.count, asked)
        w.trips = [:]
        s.compare(soonest: true)
        await settled(s)
        XCTAssertEqual(s.phase, .said("No way there by public transport today."))
    }

    func testWhatFails() async throws {
        let w = World(), s = await day(w)
        w.errors = ["West": KanteError(reason: .down)]
        w.trips = ["East": (19 * 60, 20 * 60)]
        w.lastHome = .failure(KanteError(reason: .down))
        s.open(from: Self.bern)
        s.show(try test(s))
        await settled(s)
        XCTAssertEqual(s.plan?.isPartial, true)
        await wait("the way home") { if case .failed = s.home { true } else { false } }
        // back in the app it is looked up again
        w.lastHome = .success(nil)
        w.isWalkHome = true
        s.returned()
        await wait("on foot") { if case .walk = s.home { true } else { false } }
        w.errors["East"] = KanteError(reason: .down)
        s.compare()
        await settled(s)
        XCTAssertEqual(s.phase, .said(JourneyTrip.Message.unavailable))
        w.errors["East"] = KanteError(reason: .refused, code: KanteError.outOfRange)
        s.compare()
        await settled(s)
        XCTAssertEqual(s.phase, .said("There is no timetable for that day yet."))
    }
}

private extension SkiDayStore {
    /// "Lift busyness" in the settings.
    func states(on: Bool) { liftStates.isOn = on }
}
