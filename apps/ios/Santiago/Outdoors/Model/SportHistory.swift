import Foundation

/// What was measured of one kind of run or trail.
nonisolated struct SportTally: Hashable, Sendable, Codable {
    var s = 0.0
    var m = 0.0
    var dz = 0.0
    var top = 0.0
}

/// The speeds measured, summed by day and by kind of run or trail: a run's difficulty ("easy"), or a trail's direction,
/// difficulty and slope in percent ("down2:-10"). Kept on the device only.
nonisolated struct SportHistory: Hashable, Sendable {
    typealias Day = [String: SportTally]
    private(set) var days: [String: Day] = [:]
    let sport: Sport

    /// Days kept.
    static let maxDays = 100

    init(_ sport: Sport, days: [String: Day] = [:]) {
        self.sport = sport
        self.days = days
        prune()
    }

    var isEmpty: Bool { days.isEmpty }
    var lastDay: String? { days.keys.max() }

    mutating func add(_ x: SportStretch, on day: String) {
        let key = sport == .ski ? SkiGrade(rawValue: x.grade)?.word ?? "" : "\(x.direction.rawValue)\(x.grade):\(Self.slope(x.rise / x.metres))"
        Self.add(&days[day, default: [:]], key, SportTally(s: x.seconds, m: x.metres, dz: x.rise, top: x.top), sport)
        prune()
    }

    /// The sums over some days (all by default): of each difficulty, or for bikes of each direction and difficulty ("down2"), and
    /// with `slopes` of each slope too.
    func tally(_ of: [String]? = nil, slopes: Bool = false) -> Day {
        var out: Day = [:]
        for day in (of ?? Array(days.keys)).sorted() {
            for (k, t) in (days[day] ?? [:]).sorted(by: { $0.key < $1.key }) {
                Self.add(&out, slopes ? k : String(k.prefix { $0 != ":" }), t, sport)
            }
        }
        return out
    }

    private mutating func prune() {
        for day in days.keys.sorted().dropLast(Self.maxDays) { days[day] = nil }
    }

    private static func add(_ sums: inout Day, _ key: String, _ x: SportTally, _ sport: Sport) {
        let t = sums[key] ?? SportTally()
        var sum = SportTally(s: t.s + x.s, m: t.m + x.m, dz: t.dz + x.dz, top: max(t.top, x.top))
        if sport == .mtb { sum = SportTally(
            s: round(sum.s, 10),
            m: round(sum.m, 10),
            dz: round(sum.dz, 100),
            top: round(sum.top, 10)
        ) }
        sums[key] = sum
    }

    /// Halves up, as JavaScript rounds.
    private static func round(_ x: Double, _ k: Double) -> Double {
        (x * k + 0.5).rounded(.down) / k
    }
    /// "-10": the slope in percent, in steps of two.
    private static func slope(_ g: Double) -> String {
        (g > 0 ? "+" : "-") + String(Int(round(abs(g) * 50, 1)) * 2)
    }

    // MARK: Your own speed

    /// Your speed on an easy run, or on the flat by bike (km/h); nil until enough was measured.
    var kmh: Double? {
        if sport == .ski {
            let runs = tally().sorted { $0.key < $1.key }.map { k, t in
                ["d": Double(SkiGrade(word: k)?.rawValue ?? 1), "s": t.s, "m": t.m]
            }
            return Rules.ask("sport", ["skiSpeed": runs])
        }
        return Rules.ask("sport", ["speed": ["level": segments(["down", "flat"]), "up": segments(["up"])]])
    }

    func climb(at kmh: Double) -> Double? {
        struct Climb: Encodable {
            var kmh: Double, up: [Sample]
        }
        return Rules.ask("sport", ["climb": Climb(kmh: kmh, up: segments(["up"]))])
    }

    private struct Sample: Encodable {
        let d: Int, m: Double, dz: Double, s: Double
    }

    private func segments(_ directions: [String]) -> [Sample] {
        tally(slopes: true).sorted { $0.key < $1.key }.compactMap { k, t in
            let kind = k.prefix { $0 != ":" }
            guard directions.contains(String(kind.dropLast())), let d = kind.last?.wholeNumberValue else { return nil }
            return Sample(d: d, m: t.m, dz: t.dz, s: t.s)
        }
    }

    // MARK: Kept

    var data: Data? { try? JSONEncoder().encode(days) }

    /// The history as kept; days and sums that are none, or that no day has, are left out.
    init(_ sport: Sport, data: Data) {
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var days: [String: Day] = [:]
        for (day, kinds) in raw where Self.isDay(day) {
            for (key, value) in kinds as? [String: Any] ?? [:] where Self.isKey(key, sport) {
                func number(_ k: String) -> Double? {
                    ((value as? [String: Any])?[k] as? NSNumber)?.doubleValue
                }
                guard let s = number("s"), let m = number("m"), let top = number("top"),
                      let dz = sport == .ski ? 0 : number("dz"),
                      (0.01 ... 1e6).contains(s), sport == .ski ? m >= 0 : m > 0, m <= 1e8, abs(dz) <= 1e7,
                      (0 ... 1000).contains(top) else { continue }
                days[day, default: [:]][key] = SportTally(s: s, m: m, dz: dz, top: top)
            }
        }
        self.init(sport, days: days)
    }

    private static func isKey(_ k: String, _ sport: Sport) -> Bool {
        sport == .ski ? SkiGrade(word: k) != nil : k
            .wholeMatch(of: #/((down|flat)[0-5]|up[0-3]):[+-][0-9]{1,3}/#) != nil
    }

    static func isDay(_ s: String) -> Bool {
        guard s.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil else { return false }
        let n = s.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let c = DateComponents(calendar: calendar, year: n[0], month: n[1], day: n[2])
        return c.isValidDate
    }
}
