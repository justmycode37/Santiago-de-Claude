import CoreLocation
import Foundation

/// The lines or the rings of a shape: which part is drawn, and how far a tap is from it. On Mercator's square (0…1), where
/// what is straight on the map is straight.
nonisolated struct MapOutline: Sendable {
    var lines: [[CLLocationCoordinate2D]] = []
    /// The edge of an area, then its holes.
    var rings: [[CLLocationCoordinate2D]] = []

    private static func square(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        (
            (c.longitude + 180) / 360,
            MapFit.mercatorY(c.latitude)
        )
    }

    /// The part of a line between two shares of its length on the map (0…1).
    static func part(of line: [CLLocationCoordinate2D], _ share: ClosedRange<Double>) -> [CLLocationCoordinate2D] {
        guard line.count > 1, share.lowerBound > 0 || share.upperBound < 1 else { return line }
        let p = line.map(square), pieces = zip(p, p.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) },
            all = pieces.reduce(
                0,
                +
            )
        let from = share.lowerBound * all, to = share.upperBound * all
        guard all > 0, to > from else { return [] }
        func at(_ k: Int, _ t: Double) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: MapFit.latitude(mercatorY: p[k].y + (p[k + 1].y - p[k].y) * t),
                longitude: (p[k].x + (p[k + 1].x - p[k].x) * t) * 360 - 180
            )
        }
        var out: [CLLocationCoordinate2D] = [], done = 0.0
        for (k, l) in pieces.enumerated() where l > 0 {
            defer { done += l }
            guard done + l > from, done < to else { continue }
            if out.isEmpty { out.append(from > done ? at(k, (from - done) / l) : line[k]) }
            out.append(to < done + l ? at(k, (to - done) / l) : line[k + 1])
        }
        return out
    }

    /// A circle on the ground, `radius` in metres.
    static func circle(_ c: CLLocationCoordinate2D, radius: Double) -> [CLLocationCoordinate2D] {
        let m = square(c), r = radius / (MapZoom.equatorM * cos(c.latitude * .pi / 180))
        return (0 ... 72).map { k in
            let a = Double(k % 72) / 36 * .pi
            return CLLocationCoordinate2D(
                latitude: MapFit.latitude(mercatorY: m.y + r * sin(a)),
                longitude: (m.x + r * cos(a)) * 360 - 180
            )
        }
    }

    /// How far a place is from it, in shares of the world's width; 0 inside an area.
    func distance(to c: CLLocationCoordinate2D) -> Double {
        let p = Self.square(c)
        if !rings.isEmpty { return rings.reduce(false) { $0 != Self.contains($1, p) } ? 0 : .infinity }
        var best = Double.infinity
        for l in lines {
            guard var a = l.first.map(Self.square) else { continue }
            for q in l.dropFirst() {
                let b = Self.square(q), dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                let along: Double = (p.x - a.x) * dx + (p.y - a.y) * dy, t = l2 > 0 ? min(1, max(0, along / l2)) : 0
                best = min(best, hypot(a.x + dx * t - p.x, a.y + dy * t - p.y))
                a = b
            }
        }
        return best
    }

    private static func contains(_ ring: [CLLocationCoordinate2D], _ p: (x: Double, y: Double)) -> Bool {
        guard var a = ring.last.map(square) else { return false }
        var inside = false
        for q in ring {
            let b = square(q)
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            a = b
        }
        return inside
    }
}
