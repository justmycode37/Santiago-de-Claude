// LOGIC_TEST
import XCTest
@testable import Santiago

/// Opening hours with seasons, as the places of the app's own data have them.
final class SeasonalHoursTests: XCTestCase {

    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testPlainWeeksAndTheUnknownDay() {
        let day = OpeningHours.WallClock(year: 2027, month: 1, day: 14)
        let values = ["plain": "24/7", "weekly": "Tu-Su 10:00-17:00",
                      "split": "Mo-Fr 08:00-12:00,14:00-18:00, Sa,Su 09:00-16:00; PH off"]
        let batch = values.merging(["winter": "Jan 10:00-16:00", "summer": "Jul 10:00-16:00",
                                    "unknown": "Jan 10:00-sunset"]) { _, new in new }
        let result = SeasonalHours.weeks(batch, on: day)
        for (id, hours) in values { XCTAssertEqual(result[id], hours) }
        XCTAssertEqual(result["winter"], "10:00-16:00")
        XCTAssertEqual(result["summer"], "off")
        XCTAssertNil(result["unknown"])
        XCTAssertEqual(SeasonalHours.intervals("Th 10:00-12:00,13:30-17:00", on: day), [[600, 720], [810, 1020]])
    }

    func testHolidaysAndEves() {
        func spans(_ value: String, _ date: Int) -> [[Int]]? {
            let day = OpeningHours.WallClock(year: 2026, month: 12, day: date)
            return SeasonalHours.weeks(["door": value], on: day)["door"]
                .flatMap { SeasonalHours.intervals($0, on: day) }
        }
        XCTAssertNil(spans("Mo-Su 10:00-17:00", 26))
        XCTAssertEqual(spans("Mo-Su 10:00-17:00", 27), [[600, 1020]])
        XCTAssertEqual(spans("Mo-Su,PH 10:00-17:00", 26), [[600, 1020]])
        XCTAssertNil(spans("Mo-Su 10:00-17:00; PH off", 26))
        XCTAssertEqual(spans("24/7", 26), [[0, 2880]])
        XCTAssertNil(spans("Tu-Su 10:00-17:00", 24))
        XCTAssertNil(spans("Tu-Su 10:00-17:00; PH off", 24))
        XCTAssertEqual(spans("Fr-Su 10:00-17:00", 24), [])
        XCTAssertEqual(spans("Tu-Su,PH 10:00-17:00; Dec 24 off", 24), [])
        XCTAssertEqual(spans("Tu-Su,PH 10:00-17:00", 24), [[600, 1020]])
        XCTAssertEqual(spans("Tu-Su 10:00-17:00; Dec 24 10:00-14:00", 24), [[600, 840]])
        XCTAssertEqual(spans("24/7", 24), [[0, 2880]])
    }

    /// From Christmas Eve to 2 January a place is only said to be open where its hours speak of holidays, of that very day, or are always the same.
    func testTheAppsPlacesOverTheHolidays() {
        let data = ExploreData { name in
            try? Data(contentsOf: RepoFiles.root
                .appending(path: "apps/ios/Santiago/Resources/Data/Explore/\(name).json"))
        }
        for (day, name) in [
            ("2026-12-24", "Dec 24"),
            ("2026-12-25", "Dec 25"),
            ("2026-12-26", "Dec 26"),
            ("2026-12-31", "Dec 31"),
            ("2027-01-01", "Jan 01"),
            ("2027-01-02", "Jan 02")
        ] {
            let wall = OpeningHours.WallClock(AppClock.parse("\(day)T11:00")!)
            let values = Dictionary(data.trips.map { ($0.id, $0.hours) }, uniquingKeysWith: { first, _ in first })
            let weeks = SeasonalHours.weeks(values, on: wall)
            var open = 0
            for t in data.trips where !t.isOutside {
                guard let week = weeks[t.id], let spans = SeasonalHours.intervals(week, on: wall),
                      spans.contains(where: { $0[0] <= 840 && $0[1] >= max(660, $0[0]) + 60 }) else { continue }
                open += 1
                XCTAssertTrue(
                    ["PH", "24/7", "Mo-Su 00:00-24:00", name].contains(where: t.hours.contains),
                    "\(day): \(t.name), \(t.hours)"
                )
            }
            XCTAssertGreaterThan(open, 5, day)
        }
    }

    /// All of the app's places, once a month: read, or known not to be, and most of them are.
    func testTheAppsPlaces() {
        let data = ExploreData { name in
            try? Data(contentsOf: RepoFiles.root
                .appending(path: "apps/ios/Santiago/Resources/Data/Explore/\(name).json"))
        }
        let places = data.trips.filter { !$0.isOutside }, first = OpeningHours.WallClock(year: 2027, month: 1, day: 1)
        for n in stride(from: 0, to: 365, by: 31) {
            let values = Dictionary(places.map { ($0.id, $0.hours) }, uniquingKeysWith: { first, _ in first })
            let weeks = SeasonalHours.weeks(values, on: first.adding(days: n))
            let unknown = places.filter { weeks[$0.id] == nil }
            XCTAssertLessThan(unknown.count, places.count / 20, "day \(n): \(unknown.map(\.hours))")
        }
    }
}

private nonisolated enum SeasonalHours {
    private struct Query: Encodable {
        var values: [String: String]
        var now: OpeningHours.WallClock
    }

    static func weeks(_ values: [String: String], on day: OpeningHours.WallClock) -> [String: String] {
        Rules.ask(.hours, ["weeks": Query(values: values, now: day)]) ?? [:]
    }

    /// An absent key is uncertain. An empty list means explicitly closed.
    static func intervals(_ values: [String: String], on day: OpeningHours.WallClock) -> [String: [[Int]]] {
        Rules.ask(.hours, ["intervals": Query(values: values, now: day)]) ?? [:]
    }

    static func intervals(_ value: String, on day: OpeningHours.WallClock) -> [[Int]]? {
        intervals(["place": value], on: day)["place"]
    }
}
