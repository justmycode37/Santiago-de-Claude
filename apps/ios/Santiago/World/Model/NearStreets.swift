import CoreLocation
import Foundation

/// The streets round a place, from swisstopo's map tile it lies in (`streets` of apps/web/src/app/tracking.ts).
nonisolated enum NearStreets {
    /// So near to the tile's edge streets may be missing: nothing is said there.
    static let edge = 42.0

    /// The tile a place lies in; nil: its edge is too near.
    static func key(_ p: CLLocationCoordinate2D) -> TileKey? {
        func at(_ east: Double, _ north: Double) -> TileKey {
            let c = LiveGeo.offset(p, east: east, north: north), n = Double(1 << WorldNames.finest)
            return TileKey(WorldNames.finest, Int(LocalFrame.x(c.longitude) * n), Int(LocalFrame.y(c.latitude) * n))
        }
        let k = at(-edge, -edge)
        return k == at(edge, edge) ? k : nil
    }

    /// Every piece of its streets and paths, not its rails.
    static func pieces(_ tile: VectorTile, _ key: TileKey) -> [WalkCues.Street] {
        guard let l = tile.layers["transportation"] else { return [] }
        let n = Double(1 << Int(key.level)), size = Double(l.extent)
        func place(_ p: SIMD2<Int32>) -> CLLocationCoordinate2D {
            let x = (Double(key.x) + Double(p.x) / size) / n, y = (Double(key.y) + Double(p.y) / size) / n
            return CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: x * 360 - 180)
        }
        var out: [WalkCues.Street] = []
        for f in l.features where f.kind == .line {
            let kind = l.value(f, "class")
            if kind == .text("rail") || kind == .text("transit") { continue }
            let isSeparated = isSaid(l.value(f, "brunnel")) || l
                .value(f, "subclass") == .text("steps") || isSaid(l.value(
                    f,
                    "layer"
                ))
            for line in f.lines {
                let points = l.points[l.lines[line]].map(place)
                out += zip(points, points.dropFirst()).map { .init(a: $0, b: $1, isSeparated: isSeparated) }
            }
        }
        return out
    }

    private static func isSaid(_ v: MapValue) -> Bool {
        switch v {
        case .text(let t): !t.isEmpty && Double(t) != 0
        case .number(let n): n != 0
        case .flag(let b): b
        default: false
        }
    }
}
