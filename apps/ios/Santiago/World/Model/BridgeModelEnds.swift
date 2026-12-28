import Foundation
import simd

/// Where the deck of a landmark's model ends: how its street, path or track goes over into the ground's own picture of it.
nonisolated extension BridgeMesh {
    /// `apron` behind the deck of a landmark's model. That is as wide as the real one, with its pavements, and the ground's picture has a street as wide as a map does: from the one it goes over into the other straight, half a metre narrower on its wider side with every metre,
    /// within 8 to 16. Its kerbs run together there and come down to it, the pavements fade into the land beside them, and at the end the way itself. A track does the same with its bed.
    /// Where the land beside it falls away its rim stays on what is flat: from the paint down to a rim on the slope it would go through the land's edge.
    /// Where the land is higher than the deck before its end already it begins there, on the land. Where that is a slope beside the way it goes into it; up a bank before it the way goes on, and at a wall or a tunnel's mouth it ends (`BridgeHills`).
    /// - Parameters:
    ///   - line: the survey's, on which the model was made
    ///   - under: metres a road goes over into its street there with these rails in it (`road(over:_:_:_:)`)
    mutating func apron(
        _ line: Line,
        _ e: Int,
        _ model: LandmarkIndex.End,
        _ way: BridgeFile.Way,
        painted: Double,
        under: Double = 0
    ) {
        let whole = line.length, at = line.at(e == 0 ? 0 : whole), back = min(8, whole), sign = e == 0 ? -1.0 : 1,
            out = at.d * sign, was = line.at(e == 0 ? back : whole - back).d * sign
        let turn = model.bend ?? max(
            -0.02,
            min(0.02, atan2(was.x * out.y - was.y * out.x, simd_dot(was, out)) / max(4, back))
        ), on = model.on ?? 0, rise = model.rise.flatMap { $0.count == 5 ? $0 : nil } ?? Array(repeating: 0, count: 5),
        z = at.p.z + rise[2]
        // (half as wide as the ground has it: a road between its two lines, a track without the stones beside its sleepers; one of two tramways beside each other as far as to the middle between them)
        let own: Double = painted > 0 ? painted / 2 : way == .rail ? 1.5 : way == .narrow ? 1 : way == .tram ? 1.2 : 0
        let least = SIMD2<Double>(repeating: own), half = way == .tram ? simd_max(
            least,
            simd_min(model.deck, SIMD2<Double>(repeating: 2.2))
        ) : least
        let stones = way == .rail || way == .narrow ? 0.25 : 0,
            rim: SIMD2<Double> = own > 0 ? half + (stones + 0.1) : SIMD2(repeating: 0.75),
            paint: SIMD2<Double> = model.way.x > 0 ? model.way - stones : half, long = max(
                under,
                Self.narrowing(model, rim)
            ), one = max(1.25, long / 12)
        // (what is wider than that gets one more corner in its middle, for land that is not flat across)
        let more = own > 0 ? model.deck - paint - stones : model.deck, isWide = (
            left: more.x > 1.5,
            right: more.y > 1.5
        )
        /// The way's middle so many metres behind the deck's end, or before it, to the right from there, and the deck's height.
        func along(_ s: Double) -> (p: SIMD2<Double>, side: SIMD2<Double>, z: Double) {
            if s < 0, on + s < 0 { let a = line.at(e == 0 ? -on - s : whole + on + s); return (
                SIMD2(a.p.x, a.p.y),
                SIMD2(a.d.y, -a.d.x) * sign,
                a.p.z + rise[2] + ((model.back ?? rise[2]) - rise[2]) * min(1, -s / 8)
            ) }
            let a = turn * max(0, s), r = a / 2, go = SIMD2(
                out.x * cos(r) - out.y * sin(r),
                out.x * sin(r) + out.y * cos(r)
            ) * (abs(r) > 1e-6 ? s * sin(r) / r : s)
            return (
                SIMD2(at.p.x, at.p.y) + out * on + go,
                SIMD2(out.x * sin(a) + out.y * cos(a), out.y * sin(a) - out.x * cos(a)),
                z
            )
        }
        // (up to half a metre: more is no road)
        func isUnder(_ s: Double) -> Bool {
            let c = along(s)
            let across: [Double] = [-model.deck.x + 0.3, -model.deck.x / 2, 0, model.deck.y / 2, model.deck.y - 0.3]
            for (x, up) in zip(across, rise) { if let land = ground(c.p + c.side * x),
                                                  (-0.02 ... 0.5).contains(land - c.z - up + rise[2]) { return true }
            }
            return false
        }
        // (before a tunnel tracks may lie in the land for longer: Hardturmviadukt, 25 m; rails in a road begin with the first metre that road can, on the deck's own: it is wider, so the land comes over it sooner, and its strip would lie on theirs up to where they went on)
        let mouth = self.mouth(way, z: z, upTo: long + 2.5) { along($0).p },
            isMouth = mouth ?? 3 < 3 || (ground(along(3).p) ?? z) > z + 1.5, far: Double = isMouth ? 30 : 8,
            middle = (whole / 2).rounded(.down)
        let from = way == .tram ? min(8, middle) : stride(from: min(far, middle), to: 0, by: -1)
            .first { isUnder(-$0) } ?? 0
        layer = .laid
        defer { layer = .solid }
        var before: Int?, held = SIMD2<Double>(repeating: .infinity)
        let places: [Double] = Array(stride(from: -from, to: 0, by: 1)) + Array(stride(
            from: 0,
            to: long - one / 2,
            by: one
        )) + [long, long + 2.5]
        // (a tunnel's mouth ends it on any land; else that does, where it is over the deck and no bank)
        for s in Self.rows(places, to: mouth) {
            if s >= 0, isStopped(at: s, after: s - one, z: z, { along($0).p }) { break }
            let c = along(s), t = min(1, max(0, s / long)), wide = 1 - t, low = max(0, 1 - s / 3)
            let middle = ground(c.p)
            let edge = half + (paint - half) * wide, there = s > long ? 0 : min(1, (1.03 - t) * 5),
                beside = there * (1 - t * t)
            /// The last place to one side up to which the land has not fallen by more than 20 cm since the paint's edge.
            func flat(_ from: Double, _ to: Double, _ sign: Double) -> Double {
                guard let high = ground(c.p + c.side * from * sign) else { return to }
                var x = from
                while x < to {
                    let next = min(to, x + 0.5)
                    if let land = ground(c.p + c.side * next * sign), land < high - 0.2 { return max(from + 0.1, x) }
                    x = next
                }
                return to
            }
            var rims = simd_max(rim + (model.deck - rim) * wide, edge + stones)
            if s > 0 {
                let from = own > 0 ? edge + stones : .zero
                rims = simd_max(simd_min(SIMD2(flat(from.x, rims.x, -1), flat(from.y, rims.y, 1)), held), edge + stones)
                held = rims
            }
            /// A place across, how high the deck is there, how much of it there is, and how wide what is painted.
            func add(_ x: Double, _ up: Double, _ share: Double, _ paint: Double) {
                let q = c.p + c.side * x, deck = c.z + (up - rise[2]) * min(1, max(0, 1 - s / 2)),
                    land = ground(q) ?? deck - 0.05
                // (before the end what is not under the land is under the deck, but for rails)
                let on = land + 0.05,
                    high = s > 0 ? max(on, on + (deck - on) * low) : land > deck - 0.02 ? on : s < 0 && way != .tram ?
                    deck - 0.1 : deck
                let top = s > 0 ? max(deck, (middle ?? deck) + 0.05) : deck
                corners.append(Corner(
                    p: SIMD3(q.x, q.y, min(high, top + 0.55 + max(0, s) * 0.15)),
                    n: SIMD3(0, 0, 1),
                    tone: way.rawValue | Self.laid,
                    beside: x,
                    edge: paint,
                    high: share
                ))
            }
            let first = corners.count
            if own > 0 {
                let l = edge.x + stones, r = edge.y + stones
                add(-rims.x, rise[0], beside, edge.x)
                if isWide.left { add(-(rims.x + l) / 2, rise[0], (beside + there) / 2, edge.x) }
                add(-l, rise[0], there, edge.x)
                add(-l, rise[1], there, edge.x)
                add(-l / 2, (rise[1] + rise[2]) / 2, there, edge.x)
                add(0, rise[2], there, (edge.x + edge.y) / 2)
                add(r / 2, (rise[2] + rise[3]) / 2, there, edge.y)
                add(r, rise[3], there, edge.y)
                add(r, rise[4], there, edge.y)
                if isWide.right { add((rims.y + r) / 2, rise[4], (beside + there) / 2, edge.y) }
                add(rims.y, rise[4], beside, edge.y)
            } else {
                add(-rims.x, rise[0], 1 - t, 0)
                if isWide.left { add(-rims.x / 2, (rise[0] + rise[2]) / 2, 1 - t, 0) }
                add(0, rise[2], 1 - t, 0)
                if isWide.right { add(rims.y / 2, (rise[2] + rise[4]) / 2, 1 - t, 0) }
                add(rims.y, rise[4], 1 - t, 0)
            }
            if let before { for c in 0 ..< corners.count - first - 1 { quad(
                before + c,
                before + c + 1,
                first + c,
                first + c + 1
            ) } }
            before = first
        }
    }

    /// Metres within which a deck becomes as wide as what goes on behind it, `rim` from its middle.
    private static func narrowing(_ model: LandmarkIndex.End, _ rim: SIMD2<Double>) -> Double {
        min(
            16,
            max(8, 2 * (model.deck - rim).max())
        )
    }

    /// Metres from the end of a landmark's rails to that of the strip of a road they lie in: it covers the rails the ground's picture has there, and only where it fades are they seen. So these go on as far, and fade with it.
    func road(over p: BridgeFile.Piece, _ e: Int, _ model: LandmarkIndex.End,
              _ ends: [UInt64: LandmarkIndex.End]) -> Double
    {
        guard p.way == .tram else { return 0 }
        let file = index.file, k = file.points[e == 0 ? p.points.lowerBound : p.points.upperBound - 1], tip = SIMD2(
            point(k).x,
            point(k).y
        ), far = SIMD2(repeating: 12.0)
        let own = Line(p.points.map { point(file.points[$0]) }, [.zero]),
            way = own.at(e == 0 ? 0 : own.length).d * (e == 0 ? -1 : 1)
        var most = 0.0
        index.pieces(from: frame.place(tip - far), to: frame.place(tip + far)) { i in
            let r = file.pieces[i], painted = Self.painted(r)
            guard painted > 0 else { return }
            for g in 0 ..< 2 {
                guard let end = ends[LandmarkIndex.End.key(r.id, g)] else { continue }
                let line = Line(r.points.map { point(file.points[$0]) }, [.zero]),
                    at = line.at(g == 0 ? 0 : line.length), out = at.d * (g == 0 ? -1 : 1), off = tip - SIMD2(
                        at.p.x,
                        at.p.y
                    ), along = simd_dot(off, out), right = simd_dot(off, SIMD2(out.y, -out.x))
                guard abs(along) < 6, right > -end.deck.x, right < end.deck.y,
                      simd_dot(out, way) > 0.9 else { continue }
                most = max(
                    most,
                    Self.narrowing(end, SIMD2(repeating: painted / 2 + 0.1)) + (end.on ?? 0) - along - (model.on ?? 0)
                )
            }
        }
        return most
    }
}
