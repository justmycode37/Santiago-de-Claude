// LOGIC_TEST
import XCTest
@testable import Santiago

/// Which valley station, and which journey there, against the web's cases (apps/web/tests/test_extensions.mts, "Ski day").
final class OutdoorsSkiDayTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private static let verbier = "4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon"

    /// An area as the site has it.
    private func real(_ id: String) throws -> SportArea {
        let repo = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .appending(path: "../../..").standardized
        return try SportParsing.area(Data(contentsOf: repo.appending(path: "data/ski/\(id).json")), id: id, sport: .ski)
    }
    private func names(_ id: String, max: Int? = nil) throws -> [String] {
        SkiDay.valleys(
            try real(id),
            max: max
        ) { _ in nil }.map { $0.name ?? "" }
    }

    func testWhichValleyStation() throws {
        let adelboden = try names("adelboden-lenk", max: 99)
        XCTAssertEqual(adelboden.first, "Oey-Bergläger")
        XCTAssertFalse(adelboden.contains { $0.contains("Tschenten") }, "a small part on its own")
        XCTAssertLessThanOrEqual(try names("adelboden-lenk").count, 5)
        // (a village's walk between two lifts, and a side that reaches 39 % of the area, are not cut off)
        XCTAssertTrue(try names("flumserberg").contains { $0.contains("Unterterzen") })
        XCTAssertTrue(try names("hoch-ybrig").contains { $0.contains("Weglosen") })
        // (no stop near any lift, as in Braunwald, up a funicular: all are compared)
        XCTAssertFalse(SkiDay.valleys(try real("braunwald")) { _ in
            .init(metres: .infinity, hasTrain: false)
        }.isEmpty)
    }

    /// Of a lift whose name on the map says that it does not run any more one hears nowhere that it is closed.
    func testNotToALiftOutOfService() throws {
        let area = try real("glacier-3000")
        XCTAssertTrue(area.lifts.contains { $0.name == "Reusch - Oldenegg - Hors-service" })
        XCTAssertFalse(try names("glacier-3000", max: 99).contains { $0.contains("Hors-service") })
        let bottom = Out.p(8, 46), top = Out.p(8, 46.01)
        let labels = ["Lac (Hors Service)", "ausser Betrieb", "Außer Betrieb", "Stillgelegter Skilift",
                      "impianto dismesso", "Lac", ""]
        let closed = labels.map { name in
            let lift = Out.lift(name, "t-bar", [bottom, top])
            return SkiRouter.route(Out.area(lifts: [lift]), from: bottom, to: top) == nil
        }
        XCTAssertEqual(closed, [true, true, true, true, true, false, false])
    }

    /// Only so many are planned to; one that is on foot from where you start is always among them.
    func testTheOneOnFootIsCompared() throws {
        let area = try real(Self.verbier)
        func valleys(_ max: Int, _ start: SportPoint? = nil) -> [SkiDay.Valley] {
            SkiDay.valleys(
                area,
                max: max,
                start: start
            ) { _ in nil }
        }
        let all = valleys(99), five = valleys(5)
        let near = try XCTUnwrap(all.dropFirst(5).first { v in
            !five.contains { SportGeo.distM($0.at, v.at) <= 1500 }
        }), with = valleys(
            5,
            near.at
        )
        XCTAssertEqual(with.count, 5)
        XCTAssertEqual(Array(with.prefix(4)), Array(five.prefix(4)))
        XCTAssertLessThanOrEqual(SportGeo.distM(with[4].at, near.at), 1500)
        XCTAssertEqual(valleys(5, five[1].at), five, "it is one of them anyway")
        XCTAssertEqual(valleys(5, Out.p(9, 47)), five)
    }

    func testTheOneByTheRailwayFirst() throws {
        let area = try real(Self.verbier),
            foot = try XCTUnwrap(area.lifts.first { $0.name?.hasPrefix("Châble") == true }).bottom
        let all = SkiDay.valleys(area) { .init(metres: 50, hasTrain: SportGeo.distM($0, foot) < 300) },
            first = try XCTUnwrap(all.first)
        XCTAssertLessThan(SportGeo.distM(first.at, foot), 300, "\(all.map(\.name))")
        let isolated = SkiDay.valleys(area) {
            .init(metres: SportGeo.distM($0, foot) < 100 ? 800 : .infinity, hasTrain: false)
        }
        XCTAssertEqual(isolated.map(\.lift), [first.lift])
        // closed only when no gondola there is open: Le Châble has two
        let other = try XCTUnwrap(area.lifts.firstIndex { $0.name == "Châble - Verbier" })
        XCTAssertNotEqual(other, first.lift)
        let comparison = SkiDay.Comparison(
            lifts: area.lifts.map { SkiDay.Lift($0) },
            offers: [.init(lift: first.lift, km: first.km, trips: [], walk: 60)],
            from: 0, by: 300, longest: 60, soonest: false
        )
        XCTAssertEqual([true, false, nil].map { (state: Bool?) -> Bool? in
            let open = area.lifts.indices.map { $0 == first.lift ? false : $0 == other ? state : nil }
            return comparison.ranked(open: open).first?.shut
        }, [false, true, true])
        XCTAssertEqual(comparison.ranked().first?.shut, false, "not known is not closed")
    }

    private let lift = SkiDay.Lift(Out.lift("Lift", "gondola", [Out.p(8, 46), Out.p(8, 46.01)]))
    private typealias Choice = (name: String, km: Double, trip: SkiDay.Trip)
    private func choice(_ name: String, _ km: Double, _ dep: Double, _ arr: Double, _ changes: Int = 0) -> Choice {
        (name, km, .init(dep: dep * 60, arr: arr * 60, changes: changes))
    }

    private func order(_ list: Choice..., soonest: Bool = false) -> [String] {
        let offers = list.enumerated().map { i, c in
            SkiDay.Offer(lift: i, km: c.km, trips: [c.trip], walk: nil)
        }
        return SkiDay.Comparison(
            lifts: Array(repeating: lift, count: list.count),
            offers: offers,
            from: 0, by: 10000, longest: 600, soonest: soonest
        ).ranked().map { list[$0.lift].name }
    }

    func testWhichIsBest() {
        XCTAssertEqual(order(choice("far", 80, 0, 90), choice("near", 80, 60, 90)), ["near", "far"])
        XCTAssertEqual(order(choice("small", 20, 61, 90), choice("big", 80, 60, 90)), ["big", "small"])
        XCTAssertEqual(order(choice("small", 20, 75, 90), choice("big", 80, 60, 90)), ["small", "big"])
        XCTAssertEqual(order(choice("two", 80, 61, 90, 2), choice("one", 80, 60, 90, 1)), ["one", "two"])
        XCTAssertEqual(order(choice("late", 80, 60, 120), choice("soon", 80, 50, 100), soonest: true), ["soon", "late"])
        XCTAssertEqual(order(), [])
    }

    func testWhichJourney() {
        func pick(_ list: [(Double, Double)], _ walk: Int?, _ from: Int, _ by: Int,
                  soonest: Bool = false) -> [Double]?
        {
            let trips = list.map { SkiDay.Trip(dep: $0.0, arr: $0.1, changes: 1) }
            return SkiDay.Comparison(
                lifts: [lift],
                offers: [.init(lift: 0, km: 10, trips: trips, walk: walk)],
                from: from, by: by, longest: 600, soonest: soonest
            ).ranked().first.map { [$0.dep, $0.arr, $0.index == nil ? 0 : 1] }
        }
        XCTAssertEqual(pick([(100, 200), (150, 260), (250, 310)], nil, 0, 300), [150, 260, 1])
        XCTAssertNil(pick([(100, 200)], nil, 120, 300))
        XCTAssertEqual(pick([(100, 200)], 50, 0, 300), [250, 300, 0])
        XCTAssertEqual(pick([(100, 200), (150, 190)], nil, 0, 500, soonest: true), [150, 190, 1])
        XCTAssertEqual(pick([(100, 200)], 60, 0, 500, soonest: true), [0, 60, 0])
        XCTAssertNil(pick([(600, 700)], nil, 0, 500, soonest: true))
    }

    private func at(_ day: String, _ time: String) -> Date {
        SwissTime.moment(date: day, time: time)!
    }

    func testTheUsualDay() {
        XCTAssertEqual(SkiDay.usual(now: at("2026-12-31", "07:59")).day, "2026-12-31")
        XCTAssertEqual(SkiDay.usual(now: at("2026-12-31", "08:00")).day, "2027-01-01")
        XCTAssertEqual(SkiDay.usual(now: at("2026-12-31", "00:10")).by, "09:00")
    }

    /// Before the lifts run all are closed, and yesterday's say nothing of today.
    func testOnlyTodaysReportsCount() {
        let s = LiftRadar.Status(
            open: [false, true, true, nil, false],
            at: [
                at("2026-12-25", "07:30"),
                at("2026-12-25", "09:10"),
                at("2026-12-24", "15:00"),
                nil,
                at("2026-12-25", "17:00")
            ],
            updated: at("2026-12-24", "15:00")
        )
        XCTAssertEqual(SkiDay.openToday(s, now: at("2026-12-25", "18:00")), [nil, true, nil, nil, nil])
        XCTAssertEqual(SkiDay.openToday(s, now: at("2026-12-25", "09:00")), [nil, nil, nil, nil, nil])
    }
}
