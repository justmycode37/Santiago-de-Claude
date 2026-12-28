import Foundation

/// The flat map's own style (`Resources/Data/Map/ground-….json`, in MapLibre's language), read once more for the ground of the world: its areas and
/// lines, their colours and widths. So the ground looks like the map it grows out of, and there is one place to change either. Names, icons and patterns are left out.
nonisolated struct GroundStyle: Sendable {
    struct Layer: Sendable {
        var name: String, source: String, from: String, isArea: Bool
        var least: Double, most: Double
        var filter: Rule?
        var colour: Rule, opacity: Rule, width: Rule, blur: Rule, dash: Rule?
        var cap: String, join: String
        /// Metres on the ground it is drawn at most, from close by.
        var widest: Double? = nil
        /// How wide it is on the ground, metres, instead of `width`; and how many pixels of a page more (or, below zero, less).
        var metres: Rule? = nil, more = 0.0
        /// Pixels of a page it has at least, when `metres` gives its width.
        var thinnest = 0.0
        /// The line this is the edge of: it is as wide as that one and `more`.
        var round: Inside? = nil
        /// Metres before and after a corner where its bend begins and ends; 0: corners stay corners.
        var bend = 0.0
    }
    struct Inside: Sendable {
        let filter: Rule?
        let width: Rule
    }

    /// What a rule may ask for.
    struct Scene {
        var zoom: Double, layer: VectorTile.Layer, feature: VectorTile.Feature
        /// It is no tunnel here: one looks down on an underpass whose bridges are drawn.
        var isOpen = false
    }

    indirect enum Rule: Sendable {
        case value(MapValue), get(String), has(String), type, zoom
        case match(Rule, [MapValue: Rule], Rule), choice([(Rule, Rule)], Rule)
        case steps(Rule, [(Double, Rule)]), curve(Rule, Double, [(Double, Rule)])
        case all([Rule]), any([Rule]), not(Rule), equal(Rule, Rule), greater(Rule, Rule), rest(Rule, Rule)
        case toNumber(Rule), toText(Rule), kind(Rule)
        /// Texts one after the other, how long a text is, and a curve bent by two points as CSS has it: for names.
        case join([Rule]), length(Rule), bent(Rule, SIMD4<Double>, [(Double, Rule)])
    }

    enum Failure: Error { case unknown(String) }

    private(set) var layers: [Layer] = []
    private(set) var ground = SIMD4<Float>(1, 1, 1, 1)
    /// What the style asks for and this does not know: those layers are left out.
    private(set) var left: [String] = []

    /// The colour of its lakes.
    var water: SIMD4<Float> {
        layers.lazy.filter { $0.from == "water" && $0.isArea }
            .compactMap { if case let .value(.colour(c)) = $0.colour { c } else { nil } }.first ?? .zero
    }

    /// The layers of the tiles that are drawn.
    var names: Set<String> { Set(layers.map(\.from)) }

    init(_ json: Data) throws {
        guard let d = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let list = d["layers"] as? [[String: Any]] else { throw Failure.unknown("json") }
        for l in list {
            let type = l["type"] as? String ?? "", name = l["id"] as? String ?? "",
                paint = l["paint"] as? [String: Any] ?? [:], layout = l["layout"] as? [String: Any] ?? [:]
            if type == "background", let c = paint["background-color"] as? String,
               case let .colour(c) = Self.constant(c) { ground = c; continue }
            guard type == "fill" || type == "line", layout["visibility"] as? String != "none",
                  paint["fill-pattern"] == nil,
                  let source = l["source"] as? String, let from = l["source-layer"] as? String else { continue }
            func rule(_ key: String,
                      _ otherwise: MapValue) throws -> Rule
            {
                try paint["\(type)-\(key)"].map(Self.rule) ?? .value(
                    otherwise
                )
            }
            func word(_ key: String,
                      _ otherwise: String) -> String
            {
                layout[key] as? String ?? (layout[key] as? [Any])?
                    .last as? String ?? otherwise
            }
            do {
                layers.append(Layer(
                    name: name,
                    source: source.hasPrefix("relief") ? "relief" : "base",
                    from: from,
                    isArea: type == "fill",
                    least: (l["minzoom"] as? NSNumber)?.doubleValue ?? 0,
                    most: (l["maxzoom"] as? NSNumber)?.doubleValue ?? 99,
                    filter: try l["filter"].map(Self.rule),
                    colour: try rule("color", .colour(SIMD4(0, 0, 0, 1))),
                    opacity: try rule("opacity", .number(1)),
                    width: try rule("width", .number(1)),
                    blur: try rule("blur", .number(0)),
                    dash: try paint["line-dasharray"].map(Self.rule),
                    cap: word("line-cap", "butt"),
                    join: word("line-join", "miter")
                ))
            } catch { left.append("\(name): \(error)") }
        }
    }

    // MARK: For the world

    /// The style as the land of the world wears it. Houses stand there themselves: of their
    /// outlines only a breath is left, for where none has come yet. And the mountains get what makes them mountains, a little
    /// clearer than on the flat map, quiet and in its own tones, as the relief does the work: swisstopo's drawing of the rock, scree, glaciers as the lightest there is, and woods.
    func world(dark: Bool) -> GroundStyle {
        var s = self
        func grey(_ light: Float, _ dim: Float) -> MapValue {
            .colour(SIMD4(
                SIMD3(repeating: (dark ? dim : light) / 255),
                1
            ))
        }
        func hex(_ light: UInt32, _ dim: UInt32) -> MapValue {
            let v = dark ? dim : light; return .colour(SIMD4(
                Float(v >> 16 & 255),
                Float(v >> 8 & 255),
                Float(v & 255),
                255
            ) / 255)
        }
        func curve(_ stops: [(Double, Double)]) -> Rule {
            .curve(.zoom, 1, stops.map { ($0.0, .value(.number($0.1))) })
        }
        func area(_ name: String, _ from: String, _ relief: Bool, _ filter: Rule?, _ colour: MapValue,
                  _ opacity: Rule) -> Layer
        {
            Layer(
                name: name,
                source: relief ? "relief" : "base",
                from: from,
                isArea: true,
                least: 0,
                most: 99,
                filter: filter,
                colour: .value(colour),
                opacity: opacity,
                width: .value(.number(0)),
                blur: .value(.number(0)),
                dash: nil,
                cap: "butt",
                join: "miter"
            )
        }
        s.layers.removeAll { $0.name == "hachure" || $0.name == "building_casing" }
        for i in s.layers.indices where s.layers[i].name == "building" { s.layers[i].opacity = curve([
            (13, 0),
            (13.5, 1),
            (14.2, 1),
            (14.8, 0.35)
        ]) }
        for i in s.layers.indices
            where s.layers[i].name.hasPrefix("boundary") { s.layers[i].width = .value(.number(1.4)) }
        // Where a tunnel goes is a hint, not a line across meadows and houses: the closer, the fainter, as its front is seen then.
        for i in s.layers.indices
            where s.layers[i].name
            .hasPrefix("tunnel")
        { s.layers[i].opacity = curve(s.layers[i].name.hasSuffix("pedestrian") ? [
            (14, 0),
            (15, 0.35),
            (16.5, 0.2)
        ] : [(11, 0.7), (13, 0.5), (15, 0.3), (16.5, 0.2)]) }
        // (a width of so many points is a road's when one stands on it: paths, trails and the dashes of tunnels stay as narrow as a path is)
        for i in s.layers.indices
            where s.layers[i].from == "transportation" && !s.layers[i]
            .isArea &&
            (s.layers[i].dash != nil || s.layers[i].name.hasSuffix("pedestrian")) { s.layers[i].widest = 1.5 }
        s.soften(dark, curve, grey)
        let ice = Rule.match(.get("class"), [.text("ice"): .value(.flag(true))], .value(.flag(false)))
        // (as faint as the flat map has them, or the ground would change its colour as the map tilts; woods and meadows are the flat map's own)
        let more = [
            area(
                "world-scree",
                "scree",
                true,
                nil,
                grey(224, 40),
                .choice(
                    [(.greater(.get("weight"), .value(.number(12))), curve([(10, 0.15), (13, 0.35)]))],
                    curve([(10, 0.1), (13, 0.2)])
                )
            ),
            area(
                "world-ice",
                "landcover",
                false,
                ice,
                hex(0xF6FBFD, 0x1C2428),
                curve([(6, dark ? 0.5 : 0.9), (16, dark ? 0.5 : 0.9)])
            ),
            area(
                "world-rock",
                "hachure",
                true,
                nil,
                grey(138, 84),
                curve(dark ? [(10, 0), (12, 0.1), (15, 0.2)] : [(10, 0.05), (12, 0.15), (14, 0.25)])
            ),
        ]
        let at = (s.layers.firstIndex { $0.name == "landcover" } ?? -1) + 1
        s.layers.insert(contentsOf: more, at: at)
        return s
    }

    /// Softer than on the flat map: lines bend instead of having corners, the edges of roads are fine and fade away further off, and a track is what it is in the stations: a pale bed with two rails.
    private mutating func soften(
        _ dark: Bool,
        _ curve: ([(Double, Double)]) -> Rule,
        _ grey: (Float, Float) -> MapValue
    ) {
        for i in layers.indices { layers[i].bend = Self.bends[layers[i].from] ?? 0 }
        for i in layers.indices where layers[i].name.hasSuffix("road_casing") {
            let fill = layers[i].name.replacingOccurrences(
                of: "road_casing",
                with: layers[i].name.hasPrefix("l") ? "fill" : "road_fill"
            )
            layers[i].round = layers.first { $0.name == fill }.map { Inside(filter: $0.filter, width: $0.width) }
            (layers[i].more, layers[i].blur) = (2.4, .value(.number(0)))
            layers[i].colour = .match(
                .get("class"),
                Dictionary(uniqueKeysWithValues: ["motorway", "trunk", "primary"].map { (
                    .text($0),
                    .value(grey(188, 16))
                ) }),
                .value(grey(206, 18))
            )
            layers[i].opacity = curve([(11, 0.35), (13, 0.5), (15, 0.75), (17, 1)])
        }
        let isRail = Rule.match(.get("class"), [.text("rail"): .value(.flag(true))], .value(.flag(false)))
        for name in ["public_transport", "l1_public_transport", "l2_public_transport_aerialway"] {
            guard let i = layers.firstIndex(where: { $0.name == name }), let filter = layers[i].filter else { continue }
            layers[i].colour = .match(.get("class"), [.text("transit"): .value(grey(180, 84))], .value(grey(156, 112)))
            var far = layers[i], bed = layers[i], other = layers[i]
            far.most = Self.beds
            (other.least, other.filter) = (Self.beds, .all([filter, .not(isRail)]))
            // (as wide and as grey as a station has them, sleepers and all: `StationShader`)
            let narrow = Rule.match(
                .get("subclass"),
                Dictionary(uniqueKeysWithValues: ["narrow_gauge", "rack_rail", "funicular"].map { (
                    .text($0),
                    .value(.number(1))
                ) }),
                .value(.number(1.435))
            )
            (bed.least, bed.filter, bed.opacity, bed.blur) = (
                Self.beds,
                .all([filter, isRail]),
                .value(.number(1)),
                .value(.number(0))
            )
            (bed.name, bed.colour, bed.cap, bed.join) = (
                name + "-bed",
                .steps(
                    .zoom,
                    [(0, .value(grey(178, 82))), (14.4, .value(grey(190, 62))), (15.4, .value(grey(199, 37)))]
                ),
                "round",
                "round"
            )
            // (from afar a little darker and never thinner than a line that is seen: where the trains go is what this map is for)
            bed.thinnest = 2.6
            bed.metres = .match(
                .get("subclass"),
                Dictionary(uniqueKeysWithValues: ["narrow_gauge", "rack_rail", "funicular"].map { (
                    .text($0),
                    .value(.number(2.5))
                ) }),
                .value(.number(3.5))
            )
            var rails = bed, gap = bed
            (rails.least, gap.least, rails.thinnest) = (15, 15, 0)
            gap.thinnest = 0
            (gap.colour, rails.name, rails.colour, rails.metres, rails.more, rails.cap) = (
                .value(grey(199, 37)),
                name + "-rails",
                .value(grey(163, 140)),
                narrow,
                1.1,
                "butt"
            )
            rails.opacity = curve([(15, 0), (15.9, 0.5), (17, 0.8), (18, 1)])
            (gap.name, gap.metres, gap.more, gap.cap, gap.opacity) = (
                name + "-gap",
                narrow,
                -1.1,
                "butt",
                curve([(15, 0), (15.9, 1)])
            )
            layers.replaceSubrange(i ... i, with: [far, other, bed, rails, gap])
        }
    }
    /// From this zoom on tracks have a bed and rails.
    private static let beds = 13.4
    /// Metres of a bend, by the layer of the tiles.
    private static let bends = ["transportation": 12.0, "waterway": 10, "water": 4, "landcover": 4]

    // MARK: Reading

    static func rule(_ json: Any) throws -> Rule {
        if let o = json as? [String: Any], let stops = o["stops"] as? [[Any]] { // (the old way: by zoom)
            let list = try stops.map { s -> (Double, Rule) in
                guard s.count == 2, let z = s[0] as? NSNumber else { throw Failure.unknown("stops") }
                return (z.doubleValue, .value(constant(s[1])))
            }
            if case .value(.list)? = list.first?.1 { return .steps(.zoom, list) }
            return .curve(.zoom, (o["base"] as? NSNumber)?.doubleValue ?? 1, list)
        }
        guard let a = json as? [Any] else { return .value(constant(json)) }
        guard let op = a.first as? String else { return .value(constant(json)) }
        func at(_ i: Int) throws -> Any {
            guard i < a.count else { throw Failure.unknown(op) }; return a[i]
        }
        func sub(_ i: Int) throws -> Rule {
            try rule(at(i))
        }
        // In old filters the first word is a property: ["==", "class", "lock"].
        func side() throws -> Rule {
            guard let p = try at(1) as? String else { return try sub(1) }
            return p == "$type" ? .type : .get(p)
        }
        func pairs(_ from: Int) throws -> [(Double, Rule)] {
            try stride(from: from, to: a.count - 1, by: 2).map { i in
                guard let z = a[i] as? NSNumber else { throw Failure.unknown(op) }
                return (z.doubleValue, try rule(a[i + 1]))
            }
        }
        switch op {
        case "literal": return .value(constant(try at(1)))
        case "get": return .get(try at(1) as? String ?? "")
        case "has": return .has(try at(1) as? String ?? "")
        case "zoom": return .zoom
        case "geometry-type": return .type
        case "to-number": return .toNumber(try sub(1))
        case "to-string": return .toText(try sub(1))
        case "typeof": return .kind(try sub(1))
        case "all": return .all(try a.dropFirst().map(rule))
        case "!": return .not(try sub(1))
        case "any": return .any(try a.dropFirst().map(rule))
        case "==": return .equal(try side(), try sub(2))
        case "!=": return .not(.equal(try side(), try sub(2)))
        case ">": return .greater(try side(), try sub(2))
        case "<": return .greater(try sub(2), try side())
        case ">=": return .not(.greater(try sub(2), try side()))
        case "<=": return .not(.greater(try side(), try sub(2)))
        case "%": return .rest(try sub(1), try sub(2))
        case "in", "!in":
            let list: [MapValue]
            if try at(1) is String { list = a.dropFirst(2).map(constant) }
            else if case let .value(.list(l)) = try sub(2) { list = l } else { throw Failure.unknown(op) }
            let found = Rule.match(
                try side(),
                Dictionary(list.map { ($0, .value(.flag(true))) }) { a, _ in a },
                .value(.flag(false))
            )
            return op == "in" ? found : .not(found)
        case "match":
            var table: [MapValue: Rule] = [:]
            for i in stride(from: 2, to: a.count - 2, by: 2) {
                let r = try rule(a[i + 1])
                for k in (a[i] as? [Any]) ?? [a[i]] where table[constant(k)] == nil { table[constant(k)] = r }
            }
            return .match(try sub(1), table, try sub(a.count - 1))
        case "case":
            return .choice(
                try stride(from: 1, to: a.count - 2, by: 2).map { (try sub($0), try sub($0 + 1)) },
                try sub(a.count - 1)
            )
        case "step": return .steps(try sub(1), [(-.infinity, try sub(2))] + (try pairs(3)))
        case "concat": return .join(try a.dropFirst().map(rule))
        case "format": return .join(try a.dropFirst().filter { !($0 is [String: Any]) }.map(rule))
        case "length": return .length(try sub(1))
        case "interpolate":
            if let how = try at(1) as? [Any], how.first as? String == "cubic-bezier" {
                let n = how.dropFirst().compactMap { ($0 as? NSNumber)?.doubleValue }
                guard n.count == 4 else { throw Failure.unknown("cubic-bezier") }
                return .bent(try sub(2), SIMD4(n[0], n[1], n[2], n[3]), try pairs(3))
            }
            guard let how = try at(1) as? [Any], let kind = how.first as? String,
                  kind == "linear" || kind == "exponential" else { throw Failure.unknown("interpolate") }
            return .curve(try sub(2), kind == "linear" ? 1 : (how.last as? NSNumber)?.doubleValue ?? 1, try pairs(3))
        default: throw Failure.unknown(op)
        }
    }

    static func constant(_ json: Any) -> MapValue {
        switch json {
        case let s as String: return colour(s).map { .colour($0) } ?? .text(s)
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .flag(n.boolValue) :
            .number(n.doubleValue)
        case let a as [Any]: return .list(a.map(constant))
        default: return .none
        }
    }

    private static func colour(_ s: String) -> SIMD4<Float>? {
        if s.hasPrefix("#"), s.count == 7, let v = UInt32(s.dropFirst(), radix: 16) {
            return SIMD4(Float(v >> 16 & 255) / 255, Float(v >> 8 & 255) / 255, Float(v & 255) / 255, 1)
        }
        guard s.hasPrefix("rgb"), let open = s.firstIndex(of: "("), s.hasSuffix(")") else { return nil }
        let n = s[s.index(after: open)...].dropLast().split(separator: ",")
            .compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
        return n.count >= 3 ? SIMD4(n[0] / 255, n[1] / 255, n[2] / 255, n.count > 3 ? n[3] : 1) : nil
    }
}

nonisolated extension GroundStyle.Rule {
    func value(_ s: GroundStyle.Scene) -> MapValue {
        switch self {
        case let .value(v): return v
        case let .get(k): return s.isOpen && k == "brunnel" ? .none : s.layer.value(s.feature, k)
        case let .has(k): return .flag(!(s.isOpen && k == "brunnel") && s.layer.value(s.feature, k) != .none)
        case .type: return .text(s.feature.kind == .line ? "LineString" : s.feature
                .kind == .point ? "Point" : "Polygon")
        case .zoom: return .number(s.zoom)
        case let .match(v, table, otherwise): return (table[v.value(s)] ?? otherwise).value(s)
        case let .choice(list, otherwise):
            for (test, v) in list where test.value(s).isTrue { return v.value(s) }
            return otherwise.value(s)
        case let .steps(x, list):
            let at = x.value(s).number ?? 0
            return (list.last { $0.0 <= at } ?? list.first)?.1.value(s) ?? .none
        case let .curve(x, base, list):
            guard let first = list.first, let last = list.last else { return .none }
            let at = x.value(s).number ?? 0
            if at <= first.0 { return first.1.value(s) }
            if at >= last.0 { return last.1.value(s) }
            let i = list.lastIndex { $0.0 <= at } ?? 0, (a, b) = (list[i], list[i + 1]), wide = b.0 - a.0
            let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
            switch (a.1.value(s), b.1.value(s)) {
            case let (.number(p), .number(q)): return .number(p + (q - p) * t)
            case let (.colour(p), .colour(q)): return .colour(p + (q - p) * Float(t))
            case let (p, _): return p
            }
        case let .bent(x, c, list):
            guard let at = x.value(s).number, let k = list.lastIndex(where: { $0.0 <= at }),
                  k + 1 < list.count
            else { return GroundStyle.Rule.curve(
                x,
                1,
                list
            ).value(s) }
            let a = list[k], b = list[k + 1], t = Self.bend((at - a.0) / (b.0 - a.0), c)
            guard let p = a.1.value(s).number, let q = b.1.value(s).number else { return a.1.value(s) }
            return .number(p + (q - p) * t)
        case let .join(l): return .text(l
                .map { if case let .text(t) = GroundStyle.Rule.toText($0).value(s) { t } else { "" } }.joined())
        case let .length(r): if case let .text(t) = r.value(s) { return .number(Double(t.count)) }
            else { return .number(0) }
        case let .all(l): return .flag(l.allSatisfy { $0.value(s).isTrue })
        case let .any(l): return .flag(l.contains { $0.value(s).isTrue })
        case let .not(r): return .flag(!r.value(s).isTrue)
        case let .equal(a, b): return .flag(a.value(s) == b.value(s))
        case let .greater(a, b): if let p = a.value(s).number,
                                    let q = b.value(s).number { return .flag(p > q) } else { return .flag(false) }
        case let .rest(a, b):
            guard let p = a.value(s).number, let q = b.value(s).number, q != 0 else { return .none }
            return .number(p.truncatingRemainder(dividingBy: q))
        case let .toNumber(r):
            switch r.value(s) {
            case let .number(n): return .number(n)
            case let .text(t): return Double(t).map { .number($0) } ?? .none
            case let .flag(f): return .number(f ? 1 : 0)
            default: return .number(0)
            }
        case let .toText(r):
            switch r.value(s) {
            case let .number(n): return .text(n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n))
            case let .text(t): return .text(t)
            case let .flag(f): return .text(f ? "true" : "false")
            default: return .text("")
            }
        case let .kind(r):
            switch r.value(s) {
            case .number: return .text("number")
            case .text: return .text("string")
            case .flag: return .text("boolean")
            case .colour: return .text("color")
            case .list: return .text("array")
            case .none: return .text("null")
            }
        }
    }

    /// How far along a bent curve is, `x` of the way: found by halving.
    private static func bend(_ x: Double, _ c: SIMD4<Double>) -> Double {
        func on(_ t: Double, _ a: Double,
                _ b: Double) -> Double
        {
            3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t
        }
        var low = 0.0, high = 1.0
        for _ in 0 ..< 24 { let m = (low + high) / 2; if on(m, c.x, c.z) < x { low = m } else { high = m } }
        return on((low + high) / 2, c.y, c.w)
    }
}
