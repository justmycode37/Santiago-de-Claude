import CoreLocation
import Foundation

/// How many places the map draws, and which: about the same number of icons on screen at every zoom.
/// Where icons would crowd, the higher-ranked ones are placed first and the rest appear as you zoom in
/// (src/extensions/places/index.ts).
nonisolated enum PlaceLayout {
    /// Places show from this zoom (the web map's, `MapZoom`).
    static let minZoom = 12.5
    /// The most icons at once.
    static let maxIcons = 150
    /// An icon's picture with its shadow, in points at full size: what counts for the room it takes.
    static let iconSize = 32.0
    /// Icons are smaller from further away, and come in over 0.4 of a zoom.
    static let iconScale = ZoomCurve([(minZoom, 0.8), (17, 1)]), fade = ZoomCurve([(minZoom, 0), (minZoom + 0.4, 1)])
    /// Names show under the icons from this zoom.
    static let labelZoom = 18.0

    private static let padding = ZoomCurve([(13, 16), (17, 8), (18.5, 3)])
    /// The room each icon keeps around it, in points: it shrinks with zoom.
    static func spacing(zoom: Double) -> Double { padding.value(at: zoom) }

    /// The places to draw: those of the groups shown inside `box`, thinned so that no two icons' room (`spacing` on each
    /// side) meets, the better-ranked first.
    static func select(_ places: [MapPlace], in box: GeoBox, groups: Set<MapGroup>, zoom: Double, limit: Int = maxIcons) -> [MapPlace] {
        guard box.east > box.west else { return [] }
        let pointsPerDegree = MapZoom.tile * pow(2, zoom) / 360
        let room = iconSize * iconScale.value(at: zoom) + 2 * spacing(zoom: zoom)
        let cell = max(room, 1), invCell = 1.0 / cell
        var taken: [Int64: [(Double, Double)]] = [:]
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
        var out: [MapPlace] = []
        out.reserveCapacity(min(limit, 64))
        var candidates: [MapPlace]
        if PerfFlags.useOld {
            candidates = places
                .filter { groups.contains($0.group) && $0.category.glyph != "sign" && box.contains(lon: $0.row.lon, lat: $0.row.lat) }
                .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        } else {
            // Spatial bounding check first (4 float comparisons rejects ~90% before Set/String checks).
            let west = box.west, east = box.east, south = box.south, north = box.north
            candidates = []
            candidates.reserveCapacity(min(places.count, 512))
            for p in places {
                let lon = p.row.lon, lat = p.row.lat
                guard lon >= west && lon <= east && lat >= south && lat <= north else { continue }
                guard p.category.glyph != "sign" && groups.contains(p.group) else { continue }
                candidates.append(p)
            }
            candidates.sort { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }
        }
        for place in candidates {
            // x, y in points; latitude is scaled to match longitude's metres at this latitude
            let x = (place.row.lon - box.west) * pointsPerDegree
            let y = (box.north - place.row.lat) * pointsPerDegree / max(cos(place.row.lat * .pi / 180), 0.2)
            let cx = Int(floor(x * invCell)), cy = Int(floor(y * invCell))
            var crowded = false
            search: for dx in -1...1 {
                for dy in -1...1 {
                    if let bucket = taken[key(cx + dx, cy + dy)] {
                        for p in bucket where abs(p.0 - x) < room && abs(p.1 - y) < room {
                            crowded = true
                            break search
                        }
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
