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
    /// Measured for this long, your own speed can be used (s).
    static let enoughS = 600.0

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
            let sums = tally().sorted { $0.key < $1.key }
            let s = sums.reduce(0) { $0 + $1.value.s },
                easy = sums.reduce(0) { $0 + $1.value.m / (SkiGrade(word: $1.key)?.pace ?? 1) }
            return s >= Self.enoughS ? min(80, max(5, Self.round(easy / s * 3.6, 1))) : nil
        }
        let ridden = segments(["down", "flat"]), s = ridden.reduce(0) { $0 + $1.tally.s }
        guard s >= Self.enoughS else { return nil }
        var kmh = BikePrefs().kmh
        guard climb(at: kmh) != nil else { return Self.solve(s, 6, 40, 1) { Self.time(ridden, $0, $0 * 37.5) } }
        for _ in 0 ..< 3 {
            let climb = climb(at: kmh) ?? 0
            kmh = Self.solve(s, 6, 40, 1) { Self.time(ridden, $0, climb) }
        }
        return kmh
    }

    /// The height you climb by bike in an hour (m), at that speed on the flat; nil until enough was measured.
    func climb(at kmh: Double) -> Double? {
        let ridden = segments(["up"]), s = ridden.reduce(0) { $0 + $1.tally.s }
        return s < Self.enoughS ? nil : Self.solve(s, 100, 2000, 10) { Self.time(ridden, kmh, $0) }
    }

    private func segments(_ directions: [String]) -> [(grade: Int, tally: SportTally)] {
        tally(slopes: true).sorted { $0.key < $1.key }.compactMap { k, t in
            let kind = k.prefix { $0 != ":" }
            return directions.contains(String(kind.dropLast())) ? kind.last?.wholeNumberValue.map { ($0, t) } : nil
        }
    }

    private static func time(_ ridden: [(grade: Int, tally: SportTally)], _ kmh: Double, _ climb: Double) -> Double {
        ridden.reduce(0) { $0 + BikeRouter.seconds(
            $1.tally.m,
            rising: $1.tally.dz,
            grade: $1.grade,
            kmh: kmh,
            climb: climb
        ) }
    }

    /// The x at which `time` is s, between lo and hi, to the nearest step.
    private static func solve(_ s: Double, _ lo: Double, _ hi: Double, _ step: Double,
                              time: (Double) -> Double) -> Double
    {
        var lo = lo, hi = hi
        for _ in 0 ..< 30 {
            let mid = (lo + hi) / 2
            if time(mid) > s { lo = mid } else { hi = mid }
        }
        return round((lo + hi) / 2 / step, 1) * step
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
