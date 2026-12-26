import Foundation
import simd

/// Where the deck of a landmark's model ends: how its street, path or track goes over into the ground's own picture of it.
nonisolated extension BridgeMesh {
    /// `apron` behind the deck of a landmark's model. That is as wide as the real one, with its pavements, and the ground's picture has a street as wide as a map does: from the one it goes over into the other within a quarter more metres than the two differ,
    /// and at least 8. Its kerbs run together there and come down to it, the pavements fade into the land beside them, and at the end the way itself. A track does the same with its bed.
    /// - Parameter high: the end of the survey's line above the sea, as the model has it: `line` has come to the land there
    mutating func apron(_ line: Line, _ e: Int, _ model: LandmarkIndex.End, high: Double, _ way: BridgeFile.Way, painted: Double) {
        let whole = line.length, at = line.at(e == 0 ? 0 : whole), back = min(8, whole), sign = e == 0 ? -1.0 : 1, out = at.d * sign, was = line.at(e == 0 ? back : whole - back).d * sign
        let turn = model.bend ?? max(-0.02, min(0.02, atan2(was.x * out.y - was.y * out.x, simd_dot(was, out)) / max(4, back))), on = model.on ?? 0, rise = model.rise ?? Array(repeating: 0, count: 5), z = high + rise[2]
        // (half as wide as the ground has it: a road between its two lines, a track without the stones beside its sleepers)
        let half = painted > 0 ? painted / 2 : way == .rail ? 1.5 : way == .narrow ? 1 : way == .tram ? 1.2 : 0, stones = way == .rail || way == .narrow ? 0.25 : 0, rim = half > 0 ? half + stones + 0.1 : 0.75
        let paint = model.way.x > 0 ? model.way - stones : SIMD2(repeating: half), long = max(8, 1.25 * abs(model.deck.x + model.deck.y - 2 * half)), one = max(1.25, long / 12)
        layer = .laid
        defer { layer = .solid }
        var before: Int?
        for s in Array(stride(from: 0, to: long - one / 2, by: one)) + [long, long + 2.5] {
            let a = turn * s, r = a / 2, go = SIMD2(out.x * cos(r) - out.y * sin(r), out.x * sin(r) + out.y * cos(r)) * (abs(r) > 1e-6 ? s * sin(r) / r : s), look = SIMD2(out.x * cos(a) - out.y * sin(a), out.x * sin(a) + out.y * cos(a)), side = SIMD2(look.y, -look.x)
            let p = SIMD2(at.p.x, at.p.y) + out * on + go, t = min(1, s / long), wide = 1 - t * t * (3 - 2 * t), low = max(0, 1 - s / 3)
            // (a tunnel begins there)
            if let land = ground(p), land > z + 1 + s * 0.15 { break }
            let edge = SIMD2(repeating: half) + (paint - half) * wide, rims = simd_max(SIMD2(repeating: rim) + (model.deck - rim) * wide, edge + stones), there = s > long ? 0 : min(1, (1.03 - t) * 5), beside = there * (1 - t * t)
            /// A place across, how high the deck is there, how much of it there is, and how wide what is painted.
            func add(_ x: Double, _ up: Double, _ share: Double, _ paint: Double) {
                let q = p + side * x, land = (ground(q) ?? z) + 0.05, deck = z + (up - rise[2]) * max(0, 1 - s / 2)
                corners.append(Corner(p: SIMD3(q.x, q.y, s == 0 ? deck : max(land, land + (deck - land) * low)), n: SIMD3(0, 0, 1), tone: way.rawValue | Self.laid, beside: x, edge: paint, high: share))
            }
            let first = corners.count
            if half > 0 {
                let l = edge.x + stones, r = edge.y + stones
                add(-rims.x, rise[0], beside, edge.x)
                add(-l, rise[0], there, edge.x)
                add(-l, rise[1], there, edge.x)
                add(-l / 2, (rise[1] + rise[2]) / 2, there, edge.x)
                add(0, rise[2], there, (edge.x + edge.y) / 2)
                add(r / 2, (rise[2] + rise[3]) / 2, there, edge.y)
                add(r, rise[3], there, edge.y)
                add(r, rise[4], there, edge.y)
                add(rims.y, rise[4], beside, edge.y)
            } else {
                add(-rims.x, rise[0], 1 - t, 0)
                add(0, rise[2], 1 - t, 0)
                add(rims.y, rise[4], 1 - t, 0)
            }
            if let before { for c in 0..<corners.count - first - 1 { quad(before + c, before + c + 1, first + c, first + c + 1) } }
            before = first
        }
    }
}
