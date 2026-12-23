import CoreLocation
import Foundation

/// Every stop with what the map needs to choose which to draw, the most important first. Made once from the
/// `PlatformPack`, off the main actor.
nonisolated struct StopIndex: Sendable {
    struct Entry: Sendable {
        /// The stop's place in the pack.
        var stop: Int32
        var mode: PlatformStop.Mode
        /// From which zoom it is drawn.
        var minZoom: Double
        /// The middle of its edges.
        var lon: Double
        var lat: Double
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    let pack: PlatformPack
    /// By importance: stations by their platforms, then boats and cable cars, then trams and buses by their bays.
    let entries: [Entry]

    /// From this zoom each edge is drawn, faded in over `edgeFade` (the web's PLATFORM_MIN_ZOOM).
    static let edgeZoom = 17.0, edgeFade = 0.4
    /// From this zoom a stop of trams and buses is a sign rather than a dot, and has its name.
    static let signZoom = 15.5
    static let minZoom = 9.0
    static let limit = 140

    init(_ pack: PlatformPack) {
        self.pack = pack
        var list: [(rank: Int, entry: Entry)] = []
        list.reserveCapacity(pack.count)
        for s in 0..<pack.count {
            let edges = pack.edges(at: s)
            guard !edges.isEmpty else { continue }
            var x = 0.0, y = 0.0
            for e in edges { x += Double(pack.x[e]); y += Double(pack.y[e]) }
            let mode = pack.mode(at: s), n = edges.count
            let zoom = Self.minZoom(mode, edges: n)
            let kind = mode == .train ? 0 : mode == .boat || mode == .cable ? 1 : 2
            list.append((kind * 1000 - min(n, 999), Entry(stop: Int32(s), mode: mode, minZoom: zoom, lon: x / Double(n) / 1e5, lat: y / Double(n) / 1e5)))
        }
        entries = list.sorted { ($0.rank, $0.entry.stop) < ($1.rank, $1.entry.stop) }.map(\.entry)
    }

    /// Large stations show from far, small ones nearer; trams and buses once streets can be told apart.
    static func minZoom(_ mode: PlatformStop.Mode, edges n: Int) -> Double {
        switch mode {
        case .train: return n >= 10 ? 9 : n >= 6 ? 10 : n >= 3 ? 11 : 12
        case .boat, .cable: return 13
        case .tram, .bus: return 14
        }
    }

    /// How far apart signs are at least, in points: names want room when far out, close in every stop counts.
    static func room(_ mode: PlatformStop.Mode, zoom: Double) -> Double {
        if mode == .train { return zoom < 13 ? 44 : 26 }
        return zoom < signZoom ? 14 : 24
    }

    /// The stops to draw in a box: the more important first, none on top of another.
    func select(in box: GeoBox, zoom: Double, limit: Int = limit) -> [Entry] {
        guard zoom >= Self.minZoom else { return [] }
        let perDegree = MapZoom.tile * pow(2, zoom) / 360, squeeze = 1 / max(0.2, cos(box.center.latitude * .pi / 180)), cell = 44.0
        var taken: [Int64: [(x: Double, y: Double, room: Double)]] = [:], out: [Entry] = []
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
        for e in entries where zoom >= e.minZoom && e.lon >= box.west && e.lon <= box.east && e.lat >= box.south && e.lat <= box.north {
            let x = e.lon * perDegree, y = e.lat * perDegree * squeeze, room = Self.room(e.mode, zoom: zoom)
            let cx = Int((x / cell).rounded(.down)), cy = Int((y / cell).rounded(.down))
            var free = true
            search: for i in -1...1 {
                for j in -1...1 {
                    for t in taken[key(cx + i, cy + j)] ?? [] where hypot(t.x - x, t.y - y) < min(room, t.room) { free = false; break search }
                }
            }
            guard free else { continue }
            taken[key(cx, cy), default: []].append((x, y, room))
            out.append(e)
            if out.count >= limit { break }
        }
        return out
    }
}
