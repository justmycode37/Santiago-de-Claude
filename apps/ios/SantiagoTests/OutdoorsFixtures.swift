// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// Made-up areas and fixes for the ski, bike and hiking tests (the web's apps/web/tests/test_extensions.mts).
enum Out {
    nonisolated static let degree = 1 / 111_195.0
    /// A metre to the east at 46° north.
    nonisolated static let east = degree / cos(46 * .pi / 180)

    static func p(_ lon: Double, _ lat: Double) -> SportPoint {
        SportPoint(lon, lat)
    }

    static func lift(
        _ name: String?,
        _ kind: String,
        _ path: [SportPoint],
        seconds: Double? = nil,
        goesOn: Bool = false,
        unconfirmed: Bool = false
    ) -> SportLift {
        SportLift(name: name, kind: kind, path: path, seconds: seconds, goesOn: goesOn, unconfirmed: unconfirmed)
    }

    static func run(_ name: String?, _ grade: SkiGrade?, _ path: [SportPoint], twoWay: Bool = false) -> SportWay {
        SportWay(name: name, grade: grade?.rawValue, twoWay: twoWay, path: path)
    }

    static func trail(
        _ name: String?,
        _ kind: String,
        _ c: [(Double, Double, Double)],
        grade: Int? = nil,
        oneWay: Bool = false
    ) -> SportWay {
        SportWay(
            name: name,
            grade: grade,
            twoWay: !oneWay,
            kind: kind,
            path: c.map { SportPoint($0.0, $0.1) },
            heights: c.map(\.2)
        )
    }

    static func area(
        _ id: String = "test",
        box: SportBox = SportBox(7.99, 46, 8.01, 46.02),
        lifts: [SportLift] = [],
        ways: [SportWay] = [],
        places: [SportPlace] = []
    ) -> SportArea {
        SportArea(id: id, name: "Test", box: box, lifts: lifts, ways: ways, places: places)
    }

    /// "lift:Lift way:Red", without the walks; "none" without a route.
    static func kinds(_ r: SportRoute?) -> String {
        guard let r else { return "none" }
        return r.legs.filter { $0.kind != .walk }.map { ($0.kind == .lift ? "lift:" : "way:") + $0.name }
            .joined(separator: " ")
    }

    static func near(_ x: Double, _ want: Double, _ share: Double = 0.03) -> Bool {
        abs(x / want - 1) <= share
    }

    /// A repeatable 0…1.
    struct Random {
        var seed = 7919
        mutating func next() -> Double {
            seed = seed * 16807 % 2_147_483_647
            return Double(seed) / 2_147_483_647
        }
    }

    // MARK: Fixes

    nonisolated static let start = 1e12

    static func fix(_ p: SportPoint, seconds: Double, accuracy: Double = 5, speed: Double? = nil) -> LiveFix {
        LiveFix(coordinate: p.coordinate, accuracy: accuracy, time: start + seconds * 1000, speed: speed)
    }

    /// A fix a second from a to b at a speed (m/s), swaying `side` metres to the east and west and `jitter` metres along.
    static func fixes(
        _ a: SportPoint,
        _ b: SportPoint,
        _ speed: Double,
        side: Double = 0,
        jitter: Double = 0,
        accuracy: Double = 5,
        phone: Double? = nil
    ) -> [LiveFix] {
        let n = Int(SportGeo.distM(a, b) / speed)
        return (0 ... n).map { i in
            let t = n == 0 ? 0 : Double(i) / Double(n), sign = i % 2 == 0 ? -1.0 : 1.0
            return fix(
                p(a.lon + (b.lon - a.lon) * t + sign * side * east,
                  a.lat + (b.lat - a.lat) * t + sign * jitter * degree),
                seconds: Double(i),
                accuracy: accuracy,
                speed: phone
            )
        }
    }

    static func track(_ sport: Sport, _ fixes: [LiveFix], _ area: SportArea, simulated: Bool = false) -> SportHistory {
        var tracker = SportTracker(sport), history = SportHistory(sport)
        for f in fixes { if let x = tracker.step(area, f, simulated: simulated) { history.add(x, on: "2026-12-12") } }
        return history
    }

    static func day(_ from: String, plus days: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .gmt
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: f.date(from: from)!.addingTimeInterval(Double(days) * 86400))
    }
}
