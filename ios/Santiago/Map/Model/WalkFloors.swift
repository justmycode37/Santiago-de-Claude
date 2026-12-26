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
    static let run = 1.65, lift = 0.05

    /// What is drawn across such a stretch, metres in size: the treads of its stairs so far to each side, or arrows so far apart with arms of a length.
    enum Marks: Sendable, Equatable { case treads(half: Double), arrows(every: Double, arm: Double) }

    /// Where along it the treads are, metres: one for each 75 cm up or down (`stairTreads` in src/bridge-decks.ts).
    /// - Parameter p: metres along, and the height there
    static func treads(_ p: [SIMD2<Double>]) -> [Double] {
        func climb(_ i: Int) -> Double { p[i].x - p[i - 1].x > lift * 2 ? p[i].y - p[i - 1].y : 0 }
        var out: [Double] = [], i = 1
        while i < p.count {
            guard climb(i) != 0 else { i += 1; continue }
            var j = i
            while j + 1 < p.count, climb(j + 1) * climb(i) > 0 { j += 1 }
            let from = p[i - 1].y, dz = p[j].y - from, n = max(1, Int((abs(dz) / 0.75).rounded()))
            for k in 1..<n {
                let h = from + dz * Double(k) / Double(n)
                while i < j, (p[i].y - h) * dz < 0 { i += 1 }
                out.append(p[i - 1].x + (p[i].x - p[i - 1].x) * (h - p[i - 1].y) / (p[i].y - p[i - 1].y))
            }
            i = j + 1
        }
        return out
    }

    /// Where along it the arrows are, metres: only where it is level.
    static func arrows(_ p: [SIMD2<Double>], every: Double) -> [Double] {
        guard var next = p.first.map({ $0.x + every / 2 }), every > 0 else { return [] }
        var out: [Double] = []
        for (a, b) in zip(p, p.dropFirst()) {
            if a.y != b.y { if next < b.x { next = b.x + every / 2 }; continue }
            while next <= b.x { out.append(next); next += every }
        }
        return out
    }
}
