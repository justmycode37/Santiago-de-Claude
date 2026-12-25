import CoreLocation
import Foundation
import simd

/// How high the way lies in short tunnels and underpasses, whose floor is known from one mouth to the other: whoever goes through one stands on that, not on the hill over it. (Of longer ones only the first
/// metres are known: nobody is to go in and come out on the slope.)
nonisolated struct TunnelFloors: Sendable {
    /// A straight piece of a floor: where it begins and where it leads, metres round the country's middle; how long, how high and how steep it is, and how far beside its middle one is still in it.
    private struct Piece: Sendable { var from: SIMD2<Double>, along: SIMD2<Double>, long: Double, sea: Double, rise: Double, half: Double, way: TunnelFile.Way }
    private var cells: [SIMD2<Int32>: [Piece]] = [:]

    private static let frame = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), cell = 64.0
    /// Metres the ways of the maps and the survey's may be apart.
    static let room = 2.0

    init(_ file: TunnelFile) {
        for f in file.fronts {
            let own = LocalFrame(f.place), at = Self.frame.metres(f.place), scale = own.metre / Self.frame.metre
            for h in file.holes[f.holes] where h.isThrough {
                let line = file.points[h.line], half = (h.wide / 2 + Self.room) * scale
                for (a, b) in zip(line, line.dropFirst()) {
                    let p = at + SIMD2(a.x, a.y) * scale, q = at + SIMD2(b.x, b.y) * scale, long = simd_distance(p, q)
                    guard long > 0.01 else { continue }
                    let piece = Piece(from: p, along: (q - p) / long, long: long, sea: f.sea + a.z, rise: (b.z - a.z) / long, half: half, way: h.way)
                    let low = Self.square(simd_min(p, q) - half), high = Self.square(simd_max(p, q) + half)
                    for x in low.x...high.x { for y in low.y...high.y { cells[SIMD2(x, y), default: []].append(piece) } }
                }
            }
        }
    }
    private static func square(_ p: SIMD2<Double>) -> SIMD2<Int32> { SIMD2(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down))) }

    /// Calls `add` with the height of each floor one may be on here, metres above the sea, and how far beside its middle it is.
    /// - Parameter toward: where one goes, of any length: what only crosses is another way; zero: not known, and so none
    func each(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ goes: (TunnelFile.Way) -> Bool, _ add: (Double, Double) -> Void) {
        let long = simd_length(toward)
        guard long > 0, !cells.isEmpty else { return }
        let p = Self.frame.metres(c)
        guard let near = cells[Self.square(p)] else { return }
        for f in near where goes(f.way) {
            let v = p - f.from, s = simd_dot(v, f.along)
            guard s >= 0, s <= f.long, abs(simd_dot(toward, f.along)) > 0.85 * long else { continue }
            let beside = abs(v.x * f.along.y - v.y * f.along.x)
            if beside < f.half { add(f.sea + f.rise * s, beside) }
        }
    }

    /// The one whose middle is nearest.
    func floor(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay) -> Double? {
        var best: (sea: Double, beside: Double)?
        each(at: c, toward: toward, { way.goes(in: $0) }) { sea, beside in if beside < best?.beside ?? .infinity { best = (sea, beside) } }
        return best?.sea
    }
}

nonisolated extension WorldWay {
    /// Whether it goes where a tunnel for that is. (On foot one goes along roads, too.)
    func goes(in t: TunnelFile.Way) -> Bool {
        switch self {
        case .rail: t.isRail
        case .road: !t.isRail && t != .path
        case .path: !t.isRail
        }
    }
}
