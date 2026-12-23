import CoreLocation
import MapKit
import UIKit

/// A line, an area or tiles on the ground of the map.
struct MapShape: Identifiable, Equatable {
    enum Geometry {
        case line([CLLocationCoordinate2D])
        /// Several lines drawn as one (cheaper than a shape each).
        case lines([[CLLocationCoordinate2D]])
        case area([CLLocationCoordinate2D], holes: [[CLLocationCoordinate2D]] = [])
        case circle(CLLocationCoordinate2D, radius: Double)
        /// Pictures of a web map (`MapTiles`).
        case tiles(MKTileOverlay)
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
    /// The part of a `.line` that is drawn, in shares of its length on the map (0…1): one line in two looks, the way behind
    /// you and the way ahead, is two shapes that differ in this. Changing it costs nothing but drawing.
    var trim: ClosedRange<Double>?
    /// At which zooms it is there; it comes and goes while the map is moved.
    var zooms = ZoomSpan.all
    /// Within the band, higher on top.
    var order = 0.0
    /// Over Apple's names and buildings, or (as a rule) under them.
    var aboveLabels = false
    /// What a tap on it means next to others; nil: it cannot be tapped.
    var rank: MapTapRank?

    static func == (a: MapShape, b: MapShape) -> Bool {
        a.id == b.id && a.sameLook(as: b) && a.band == b.band && a.order == b.order && a.aboveLabels == b.aboveLabels && a.rank == b.rank && a.sameWay(as: b)
    }

    func sameLook(as b: MapShape) -> Bool {
        stroke == b.stroke && width == b.width && fill == b.fill && alpha == b.alpha && dash == b.dash && cap == b.cap && trim == b.trim && zooms == b.zooms
    }

    /// The same place on the ground: only its look has to change.
    func sameWay(as b: MapShape) -> Bool {
        func same(_ p: [CLLocationCoordinate2D], _ q: [CLLocationCoordinate2D]) -> Bool {
            p.count == q.count && zip(p, q).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
        }
        func sameAll(_ p: [[CLLocationCoordinate2D]], _ q: [[CLLocationCoordinate2D]]) -> Bool { p.count == q.count && zip(p, q).allSatisfy(same) }
        switch (geometry, b.geometry) {
        case (.line(let p), .line(let q)): return same(p, q)
        case (.lines(let p), .lines(let q)): return sameAll(p, q)
        case (.area(let p, let h), .area(let q, let k)): return same(p, q) && sameAll(h, k)
        case (.circle(let p, let r), .circle(let q, let s)): return same([p], [q]) && r == s
        case (.tiles(let p), .tiles(let q)): return p === q
        default: return false
        }
    }

    fileprivate func overlay() -> MKOverlay {
        switch geometry {
        case .line(let c): return MKPolyline(coordinates: c, count: c.count)
        case .lines(let l): return MKMultiPolyline(l.map { MKPolyline(coordinates: $0, count: $0.count) })
        case .area(let c, let holes):
            return MKPolygon(coordinates: c, count: c.count, interiorPolygons: holes.map { MKPolygon(coordinates: $0, count: $0.count) })
        case .circle(let c, let r): return MKCircle(center: c, radius: r)
        case .tiles(let t): return t
        }
    }
}

/// A shape on the map with its overlay and what draws it.
final class PlacedShape {
    let overlay: MKOverlay
    let surface: MapSurface
    private(set) var shape: MapShape
    let renderer: MKOverlayRenderer
    private var drawnWidth = 0.0
    private var ink: UIColor?
    /// The map's zoom is not one of its own.
    private(set) var isOut = false

    init(_ shape: MapShape, surface: MapSurface, theme: MapTheme, zoom: Double) {
        self.shape = shape
        self.surface = surface
        overlay = shape.overlay()
        renderer = switch overlay {
        case let o as MKPolyline: MKPolylineRenderer(polyline: o)
        case let o as MKMultiPolyline: MKMultiPolylineRenderer(multiPolyline: o)
        case let o as MKPolygon: MKPolygonRenderer(polygon: o)
        case let o as MKCircle: MKCircleRenderer(circle: o)
        case let o as MKTileOverlay: MKTileOverlayRenderer(tileOverlay: o)
        default: MKOverlayRenderer(overlay: overlay)
        }
        style(theme: theme, zoom: zoom)
    }

    func update(_ shape: MapShape, theme: MapTheme, zoom: Double) {
        self.shape = shape
        style(theme: theme, zoom: zoom)
    }

    func style(theme: MapTheme, zoom: Double) {
        isOut = !shape.zooms.contains(zoom)
        renderer.alpha = isOut ? 0 : shape.alpha
        pauseTiles()
        if let line = renderer as? MKPolylineRenderer {
            line.strokeStart = CGFloat(shape.trim?.lowerBound ?? 0)
            line.strokeEnd = CGFloat(shape.trim?.upperBound ?? 1)
        }
        guard let r = renderer as? MKOverlayPathRenderer else { return }
        ink = shape.stroke?.resolvedColor(with: theme.traits)
        r.fillColor = shape.fill?.resolvedColor(with: theme.traits)
        r.lineCap = shape.cap
        r.lineJoin = .round
        setWidth(shape.width.value(at: zoom), r)
    }

    /// Tiles that are not seen are not loaded.
    private func pauseTiles() {
        guard let t = overlay as? MapTiles, t.isPaused != isOut else { return }
        t.isPaused = isOut
        if !isOut { (renderer as? MKTileOverlayRenderer)?.reloadData() }
    }

    /// Asks again for the tiles that could not be fetched.
    func fetchMissed() {
        guard let t = overlay as? MapTiles, !t.isPaused, t.takeMissed() else { return }
        (renderer as? MKTileOverlayRenderer)?.reloadData()
    }

    /// The width follows the zoom, in steps too small to see.
    func zoomed(_ zoom: Double) {
        if shape.zooms.contains(zoom) == isOut {
            isOut.toggle()
            renderer.alpha = isOut ? 0 : shape.alpha
            pauseTiles()
        }
        guard let r = renderer as? MKOverlayPathRenderer else { return }
        let w = shape.width.value(at: zoom)
        if abs(w - drawnWidth) >= 0.2 || (w > 0) != (drawnWidth > 0) { setWidth(w, r) }
    }

    private func setWidth(_ w: Double, _ r: MKOverlayPathRenderer) {
        drawnWidth = w
        // (to MapKit a width of 0 means "as wide as the road")
        r.strokeColor = w > 0 ? ink : nil
        r.lineWidth = w
        r.lineDashPattern = w > 0 ? shape.dash?.map { NSNumber(value: $0 * w) } : nil
        r.setNeedsDisplay()
    }

    /// Map points from `p` to the line (0 inside an area).
    func distance(to p: MKMapPoint) -> Double {
        func toLine(_ l: MKPolyline) -> Double {
            let pts = l.points(), pieces = 0..<max(0, l.pointCount - 1)
            var best = Double.infinity, at = 0.0
            // (only the part that is drawn)
            let all = shape.trim == nil ? 0 : pieces.reduce(0) { $0 + hypot(pts[$1 + 1].x - pts[$1].x, pts[$1 + 1].y - pts[$1].y) }
            let from = (shape.trim?.lowerBound ?? 0) * all, to = (shape.trim?.upperBound ?? 1) * all
            for k in pieces {
                let a = pts[k], b = pts[k + 1], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                var low = 0.0, high = 1.0
                if shape.trim != nil, l2 > 0 {
                    let length = l2.squareRoot()
                    (low, high) = ((from - at) / length, (to - at) / length)
                    at += length
                    guard high >= 0, low <= 1 else { continue }
                }
                let t = l2 > 0 ? min(1, high, max(0, low, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
                best = min(best, hypot(a.x + dx * t - p.x, a.y + dy * t - p.y))
            }
            return best
        }
        switch overlay {
        case let o as MKPolyline: return toLine(o)
        case let o as MKMultiPolyline: return o.polylines.map(toLine).min() ?? .infinity
        case is MKPolygon, is MKCircle:
            guard let r = renderer as? MKOverlayPathRenderer else { return .infinity }
            if r.path == nil { r.createPath() }
            return r.path?.contains(r.point(for: p), using: .evenOdd) == true ? 0 : .infinity
        default: return .infinity
        }
    }
}
