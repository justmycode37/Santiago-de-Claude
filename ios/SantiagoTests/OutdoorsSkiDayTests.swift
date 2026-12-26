// LOGIC_TEST
import XCTest
@testable import Santiago

/// Which valley station, and which journey there, against the web's cases (tools/test_extensions.mts, "Ski day").
final class OutdoorsSkiDayTests: XCTestCase {
    private static let verbier = "4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon"

    /// An area as the site has it.
    private func real(_ id: String) throws -> SportArea {
        let repo = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().appending(path: "../..").standardized
        return try SportParsing.area(Data(contentsOf: repo.appending(path: "ski/\(id).json")), id: id, sport: .ski)
    }
    private func names(_ id: String, max: Int = SkiDay.maxPlans) throws -> [String] { SkiDay.valleys(try real(id), max: max) { _ in nil }.map { $0.name ?? "" } }

    func testWhichValleyStation() throws {
        let adelboden = try names("adelboden-lenk", max: 99)
        XCTAssertEqual(adelboden.first, "Oey-Bergläger")
        XCTAssertFalse(adelboden.contains { $0.contains("Tschenten") }, "a small part on its own")
        XCTAssertLessThanOrEqual(try names("adelboden-lenk").count, SkiDay.maxPlans)
        // (a village's walk between two lifts, and a side that reaches 39 % of the area, are not cut off)
        XCTAssertTrue(try names("flumserberg").contains { $0.contains("Unterterzen") })
        XCTAssertTrue(try names("hoch-ybrig").contains { $0.contains("Weglosen") })
        // (no stop near any lift, as in Braunwald, up a funicular: all are compared)
        XCTAssertFalse(SkiDay.valleys(try real("braunwald")) { _ in .init(metres: SkiDay.stopM + 1, hasTrain: false) }.isEmpty)
    }

    func testTheOneByTheRailwayFirst() throws {
        let area = try real(Self.verbier), foot = try XCTUnwrap(area.lifts.first { $0.name?.hasPrefix("Châble") == true }).bottom
        let all = SkiDay.valleys(area) { .init(metres: 50, hasTrain: SportGeo.distM($0, foot) < 300) }, first = try XCTUnwrap(all.first)
        XCTAssertLessThan(SportGeo.distM(first.at, foot), 300, "\(all.map(\.name))")
        // closed only when no gondola there is open: Le Châble has two
        let other = try XCTUnwrap(area.lifts.firstIndex { $0.name == "Châble - Verbier" })
        XCTAssertNotEqual(other, first.lift)
        XCTAssertEqual([true, false, nil].map { state -> Bool in
            SkiDay.isShut(area, first, open: area.lifts.indices.map { $0 == first.lift ? false : $0 == other ? state : nil })
        }, [false, true, true])
        XCTAssertFalse(SkiDay.isShut(area, first, open: area.lifts.map { _ in nil }), "not known is not closed")
    }

    /// A lift named as out of service is no station, nor is the short unnamed chair lift beside it, which leads to the runs only by it.
    func testOutOfServiceIsNoStation() throws {
        let area = try real("glacier-3000"), reusch = area.lifts.filter { $0.name?.contains("Reusch") == true }, foot = try XCTUnwrap(reusch.first).bottom
        XCTAssertEqual(reusch.map(\.isOutOfService), [true])
        let all = SkiDay.valleys(area, max: 99) { _ in nil }
        XCTAssertTrue(all.contains { $0.name?.contains("Col du Pillon") == true })
        XCTAssertFalse(all.contains { SportGeo.distM($0.at, foot) < SportGeo.reachM })
        let path = [Out.p(8, 46), Out.p(8, 46.01)]
        for name in ["Reusch - Hors service", "Sessellift (ausser Betrieb)", "Lift außer Betrieb", "stillgelegte Gondel", "Funivia fuori servizio"] {
            XCTAssertTrue(Out.lift(name, "gondola", path).isOutOfService, name)
        }
        for name in ["Oldenegg", "Betrieb", nil] { XCTAssertFalse(Out.lift(name, "gondola", path).isOutOfService) }
    }

    /// From Verbier its own gondola is compared too, and still five at most.
    func testOneOnFootFromTheStart() throws {
        let area = try real(Self.verbier), chable = try XCTUnwrap(area.lifts.first { $0.name?.hasPrefix("Châble") == true }).bottom, verbier = Out.p(7.2283, 46.0966)
        func from(_ start: SportPoint?) -> [SkiDay.Valley] { SkiDay.valleys(area, from: start) { .init(metres: 50, hasTrain: SportGeo.distM($0, chable) < 300) } }
        func near(_ v: SkiDay.Valley) -> Bool { SportGeo.distM(v.at, verbier) <= SkiDay.nearM }
        let usual = from(nil), there = from(verbier)
        XCTAssertFalse(usual.contains(where: near))
        XCTAssertEqual(there.first(where: near)?.name?.contains("Médran"), true, "\(there.map(\.name))")
        XCTAssertEqual(there.count, SkiDay.maxPlans)
        XCTAssertEqual(there.dropLast(), usual.dropLast())
        XCTAssertEqual(from(Out.p(6.1423, 46.2102)), usual, "from Geneva")
    }

    private typealias Choice = (valley: SkiDay.Valley, trip: SkiDay.Trip)
    /// A station that reaches `km`, left and reached at these minutes.
    private func choice(_ name: String, _ km: Double, _ dep: Double, _ arr: Double, _ changes: Int = 0) -> Choice {
        (.init(lift: 0, name: name, kind: "gondola", at: Out.p(8, 46), km: km), .init(dep: dep * 60, arr: arr * 60, changes: changes))
    }
    private func order(_ list: Choice..., soonest: Bool = false) -> [String?] { SkiDay.ranked(list, soonest: soonest) { $0 }.map(\.valley.name) }

    func testWhichIsBest() {
        XCTAssertEqual(order(choice("far", 80, 0, 90), choice("near", 80, 60, 90)), ["near", "far"])
        XCTAssertEqual(order(choice("small", 20, 61, 90), choice("big", 80, 60, 90)), ["big", "small"])
        XCTAssertEqual(order(choice("small", 20, 75, 90), choice("big", 80, 60, 90)), ["small", "big"])
        XCTAssertEqual(order(choice("two", 80, 61, 90, 2), choice("one", 80, 60, 90, 1)), ["one", "two"])
        XCTAssertEqual(order(choice("late", 80, 60, 120), choice("soon", 80, 50, 100), soonest: true), ["soon", "late"])
        XCTAssertEqual(order(), [])
    }

    func testWhichJourney() {
        func pick(_ list: [(Double, Double)], _ walk: Double?, _ from: Double, _ by: Double, soonest: Bool = false) -> [Double]? {
            SkiDay.pick(list.map { .init(dep: $0.0, arr: $0.1, changes: 1) }, walkS: walk, from: from, by: by, soonest: soonest).map { [$0.trip.dep, $0.trip.arr, $0.index == nil ? 0 : 1] }
        }
        XCTAssertEqual(pick([(100, 200), (150, 260), (250, 310)], nil, 0, 300), [150, 260, 1])
        XCTAssertNil(pick([(100, 200)], nil, 120, 300))
        XCTAssertEqual(pick([(100, 200)], 50, 0, 300), [250, 300, 0])
        XCTAssertEqual(pick([(100, 200), (150, 190)], nil, 0, 500, soonest: true), [150, 190, 1])
        XCTAssertEqual(pick([(100, 200)], 60, 0, 500, soonest: true), [0, 60, 0])
        XCTAssertNil(pick([(600, 700)], nil, 0, 500, soonest: true))
    }

    private func at(_ day: String, _ time: String) -> Date { SwissTime.moment(date: day, time: time)! }

    func testTheUsualDay() {
        XCTAssertEqual(SkiDay.usual(now: at("2026-12-31", "07:59")).day, "2026-12-31")
        XCTAssertEqual(SkiDay.usual(now: at("2026-12-31", "08:00")).day, "2027-01-01")
        XCTAssertEqual(SkiDay.usual(now: at("2026-12-31", "00:10")).by, "09:00")
    }

    private func told(_ day: String, _ time: String) -> LiftRadar.Told { .init(at: at(day, time)) }
    /// Before the lifts run all are closed, and yesterday's say nothing of today.
    func testOnlyTodaysReportsCount() {
        let s = LiftRadar.Status(open: [false, true, true, nil, false], at: [told("2026-12-25", "07:30"), told("2026-12-25", "09:10"), told("2026-12-24", "15:00"), nil, told("2026-12-25", "17:00")], updated: told("2026-12-24", "15:00"))
        XCTAssertEqual(SkiDay.openToday(s, now: at("2026-12-25", "18:00")), [nil, true, nil, nil, nil])
    }

    func testTheAreasToChooseFrom() {
        func area(_ name: String, _ lon: Double, size: Double) -> SportAreaInfo { SportAreaInfo(id: name, name: name, box: SportBox(lon, 46, lon + size, 46 + size)) }
        let all = [area("Zermatt", 8, size: 0.1), area("Übungslift", 7, size: 0.01), area("Engelberg", 7.1, size: 0.1)]
        XCTAssertEqual(SkiDay.areas(all, named: "", near: Out.p(7, 46)).map(\.area.name), ["Engelberg", "Zermatt"], "a lift alone is no area for a day")
        XCTAssertEqual(SkiDay.areas(all, named: " ubung", near: Out.p(7, 46)).map(\.area.name), ["Übungslift"])
        XCTAssertEqual(SkiDay.areas(all, named: "x", near: Out.p(7, 46)).count, 0)
    }

    /// By its name, however typed, and by its villages.
    func testTheSearchFindsAnArea() throws {
        let areas = try SportParsing.areas(RepoFiles.data("ski/areas.json"))
        let stops = SkiDay.named(try XCTUnwrap(PlatformStore.unpack(RepoFiles.data("ios/Santiago/Resources/Data/Stops/platforms.bin"))))
        func find(_ q: String, _ stops: [SkiDay.NamedStop]) -> [String] { SkiDay.areas(areas, named: q, near: Out.p(8, 47), stops: stops).map(\.area.id) }
        for (q, want) in [
            ("Davos", ["parsenn", "jakobshorn", "rinerhorn", "pischa"]), ("Klosters", ["parsenn", "madrisa"]), ("St. Moritz", ["corviglia-corvatsch-furtschellas", "st-moritz-zuoz"]),
            ("st moritz", ["corviglia-corvatsch-furtschellas", "st-moritz-zuoz"]), ("Saas-Fee", ["saas-fee"]), ("Crans Montana", ["crans-montana"]), ("Hoch Ybrig", ["hoch-ybrig"]),
            ("Hochybrig", ["hoch-ybrig"]), ("Bettmeralp", ["aletsch-arena"]), ("Riederalp", ["aletsch-arena"]),
            ("Engadin", ["corviglia-corvatsch-furtschellas", "diavolezza-lagalb", "scuol-motta-naluns", "st-moritz-zuoz"]), ("Pontresina", ["diavolezza-lagalb"]),
        ] {
            let got = find(q, stops)
            XCTAssertTrue(want.allSatisfy(got.contains), "\(q): \(got)")
        }
        XCTAssertEqual(find("Interlaken", stops), [])
        XCTAssertFalse(find("au", stops).contains("arosa-lenzerheide"), "two letters are no village")
        XCTAssertEqual(find("Saas-Fee", stops).first, "saas-fee", "the one of that name first")
        XCTAssertEqual(find("Saas-Fee", []), ["saas-fee"])
        XCTAssertEqual(find("Grächen", []).count, 1)
    }
}
