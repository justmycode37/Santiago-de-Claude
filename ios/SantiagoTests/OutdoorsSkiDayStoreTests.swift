// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What Ski day asks for, and what its page says of the answers (src/extensions/ski/day-sheet.ts).
@MainActor
final class OutdoorsSkiDayStoreTests: XCTestCase {
    private static let id = "hoch-ybrig"
    private static let area: SportArea = {
        let repo = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().appending(path: "../..").standardized
        return try! SportParsing.area(Data(contentsOf: repo.appending(path: "ski/\(id).json")), id: id, sport: .ski)
    }()
    /// The stations that are compared.
    private static let stations = SkiDay.valleys(area) { _ in nil }
    private static func at(_ time: String, _ day: String = "2027-01-15") -> Date { SwissTime.moment(date: day, time: time)! }
    private static let bern = JourneyEnd(title: "Bern", latitude: 46.949, longitude: 7.439), here = JourneyEnd(title: JourneyEnd.yourLocation, latitude: 47.05, longitude: 8.31)

    /// The world around it: the time, where you are, what the planner knows, and what was asked.
    private final class World {
        var now = OutdoorsSkiDayStoreTests.at("18:00", "2027-01-14")
        var here: JourneyEnd? = OutdoorsSkiDayStoreTests.here
        var area: SportArea? = OutdoorsSkiDayStoreTests.area
        /// By station: when the journey leaves and is there, the changes; nil: none.
        var ways: [(dep: String, arr: String, changes: Int)?] = [("06:10", "08:50", 1), ("06:40", "08:55", 1), ("05:30", "08:40", 2)]
        var day = "2027-01-15"
        /// Minutes on foot, to all.
        var walkMin: Int?
        var error: (any Error)?
        var home: Result<String?, any Error> = .success("17:30")
        var planned: [JourneyTimeQuery] = [], starts: [String] = [], homes: [String] = [], radar: [String] = []
        /// The state of its lifts, by name.
        var states: [String: String] = [:], reported = "2027-01-15T09:10:00+01:00"
    }
    private var world: World!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        world = World()
        suite = "ski-day-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private static func journey(_ id: String, _ dep: Date, _ arr: Date, changes: Int) -> Journey {
        let n = changes + 1, step = arr.timeIntervalSince(dep) / Double(n)
        return Journey(Fx.journey(id, (0..<n).map { i in
            Fx.ride("\(id)-\(i)", line: Fx.s3, headsign: "Weglosen", from: Fx.call(1, "Bern", dep: (dep + step * Double(i) + (i > 0 ? 300 : 0)).kanteSeconds),
                    to: Fx.call(2, "Weglosen", arr: (dep + step * Double(i + 1)).kanteSeconds))
        }))
    }

    private func store(from: JourneyEnd? = nil) -> SkiDayStore {
        let w = world!, area = Self.area, stations = Self.stations
        let names = area.lifts.compactMap(\.name)
        let lifts = LiftStates(defaults: defaults, now: { w.now }) { url in
            await MainActor.run {
                w.radar.append(url.path())
                if url.path().hasSuffix("index.json") {
                    return Data(#"{"resorts":[{"id":"hoch","country":"ch","location":{"lat":47.03,"lon":8.79},"linked_area":"hoch-ybrig"}]}"#.utf8)
                }
                if url.path().hasSuffix("hoch.json") { return Data(#"{"details":"https://liftradar.eu/json/lifts.json"}"#.utf8) }
                let list = names.map { ["name": $0, "status": w.states[$0] ?? "open"] }
                return try! JSONSerialization.data(withJSONObject: ["updated_at": w.reported, "lifts": list])
            }
        }
        self.lifts = lifts
        return SkiDayStore(Self.id, from: from, lifts: lifts, services: .init(
            area: { _ in w.area }, stops: { _ in { _ in nil } }, here: { w.here }, awaitHere: {},
            plan: { from, to, query in
                w.planned.append(query)
                w.starts.append(from.title)
                if let e = w.error { throw e }
                let i = stations.firstIndex { SkiDayStore.name($0) == to.title && $0.at.coordinate.latitude == to.latitude }!
                let list = (w.ways.indices.contains(i) ? w.ways[i] : nil).map { [Self.journey("to\(i)", Self.at($0.dep, w.day), Self.at($0.arr, w.day), changes: $0.changes)] } ?? []
                let walk = w.walkMin.map { min in
                    let by = query.date!.kanteSeconds
                    return Journey(Fx.journey("walk", [Fx.walk(.direct, dep: by - UInt32(min * 60), arr: by)]))
                }
                guard let best = list.first ?? walk else { return nil }
                return PlanResult(list: list, walk: walk, best: best, request: .init())
            },
            home: { _, to, day in
                w.homes.append("\(to.title) \(day)")
                let dep = try w.home.get()
                return LastConnection(last: dep.map { Self.journey("home", Self.at($0, day), Self.at($0, day) + 5400, changes: 1) }, walk: nil)
            },
            maxWalkMin: { 20 }, trouble: { _ in "no answer" }), now: { w.now })
    }
    private var lifts: LiftStates!

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<500 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still waiting: \(what)")
    }
    private func opened(from: JourneyEnd? = nil) async -> SkiDayStore {
        let s = store(from: from)
        s.open()
        await s.settled()
        return s
    }
    private func isAsked(_ s: SkiDayStore) -> Bool { if case .asking = s.chosen?.home { return false } else { return true } }

    // MARK: Comparing

    func testTheBestStationForTomorrow() async throws {
        XCTAssertGreaterThanOrEqual(Self.stations.count, 3)
        let s = await opened()
        XCTAssertEqual(s.phase, .ready)
        XCTAssertEqual(s.at, Self.at("09:00"))
        XCTAssertEqual(world.planned, Array(repeating: JourneyTimeQuery(arriveBy: true, date: Self.at("09:00")), count: Self.stations.count), "one request a station")
        XCTAssertEqual(s.chosen?.valley, Self.stations[1], "left last")
        XCTAssertEqual(s.ranked.map(\.id), [1, 0, 2].map { Self.stations[$0].lift })
        XCTAssertEqual(s.chosen.map { SwissTime.clock($0.leave) }, "06:40")
        // the very journey is opened
        let j = try XCTUnwrap(s.chosen.flatMap { s.journey($0) })
        XCTAssertEqual([j.from.title, j.to.title], [JourneyEnd.yourLocation, SkiDayStore.name(Self.stations[1])])
        XCTAssertEqual(j.rides, s.chosen?.journey?.journey.ridesKey)
        XCTAssertTrue(j.arriveBy)
        XCTAssertEqual(j.at, Int(Self.at("09:00").timeIntervalSince1970))
        // open again (back from the journey): nothing is planned anew
        s.open()
        await s.settled()
        XCTAssertEqual(world.planned.count, Self.stations.count)
    }

    func testAnotherOneIsPicked() async {
        let s = await opened()
        await wait("the way home") { s.chosen?.wayHome != nil }
        s.pick(Self.stations[2].lift)
        XCTAssertEqual(s.chosen?.valley, Self.stations[2])
        await wait("the way home from there") { s.chosen?.wayHome != nil }
        XCTAssertEqual(world.homes.count, 2)
        s.pick(Self.stations[1].lift)
        XCTAssertEqual(world.homes.count, 2, "known already")
        s.pick(-1)
        XCTAssertEqual(s.chosen?.valley, Self.stations[1])
    }

    func testTooLateForToday() async {
        world.now = Self.at("07:30")
        world.ways = [nil, nil, nil]
        let s = await opened()
        XCTAssertEqual(s.phase, .tooLate(canPlanNow: true))
        world.ways = [("07:40", "10:20", 1), ("07:50", "10:05", 1), nil]
        s.planFromNow()
        await s.settled()
        XCTAssertEqual(world.planned.last, JourneyTimeQuery(date: Self.at("07:30")))
        XCTAssertEqual(s.chosen?.valley, Self.stations[1], "there first")
        XCTAssertEqual(s.chosen.flatMap { s.journey($0) }?.arriveBy, false)
        world.ways = []
        s.planFromNow()
        await s.settled()
        XCTAssertEqual(s.phase, .failed("No way there by public transport today.", canRetry: false))
        // a time that is over is not planned for at all
        let asked = world.planned.count
        world.now = Self.at("10:00")
        s.start(from: Self.bern)
        await s.settled()
        XCTAssertEqual(s.phase, .tooLate(canPlanNow: true))
        XCTAssertEqual(world.planned.count, asked)
    }

    func testOnFoot() async {
        // near enough: it leaves last
        world.walkMin = 15
        let near = await opened()
        XCTAssertNil(near.chosen?.journey)
        XCTAssertEqual(near.chosen.map { SwissTime.clock($0.leave) }, "08:45")
        XCTAssertEqual(near.chosen.flatMap { near.journey($0) }?.rides, "")
        // farther than you want to walk: only where nothing else goes
        world.walkMin = 50
        let far = await opened()
        XCTAssertNotNil(far.chosen?.journey)
        XCTAssertEqual(far.choices.count, 3)
        world.ways = []
        let only = await opened()
        XCTAssertNil(only.chosen?.journey)
        XCTAssertEqual(only.phase, .ready)
    }

    // MARK: What is missing

    func testWithoutAnswers() async {
        world.error = KanteError(reason: .down)
        let s = await opened()
        XCTAssertEqual(s.phase, .failed("no answer", canRetry: true))
        world.error = KanteError(reason: .refused, code: KanteError.outOfRange)
        s.returned()
        await s.settled()
        XCTAssertEqual(s.phase, .failed("There is no timetable for that day yet.", canRetry: false))
        world.area = nil
        let none = await opened()
        XCTAssertEqual(none.phase, .failed("The ski area could not be loaded. Check your connection.", canRetry: true))
        world.area = Self.area
        world.error = nil
        none.returned()
        await none.settled()
        XCTAssertEqual(none.phase, .ready)
    }

    func testWithoutAStart() async {
        world.here = nil
        let s = await opened()
        XCTAssertEqual(s.phase, .noStart)
        XCTAssertEqual(world.planned.count, 0)
        world.here = Self.here
        s.located()
        await s.settled()
        XCTAssertEqual(s.phase, .ready)
        s.start(from: Self.bern)
        await s.settled()
        XCTAssertEqual(world.starts.last, "Bern")
        XCTAssertEqual(world.homes.last, "Bern 2027-01-15")
    }

    func testAnotherTime() async {
        let s = await opened(), asked = world.planned.count
        // (the wheels tell of each that goes by: only the last one is planned)
        for time in ["09:30", "10:00", "10:30"] { s.be(at: Self.at(time)) }
        XCTAssertEqual(s.phase, .comparing)
        await s.settled()
        XCTAssertEqual(world.planned.dropFirst(asked).map(\.date), Array(repeating: Self.at("10:30"), count: Self.stations.count))
    }

    /// Left open over night, it is about the next day.
    func testTheDayAfter() async {
        let s = await opened()
        world.now = Self.at("18:00", "2027-01-16")
        world.day = "2027-01-17"
        s.returned()
        await s.settled()
        XCTAssertEqual(s.at, Self.at("09:00", "2027-01-17"))
        XCTAssertEqual(s.phase, .ready)
    }

    // MARK: The way home

    func testTheLastWayHome() async throws {
        let s = await opened()
        await wait("the way home") { s.chosen?.wayHome != nil }
        XCTAssertEqual(world.homes, ["\(JourneyEnd.yourLocation) 2027-01-15"], "for the one on show only")
        let j = try XCTUnwrap(s.chosen.flatMap { s.journeyHome($0) })
        XCTAssertEqual([j.from.title, j.to.title], [SkiDayStore.name(Self.stations[1]), JourneyEnd.yourLocation])
        XCTAssertFalse(j.arriveBy)
        XCTAssertEqual(j.at, Int(Self.at("17:30").timeIntervalSince1970))
    }

    func testNoWayHome() async {
        world.home = .failure(KanteError(reason: .down))
        let s = await opened()
        await wait("the way home") { isAsked(s) }
        guard case .failed = s.chosen?.home else { return XCTFail("\(String(describing: s.chosen?.home))") }
        // asked for again once the page is back; one that leaves before you are there is none
        world.home = .success("08:00")
        s.returned()
        await wait("the way home") { isAsked(s) }
        guard case .known(.some, canWalk: false) = s.chosen?.home else { return XCTFail("\(String(describing: s.chosen?.home))") }
        XCTAssertNil(s.chosen?.wayHome)
        XCTAssertNil(s.chosen.flatMap { s.journeyHome($0) })
    }

    // MARK: Lifts

    func testLiftRadarIsAskedOnlyOnATap() async {
        let s = await opened()
        XCTAssertEqual(s.liftsNow, .mayAsk)
        XCTAssertEqual(world.radar, [], "no request")
        world.now = Self.at("18:30", "2027-01-14")
        world.reported = "2027-01-14T16:10:00+01:00"
        s.checkLifts()
        await wait("the lifts") { s.liftsNow != .asking }
        guard case .known(let open, let closed, isToday: false, let asOf) = s.liftsNow else { return XCTFail("\(String(describing: s.liftsNow))") }
        XCTAssertGreaterThan(open.count, 5)
        XCTAssertEqual(closed, [])
        XCTAssertEqual(asOf, Self.at("16:10", "2027-01-14"))
        // nothing else shows them, and no other area is asked about
        XCTAssertFalse(lifts.isOn)
        XCTAssertNil(lifts.openCount(Self.area))
        XCTAssertNil(lifts.isOpen(Self.id, 0))
        XCTAssertFalse(lifts.mayAsk("flumserberg"))
        // switched on and off, all is forgotten, and that it was allowed too
        lifts.isOn = true
        lifts.isOn = false
        XCTAssertEqual(s.liftsNow, .mayAsk)
    }

    func testAClosedLiftComesLast() async throws {
        world.now = Self.at("05:00")
        let s = await opened()
        XCTAssertEqual(s.chosen?.valley, Self.stations[1])
        // before the lifts run nothing is known of the day
        world.reported = "2027-01-15T04:50:00+01:00"
        s.checkLifts()
        await wait("the lifts") { s.liftsNow != .asking }
        XCTAssertEqual(s.liftsNow, .notYet(Self.at("04:50")))
        // (its lift, and those as good beside it)
        let best = Self.stations[1]
        for l in Self.area.lifts where SportGeo.distM(l.bottom, best.at) <= SportGeo.reachM { if let n = l.name { world.states[n] = "closed" } }
        world.now = Self.at("09:20")
        world.reported = "2027-01-15T09:10:00+01:00"
        s.returned()
        await wait("today's") { if case .known = s.liftsNow { true } else { false } }
        XCTAssertEqual(s.closedAsOf(try XCTUnwrap(s.choices.first { $0.valley == best })), Self.at("09:10"))
        XCTAssertEqual(s.ranked.last?.valley, best)
        XCTAssertEqual(s.chosen?.valley, Self.stations[0])
        XCTAssertNil(s.closedAsOf(try XCTUnwrap(s.chosen)))
    }
}
