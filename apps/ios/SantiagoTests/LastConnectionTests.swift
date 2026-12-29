// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// "The last connection home" of apps/web/tests/test_engine_journeys.mts.
final class LastConnectionTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private actor Pages {
        var asked: [Kante_V1_PlanRequest] = []
        let all: [Kante_V1_PlanResponse]
        init(_ all: [Kante_V1_PlanResponse]) {
            self.all = all
        }
        func plan(_ r: Kante_V1_PlanRequest) -> Kante_V1_PlanResponse {
            asked.append(r)
            return Fx.chosen(asked.count <= all.count ? all[asked.count - 1] : .with { $0.earlier = "e" }, for: r)
        }
    }
    private struct Night: Equatable { var last: String?; var walk: String?; var asks: Int }

    private func at(_ time: String,
                    _ day: String = "2027-01-16") -> UInt32
    {
        SwissTime.moment(date: day, time: time)!.kanteSeconds
    }
    private func go(
        _ id: String,
        _ dep: UInt32,
        _ min: UInt32,
        cancelled: Bool = false,
        alerts: [Kante_V1_JourneyAlert] = []
    ) -> Kante_V1_Journey {
        let from = Fx.call(1, "Bern", dep: dep), to = Fx.call(
            9,
            "Thun",
            id: "st:Parentch:1:sloid:7100",
            arr: dep + min * 60
        )
        return Fx.journey(
            id,
            [Fx.ride("trip-\(id)", line: Fx.s3, headsign: "Thun", from: from, to: to, cancelled: cancelled)],
            alerts: alerts
        )
    }
    /// What is found on the evening of 15 January, and what was asked for it.
    @discardableResult
    private func night(_ pages: [[Kante_V1_Journey]],
                       walk: Kante_V1_Journey? = nil) async throws -> (Night, [Kante_V1_PlanRequest])
    {
        let engine = Pages(pages.map { page in
            .with {
                $0.journeys = page
                $0.earlier = "e"
                if let walk { $0.walkOnly = walk }
            }
        })
        let found = try await JourneyPlanner(plan: { await engine.plan($0) })
            .lastConnection(
                from: .init(latitude: 46.95, longitude: 7.44),
                to: .init(latitude: 46.75, longitude: 7.63),
                date: "2027-01-15",
                options: .with { $0.maxWalkMin = 20 }
            )
        let asked = await engine.asked
        return (Night(last: found.last?.id, walk: found.walk?.id, asks: asked.count), asked)
    }
    private func check(
        _ pages: [[Kante_V1_Journey]],
        walk: Kante_V1_Journey? = nil,
        _ last: String?,
        onFoot: String? = nil,
        asks: Int = 1,
        _ why: String,
        line: UInt = #line
    ) async throws {
        let found = try await night(pages, walk: walk).0
        XCTAssertEqual(found, Night(last: last, walk: onFoot, asks: asks), why, line: line)
    }

    private var s: Kante_V1_Journey { go("s", at("23:47", "2027-01-15"), 32) }
    private var first: Kante_V1_Journey { go("first", at("04:20"), 25) }

    func testEveryPageIsAskedWithThePreferences() async throws {
        let engine = Pages([.with { $0.journeys = [first]; $0.earlier = "e" }, .with { $0.journeys = [s] }])
        let found = try await JourneyPlanner(plan: { await engine.plan($0) }).lastConnection(
            from: .init(latitude: 46.95, longitude: 7.44),
            to: .init(latitude: 46.75, longitude: 7.63),
            date: "2027-01-15",
            options: .init(),
            preferences: .with { ($0.lessWalking, $0.lessOutside) = (true, true) }
        )
        XCTAssertEqual(found.last?.id, "s")
        let asked = await engine.asked.map(\.choose)
        XCTAssertEqual(asked.map(\.lessWalking), [true, true])
        XCTAssertEqual(asked.map(\.lessOutside), [true, true])
        XCTAssertEqual(asked.map(\.strictWalk), [false, false])
    }

    func testAnEveningGoesOnToFourInTheMorning() {
        func evening(_ time: String,
                     _ day: String = "2027-01-16") -> String?
        {
            LastConnection.evening(of: Date(kante: at(
                time,
                day
            )))
        }
        XCTAssertEqual(["16:59", "17:00", "23:59"].map { evening($0) }, [nil, "2027-01-16", "2027-01-16"])
        XCTAssertEqual(
            ["00:00", "03:59", "04:00"].map { evening($0) },
            ["2027-01-15", "2027-01-15", nil],
            "past midnight: still the evening before"
        )
        XCTAssertEqual(evening("01:00", "2027-01-01"), "2026-12-31")
    }

    func testTheNightTheClocksChange() throws {
        // (28 March 2027: 02:00 is 03:00; 31 October: 03:00 is 02:00 again)
        let spring = try XCTUnwrap(LastConnection.night("2027-03-27")).span,
            autumn = try XCTUnwrap(LastConnection.night("2027-10-30")).span
        XCTAssertEqual(spring.upperBound.timeIntervalSince(spring.lowerBound), 23 * 3600)
        XCTAssertEqual(autumn.upperBound.timeIntervalSince(autumn.lowerBound), 25 * 3600)
        XCTAssertNil(LastConnection.night("tomorrow"))
    }

    func testThereByFiveTheNextMorning() async throws {
        let asked = try await night([[s]]).1
        XCTAssertEqual(asked.map(\.time), [at("05:00")])
        XCTAssertEqual(asked.map(\.arriveBy), [true])
    }

    func testTheLastSensibleOne() async throws {
        try await check([[s, go("bus", at("02:10"), 56), first]], "bus", "a night bus counts, the first train does not")
        try await check([[s, go("wait", at("00:40"), 230)]], "s", "a night at a station")
        try await check(
            [[
                s,
                go("off", at("00:10"), 30, cancelled: true),
                SaidStandIn.missed(go("miss", at("00:15"), 30))
            ]],
            "s",
            "cancelled, missed"
        )
        try await check([[go("yesterday", at("22:00", "2027-01-14"), 30)]], nil, "none that evening")
    }

    func testAWalkBeforeFourToTheFirstTrainIsNoWay() async throws {
        let walked = Fx.journey("walked", [
            Fx.walk(.access, dep: at("03:55"), arr: at("04:15")),
            Fx.ride(
                "early",
                line: Fx.s3,
                headsign: "Thun",
                from: Fx.call(1, "Bern", dep: at("04:15")),
                to: Fx.call(9, "Thun", arr: at("04:40"))
            ),
        ])
        try await check([[s, walked]], "s", "the walk begins before 04:00, the train leaves after")
    }

    func testThePagesBefore() async throws {
        try await check([[first], [s]], "s", asks: 2, "only first trains: the page before them")
        try await check([[first], [go("second", at("04:10"), 25)], [s]], "s", asks: 3, "two pages of first trains")
        try await check(
            [[first], [go("before", at("22:00", "2027-01-14"), 30)], [s]],
            nil,
            asks: 2,
            "none that evening, only the day before: no further"
        )
        try await check(
            [[go("off", at("00:10"), 30, cancelled: true)], [s]],
            "s",
            asks: 2,
            "all cancelled: the page before them"
        )
    }

    func testNoMoreThanThreePagesBefore() async throws {
        let firsts = (0 ..< 6).map { [go("first\($0)", at("04:50") - UInt32($0) * 480, 25)] }
        try await check(firsts, nil, asks: 4, "three pages before, no more")
    }

    func testOnFoot() async throws {
        try await check(
            [[s]],
            walk: Fx.journey("w", [Fx.walk(.direct, dep: at("04:40"), arr: at("04:55"))]),
            "s",
            onFoot: "w",
            "a short way"
        )
    }

    func testOfTwoAtTheSameTimeTheOneWithFewerChanges() throws {
        var a = go("a", at("23:00", "2027-01-15"), 40), b = go("b", at("23:00", "2027-01-15"), 45)
        (a.transfers, b.transfers) = (2, 1)
        let span = try XCTUnwrap(LastConnection.night("2027-01-15")).span
        XCTAssertEqual(LastConnection.pick([Journey(a), Journey(b)], in: span, page: 0).last?.id, "b")
        XCTAssertEqual(LastConnection.pick([Journey(b), Journey(a)], in: span, page: 0).last?.id, "b")
    }

    func testNoWayAndNoAnswer() async throws {
        let bern = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), options = Kante_V1_PlanOptions()
        let none = try await JourneyPlanner(plan: { _ in throw KanteError(reason: .refused, code: 5) }).lastConnection(
            from: bern,
            to: bern,
            date: "2027-01-15",
            options: options
        )
        XCTAssertNil(none.last)
        do {
            _ = try await JourneyPlanner(plan: { _ in throw KanteError(reason: .down) }).lastConnection(
                from: bern,
                to: bern,
                date: "2027-01-15",
                options: options
            )
            XCTFail("said, not taken for no way")
        } catch let e as KanteError { XCTAssertEqual(e.reason, .down) }
    }
}
