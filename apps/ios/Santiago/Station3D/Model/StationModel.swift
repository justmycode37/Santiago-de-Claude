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

        init(from decoder: Decoder) throws {
            // `closed: true` (old models): closed with no dates; `false` never becomes a closure (`decodeClosure`)
            if let c = try? decoder.singleValueContainer(), (try? c.decode(Bool.self)) != nil {
                self.init()
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(from: try? c.decodeIfPresent(String.self, forKey: .from),
                      until: try? c.decodeIfPresent(String.self, forKey: .until),
                      note: try? c.decodeIfPresent(String.self, forKey: .note))
        }
        private enum CodingKeys: String, CodingKey { case from, until, note }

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

    struct Notice: Decodable, Hashable, Sendable {
        var text: String
        var from: String?
        var until: String?
        init(text: String, from: String? = nil, until: String? = nil) {
            self.text = text; self.from = from; self.until = until
        }
        init(from decoder: Decoder) throws {
            if let c = try? decoder.singleValueContainer(), let s = try? c.decode(String.self) {
                self.init(text: s); return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(text: (try? c.decode(String.self, forKey: .text)) ?? "",
                      from: try? c.decodeIfPresent(String.self, forKey: .from),
                      until: try? c.decodeIfPresent(String.self, forKey: .until))
        }
        private enum CodingKeys: String, CodingKey { case text, from, until }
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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Double.self, forKey: .id)
            z = try c.decode(Double.self, forKey: .z)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            sh = try? c.decodeIfPresent(Double.self, forKey: .sh)
            number = id
        }
        private enum CodingKeys: String, CodingKey { case id, z, name, sh }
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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            level = (try? c.decode(Double.self, forKey: .level)) ?? 0
            kind = Kind(rawValue: (try? c.decode(String.self, forKey: .kind)) ?? "") ?? .other
            ring = try c.decodeXYs(.ring) ?? []
            holes = (try? c.decodeIfPresent([[[Double]]].self, forKey: .holes))?.map { $0.compactMap(XY.from) } ?? []
            refs = (try? c.decodeIfPresent([LooseString].self, forKey: .refs))?.map(\.value) ?? []
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            closed = c.decodeClosure(.closed)
        }
        private enum CodingKeys: String, CodingKey { case level, kind, ring, holes, refs, name, closed }
    }

    struct Track: Decodable, Sendable {
        var level: Double
        var line: [XY]
        var ref: String?
        /// "narrow_gauge", "tram", "light_rail"; nil = standard gauge.
        var kind: String?
        init(level: Double, line: [XY], ref: String? = nil, kind: String? = nil) {
            self.level = level; self.line = line; self.ref = ref; self.kind = kind
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            level = (try? c.decode(Double.self, forKey: .level)) ?? 0
            line = try c.decodeXYs(.line) ?? []
            ref = (try? c.decodeIfPresent(LooseString.self, forKey: .ref))?.value
            kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        }
        private enum CodingKeys: String, CodingKey { case level, line, ref, kind }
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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
            line = (try? c.decodeIfPresent([[Double]].self, forKey: .line))?.compactMap(XYL.from) ?? []
            width = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 2
            oneway = try? c.decodeIfPresent(String.self, forKey: .oneway)
            xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from)
            levels = (try? c.decodeIfPresent([Double].self, forKey: .levels)) ?? []
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            closed = c.decodeClosure(.closed)
        }
        private enum CodingKeys: String, CodingKey { case kind, line, width, oneway, xy, levels, name, closed }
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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uic = (try? c.decode(LooseString.self, forKey: .uic))?.value ?? ""
            ref = (try? c.decodeIfPresent(LooseString.self, forKey: .ref))?.value ?? ""
            mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? ""
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            level = (try? c.decodeIfPresent(Double.self, forKey: .level)) ?? 0
            xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from) ?? .zero
            node = (try? c.decodeIfPresent(Int.self, forKey: .node)) ?? -1
            nodes = (try? c.decodeIfPresent([Int].self, forKey: .nodes)) ?? []
            closed = c.decodeClosure(.closed)
            note = try? c.decodeIfPresent(String.self, forKey: .note)
            at = (try? c.decodeIfPresent([Double].self, forKey: .at)).flatMap(XY.from)
        }
        private enum CodingKeys: String,
            CodingKey { case uic, ref, mode, name, level, xy, node, nodes, closed, note, at }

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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ref = (try? c.decode(LooseString.self, forKey: .ref))?.value ?? ""
            name = (try? c.decode(LooseString.self, forKey: .name))?.value ?? ""
            xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from)
            node = try? c.decodeIfPresent(Int.self, forKey: .node)
        }
        private enum CodingKeys: String, CodingKey { case ref, name, xy, node }
    }

    struct SectorSpan: Decodable, Sendable {
        var ref: String
        var name: String
        var a: XY
        var b: XY
        var line: [XY]?
        init(ref: String, name: String, a: XY, b: XY, line: [XY]? = nil) {
            self.ref = ref; self.name = name; self.a = a; self.b = b; self.line = line
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ref = (try? c.decode(LooseString.self, forKey: .ref))?.value ?? ""
            name = (try? c.decode(LooseString.self, forKey: .name))?.value ?? ""
            a = (try? c.decode([Double].self, forKey: .a)).flatMap(XY.from) ?? .zero
            b = (try? c.decode([Double].self, forKey: .b)).flatMap(XY.from) ?? .zero
            line = try c.decodeXYs(.line)
        }
        private enum CodingKeys: String, CodingKey { case ref, name, a, b, line }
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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            level = (try? c.decodeIfPresent(Double.self, forKey: .level)) ?? 0
            xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from) ?? .zero
            node = (try? c.decodeIfPresent(Int.self, forKey: .node)) ?? -1
            closed = c.decodeClosure(.closed)
        }
        private enum CodingKeys: String, CodingKey { case name, level, xy, node, closed }
    }

    struct POI: Decodable, Sendable {
        var kind: String
        var name: String
        var level: Double
        var xy: XY
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            level = (try? c.decodeIfPresent(Double.self, forKey: .level)) ?? 0
            xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from) ?? .zero
        }
        private enum CodingKeys: String, CodingKey { case kind, name, level, xy }
    }

    /// Station furniture: sector signs, clocks, ticket machines, meeting points.
    struct Prop: Decodable, Sendable {
        var kind: String
        var xy: XY
        var level: Double
        var ref: String
        var name: String
        var mount: String
        init(kind: String, xy: XY, level: Double = 0, ref: String = "", name: String = "", mount: String = "") {
            self.kind = kind; self.xy = xy; self.level = level; self.ref = ref; self.name = name; self.mount = mount
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
            xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from) ?? .zero
            level = (try? c.decodeIfPresent(Double.self, forKey: .level)) ?? 0
            ref = (try? c.decodeIfPresent(LooseString.self, forKey: .ref))?.value ?? ""
            name = (try? c.decodeIfPresent(LooseString.self, forKey: .name))?.value ?? ""
            mount = (try? c.decodeIfPresent(String.self, forKey: .mount)) ?? ""
        }
        private enum CodingKeys: String, CodingKey { case kind, xy, level, ref, name, mount }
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
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            a = (try? c.decode(Int.self, forKey: .a)) ?? -1
            b = (try? c.decode(Int.self, forKey: .b)) ?? -1
            kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "walk"
            len = try? c.decodeIfPresent(Double.self, forKey: .len)
            oneway = (try? c.decodeIfPresent(Bool.self, forKey: .oneway)) ?? false
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            outdoor = (try? c.decodeIfPresent(Bool.self, forKey: .outdoor)) ?? false
            wheelchair = try? c.decodeIfPresent(Bool.self, forKey: .wheelchair)
            incline = try? c.decodeIfPresent(Double.self, forKey: .incline)
            closed = c.decodeClosure(.closed)
            inferred = (try? c.decodeIfPresent(Bool.self, forKey: .inferred)) ?? false
        }
        private enum CodingKeys: String,
            CodingKey { case a, b, kind, len, oneway, name, outdoor, wheelchair, incline, closed, inferred }
    }

    struct Graph: Codable, Sendable {
        var nodes: [XYL]
        var edges: [Edge]
        init(nodes: [XYL], edges: [Edge]) {
            self.nodes = nodes; self.edges = edges
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nodes = (try? c.decode([[Double]].self, forKey: .nodes))?.map { XYL.from($0) ?? XYL(0, 0, 0) } ?? []
            edges = (try? c.decode([Edge].self, forKey: .edges)) ?? []
        }
        private enum CodingKeys: String, CodingKey { case nodes, edges }
    }

    /// A station complex: `stations3d/<key>.js`.
    struct Model: Decodable, Sendable {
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

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? key
            built = (try? c.decodeIfPresent(String.self, forKey: .built)) ?? ""
            attribution = (try? c.decodeIfPresent([String].self, forKey: .attribution)) ?? []
            notices = (try? c.decodeIfPresent([Notice].self, forKey: .notices)) ?? []
            origin = (try? c.decode([Double].self, forKey: .origin)).flatMap(XY.from) ?? .zero
            uics = (try? c.decodeIfPresent([LooseString].self, forKey: .uics))?.map(\.value) ?? []
            levels = LevelNumbers.numbered(
                ((try? c.decodeIfPresent([Level].self, forKey: .levels)) ?? []).sorted { $0.id < $1.id },
                at: key
            )
            areas = (try? c.decodeIfPresent([Area].self, forKey: .areas)) ?? []
            tracks = (try? c.decodeIfPresent([Track].self, forKey: .tracks)) ?? []
            connectors = (try? c.decodeIfPresent([Connector].self, forKey: .connectors)) ?? []
            stops = (try? c.decodeIfPresent([Stop].self, forKey: .stops)) ?? []
            sectors = (try? c.decodeIfPresent([Sector].self, forKey: .sectors)) ?? []
            sectorSpans = (try? c.decodeIfPresent([SectorSpan].self, forKey: .sectorSpans)) ?? []
            entrances = (try? c.decodeIfPresent([Entrance].self, forKey: .entrances)) ?? []
            pois = (try? c.decodeIfPresent([POI].self, forKey: .pois)) ?? []
            props = (try? c.decodeIfPresent([Prop].self, forKey: .props)) ?? []
            graph = try c.decode(Graph.self, forKey: .graph)
            layout = nil
            if let b = try? c.decodeIfPresent([Double].self, forKey: .bbox), b.count == 4 { bbox = SIMD4(
                b[0],
                b[1],
                b[2],
                b[3]
            ) } else { bbox = Model.extent(of: graph.nodes.map(\.xy)) }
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
                 sectorSpans, entrances, pois, props, graph, bbox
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
            let refs = Set(stops.filter { $0.isTrain && !$0.ref.isEmpty }.map(\.ref))
            return refs.sorted { a, b in
                let ka = StationRouter.platformKey(a), kb = StationRouter.platformKey(b)
                if let ia = Int(ka), let ib = Int(kb), ia != ib { return ia < ib }
                return a.localizedStandardCompare(b) == .orderedAscending
            }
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

// MARK: - Plausible numbers

nonisolated extension Station3D {
    /// What the numbers of a station can be at the most, far above any there is (the largest of all files: 879 m from the middle, 126 m up,
    /// floor 5, an edge of 227 m, 146 steps, floors half a level apart). Whole numbers are made of them, which have an end, and grids.
    enum Bounds {
        static let metres = 5000.0, height = 1000.0, level = 100.0, edge = 10_000.0, incline = 100.0, width = 1000.0,
                   steps = 10_000
        /// Two floors are at least this far apart: heights between them are divided by it.
        static let apart = 0.01

        // (a number that is none is in no range)
        static func isNear(_ p: XY) -> Bool {
            abs(p.x) <= metres && abs(p.y) <= metres
        }
        static func areNear(_ line: [XY]) -> Bool {
            line.allSatisfy { isNear($0) }
        }
        static func isHeight(_ z: Double) -> Bool {
            abs(z) <= height
        }
        static func isLevel(_ l: Double) -> Bool {
            abs(l) <= level
        }
        static func isPlace(_ p: XYL) -> Bool {
            isNear(p.xy) && isLevel(p.level)
        }
        static func isWidth(_ w: Double) -> Bool {
            w >= 0 && w <= width
        }
        /// Bottom to top, no floor twice.
        static func areLevels(_ l: [Level]) -> Bool {
            l.allSatisfy { isLevel($0.id) && isHeight($0.z) && isHeight($0.sh ?? 0) } && zip(l, l.dropFirst())
                .allSatisfy { $1.id - $0.id >= apart }
        }

        /// A grid holds a line in every cell that its box touches (`SegmentGrid`, `IndoorModel`), so many long lines are far more in memory than
        /// in their file. All the lines of a file together may touch this many cells of 6 m: ten times those of the largest there is (Zürich HB, 97,000).
        static let cells = 1_000_000.0
        /// The cells of 6 m that the boxes of a line's pieces touch, about. `closed`: with the piece from its end back to its beginning.
        static func cells(of line: [XY], closed: Bool = false) -> Double {
            var n = 0.0
            for (a, b) in zip(line, line.dropFirst()) { n += cells(a, b) }
            if closed, let a = line.last, let b = line.first { n += cells(a, b) }
            return n
        }
        static func cells(_ a: XY, _ b: XY) -> Double {
            (abs(b.x - a.x) / 6 + 1) * (abs(b.y - a.y) / 6 + 1)
        }
    }
}

nonisolated extension Station3D.Model {
    /// Its numbers are those of a station. Asked once, when the file is read.
    var isPlausible: Bool {
        typealias B = Station3D.Bounds
        // (a degree of longitude has a length)
        guard abs(origin.x) <= 180, abs(origin.y) <= 85, B.areLevels(levels) else { return false }
        guard abs(bbox.x) <= B.metres, abs(bbox.y) <= B.metres, abs(bbox.z) <= B.metres,
              abs(bbox.w) <= B.metres else { return false }
        // (counted once its places are known to be near)
        var cells = 0.0
        for a in areas {
            guard B.isLevel(a.level), B.areNear(a.ring), a.holes.allSatisfy({ B.areNear($0) }) else { return false }
            cells += B.cells(of: a.ring, closed: true) + a.holes.reduce(0) { $0 + B.cells(of: $1, closed: true) }
        }
        for t in tracks {
            guard B.isLevel(t.level), B.areNear(t.line) else { return false }
            cells += B.cells(of: t.line)
        }
        for c in connectors {
            guard B.isWidth(c.width), B.isNear(c.xy ?? .zero), c.line.allSatisfy({ B.isPlace($0) }),
                  c.levels.allSatisfy({ B.isLevel($0) }) else { return false }
            cells += B.cells(of: c.line.map(\.xy))
        }
        for s in stops { guard B.isLevel(s.level), B.isNear(s.xy), B.isNear(s.at ?? .zero) else { return false } }
        for s in sectors { guard B.isNear(s.xy ?? .zero) else { return false } }
        for s in sectorSpans {
            guard B.isNear(s.a), B.isNear(s.b), B.areNear(s.line ?? []) else { return false }
            cells += B.cells(of: s.line ?? [])
        }
        for e in entrances { guard B.isLevel(e.level), B.isNear(e.xy) else { return false } }
        for p in pois { guard B.isLevel(p.level), B.isNear(p.xy) else { return false } }
        for p in props { guard B.isLevel(p.level), B.isNear(p.xy) else { return false } }
        let nodes = graph.nodes
        for n in nodes { guard B.isPlace(n) else { return false } }
        for e in graph.edges {
            let len = e.len ?? 0
            guard len >= 0, len <= B.edge, abs(e.incline ?? 0) <= B.incline else { return false }
            if nodes.indices.contains(e.a),
               nodes.indices.contains(e.b) { cells += B.cells(nodes[e.a].xy, nodes[e.b].xy) }
        }
        return cells <= B.cells
    }
}

// MARK: - Decoding helpers

/// A string that may come as a number in the data (refs, stop ids).
nonisolated struct LooseString: Decodable, Sendable {
    var value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let i = try? c.decode(Int.self) { value = String(i) }
        else if let d = try? c.decode(Double.self) { value = String(d) }
        else { value = "" }
    }
}

nonisolated extension SIMD2 where Scalar == Double {
    static func from(_ a: [Double]) -> SIMD2<Double>? {
        a.count >= 2 ? SIMD2(a[0], a[1]) : nil
    }
    var length: Double { (x * x + y * y).squareRoot() }
}

nonisolated extension Station3D.XYL {
    static func from(_ a: [Double]) -> Station3D.XYL? {
        a.count >= 2 ? Station3D.XYL(
            a[0],
            a[1],
            a.count > 2 ? a[2] : 0
        ) : nil
    }
}

nonisolated extension KeyedDecodingContainer {
    func decodeXYs(_ key: Key) throws -> [SIMD2<Double>]? {
        (try? decodeIfPresent([[Double]].self, forKey: key))?.compactMap(SIMD2<Double>.from)
    }
    /// `closed`: an object, `true` (always) or `false` / missing (open).
    func decodeClosure(_ key: Key) -> Station3D.Closure? {
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b ? Station3D.Closure() : nil }
        return try? decodeIfPresent(Station3D.Closure.self, forKey: key)
    }
}

nonisolated extension [Station3D.Level] {
    /// The floor a height between two floors belongs to: the nearest (halfway, the one further from the street). A few layouts have half floors.
    func floor(of level: Double) -> Double {
        self.min { (abs($0.id - level), -abs($0.id)) < (abs($1.id - level), -abs($1.id)) }?.id ?? level.rounded()
    }
    /// The step ends on another floor than it begins on.
    func changes(in s: StationRouter.Step) -> Bool {
        floor(of: s.level) != floor(of: s.toLevel)
    }
}

nonisolated extension Station3D.Model {
    /// The floors a way uses (without one, all), the uppermost first.
    func floors(of route: StationRouter.Route?) -> [Station3D.Level] {
        let used = Set((route?.points ?? []).map { levels.floor(of: $0.level) })
        return levels.sorted { $0.id > $1.id }.filter { route == nil || used.contains($0.id) }
    }
}
