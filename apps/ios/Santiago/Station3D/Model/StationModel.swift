import CoreLocation
import Foundation

/// The station 3D models (stations3d/SCHEMA.md in the web app): one walking graph, the floors, platforms, stairs,
/// escalators and lifts of a station complex, in a local frame in metres around `origin` (x = east, y = north).
/// Everything here is plain data, readable off the main actor.
nonisolated enum Station3D {
    /// A point in the model's local frame (metres).
    typealias XY = SIMD2<Double>
    /// A point with its level (the OpenStreetMap level number; fractional on stairs and ramps).
    struct XYL: Hashable, Sendable, Codable {
        func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(x)
            try c.encode(y)
            try c.encode(level)
        }
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            try self.init(c.decode(Double.self), c.decode(Double.self), c.decode(Double.self))
        }
        var x: Double, y: Double, level: Double
        init(_ x: Double, _ y: Double, _ level: Double) {
            self.x = x; self.y = y; self.level = level
        }
        var xy: XY { XY(x, y) }
    }

    /// Closed when `from <= day < until`; a missing bound is open-ended. `true` in old models: always closed.
    struct Closure: Codable, Hashable, Sendable {
        var from: String?
        var until: String?
        var note: String?

        init(from: String? = nil, until: String? = nil, note: String? = nil) {
            self.from = from; self.until = until; self.note = note
        }


        /// Whether it is closed on `day` ("YYYY-MM-DD").
        func active(on day: String) -> Bool {
            let f = Closure.validDay(from), u = Closure.validDay(until)
            return (f == nil || f! <= day) && (u == nil || day < u!)
        }

        static func validDay(_ s: String?) -> String? {
            guard let s, s.count >= 10 else { return nil }
            let d = String(s.prefix(10))
            let ok = d.enumerated().allSatisfy { i, ch in (i == 4 || i == 7) ? ch == "-" : ch.isASCII && ch.isNumber }
            return ok ? d : nil
        }
    }

    struct Notice: Codable, Hashable, Sendable {
        var text: String
        var from: String?
        var until: String?
        init(text: String, from: String? = nil, until: String? = nil) {
            self.text = text; self.from = from; self.until = until
        }
    }

    struct Level: Codable, Hashable, Sendable, Identifiable {
        var id: Double
        var z: Double
        var name: String
        /// How sure the height is, in metres (the indoor position weighs the barometer by it).
        var sh: Double?
        /// What it is called: the same, but for the few of `LevelNumbers`.
        var number: Double
        init(id: Double, z: Double, name: String, sh: Double? = nil) {
            self.id = id; self.z = z; self.name = name; self.sh = sh; number = id
        }
    }

    struct Area: Codable, Sendable {
        enum Kind: String, Codable, Sendable { case platform, floor, room, plaza, other }
        var level: Double
        var kind: Kind
        var ring: [XY]
        var holes: [[XY]]
        var refs: [String]
        var name: String
        var closed: Closure?

        init(
            level: Double,
            kind: Kind,
            ring: [XY],
            holes: [[XY]] = [],
            refs: [String] = [],
            name: String = "",
            closed: Closure? = nil
        ) {
            self.level = level; self.kind = kind; self.ring = ring; self.holes = holes; self.refs = refs; self
                .name = name; self.closed = closed
        }
    }

    struct Track: Codable, Sendable {
        var level: Double
        var line: [XY]
        var ref: String?
        /// "narrow_gauge", "tram", "light_rail"; nil = standard gauge.
        var kind: String?
        init(level: Double, line: [XY], ref: String? = nil, kind: String? = nil) {
            self.level = level; self.line = line; self.ref = ref; self.kind = kind
        }
    }

    /// Stairs, an escalator or a ramp (`line`), or a lift (`xy` and `levels`).
    struct Connector: Codable, Sendable {
        var kind: String
        var line: [XYL]
        var width: Double
        var oneway: String?
        var xy: XY?
        var levels: [Double]
        var name: String
        var closed: Closure?
        init(
            kind: String,
            line: [XYL] = [],
            width: Double = 2,
            oneway: String? = nil,
            xy: XY? = nil,
            levels: [Double] = [],
            name: String = "",
            closed: Closure? = nil
        ) {
            self.kind = kind; self.line = line; self.width = width; self.oneway = oneway; self.xy = xy; self
                .levels = levels; self.name = name; self.closed = closed
        }
    }

    /// A platform or stop edge of the complex, tied to the graph.
    struct Stop: Codable, Sendable, Identifiable {
        var id: String { "\(uic)|\(ref)|\(node)" }
        var uic: String
        var ref: String
        var mode: String
        var name: String
        var level: Double
        var xy: XY
        var node: Int
        var nodes: [Int]
        var closed: Closure?
        var note: String?
        var at: XY?
        init(
            uic: String,
            ref: String,
            mode: String = "train",
            name: String = "",
            level: Double = 0,
            xy: XY,
            node: Int,
            nodes: [Int] = [],
            closed: Closure? = nil,
            at: XY? = nil
        ) {
            self.uic = uic; self.ref = ref; self.mode = mode; self.name = name; self.level = level; self.xy = xy; self
                .node = node
            self.nodes = nodes; self.closed = closed; self.at = at
        }

        var isTrain: Bool { ["train", "cable", "cableway", "rack", "funicular"].contains(mode) }
    }

    struct Sector: Codable, Sendable {
        var ref: String
        var name: String
        var xy: XY?
        var node: Int?
        init(ref: String, name: String, xy: XY?, node: Int? = nil) {
            self.ref = ref; self.name = name; self.xy = xy; self.node = node
        }
    }

    struct SectorSpan: Codable, Sendable {
        var ref: String
        var name: String
        var a: XY
        var b: XY
        var line: [XY]?
        init(ref: String, name: String, a: XY, b: XY, line: [XY]? = nil) {
            self.ref = ref; self.name = name; self.a = a; self.b = b; self.line = line
        }
    }

    struct Entrance: Codable, Sendable {
        var name: String
        var level: Double
        var xy: XY
        var node: Int
        var closed: Closure?
        init(name: String, level: Double, xy: XY, node: Int, closed: Closure? = nil) {
            self.name = name; self.level = level; self.xy = xy; self.node = node; self.closed = closed
        }
    }

    struct POI: Codable, Sendable {
        var kind: String
        var name: String
        var level: Double
        var xy: XY
    }

    /// Station furniture: sector signs, clocks, ticket machines, meeting points.
    struct Prop: Codable, Sendable {
        var kind: String
        var xy: XY
        var level: Double
        var ref: String
        var name: String
        var mount: String
        init(kind: String, xy: XY, level: Double = 0, ref: String = "", name: String = "", mount: String = "") {
            self.kind = kind; self.xy = xy; self.level = level; self.ref = ref; self.name = name; self.mount = mount
        }
    }

    /// An edge of the walking graph. `len`: horizontal metres; undirected unless `oneway` (then only a → b).
    struct Edge: Codable, Sendable {
        var a: Int
        var b: Int
        var kind: String
        var len: Double?
        var oneway: Bool
        var name: String
        var outdoor: Bool
        var wheelchair: Bool?
        var incline: Double?
        var closed: Closure?
        /// Joined by the model builder where no way is mapped.
        var inferred = false
        init(
            a: Int,
            b: Int,
            kind: String = "walk",
            len: Double? = nil,
            oneway: Bool = false,
            name: String = "",
            outdoor: Bool = false,
            wheelchair: Bool? = nil,
            incline: Double? = nil,
            closed: Closure? = nil
        ) {
            self.a = a; self.b = b; self.kind = kind; self.len = len; self.oneway = oneway; self.name = name; self
                .outdoor = outdoor
            self.wheelchair = wheelchair; self.incline = incline; self.closed = closed
        }
    }

    struct Graph: Codable, Sendable {
        var nodes: [XYL]
        var edges: [Edge]
        init(nodes: [XYL], edges: [Edge]) {
            self.nodes = nodes; self.edges = edges
        }
    }

    /// A station complex: `stations3d/<key>.js`.
    struct Model: Codable, Sendable {
        var key: String
        var name: String
        var built: String
        var attribution: [String]
        var notices: [Notice]
        /// [lng, lat] of the local frame's origin.
        var origin: XY
        var uics: [String]
        /// Bottom to top.
        var levels: [Level]
        var areas: [Area]
        var tracks: [Track]
        var connectors: [Connector]
        var stops: [Stop]
        var sectors: [Sector]
        var sectorSpans: [SectorSpan]
        var entrances: [Entrance]
        var pois: [POI]
        var props: [Prop]
        var graph: Graph
        /// min x, min y, max x, max y of the model, in local metres.
        var bbox: SIMD4<Double>
        /// The floors as they are drawn, for the line of a walk; nil: without its companion, or none could be had.
        var floor: Floor?
        /// Set on a layout (a station without a model): what is said of how it is drawn.
        var layout: [StationLayout.Note]?
        /// The same in words, in the app's language.
        var layoutNote: String? { layout?.map(\.text).joined(separator: " · ") }

        init(
            key: String,
            name: String,
            origin: XY = .zero,
            uics: [String] = [],
            levels: [Level],
            areas: [Area] = [],
            tracks: [Track] = [],
            connectors: [Connector] = [],
            stops: [Stop] = [],
            sectors: [Sector] = [],
            sectorSpans: [SectorSpan] = [],
            entrances: [Entrance] = [],
            props: [Prop] = [],
            graph: Graph,
            bbox: SIMD4<Double>? = nil,
            built: String = "",
            attribution: [String] = [],
            layout: [StationLayout.Note]? = nil
        ) {
            self.key = key; self.name = name; self.built = built; self.attribution = attribution; notices = []; self
                .props = props
            self.bbox = bbox ?? Model.extent(of: graph.nodes.map(\.xy)); self.layout = layout; self
                .origin = origin; self.uics = uics
            self.levels = levels; self.areas = areas; self.tracks = tracks; self.connectors = connectors; self
                .stops = stops
            self.sectors = sectors; self.sectorSpans = sectorSpans; self.entrances = entrances; pois = []; self
                .graph = graph
        }


        private static func extent(of pts: [XY]) -> SIMD4<Double> {
            guard let f = pts.first else { return SIMD4(-50, -50, 50, 50) }
            return pts.reduce(SIMD4(f.x, f.y, f.x, f.y)) { SIMD4(
                min($0.x, $1.x),
                min($0.y, $1.y),
                max($0.z, $1.x),
                max($0.w, $1.y)
            ) }
        }
        private enum CodingKeys: String, CodingKey {
            case key, name, built, attribution, notices, origin, uics, levels, areas, tracks, connectors, stops,
                 sectors,
                 sectorSpans, entrances, pois, props, graph, bbox, layout
        }

        // MARK: Frame and heights

        private var kx: Double { 111_320 * cos(origin.y * .pi / 180) }
        private static let ky = 110_540.0

        /// Local metres of a WGS 84 position.
        func toLocal(_ c: CLLocationCoordinate2D) -> XY {
            XY((c.longitude - origin.x) * kx, (c.latitude - origin.y) * Model.ky)
        }
        /// The WGS 84 position of a local point.
        func toCoordinate(_ p: XY) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: origin.y + p.y / Model.ky, longitude: origin.x + p.x / kx)
        }

        /// Metres above level 0 for a level number: piecewise linear through `levels[].z`.
        func z(_ level: Double) -> Double {
            Station3D.height(of: level, levels: levels)
        }

        /// The nearest whole level's entry.
        func levelInfo(_ level: Double) -> Level? {
            guard let best = levels.min(by: { abs($0.id - level) < abs($1.id - level) }),
                  abs(best.id - level) < 0.5 else { return nil }
            return best
        }

        /// The notices that hold on `day` ("YYYY-MM-DD").
        func activeNotices(on day: String) -> [Notice] {
            notices.filter { n in
                guard !n.text.isEmpty else { return false }
                if Closure.validDay(n.from) == nil && Closure.validDay(n.until) == nil { return true }
                return Closure(from: n.from, until: n.until).active(on: day)
            }
        }

        /// Platform refs ("7", "12") of the train platforms, sorted.
        var platformRefs: [String] {
            Station.refs(stops.filter(\.isTrain).map(\.ref))
        }
    }

    /// Piecewise linear interpolation of a level number through the levels' heights (4.5 m a level without them).
    static func height(of level: Double, levels: [Level]) -> Double {
        let lv = levels.filter { $0.id.isFinite && $0.z.isFinite }
        if lv.isEmpty { return level * 4.5 }
        if lv.count == 1 { return lv[0].z + (level - lv[0].id) * 4.5 }
        var i = 0
        while i < lv.count - 2 && level > lv[i + 1].id { i += 1 }
        let a = lv[i], b = lv[i + 1]
        return a.z + (level - a.id) * (b.z - a.z) / (b.id - a.id)
    }
}

// MARK: - Geometry

nonisolated extension SIMD2 where Scalar == Double {
    static func from(_ a: [Double]) -> SIMD2<Double>? {
        a.count >= 2 ? SIMD2(a[0], a[1]) : nil
    }
    var length: Double { (x * x + y * y).squareRoot() }
}

nonisolated extension [Station3D.Level] {
    /// The floor a height between two floors belongs to: the nearest (halfway, the one further from the street). A few layouts have half floors.
    func floor(of level: Double) -> Double {
        self.min { (abs($0.id - level), -abs($0.id)) < (abs($1.id - level), -abs($1.id)) }?.id ?? level.rounded()
    }
    /// The step ends on another floor than it begins on.
    func changes(in s: StationRouter.Step) -> Bool {
        StationRouter.markers([s], in: self)?[0].levelChange ?? false
    }
}

nonisolated extension Station3D.Model {
    /// The floors a way uses (without one, all), the uppermost first.
    func floors(of route: StationRouter.Route?) -> [Station3D.Level] {
        let used = Set((route?.points ?? []).map { levels.floor(of: $0.level) })
        return levels.sorted { $0.id > $1.id }.filter { route == nil || used.contains($0.id) }
    }
}
