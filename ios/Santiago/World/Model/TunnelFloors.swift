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

    /// Metres that may be missing between what the file has of a floor from both mouths.
    static let gap = 12.0

    init(_ file: TunnelFile) {
        /// A floor from its mouth inwards, and which way it goes at its inner end.
        struct Half { var line: [SIMD3<Double>], toward: SIMD2<Double>, half: Double, way: TunnelFile.Way, front: Int }
        var some: [Half] = [], ends: [SIMD2<Int32>: [Int]] = [:]
        for (i, f) in file.fronts.enumerated() {
            let own = LocalFrame(f.place), at = Self.frame.metres(f.place), scale = own.metre / Self.frame.metre
            for h in file.holes[f.holes] {
                let line = file.points[h.line].map { SIMD3(at.x + $0.x * scale, at.y + $0.y * scale, f.sea + $0.z) }
                guard line.count > 1, case let a = line[line.count - 2], case let b = line[line.count - 1], case let d = SIMD2(b.x - a.x, b.y - a.y), simd_length(d) > 0.01 else { continue }
                ends[Self.square(SIMD2(b.x, b.y)), default: []].append(some.count)
                some.append(Half(line: line, toward: simd_normalize(d), half: (h.wide / 2 + Self.room) * scale, way: h.way, front: i))
            }
        }
        for (i, h) in some.enumerated() {
            // The half that comes towards it from the other mouth.
            let e = h.line[h.line.count - 1], end = SIMD2(e.x, e.y), low = Self.square(end - Self.gap), high = Self.square(end + Self.gap)
            var other: (i: Int, away: Double)?
            for x in low.x...high.x { for y in low.y...high.y { for j in ends[SIMD2(x, y)] ?? [] {
                let o = some[j], q = o.line[o.line.count - 1], away = simd_distance(SIMD2(q.x, q.y), end)
                guard o.front != h.front, o.way.isRail == h.way.isRail, away < min(Self.gap, other?.away ?? .infinity), abs(q.z - e.z) < 1.5, simd_dot(o.toward, h.toward) < -0.7 else { continue }
                other = (j, away)
            } } }
            guard let other else { continue }
            for (a, b) in zip(h.line, h.line.dropFirst()) { add(a, b, h.half, h.way) }
            if i < other.i { add(e, some[other.i].line[some[other.i].line.count - 1], h.half, h.way) }
        }
    }
    private mutating func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ half: Double, _ way: TunnelFile.Way) {
        let p = SIMD2(a.x, a.y), q = SIMD2(b.x, b.y), long = simd_distance(p, q)
        guard long > 0.05 else { return }
        let low = Self.square(simd_min(p, q) - half), high = Self.square(simd_max(p, q) + half), piece = Piece(from: p, along: (q - p) / long, long: long, sea: a.z, rise: (b.z - a.z) / long, half: half, way: way)
        for x in low.x...high.x { for y in low.y...high.y { cells[SIMD2(x, y), default: []].append(piece) } }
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
