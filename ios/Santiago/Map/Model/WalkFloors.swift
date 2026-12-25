import Foundation

/// A stretch of a walk that leaves the ground, on the floors of a station (`buildWalk` in src/app/xray.ts): how high it goes there in the world in 3D.
nonisolated struct WalkFloors: Sendable, Equatable {
    /// Shares of its line, as `MapShape.trim` counts.
    var range: ClosedRange<Double>
    /// A share of the line, and the metres over the ground it is at there; straight from one to the next.
    var steps: [SIMD2<Double>]
    /// Its ends lie on the ground. (Else it comes from a floor, or stays on one.)
    var starts = true, ends = true

    /// Metres along a flight of stairs for each it climbs, and those a lift takes: it goes straight up.
    private static let run = 1.65, lift = 0.05

    /// - Parameters:
    ///   - levels: the floor each point of the line is on
    ///   - lifts: the points at which a lift is taken
    ///   - height: of a floor, metres over the ground
    static func of(_ levels: [Double], _ measure: JourneyMapParts.Measure, lifts: Set<Int> = [], height: (Double) -> Double) -> [WalkFloors] {
        let m = measure.cum.map { $0 * 1000 }
        guard levels.count == m.count, m.count > 1 else { return [] }
        var out: [WalkFloors] = [], i = 0
        while i < levels.count {
            guard levels[i] != 0 else { i += 1; continue }
            var to = i
            while to + 1 < levels.count, levels[to + 1] != 0 { to += 1 }
            let from = max(0, i - 1)
            to = min(levels.count - 1, to + 1)
            i = to + 1
            let start = m[from], end = m[to], z = (from...to).map { height(levels[$0]) }
            guard end > start else { continue }
            /// Where it climbs: in the middle between the two points, as long as stairs are.
            let climbs = (from..<to).compactMap { k -> (a: Double, b: Double, dz: Double)? in
                let dz = z[k + 1 - from] - z[k - from]
                guard dz != 0 else { return nil }
                let long = lifts.contains(k) || lifts.contains(k + 1) ? min(Self.lift, end - start) : min(end - start, abs(dz) * run), a = min(max((m[k + 1] + m[k] - long) / 2, start), end - long)
                return (a, a + long, dz)
            }
            let marks = Set([start, end] + climbs.flatMap { [$0.a, $0.b] }).sorted()
            out.append(WalkFloors(range: measure.share(atKm: start / 1000)...measure.share(atKm: end / 1000),
                                  steps: marks.map { d in SIMD2(measure.share(atKm: d / 1000), climbs.reduce(z[0]) { $0 + $1.dz * min(1, max(0, (d - $1.a) / ($1.b - $1.a))) }) },
                                  starts: levels[from] == 0, ends: levels[to] == 0))
        }
        return out
    }
}
