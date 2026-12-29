import CoreLocation
import simd

/// How high the rails of a station lie, for the journey's line and the vehicles on them: the drawn land is flatter there than it is.
nonisolated struct StationRails: Sendable {
    /// A piece of track, metres round the station's middle; heights over its level.
    private struct Piece: Sendable { var a: SIMD3<Float>, b: SIMD3<Float> }
    private var pieces: [Piece] = [], cells: [SIMD2<Int32>: [Int32]] = [:]
    let frame: LocalFrame, level: Double
    /// Where they are.
    private(set) var square: MercatorRect

    private static let cell: Float = 16
    /// How far beside the middle of a track something still is on it, metres: the next one is 3.8 m away or more.
    static let beside: Float = 1.8

    init(_ tracks: [WorldStationPlan.Track], frame: LocalFrame, level: Double) {
        (self.frame, self.level, square) = (
            frame,
            level,
            MercatorRect(west: frame.x, north: frame.y, east: frame.x, south: frame.y)
        )
        var reach: Float = 0
        for t in tracks {
            for (a, b) in zip(t.line, t.line.dropFirst()) where a != b {
                let n = Int32(pieces.count), low = simd_min(a, b) - Self.beside, high = simd_max(a, b) + Self.beside,
                    from = Self.key(low), to = Self.key(high)
                pieces.append(Piece(a: a, b: b))
                reach = max(
                    reach,
                    simd_reduce_max(simd_max(simd_abs(SIMD2(low.x, low.y)), simd_abs(SIMD2(high.x, high.y))))
                )
                for x in from.x ... to.x { for y in from.y ... to.y { cells[SIMD2(x, y), default: []].append(n) } }
            }
        }
        let far = Double(reach) * frame.metre
        square = MercatorRect(west: frame.x - far, north: frame.y - far, east: frame.x + far, south: frame.y + far)
    }

    private static func key(_ p: SIMD3<Float>) -> SIMD2<Int32> {
        SIMD2(
            Int32((p.x / cell).rounded(.down)),
            Int32((p.y / cell).rounded(.down))
        )
    }

    /// Metres above the sea of the nearest rail; nil beside the tracks.
    func height(at place: CLLocationCoordinate2D) -> Double? {
        let m = SIMD2<Float>(frame.metres(place))
        guard abs(m.x) < 5000, abs(m.y) < 5000, let near = cells[Self.key(SIMD3(m, 0))] else { return nil }
        var best = Self.beside, up: Float?
        for i in near {
            let p = pieces[Int(i)], a = SIMD2(p.a.x, p.a.y), d = SIMD2(p.b.x, p.b.y) - a, l = simd_length_squared(d)
            let t = l > 0 ? simd_clamp(simd_dot(m - a, d) / l, 0, 1) : 0, off = simd_distance(m, a + d * t)
            if off < best { (best, up) = (off, p.a.z + (p.b.z - p.a.z) * t) }
        }
        return up.map { level + Double($0) }
    }
}
