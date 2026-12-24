// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The last connection home (tools/test_engine_journeys.mts, "The last connection home").
final class LastConnectionTests: XCTestCase {
    private func at(_ hm: String, _ day: String = "2027-01-16") -> UInt32 { SwissTime.moment(date: day, time: hm)!.kanteSeconds }
    private func go(_ id: String, _ dep: UInt32, _ min: Int, cancelled: Bool = false, alerts: [Kante_V1_JourneyAlert] = []) -> Kante_V1_Journey {
        Fx.journey(id, [Fx.ride("trip-\(id)", line: Fx.s3, headsign: "Thun", from: Fx.call(1, "Bern", dep: dep), to: Fx.call(9, "Thun", arr: dep + UInt32(min * 60)), cancelled: cancelled)],
                   alerts: alerts)
    }
    private actor Engine {
        var asked: [Kante_V1_PlanRequest] = []
        let pages: [[Kante_V1_Journey]], walkOnly: Kante_V1_Journey?
        init(_ pages: [[Kante_V1_Journey]], _ walkOnly: Kante_V1_Journey?) { (self.pages, self.walkOnly) = (pages, walkOnly) }
        func plan(_ r: Kante_V1_PlanRequest) -> Kante_V1_PlanResponse {
            asked.append(r)
            return .with {
                $0.journeys = asked.count <= pages.count ? pages[asked.count - 1] : []
                if let walkOnly { $0.walkOnly = walkOnly }
                $0.earlier = "e"
            }
        }
    }
    private func night(_ pages: [[Kante_V1_Journey]], walk: Kante_V1_Journey? = nil) async throws -> (found: [String?], asked: [Kante_V1_PlanRequest]) {
        let e = Engine(pages, walk)
        let request = JourneyPlanning.request(from: .init(latitude: 46.95, longitude: 7.44), to: .init(latitude: 46.75, longitude: 7.63), toKanteID: nil, at: nil, arriveBy: false, options: .init())
        let r = try await LastConnection.find(request, on: "2027-01-15", lessOutside: false, planner: JourneyPlanner(plan: { await e.plan($0) }))
        let asked = await e.asked
        return ([r.last?.id, r.walk?.id, "\(asked.count)"], asked)
    }

    func testAnEveningGoesOnToFour() {
        func evening(_ hm: String) -> String? { LastConnection.evening(of: Date(kante: at(hm))) }
        XCTAssertEqual(["16:59", "17:00", "23:59"].map(evening), [nil, "2027-01-16", "2027-01-16"])
        XCTAssertEqual(["00:00", "03:59", "04:00"].map(evening), ["2027-01-15", "2027-01-15", nil], "past midnight: still the evening before")
        XCTAssertEqual(LastConnection.evening(of: Date(kante: at("02:30", "2027-01-01"))), "2026-12-31")
    }

    func testDaysAreCounted() {
        XCTAssertEqual(SwissTime.day("2026-12-31", plus: 1), "2027-01-01")
        XCTAssertEqual(SwissTime.day("2028-03-01", plus: -1), "2028-02-29")
        XCTAssertEqual(SwissTime.day("2027-03-27", plus: 1), "2027-03-28", "the clocks change that night")
        XCTAssertEqual(SwissTime.day("2027-10-31", plus: 1), "2027-11-01")
    }

    func testTheLastSensibleOne() async throws {
        let s = go("s", at("23:47", "2027-01-15"), 32), first = go("first", at("04:20"), 25), bus = go("bus", at("02:10"), 56), off = go("off", at("00:10"), 30, cancelled: true)
        let a = try await night([[s, bus, first]])
        XCTAssertEqual(a.found, ["bus", nil, "1"], "a night bus counts, the first train does not")
        XCTAssertEqual(a.asked[0].time, at("05:00"), "home by 05:00 the next morning")
        XCTAssertTrue(a.asked[0].arriveBy)
        let wait = try await night([[s, go("wait", at("00:40"), 230)]])
        XCTAssertEqual(wait.found, ["s", nil, "1"], "a night at a station")
        let miss = try await night([[s, off, go("miss", at("00:15"), 30, alerts: [Fx.alert(.missedConnection, .severe)])]])
        XCTAssertEqual(miss.found, ["s", nil, "1"], "cancelled, missed")
        let page = try await night([[first], [s]])
        XCTAssertEqual(page.found, ["s", nil, "2"], "only first trains: the page before them")
        let two = try await night([[first], [go("second", at("04:10"), 25)], [s]])
        XCTAssertEqual(two.found, ["s", nil, "3"], "two pages of first trains")
        let none = try await night([[first], [go("before", at("22:00", "2027-01-14"), 30)], [s]])
        XCTAssertEqual(none.found, [nil, nil, "2"], "none that evening, only the day before: no further")
        let walked = Fx.journey("walked", [Fx.walk(.access, dep: at("03:55"), arr: at("04:15")),
                                           Fx.ride("w", line: Fx.s3, headsign: "Thun", from: Fx.call(1, "Bern", dep: at("04:15")), to: Fx.call(9, "Thun", arr: at("04:40")))])
        let morning = try await night([[s, walked]])
        XCTAssertEqual(morning.found, ["s", nil, "1"], "the walk to the first train begins before 04:00")
        let allOff = try await night([[off], [s]])
        XCTAssertEqual(allOff.found, ["s", nil, "2"], "all cancelled: the page before them")
        let yesterday = try await night([[go("yesterday", at("22:00", "2027-01-14"), 30)]])
        XCTAssertEqual(yesterday.found, [nil, nil, "1"], "none that evening")
        let foot = try await night([[s]], walk: Fx.journey("w", [Fx.walk(.direct, dep: at("04:40"), arr: at("04:55"))]))
        XCTAssertEqual(foot.found, ["s", "w", "1"], "on foot")
        let far = try await night(Array(repeating: [first], count: 9))
        XCTAssertEqual(far.found, [nil, nil, "4"], "three pages at most")
    }

    func testOfTwoThatLeaveTogetherTheOneWithFewerChanges() {
        var a = go("a", at("23:00", "2027-01-15"), 30), b = go("b", at("23:00", "2027-01-15"), 40)
        (a.transfers, b.transfers) = (2, 1)
        XCTAssertEqual(LastConnection.lastSensible([Journey(a), Journey(b)], from: at("04:00", "2027-01-15"), until: at("04:00"))?.id, "b")
    }
}
