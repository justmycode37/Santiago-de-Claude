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
        /// What its edges span.
        var span: GeoBox
        /// Another stop's sign stands where this one's would. Only close in, where its edges are drawn all the same.
        var isCrowded = false
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    let pack: PlatformPack
    /// By importance: stations by their platforms, then boats and cable cars, then trams and buses by their bays.
    let entries: [Entry]

    /// From this zoom each edge is drawn (the web's PLATFORM_MIN_ZOOM).
    static let edgeZoom = 17.0
    /// From this zoom a stop of trams and buses is a sign rather than a dot, and has its name.
    static let signZoom = 15.5
    static let minZoom = 9.0
    static let limit = 140

    /// What is drawn of the stops from near by. As a tilted map comes to rest its middle goes down onto the land
    /// (`WorldAnchor.rest`), and its zoom with it, by some hundredths: a map opened at 15.5 is one of 15.47 after that. So what
    /// is there stays until the map is clearly further away.
    struct Detail: Equatable {
        /// The nearest of the zooms from which there are more stops (`minZoom(_:edges:)`): those from up to there are drawn.
        private(set) var from: Double
        /// Signs with names rather than dots, for trams and buses.
        private(set) var signs: Bool
        /// Each edge.
        private(set) var edges: Bool
        static let slack = 0.1
        /// From which zoom one edge of a stop is drawn on the way out, until the map comes to rest: only the one that stands for the stop, with its name, for as long as the stop itself.
        static func from(_ e: Entry, isAlone: Bool) -> Double {
            (isAlone ? e.minZoom : StopIndex.edgeZoom) - slack
        }
        private static let steps = [9.0, 10, 11, 12, 13, 14]

        init(zoom: Double, after was: Detail? = nil) {
            from = Self.steps.last { zoom >= $0 - ((was?.from ?? 0) >= $0 ? Self.slack : 0.01) } ?? 0
            signs = zoom >= StopIndex.signZoom - (was?.signs == true ? Self.slack : 0.01)
            edges = zoom >= StopIndex.edgeZoom - (was?.edges == true ? Self.slack : 0.01) // (where `fit` stops)
        }
    }

    /// The zoom a layer's limits are held against: it goes in with the map, and out only once that is clearly further away (`Detail`), or at another place.
    struct Steady {
        private var was: (zoom: Double, box: GeoBox)?
        mutating func zoom(_ zoom: Double, in box: GeoBox) -> Double {
            let z = was
                .map { zoom < $0.zoom && zoom >= $0.zoom - Detail.slack && $0.box.intersects(box) ? $0.zoom : zoom } ??
                zoom
            was = (z, box)
            return z
        }
        /// Nothing is drawn.
        mutating func clear() {
            was = nil
        }
    }

    /// What was drawn last, and where. It counts only as long as the map goes on from there: at another place nothing is there yet that could stay.
    struct Last {
        private var was: (detail: Detail, box: GeoBox)?
        mutating func detail(zoom: Double, in box: GeoBox) -> Detail {
            let d = Detail(zoom: zoom, after: was.flatMap { $0.box.intersects(box) ? $0.detail : nil })
            was = (d, box)
            return d
        }
        /// Nothing is drawn.
        mutating func clear() {
            was = nil
        }
    }

    init(_ pack: PlatformPack) {
        self.pack = pack
        var list: [(rank: Int, entry: Entry)] = []
        list.reserveCapacity(pack.count)
        for s in 0 ..< pack.count {
            let edges = pack.edges(at: s)
            guard !edges.isEmpty else { continue }
            var x = 0.0, y = 0.0, west = Int32.max, east = Int32.min, south = Int32.max, north = Int32.min
            for e in edges {
                let (ex, ey) = (Int32(pack.x[e]), Int32(pack.y[e]))
                x += Double(ex)
                y += Double(ey)
                (west, east, south, north) = (min(west, ex), max(east, ex), min(south, ey), max(north, ey))
            }
            let span = GeoBox(
                west: Double(west) / 1e5,
                south: Double(south) / 1e5,
                east: Double(east) / 1e5,
                north: Double(north) / 1e5
            )
            let mode = pack.mode(at: s), n = edges.count
            let zoom = Self.minZoom(mode, edges: n)
            let kind = mode == .train ? 0 : mode == .boat || mode == .cable ? 1 : 2
            list.append((
                kind * 1000 - min(n, 999),
                Entry(
                    stop: Int32(s),
                    mode: mode,
                    minZoom: zoom,
                    lon: x / Double(n) / 1e5,
                    lat: y / Double(n) / 1e5,
                    span: span
                )
            ))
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
    static func room(_ mode: PlatformStop.Mode, _ detail: Detail) -> Double {
        if mode == .train { return detail.from < 13 ? 44 : 26 }
        return detail.signs ? 24 : 14
    }

    /// The stops to draw in a box: the more important first, none on top of another. Where each edge is drawn, every stop
    /// with an edge that may be in the box: a large station's platforms are in view while its middle is not.
    func select(in box: GeoBox, zoom: Double, detail: Detail? = nil, limit: Int = limit) -> [Entry] {
        let detail = detail ?? Detail(zoom: zoom)
        guard detail.from >= Self.minZoom else { return [] }
        let perDegree = MapZoom.tile * pow(2, zoom) / 360, squeeze = 1 / max(0.2, cos(box.center.latitude * .pi / 180)),
            cell = 44.0
        var taken: [Int64: [(x: Double, y: Double, room: Double)]] = [:], out: [Entry] = []
        func key(_ x: Int,
                 _ y: Int) -> Int64
        {
            Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y)))
        }
        let near = detail.edges
        for var e in entries where detail.from >= e.minZoom {
            let s = near ? e.span : GeoBox(west: e.lon, south: e.lat, east: e.lon, north: e.lat)
            guard s.east >= box.west, s.west <= box.east, s.north >= box.south, s.south <= box.north else { continue }
            let x = e.lon * perDegree, y = e.lat * perDegree * squeeze, room = Self.room(e.mode, detail)
            let cx = Int((x / cell).rounded(.down)), cy = Int((y / cell).rounded(.down))
            var free = true
            search: for i in -1 ... 1 {
                for j in -1 ... 1 {
                    for t in taken[key(cx + i, cy + j)] ?? []
                        where hypot(t.x - x, t.y - y) < min(room, t.room) { free = false; break search }
                }
            }
            guard free || near else { continue }
            e.isCrowded = !free
            if free { taken[key(cx, cy), default: []].append((x, y, room)) }
            out.append(e)
            if out.count >= limit { break }
        }
        return out
    }
}
