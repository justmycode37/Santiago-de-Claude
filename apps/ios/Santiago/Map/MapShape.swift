import CoreLocation
import MapLibre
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
    /// The part of a `.line` that is drawn, in shares of its length on the map (0…1): one line in two looks, the way behind
    /// you and the way ahead, is two shapes that differ in this.
    var trim: ClosedRange<Double>?
    /// The parts of a `.line` in a tunnel, in the same shares: in the world in 3D they go through the mountain, on the flat map the line is paler there.
    var tunnels: [ClosedRange<Double>] = []
    /// What a `.line` goes on: in the world in 3D the bridges for that carry it. `.lines` on a rope are lifts: from near the world has their ropes instead.
    var on = WorldWay.path
    /// Of a `.line` through a station whose levels are looked at: metres above the sea of each of its points; not a number: on the land (`WorldLine.heights`).
    var heights: [Float] = []
    /// Of a ride's `.line`: what goes on it, whose heights it has in the world in 3D.
    var ride: Kante_V1_Mode?
    /// The same way before it got more points (`WorldLine.plain`).
    var plain: [CLLocationCoordinate2D] = []
    /// The map draws this `.line` by itself, not MapLibre (`FlatLines`), and how far the traveller has come on it, asked in each frame.
    var flows = false, passed: MapPassed?
    /// Where they are, as a share, for a map that cannot (`FlatLines.isBroken`): there it is drawn in two strengths.
    var behind = 0.0
    /// It is the edge under another line, which has none under the ground.
    var isEdge = false
    /// Of a `.line` that is fainter on a stretch of its way: which piece this is, and how much stronger its neighbours are.
    var piece: LinePiece?
    /// These lifts are closed: in the world in 3D their ropes are paler.
    var isClosed = false
    /// At which zooms it is there; it comes and goes while the map is moved.
    var zooms = ZoomSpan.all
    /// Within the band, higher on top.
    var order = 0.0
    /// Over the ground's names, or (as a rule) under them.
    var aboveLabels = false
    /// What a tap on it means next to others; nil: it cannot be tapped.
    var rank: MapTapRank?

    static func == (a: MapShape, b: MapShape) -> Bool {
        a.id == b.id && a.sameLook(as: b) && a.trim == b.trim && a.tunnels == b.tunnels && a.on == b.on && a.ride == b
            .ride && a.flows == b.flows && a.passed == b.passed && a.behind == b.behind && a.isClosed == b.isClosed && a
            .heights.count == b.heights.count && zip(
                a.heights,
                b.heights
            ).allSatisfy { $0.bitPattern == $1.bitPattern } && a.sameHeight(as: b) && a.rank == b.rank && a.sameWay(
                as: b
            )
    }

    func sameLook(as b: MapShape) -> Bool {
        stroke == b.stroke && width == b.width && fill == b.fill && alpha == b.alpha && dash == b.dash && cap == b
            .cap && zooms == b.zooms && isEdge == b.isEdge && piece == b.piece
    }

    /// Neither is above the other for its band and order.
    func sameHeight(as b: MapShape) -> Bool {
        band == b.band && order == b.order && aboveLabels == b.aboveLabels
    }

    /// The same place on the ground.
    func sameWay(as b: MapShape) -> Bool {
        func same(_ p: [CLLocationCoordinate2D], _ q: [CLLocationCoordinate2D]) -> Bool {
            // (as a rule it is the very same array)
            p.count == q
                .count &&
                (p.withUnsafeBufferPointer { a in
                    q.withUnsafeBufferPointer { $0.baseAddress == a.baseAddress }
                } || zip(
                    p,
                    q
                ).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude })
        }
        func sameAll(_ p: [[CLLocationCoordinate2D]],
                     _ q: [[CLLocationCoordinate2D]]) -> Bool
        {
            p.count == q.count && zip(
                p,
                q
            ).allSatisfy(same)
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

    /// Where on the map it is, for its drawing and for taps.
    var outline: MapOutline {
        switch geometry {
        case .line(let c): MapOutline(lines: [trim.map { MapOutline.part(of: c, $0) } ?? c])
        case .lines(let l): MapOutline(lines: l)
        case .area(let c, let holes): MapOutline(rings: [c] + holes)
        case .circle(let c, let r): MapOutline(rings: [MapOutline.circle(c, radius: r)])
        case .tiles: MapOutline()
        }
    }
}

/// A shape on the map, with the source and the layers of MapLibre that draw it once the style is there.
final class PlacedShape {
    let surface: MapSurface
    private(set) var shape: MapShape
    /// (worked out when it is asked for: the world in 3D draws lines without it)
    var outline: MapOutline {
        if let workedOut { return workedOut }
        let o = shape.outline
        workedOut = o
        return o
    }
    private var workedOut: MapOutline?
    /// The map's zoom is not one of its own.
    private(set) var isOut = false
    /// What draws it, the lowest first; none while there is no style.
    private(set) var layers: [MLNStyleLayer] = []
    private var source: MLNSource?
    private static var made = 0

    init(_ shape: MapShape, surface: MapSurface, zoom: Double) {
        self.shape = shape
        self.surface = surface
        zoomed(zoom)
    }

    func zoomed(_ zoom: Double) {
        isOut = !shape.zooms.contains(zoom)
    }

    /// Another look, or another way for the same kind of shape. False: it has to be made anew.
    func become(_ new: MapShape, theme: MapTheme, zoom: Double) -> Bool {
        guard new.sameHeight(as: shape), kind(new) == kind(shape) else { return false }
        if case .tiles(let a) = shape.geometry, case .tiles(let b) = new.geometry, a != b { return false }
        let old = shape
        shape = new
        if old.trim != new.trim || old.behind != new.behind || !old.sameWay(as: new) {
            workedOut = nil
            upload()
        }
        if !old.sameLook(as: new) || (old.behind > 0) != (new.behind > 0) { style(theme) }
        zoomed(zoom)
        return true
    }

    /// (one with an edge has a layer more)
    private func kind(_ s: MapShape) -> Int {
        switch s.geometry {
        case .line, .lines: 0
        case .area, .circle: s.stroke == nil ? 1 : 2
        case .tiles: 3
        }
    }

    // MARK: In the style

    /// - Parameter insert: puts a layer where the shape belongs
    func enter(_ style: MLNStyle, theme: MapTheme, insert: (MLNStyleLayer) -> Void) {
        Self.made += 1
        let id = "shape-\(Self.made)"
        let source: MLNSource
        switch shape.geometry {
        case .tiles(let t):
            source = MLNRasterTileSource(identifier: id, tileURLTemplates: [t.template], options: [
                // (the services' 256 pixels on half as many points: at 256 points their lines are twice as thick, and blurred)
                .maximumZoomLevel: t.deepest, .tileSize: 128, .attributionHTMLString: t.source,
                .coordinateBounds: NSValue(mlnCoordinateBounds: MLNCoordinateBounds(
                    sw: CLLocationCoordinate2D(latitude: t.box.south, longitude: t.box.west),
                    ne: CLLocationCoordinate2D(latitude: t.box.north, longitude: t.box.east)
                ))
            ])
            layers = [MLNRasterStyleLayer(identifier: id, source: source)]
        case .line, .lines:
            source = MLNShapeSource(identifier: id, shape: drawing, options: nil)
            layers = [MLNLineStyleLayer(identifier: id, source: source)]
        case .area, .circle:
            source = MLNShapeSource(identifier: id, shape: drawing, options: nil)
            layers = [MLNFillStyleLayer(identifier: id, source: source)]
            if shape.stroke != nil { layers.append(MLNLineStyleLayer(identifier: id + "-edge", source: source)) }
        }
        self.source = source
        style.addSource(source)
        self.style(theme)
        layers.forEach(insert)
    }

    func leave(_ style: MLNStyle?) {
        if let style {
            layers.forEach(style.removeLayer)
            if let source { style.removeSource(source) }
        }
        forget()
    }

    /// The world covers it: it stays in the style, with its tiles, but is not drawn. A way that moves meanwhile (what lies behind a traveller,
    /// every second) is brought there when it is drawn again.
    var isHidden = false {
        didSet {
            guard isHidden != oldValue else { return }
            if isBehind { upload() }
            layers.forEach { $0.minimumZoomLevel = begins }
        }
    }
    /// The source still has the way from before.
    private(set) var isBehind = false
    private func upload() {
        guard let source = source as? MLNShapeSource else { return }
        isBehind = isHidden
        if !isHidden { source.shape = drawing }
    }
    private var begins: Float { isHidden ? MapStyle.never : Float(shape.zooms.from - 0.01) }

    /// The style they were in is gone.
    func forget() {
        (layers, source, isBehind) = ([], nil, false)
    }

    func style(_ theme: MapTheme) {
        func constant(_ v: Any) -> NSExpression {
            NSExpression(forConstantValue: v)
        }
        for l in layers {
            l.minimumZoomLevel = begins
            l.maximumZoomLevel = shape.zooms.to.isFinite ? Float(shape.zooms.to - 0.01) : 30
            switch l {
            case let l as MLNLineStyleLayer:
                l.lineColor = constant(shape.stroke?.resolvedColor(with: theme.traits) ?? .clear)
                l.lineWidth = Self.expression(shape.width)
                l.lineOpacity = shape.behind > 0 ? NSExpression(mglJSONObject: [
                    "case",
                    ["==", ["get", "behind"], 1],
                    shape.alpha * JourneyMapParts.pale,
                    shape.alpha
                ]) : constant(shape.alpha)
                l.lineCap = constant(shape.cap == .round ? "round" : shape.cap == .square ? "square" : "butt")
                l.lineJoin = constant("round")
                l.lineDashPattern = shape.dash.map(constant)
            case let l as MLNFillStyleLayer:
                l.fillColor = constant(shape.fill?.resolvedColor(with: theme.traits) ?? .clear)
                l.fillOpacity = constant(shape.alpha)
            case let l as MLNRasterStyleLayer:
                l.rasterOpacity = constant(shape.alpha)
            default: break
            }
        }
    }

    /// The curve as MapLibre works it out, on every frame.
    static func expression(_ c: ZoomCurve) -> NSExpression {
        guard c.stops.count > 1 else { return NSExpression(forConstantValue: c.stops.first?.value ?? 0) }
        var stops: [Any] = [], last = -Double.infinity
        for s in c.stops { // (it wants each further than the one before)
            last = max(s.zoom, last + 0.001)
            stops += [last, s.value]
        }
        return NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"]] + stops)
    }

    private var drawing: MLNShape? {
        if !outline.rings.isEmpty {
            let holes = outline.rings.dropFirst().map { MLNPolygon(coordinates: $0, count: UInt($0.count)) }
            return MLNPolygon(
                coordinates: outline.rings[0],
                count: UInt(outline.rings[0].count),
                interiorPolygons: Array(holes)
            )
        }
        if shape.behind > 0, case .line(let c) = shape.geometry {
            let all = shape.trim ?? 0 ... 1, at = min(max(shape.behind, all.lowerBound), all.upperBound)
            return MLNShapeCollectionFeature(shapes: [(all.lowerBound ... at, 1), (at ... all.upperBound, 0)]
                .filter { $0.0.upperBound > $0.0.lowerBound }.map { part, behind in
                    let way = MapOutline.part(of: c, part), f = MLNPolylineFeature(
                        coordinates: way,
                        count: UInt(way.count)
                    )
                    f.attributes = ["behind": behind]
                    return f
                })
        }
        let lines = outline.lines.filter { $0.count > 1 }.map { MLNPolylineFeature(
            coordinates: $0,
            count: UInt($0.count)
        ) }
        return lines.count == 1 ? lines[0] : lines.isEmpty ? nil : MLNShapeCollectionFeature(shapes: lines)
    }
}
