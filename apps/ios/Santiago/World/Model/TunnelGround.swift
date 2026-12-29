import CoreLocation
import Foundation
import simd

/// What the ground's picture shows of roads and rails at the mouths of tunnels: the way up to the front, and dashes only from there on. OpenStreetMap has the mouth up to some 30 m before or behind
/// where swisstopo and the land's step have it: the dashes would lie on the open road, or the road would go up the slope over the tunnel.
nonisolated struct TunnelGround: Sendable {
    /// A hole on Mercator's square, and in metres from there.
    private struct Door: Sendable { var frame: LocalFrame, middle: SIMD2<Double>, right: SIMD2<Double>,
                                        way: SIMD2<Double>, half: Double, long: Double, before: Double
    }
    private var doors: [Door] = []
    var isEmpty: Bool { doors.isEmpty }

    /// Metres of a tunnel's line that may lie before its front, and metres it may be beside the hole.
    static let before = (usual: 40.0, further: 240.0), beside = 2.5
    /// Metres of dashes left out behind a front: they would lie on the wall and on the slope one looks at.
    static let behind = 60.0

    init(_ index: TunnelIndex, in r: MercatorRect) {
        for i in index.fronts(in: r, room: Self.before.further + 40) {
            let f = index.file.fronts[i]
            for h in index.file.holes[f.holes] {
                guard let m = TunnelMouth(index.file, f, h) else { continue }
                let long = zip(m.line, m.line.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
                doors.append(Door(
                    frame: LocalFrame(f.place),
                    middle: SIMD2(m.line[0].x, m.line[0].y),
                    right: f.right,
                    way: m.way,
                    half: m.half + Self.beside,
                    long: long,
                    before: h.isFurtherIn ? Self.before.further : Self.before.usual
                ))
            }
        }
    }

    /// A front on a tile of the map, in that tile's own units: what is painted of a way that goes in ends there, along the front, and not with a round end that would lie on the land behind it.
    struct Wall: Sendable {
        /// The middle of the opening, a little behind the front (`deep`), and the way in, across that.
        let at: SIMD2<Double>, inward: SIMD2<Double>
        fileprivate let way: SIMD2<Double>, half: Double, metre: Double
        /// Metres before a front a way may end whose round end still reaches behind it.
        static let before = 9.0
        /// Metres the picture goes on below the tube's floor: it is known to some decimetres only, and what is missing of it before the front was a pale line across the rails.
        static let deep = 0.4

        /// Whether a line that ends at a place, and comes from another, ends at this front.
        func ends(_ tip: SIMD2<Int32>, from last: SIMD2<Int32>) -> Bool {
            let v = (SIMD2<Double>(tip) - at) / metre, along = simd_dot(v, inward) + Self.deep,
                d = SIMD2<Double>(tip &- last)
            // (a tile's unit is up to half a metre)
            return along > -Self.before && along < 0.7 && abs(v.x * inward.y - v.y * inward.x) < half && simd_dot(
                d,
                way
            ) > 0.8 * simd_length(d)
        }
    }

    /// - Parameter extent: how many units a tile is wide
    func walls(on tile: TileKey, _ extent: Int) -> [Wall] {
        let n = Double(1 << Int(tile.level)), wide = Double(extent)
        return doors.map { d in
            let inward = SIMD2(-d.right.y, d.right.x), m = d.middle + d.way * (Wall.deep / max(
                0.4,
                simd_dot(d.way, inward)
            )), c = SIMD2(d.frame.x + m.x * d.frame.metre, d.frame.y - m.y * d.frame.metre)
            // (down the page is south)
            return Wall(
                at: (c * n - SIMD2(Double(tile.x), Double(tile.y))) * wide,
                inward: SIMD2(-d.right.y, -d.right.x),
                way: SIMD2(d.way.x, -d.way.y),
                half: d.half,
                metre: d.frame.metre * n * wide
            )
        }
    }

    /// What of a line that goes through a front is asked for.
    enum Part { case tunnelBefore, tunnelBehind, wayBehind }

    /// The part of a line that goes through a front, as numbers of its points (1.5: half way from the second to the third): of a tunnel's what lies before it or the first of what lies behind it, of any other way what lies behind it.
    /// - Parameters:
    ///   - count: how many points it has; at: where they are
    func parts(_ part: Part, _ count: Int, _ at: (Int) -> CLLocationCoordinate2D) -> [ClosedRange<Double>] {
        guard count > 1, !doors.isEmpty else { return [] }
        let line = (0 ..< count).map { i in let p = at(i); return SIMD2(
            LocalFrame.x(p.longitude),
            LocalFrame.y(p.latitude)
        ) }
        var low = line[0], high = line[0]
        for p in line { low = simd_min(low, p); high = simd_max(high, p) }
        var out: [ClosedRange<Double>] = []
        for d in doors {
            let c = SIMD2(d.frame.x + d.middle.x * d.frame.metre, d.frame.y - d.middle.y * d.frame.metre),
                room = (d.half + 1) * d.frame.metre
            guard c.x > low.x - room, c.x < high.x + room, c.y > low.y - room, c.y < high.y + room else { continue }
            // Metres from the hole's middle: along the front, and across the way in.
            let normal = SIMD2(-d.right.y, d.right.x), p = line.map { SIMD2($0.x - c.x, c.y - $0.y) / d.frame.metre }
            for i in 0 ..< count - 1 {
                let a = simd_dot(p[i], normal), b = simd_dot(p[i + 1], normal)
                guard (a < 0) != (b < 0) else { continue }
                let t = a / (a - b), q = p[i] + (p[i + 1] - p[i]) * t, u = p[i + 1] - p[i]
                // (what only crosses there is another way)
                guard abs(simd_dot(q, d.right)) < d.half,
                      abs(simd_dot(u, d.way)) > 0.8 * simd_length(u) else { continue }
                // From the front to the side that is asked for, as far as the line goes; but of a tunnel's no more than its end, and over a tunnel no further than that is built.
                let goesOn = (part == .tunnelBefore) == (a < 0) ? -1 : 1, from = Double(i) + t,
                    most = part == .tunnelBefore ? d.before : part == .tunnelBehind ? Self.behind : d.long
                var v = from, long = 0.0
                while true {
                    let next = goesOn > 0 ? min(Double(count - 1), v.rounded(.down) + 1) : max(0, v.rounded(.up) - 1)
                    if next == v { break }
                    func place(_ v: Double) -> SIMD2<Double> {
                        let i = min(count - 2, Int(v)); return p[i] +
                            (p[i + 1] - p[i]) * (v - Double(i))
                    }
                    let step = simd_distance(place(v), place(next))
                    if long + step >
                        most { v += Double(goesOn) * abs(next - v) * (most - long) / step; long = most; break }
                    (v, long) = (next, long + step)
                }
                if part == .tunnelBefore, long >= most { continue }
                if abs(v - from) > 1e-6 { out.append(min(v, from) ... max(v, from)) }
            }
        }
        return Self.joined(out)
    }

    /// In order, and what overlaps as one.
    static func joined(_ some: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        some.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { out, r in
            if let l = out.last, r.lowerBound <= l.upperBound { out[out.count - 1] = l.lowerBound ... max(
                l.upperBound,
                r.upperBound
            ) } else { out.append(r) }
        }
    }
    /// What is left of some ranges without others.
    static func without(_ some: [ClosedRange<Double>], _ gone: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        some.flatMap { r in
            var from = r.lowerBound, out: [ClosedRange<Double>] = []
            for g in gone where g.upperBound > from && g.lowerBound < r.upperBound {
                if g.lowerBound > from + 1e-6 { out.append(from ... g.lowerBound) }
                from = max(from, g.upperBound)
            }
            return from < r.upperBound - 1e-6 ? out + [from ... r.upperBound] : out
        }
    }
}
