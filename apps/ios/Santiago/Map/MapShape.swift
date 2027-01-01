import CoreLocation
import UIKit

/// A line, an area or tiles on the ground of the map. The engine draws it (docs/map-engine.md, "Shapes").
struct MapShape: Identifiable, Equatable {
    enum Geometry {
        case line([CLLocationCoordinate2D])
        /// Several lines drawn as one (cheaper than a shape each).
        case lines([[CLLocationCoordinate2D]])
        case area([CLLocationCoordinate2D], holes: [[CLLocationCoordinate2D]] = [])
        case circle(CLLocationCoordinate2D, radius: Double)
        /// Pictures of a web map (`MapTiles`); there is room for one of them on the map.
        case tiles(MapTiles)
    }

    var id: String
    var geometry: Geometry
    /// Dynamic colours are taken as the map's theme has them.
    var stroke: UIColor?
    var width: ZoomCurve = 3
    var fill: UIColor?
    var alpha = 1.0
    /// Lengths of dashes and gaps in line widths, as in the web's `line-dasharray`.
    var dash: [Double]?
    var cap = CGLineCap.round
    var band = MapBand.lines
    /// At which zooms it is there; it comes and goes while the map is moved.
    var zooms = ZoomSpan.all
    /// Within the band, higher on top.
    var order = 0.0
    /// What a tap on it means next to others; nil: it cannot be tapped.
    var rank: MapTapRank?
    /// The line of a lift: tilted and from near its ropes are seen instead.
    var lift: Lift?
    enum Lift: String, Encodable { case open, closed }

    static func == (a: MapShape, b: MapShape) -> Bool {
        a.id == b.id && a.stroke == b.stroke && a.width == b.width && a.fill == b.fill && a.alpha == b.alpha && a
            .dash == b.dash && a.cap == b.cap && a.zooms == b.zooms && a.band == b.band && a.order == b.order && a
            .rank == b.rank && a.lift == b.lift && a.sameWay(as: b)
    }

    /// The same place on the ground.
    private func sameWay(as b: MapShape) -> Bool {
        func same(_ p: [CLLocationCoordinate2D], _ q: [CLLocationCoordinate2D]) -> Bool {
            // (as a rule it is the very same array)
            p.count == q.count &&
                (p.withUnsafeBufferPointer { a in q.withUnsafeBufferPointer { $0.baseAddress == a.baseAddress } }
                    || zip(p, q).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude })
        }
        func sameAll(_ p: [[CLLocationCoordinate2D]], _ q: [[CLLocationCoordinate2D]]) -> Bool {
            p.count == q.count && zip(p, q).allSatisfy(same)
        }
        switch (geometry, b.geometry) {
        case (.line(let p), .line(let q)): return same(p, q)
        case (.lines(let p), .lines(let q)): return sameAll(p, q)
        case (.area(let p, let h), .area(let q, let k)): return same(p, q) && sameAll(h, k)
        case (.circle(let p, let r), .circle(let q, let s)): return same([p], [q]) && r == s
        case (.tiles(let p), .tiles(let q)): return p == q
        default: return false
        }
    }

    /// Where it lies among all shapes of the map.
    var height: Double { Double(band.rawValue) * 1e6 + order }
}

/// As the engine is told of it, on the channels `shapes.…` and `overlay`.
extension MapShape {
    struct Told: Encodable, Equatable {
        var lines: [[[Double]]]?, area: [[[Double]]]?, circle: [Double]?
        var stroke: [Double]?, fill: [Double]?, width: [[Double]]?, dash: [Double]?
        var butt: Bool, zooms: [Double]?, order: Double
        /// What it says of a tap: the id.
        var tap: String?, lift: Lift?
    }
    struct Overlay: Encodable, Equatable {
        var address: String, deepest: Int, box: [Double], alpha: Double, from: Double
    }
    /// What the engine has near a point.
    struct Hit: Decodable { var set: String, tap: String, distance: Double }

    /// nil: it is no shape of the ground, but tiles.
    func told(_ theme: MapTheme) -> Told? {
        func ink(_ c: UIColor?) -> [Double]? {
            guard let c else { return nil }
            var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            c.resolvedColor(with: theme.traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return [r, g, b, a * alpha].map { min(1, max(0, Double($0))) }
        }
        var t = Told(
            stroke: ink(stroke), fill: ink(fill), width: stroke == nil ? nil : width.stops.map { [$0.zoom, $0.value] },
            dash: dash, butt: cap != .round,
            zooms: zooms == .all ? nil : [zooms.from - 0.01, zooms.to.isFinite ? zooms.to - 0.01 : 99],
            order: height, tap: rank == nil ? nil : id, lift: lift
        )
        switch geometry {
        case .line(let l): t.lines = [l.map(\.pair)]
        case .lines(let all): t.lines = all.map { $0.map(\.pair) }
        case .area(let ring, let holes): t.area = ([ring] + holes).map { $0.map(\.pair) }
        case .circle(let c, let radius): t.circle = c.pair + [radius]
        case .tiles: return nil
        }
        return t
    }

    var overlay: Overlay? {
        guard case .tiles(let t) = geometry else { return nil }
        return Overlay(address: t.template, deepest: t.deepest,
                       box: [t.box.west, t.box.south, t.box.east, t.box.north], alpha: alpha, from: zooms.from)
    }
}
