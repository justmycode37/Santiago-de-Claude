import CoreLocation
import Foundation

/// How many places the map draws, and which: the same number of icons on screen at every zoom (about 70 on a phone).
/// Where icons would crowd, the higher-ranked ones are placed first and the rest appear as you zoom in
/// (src/extensions/places/index.ts).
nonisolated enum PlaceLayout {
    /// Places show from this zoom (web zoom levels: 256-point tiles).
    static let minZoom = 12.5
    /// The most icons at once.
    static let maxIcons = 90
    /// An icon's size on screen, in points.
    static let iconSize = 26.0
    /// Names show under the icons from this zoom.
    static let labelZoom = 17.5

    /// The web zoom level of a map that shows `longitudeDelta` degrees across `width` points.
    static func zoom(longitudeDelta: Double, width: Double = 390) -> Double {
        guard longitudeDelta > 0 else { return 22 }
        return log2(360 * width / (256 * longitudeDelta))
    }

    /// The room each icon keeps around it, in points: it shrinks with zoom (13 → 16, 17 → 8, 18.5 → 3).
    static func spacing(zoom: Double) -> Double {
        let stops: [(Double, Double)] = [(13, 16), (17, 8), (18.5, 3)]
        if zoom <= stops[0].0 { return stops[0].1 }
        for (a, b) in zip(stops, stops.dropFirst()) where zoom <= b.0 {
            return a.1 + (b.1 - a.1) * (zoom - a.0) / (b.0 - a.0)
        }
        return stops[stops.count - 1].1
    }

    /// Whether places are drawn at all for a view this wide.
    static func shows(longitudeDelta: Double, width: Double = 390) -> Bool {
        zoom(longitudeDelta: longitudeDelta, width: width) >= minZoom - 0.5
    }

    /// The places to draw: those of the groups shown inside `box`, thinned so no two icons are closer than `spacing`
    /// points (plus the icon's own size), the better-ranked first.
    static func select(_ places: [MapPlace], in box: GeoBox, groups: Set<MapGroup>, zoom: Double,
                       width: Double = 390, limit: Int = maxIcons) -> [MapPlace] {
        let lonSpan = box.east - box.west
        guard lonSpan > 0 else { return [] }
        let pointsPerDegree = width / lonSpan
        let room = iconSize + spacing(zoom: zoom)
        let cell = max(room, 1)
        var taken: [Int64: [(Double, Double)]] = [:]
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
        var out: [MapPlace] = []
        let candidates = places
            .filter { groups.contains($0.group) && $0.category.glyph != "sign" && box.contains(lon: $0.row.lon, lat: $0.row.lat) }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        for place in candidates {
            // x, y in points; latitude is scaled to match longitude's metres at this latitude
            let x = (place.row.lon - box.west) * pointsPerDegree
            let y = (box.north - place.row.lat) * pointsPerDegree / max(cos(place.row.lat * .pi / 180), 0.2)
            let cx = Int((x / cell).rounded(.down)), cy = Int((y / cell).rounded(.down))
            var crowded = false
            search: for dx in -1...1 {
                for dy in -1...1 {
                    for p in taken[key(cx + dx, cy + dy)] ?? [] where abs(p.0 - x) < room && abs(p.1 - y) < room {
                        crowded = true
                        break search
                    }
                }
            }
            if crowded { continue }
            taken[key(cx, cy), default: []].append((x, y))
            out.append(place)
            if out.count >= limit { break }
        }
        return out
    }
}
