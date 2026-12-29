import CoreLocation
import Foundation

/// The web map's zoom (MapLibre: Web Mercator, 512-point tiles), so that every zoom threshold of the web app is used as it
/// is, and how it goes together with how far the camera is from the ground, for what follows something.
nonisolated enum MapZoom {
    /// Metres round the equator, as Web Mercator counts them.
    static let equatorM = 40_075_016.686
    static let tile = 512.0
    /// The web map's limits.
    static let min = 6.0, max = 20.0
    /// The most the map tilts, degrees.
    static let pitch = 60.0
    /// The camera is taken to see 30° of the map's height, so a point of the screen is `distance · viewPerDistance / height` metres.
    static let viewPerDistance = 2 * tan(15 * Double.pi / 180)

    /// Metres a point of the screen stands for.
    static func metresPerPoint(zoom: Double, latitude: Double) -> Double {
        equatorM * cos(latitude * .pi / 180) / (tile * pow(2, zoom))
    }

    static func zoom(metresPerPoint m: Double, latitude: Double) -> Double {
        guard m > 0, m.isFinite else { return max }
        return log2(equatorM * cos(latitude * .pi / 180) / (tile * m))
    }

    /// How far the camera is from what it looks at, for a map `height` points high.
    static func distance(zoom: Double, latitude: Double, height: Double) -> Double {
        metresPerPoint(zoom: zoom, latitude: latitude) * height / viewPerDistance
    }

    static func zoom(distance: Double, latitude: Double, height: Double) -> Double {
        guard height > 0 else { return min }
        return zoom(metresPerPoint: distance * viewPerDistance / height, latitude: latitude)
    }

    /// The zoom at which `span` degrees of longitude fill `width` points.
    static func zoom(longitudeDelta: Double, width: Double) -> Double {
        guard longitudeDelta > 0 else { return max }
        return log2(360 * width / (tile * longitudeDelta))
    }
}

/// A value that changes with the zoom, linear between its stops and level beyond them (the web's
/// `['interpolate', ['linear'], ['zoom'], 10, 7, 17, 8]`).
nonisolated struct ZoomCurve: Hashable, Sendable {
    struct Stop: Hashable, Sendable { var zoom: Double; var value: Double }
    var stops: [Stop]

    init(_ stops: [(Double, Double)]) {
        self.stops = stops.map { Stop(zoom: $0.0, value: $0.1) }
    }
    init(_ value: Double) {
        stops = [Stop(zoom: 0, value: value)]
    }

    func value(at zoom: Double) -> Double {
        if stops.count == 1 { return stops[0].value }
        guard let first = stops.first, let last = stops.last else { return 0 }
        if zoom <= first.zoom { return first.value }
        for (a, b) in zip(stops, stops.dropFirst()) where zoom <= b.zoom {
            return a.value + (b.value - a.value) * (zoom - a.zoom) / Swift.max(b.zoom - a.zoom, 1e-9)
        }
        return last.value
    }
}

extension ZoomCurve: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    init(floatLiteral value: Double) {
        self.init(value)
    }
    init(integerLiteral value: Int) {
        self.init(Double(value))
    }
}

/// From which zoom to which a thing is on the map, as the web's `minzoom` and `maxzoom`: there from the first on, gone at
/// the second.
nonisolated struct ZoomSpan: Hashable, Sendable {
    var from = 0.0
    var to = Double.infinity

    static let all = ZoomSpan()

    init(from: Double = 0, to: Double = .infinity) {
        self.from = from; self.to = to
    }

    /// (a camera sent to zoom 17 may come to rest a hair before it)
    func contains(_ zoom: Double) -> Bool {
        zoom >= from - 0.01 && zoom < to - 0.01
    }
}

/// A box in degrees.
nonisolated struct GeoBox: Hashable, Sendable {
    var west: Double
    var south: Double
    var east: Double
    var north: Double

    init(west: Double, south: Double, east: Double, north: Double) {
        self.west = west; self.south = south; self.east = east; self.north = north
    }

    /// The box a map region shows, with `margin` (a fraction of its size) more on each side: the places are loaded for
    /// a quarter of the view more all around so a small pan does not wait for tiles.
    init(center: CLLocationCoordinate2D, latitudeDelta: Double, longitudeDelta: Double, margin: Double = 0) {
        let h = latitudeDelta * (1 + 2 * margin) / 2, w = longitudeDelta * (1 + 2 * margin) / 2
        self.init(
            west: center.longitude - w,
            south: center.latitude - h,
            east: center.longitude + w,
            north: center.latitude + h
        )
    }

    /// The smallest box round the points; nil without a valid one.
    init?(_ points: some Sequence<CLLocationCoordinate2D>) {
        var box: GeoBox?
        for p in points where CLLocationCoordinate2DIsValid(p) {
            guard let b = box else { box = GeoBox(
                west: p.longitude,
                south: p.latitude,
                east: p.longitude,
                north: p.latitude
            ); continue }
            box = GeoBox(
                west: min(b.west, p.longitude),
                south: min(b.south, p.latitude),
                east: max(b.east, p.longitude),
                north: max(b.north, p.latitude)
            )
        }
        guard let box else { return nil }
        self = box
    }

    var center: CLLocationCoordinate2D { CLLocationCoordinate2D(
        latitude: (south + north) / 2,
        longitude: (west + east) / 2
    ) }

    func contains(lon: Double, lat: Double) -> Bool {
        lon >= west && lon <= east && lat >= south && lat <= north
    }
    func contains(_ c: CLLocationCoordinate2D) -> Bool {
        contains(lon: c.longitude, lat: c.latitude)
    }
    func contains(_ b: GeoBox) -> Bool {
        b.west >= west && b.east <= east && b.south >= south && b.north <= north
    }
    func intersects(_ b: GeoBox) -> Bool {
        b.west <= east && b.east >= west && b.south <= north && b.north >= south
    }

    /// With a share of its size more on each side.
    func padded(_ share: Double) -> GeoBox {
        let w = (east - west) * share, h = (north - south) * share
        return GeoBox(west: west - w, south: south - h, east: east + w, north: north + h)
    }
}

/// Where the camera goes so that a box fits the free part of the map.
nonisolated enum MapFit {
    /// How far down the world a latitude is on the map: 0 at the top, 1 at the bottom.
    static func mercatorY(_ lat: Double) -> Double {
        0.5 - log(tan(.pi / 4 + lat * .pi / 360)) / (2 * .pi)
    }

    static func latitude(mercatorY y: Double) -> Double {
        (2 * atan(exp((0.5 - y) * 2 * .pi)) - .pi / 2) * 180 / .pi
    }

    /// - Parameters:
    ///   - width: points free for the box, across and down
    ///   - maxZoom: never closer than this (one stop would fill the screen otherwise)
    static func camera(for box: GeoBox, width: Double, height: Double,
                       maxZoom: Double) -> (center: CLLocationCoordinate2D, zoom: Double)
    {
        let top = mercatorY(box.north), bottom = mercatorY(box.south), y = (top + bottom) / 2
        // (the world is 512 · 2^zoom points across)
        let across = (box.east - box.west) / 360, down = bottom - top
        let zx = across > 0 ? log2(Swift.max(width, 1) / (MapZoom.tile * across)) : MapZoom.max
        let zy = down > 0 ? log2(Swift.max(height, 1) / (MapZoom.tile * down)) : MapZoom.max
        let zoom = Swift.max(MapZoom.min, Swift.min(maxZoom, zx, zy))
        return (CLLocationCoordinate2D(latitude: latitude(mercatorY: y), longitude: (box.west + box.east) / 2), zoom)
    }

    /// The box is seen already, about as large as it could be: the camera need not move for it.
    /// - Parameters:
    ///   - center: in the middle of the free part, north up and flat
    ///   - width: of the free part, all of it
    ///   - padding: what `camera(for:)` would leave free inside it
    static func holds(
        _ box: GeoBox,
        at center: CLLocationCoordinate2D,
        zoom: Double,
        width: Double,
        height: Double,
        padding: Double,
        maxZoom: Double
    ) -> Bool {
        let world = MapZoom.tile * pow(2, zoom), y = mercatorY(center.latitude)
        let across = Swift.max(center.longitude - box.west, box.east - center.longitude) / 360 * world
        let down = Swift.max(mercatorY(box.south) - y, y - mercatorY(box.north)) * world
        guard across <= width / 2 - nearEdge, down <= height / 2 - nearEdge else { return false }
        return camera(for: box, width: width - 2 * padding, height: height - 2 * padding, maxZoom: maxZoom)
            .zoom - zoom <= 0.6
    }
    /// Points that stay free at the edges of what is seen well.
    private static let nearEdge = 16.0

    /// So far away that the map is there at once: a flight would ask for tiles of zooms nobody stops at.
    /// - Parameter screens: how many heights of the map away, as it is now
    static func isFar(screens: Double, zooms: Double) -> Bool {
        screens > 3 || abs(zooms) > 3
    }
}
