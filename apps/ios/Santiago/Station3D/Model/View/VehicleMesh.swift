import Foundation
import simd

/// The shells of trains, trams and buses (station3d-solid.ts `coachGeometry`, `skin`): a profile drawn out along the
/// coach, with a sloping nose where it is an end of the train, and what is painted on its sides.
nonisolated enum VehicleMesh {
    typealias V3 = SIMD3<Float>
    enum Shape: String, Hashable, Sendable {
        case doubleDeck, loco, tram, singleDeck, bus
        /// Across and up, in metres, round the outside from the foot of one side to the other.
        var profile: [SIMD2<Float>] {
            let half: [(Float, Float)] = switch self {
            case .doubleDeck: [(1.4, 0.6), (1.42, 3.35), (1.3, 4.1), (0.9, 4.48), (0, 4.6)]
            case .loco: [(1.48, 0.7), (1.5, 3.0), (1.32, 3.65), (0.8, 3.92), (0, 3.98)]
            case .tram: [(1.15, 0.35), (1.17, 2.95), (1.02, 3.35), (0.5, 3.5), (0, 3.52)]
            case .singleDeck: [(1.3, 0.5), (1.33, 2.95), (1.2, 3.5), (0.62, 3.74), (0, 3.78)]
            case .bus: [(1.27, 0.3), (1.28, 2.75), (1.15, 3.05), (0, 3.12)]
            }
            return half.map { SIMD2(-$0.0, $0.1) } + half.dropLast().reversed().map { SIMD2($0.0, $0.1) }
        }
    }
    enum Paint: String, Hashable, Sendable { case first, second, both, restaurant, loco, plain, single, tram, bus }

    /// One look of a shell: coaches that share it share their picture.
    struct Skin: Hashable,
        Sendable { var shape: Shape; var paint: Paint; var length: Float; var noseA: Bool; var noseB: Bool }

    static func skin(_ car: TrainLayout.Car, in l: TrainLayout) -> Skin {
        let loco = car.coach?.kind == .loco, len = Float((car.s1 - car.s0 - 0.4).rounded(toPlaces: 1))
        let shape: Shape = l.kind == .tram ? .tram : l.kind == .bus ? .bus : loco ? .loco : l
            .narrow ? .singleDeck : .doubleDeck
        let paint: Paint = switch l.kind {
        case .tram: .tram
        case .bus: .bus
        case .train:
            if loco { .loco } else if l.narrow { .single } else if car.coach?.kind == .restaurant { .restaurant } else {
                switch car.coach?
                    .classes { case .first: .first; case .second: .second; case .both: .both; case nil: .plain }
            }
        }
        return Skin(shape: shape, paint: paint, length: len, noseA: car.noseA, noseB: car.noseB)
    }

    private static func perimeter(_ prof: [SIMD2<Float>]) -> [Float] {
        prof.indices.dropFirst()
            .reduce(into: [0]) { $0.append($0[$1 - 1] + distance(
                prof[$1],
                prof[$1 - 1]
            )) }
    }

    /// The shell along +x from 0, its floor at 0; uv: along, round the profile.
    static func shell(_ s: Skin) -> (body: MeshData, edges: MeshData) {
        let L = s.length, prof = s.shape.profile, n = prof.count, base = prof[0].y, per = perimeter(prof),
            P = per[n - 1], N = min(
                3.4,
                L / 3
            ), N1 = N * 1.1 / 3.4
        typealias Ring = (x: Float, wide: Float, high: Float)
        let front: [Ring] = s.noseA ? [(0, 0.84, 0.5), (N1, 0.95, 0.8), (N, 1, 1)] : [(0, 1, 1)]
        let back: [Ring] = s.noseB ? [(L - N, 1, 1), (L - N1, 0.95, 0.8), (L, 0.84, 0.5)] : [(L, 1, 1)]
        let rings = front + back, bare = [SIMD2<Float>](repeating: SIMD2(-1, -1), count: 4)
        func p(_ r: Ring, _ k: Int) -> V3 {
            V3(r.x, base + (prof[k].y - base) * r.high, prof[k].x * r.wide)
        }
        var m = MeshData(), e = MeshData()
        let c = SIMD4<Float>(repeating: 1)
        for (a, b) in zip(rings, rings.dropFirst()) {
            for k in 0 ..< n {
                let j = (k + 1) % n, v0 = per[k] / P, v1 = j == 0 ? 1.0 : per[j] / P
                m.quad(
                    p(a, k),
                    p(a, j),
                    p(b, j),
                    p(b, k),
                    c,
                    uv: j == 0 ? bare : [SIMD2(a.x / L, v0), SIMD2(a.x / L, v1), SIMD2(b.x / L, v1), SIMD2(b.x / L, v0)]
                )
            }
            for k in [0, 1, n - 2, n - 1, n / 2] { e.line(p(a, k), p(b, k), c) }
        }
        for (i, r) in [rings[0], rings[rings.count - 1]].enumerated() {
            let mid = V3(r.x, base + (2.2 - base) * r.high, 0), none = (
                SIMD2<Float>(repeating: -1),
                SIMD2<Float>(repeating: -1),
                SIMD2<Float>(repeating: -1)
            )
            for k in 0 ..< n {
                let j = (k + 1) % n
                if i == 0 { m.triangle(mid, p(r, j), p(r, k), c, uv: none) } else { m.triangle(
                    mid,
                    p(r, k),
                    p(r, j),
                    c,
                    uv: none
                ) }
                e.line(p(r, k), p(r, j), c)
            }
        }
        return (m, e)
    }

    /// How far round the profile (0…1) a height lies on the first side.
    static func along(_ shape: Shape, height h: Float) -> Float {
        let prof = shape.profile, per = perimeter(prof), P = per[per.count - 1]
        for i in 1 ..< prof.count where prof[i].y > prof[i - 1].y && h <= prof[i].y {
            return (per[i - 1] + (per[i] - per[i - 1]) * max(0, (h - prof[i - 1].y) / (prof[i].y - prof[i - 1].y))) / P
        }
        return 0.5
    }

    /// What is painted on both sides, in metres along and up.
    struct Mark: Sendable {
        enum Kind: Sendable { case window, faint, frame, door, number(String) }; var kind: Kind; var x0: Float,
                                                                                                     x1: Float,
                                                                                                     h0: Float,
                                                                                                     h1: Float
    }
    static func marks(_ s: Skin) -> [Mark] {
        let L = s.length
        var out = [Mark(kind: .frame, x0: 0.3, x1: L - 0.3, h0: 0.62, h1: 0.72)]
        func add(_ k: Mark.Kind, _ x0: Float, _ x1: Float, _ h0: Float, _ h1: Float) {
            out.append(Mark(
                kind: k,
                x0: x0,
                x1: x1,
                h0: h0,
                h1: h1
            ))
        }
        let doorIn = Float(TrainLayout.doorInM), noseIn = Float(TrainLayout.noseDoorM), rail = [
            (s.noseA ? noseIn : doorIn) - 0.9,
            L - (s.noseB ? noseIn : doorIn) - 0.5
        ]
        switch s.paint {
        case .single, .tram, .bus:
            let one = s.paint == .single, top: Float = one ? 2.45 : s.paint == .tram ? 2.55 : 2.6
            let doors = one ? rail : s.paint == .tram ? [L / 2 - 0.65] : L > 9 ? [0.9, L / 2 - 0.6] : [L / 2 - 0.6]
            let w: Float = one ? 1.3 : 1.1, pad: Float = one ? 0.15 : 0.1
            var x: Float = one ? 0.6 : 0.5
            while x + w < L - (one ? 0.5 : 0.4) {
                if !doors.contains(where: { x + w > $0 - pad && x < $0 + (one ? 1.45 : 1.4) }) { add(
                    .window,
                    x,
                    x + w,
                    one ? 1.2 : 1.15,
                    top
                ) }
                x += one ? 1.75 : 1.55
            }
            for d in doors { add(.door, d, d + 1.3, one ? 0.55 : 0.45, one ? 2.5 : top) }
        case .loco:
            for x in [0.4, L - 2.6] { add(.window, x, x + 2.2, 2.3, 3.2) }
            var x: Float = 4.2
            while x + 1.2 < L - 4.2 { add(.faint, x, x + 1.2, 2.2, 2.9); x += 2.2 }
        default:
            add(.frame, 0.3, L - 0.3, 4.02, 4.1)
            for d in rail { add(.door, d, d + 1.4, 0.75, 2.55) }
            var x: Float = 4.4
            while x + 1.5 < L -
                4.2 { add(.window, x, x + 1.5, 1.3, 2.15); add(.window, x, x + 1.5, 2.65, 3.55); x += 1.95 }
            if s.paint == .first || s
                .paint == .both { add(.frame, 0.3, s.paint == .first ? L - 0.3 : L / 2, 3.72, 3.86) }
            let numbers = s.paint == .first ? ["1", "1"] : s.paint == .second ? ["2", "2"] : s.paint == .both ? [
                "1",
                "2"
            ] : []
            for (i, n) in numbers.enumerated() { let x = i == 0 ? 2.9 : L - 2.9; add(
                .number(n),
                x - 0.6,
                x + 0.6,
                2.72,
                3.48
            ) }
        }
        return out
    }
}

private nonisolated extension Double {
    func rounded(toPlaces n: Int) -> Double {
        let k = pow(10, Double(n)); return (self * k).rounded() / k
    }
}
