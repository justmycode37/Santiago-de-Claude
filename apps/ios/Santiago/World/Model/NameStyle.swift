import Foundation

/// How a name is written: all that makes its picture, but the words.
nonisolated struct NameLook: Hashable, Sendable {
    /// swisstopo's name of the typeface.
    var font: String
    /// Points; lengths of the text are measured in it ("em").
    var size: Double
    var ink: SIMD4<Float>, halo: SIMD4<Float>
    /// Points of the halo, and of its soft edge.
    var haloWidth: Double, haloBlur: Double
    /// Between two letters, from line to line, and how wide a line may be, all in em.
    var spacing: Double, line: Double, width: Double
    /// How much smaller what follows a line break is (a summit's height).
    var after = 1.0
}

/// Where a name stands beside its place, and the spot that marks the place.
nonisolated struct NameStand: Hashable, Sendable {
    /// The point of the text's box that is at the place, 0…1 from its left and its top, and how far it is moved from there, points.
    var anchor = SIMD2(0.5, 0.5), moved = SIMD2<Double>.zero
    /// swisstopo's name of the spot ("circle_dark_grey_8"); nil: there is none.
    var spot: String?
}

/// The flat map's names (`ground-….json`), read for the world: which there are at which zoom, and how they are written. So a name looks the same when the map tilts.
nonisolated struct NameStyle: Sendable {
    enum Kind: Int, Sendable { case place, peak, water, area, sight, street }

    struct Layer: Sendable {
        var name: String, from: String, kind: Kind
        var least: Double, most: Double
        var filter: GroundStyle.Rule?
        var text: GroundStyle.Rule, font: GroundStyle.Rule, size: GroundStyle.Rule, opacity: GroundStyle.Rule,
            rank: GroundStyle.Rule, upper: GroundStyle.Rule
        var ink: GroundStyle.Rule, halo: GroundStyle.Rule, haloWidth: GroundStyle.Rule, haloBlur: GroundStyle.Rule,
            spacing: GroundStyle.Rule
        var side: GroundStyle.Rule, moved: GroundStyle.Rule, spot: GroundStyle.Rule, spotOpacity: GroundStyle.Rule
        /// In em; nil: `moved` counts.
        var away: Double?
        var line: Double, width: Double, after: Double
        /// Written along a line on the flat map; here upright, at the line's middle.
        var isLine: Bool
    }

    /// The most important first: what MapLibre draws last it gives room first.
    private(set) var layers: [Layer] = []
    private(set) var left: [String] = []
    var names: Set<String> { Set(layers.map(\.from)) }
    /// The typefaces, as the service names them.
    static let fonts = [
        "Frutiger Neue Condensed Bold",
        "Frutiger Neue Condensed Medium",
        "Frutiger Neue Condensed Regular",
        "Frutiger Neue Italic",
        "Frutiger Neue Regular"
    ]

    /// Streets are named from here on in the world: seen from the side they stand closer than on the flat map.
    static let streets = 15.0
    private static let kinds: [String: Kind] = [
        "place": .place,
        "mountain_peak": .peak,
        "water_name": .water,
        "waterway": .water,
        "area_name": .area,
        "park": .area,
        "poi": .sight,
        "aerodrome_label": .sight,
        "transportation_name": .street
    ]
    /// Heights along lines, numbers of roads, and what lies along the ice: signs on the ground, not names in the air.
    private static let flat: Set<String> = ["road_number", "area_name_glacier_line_label"]

    init(_ json: Data) throws {
        guard let d = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let list = d["layers"] as? [[String: Any]] else { throw GroundStyle.Failure.unknown("json") }
        for l in list.reversed() {
            let name = l["id"] as? String ?? "", layout = l["layout"] as? [String: Any] ?? [:],
                paint = l["paint"] as? [String: Any] ?? [:]
            guard l["type"] as? String == "symbol", layout["visibility"] as? String != "none", !Self.flat.contains(
                      name
                  ),
                  let from = l["source-layer"] as? String, let kind = Self.kinds[from],
                  let field = layout["text-field"] else { continue }
            func rule(_ json: Any?, _ otherwise: MapValue) throws -> GroundStyle.Rule {
                // (typefaces and lengths may stand there as they are, without the word "literal")
                if let fonts = json as? [String],
                   fonts.first.map(Self.fonts.contains) == true { return .value(.list(fonts.map(MapValue.text))) }
                if let lengths = json as? [NSNumber] { return .value(.list(lengths.map { .number($0.doubleValue) })) }
                return try json.map(GroundStyle.rule) ?? .value(otherwise)
            }
            func number(_ key: String,
                        _ otherwise: Double) -> Double
            {
                (layout[key] as? NSNumber)?.doubleValue ?? otherwise
            }
            // ("{name:latin}": the old way to say ["get", "name:latin"])
            func text() throws -> GroundStyle.Rule {
                if let t = field as? String, t.hasPrefix("{"),
                   t.hasSuffix("}") { return .get(String(t.dropFirst().dropLast())) }
                return try GroundStyle.rule(field)
            }
            let after = ((field as? [Any])?.last as? [String: Any])?["font-scale"] as? NSNumber,
                along = layout["symbol-placement"] as? String ?? "point"
            do {
                layers.append(Layer(
                    name: name, from: from, kind: kind, least: max(
                        (l["minzoom"] as? NSNumber)?.doubleValue ?? 0,
                        kind == .street ? Self.streets : 0
                    ), most: (l["maxzoom"] as? NSNumber)?.doubleValue ?? 99,
                    filter: try l["filter"].map(GroundStyle.rule), text: try text(), font: try rule(
                        layout["text-font"],
                        .list([])
                    ), size: try rule(layout["text-size"], .number(16)),
                    opacity: try rule(paint["text-opacity"], .number(1)), rank: try rule(
                        layout["symbol-sort-key"],
                        .number(0)
                    ), upper: try rule(layout["text-transform"], .text("none")),
                    ink: try rule(paint["text-color"], .colour(SIMD4(0, 0, 0, 1))), halo: try rule(
                        paint["text-halo-color"],
                        .colour(.zero)
                    ), haloWidth: try rule(paint["text-halo-width"], .number(0)),
                    haloBlur: try rule(paint["text-halo-blur"], .number(0)), spacing: try rule(
                        layout["text-letter-spacing"],
                        .number(0)
                    ),
                    side: try rule(layout["text-anchor"], .text("center")), moved: try rule(
                        layout["text-offset"],
                        .list([])
                    ), spot: try rule(layout["icon-image"], .text("")),
                    spotOpacity: try rule(paint["icon-opacity"], .number(1)),
                    away: (layout["text-radial-offset"] as? NSNumber)?.doubleValue,
                    line: number("text-line-height", 1.2), width: along == "point" ? number("text-max-width", 10) : 999,
                    after: after?.doubleValue ?? 1, isLine: along != "point"
                ))
            } catch { left.append("\(name): \(error)") }
        }
    }

    /// The name of a feature at a zoom; nil: none is written.
    func name(_ l: Layer, _ s: GroundStyle.Scene) -> (text: String, look: NameLook, stand: NameStand, rank: Double)? {
        guard s.zoom >= l.least, s.zoom < l.most, l.filter?.value(s).isTrue ?? true,
              (l.opacity.value(s).number ?? 0) > 0.05, case var .text(text) = l.text.value(s) else { return nil }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if l.upper.value(s) == .text("uppercase") { text = text.uppercased() }
        var font = ""
        if case let .list(f) = l.font.value(s), case let .text(t)? = f.first { font = t }
        func colour(_ r: GroundStyle.Rule) -> SIMD4<Float> {
            if case let .colour(c) = r.value(s) { c } else { .zero }
        }
        // (half points: a name is not drawn anew for each hair of zoom)
        let size = ((l.size.value(s).number ?? 16) * 2).rounded() / 2, spacing = l.spacing.value(s).number ?? 0
        return (
            text,
            NameLook(
                font: font,
                size: size,
                ink: colour(l.ink),
                halo: colour(l.halo),
                haloWidth: ((l.haloWidth.value(s).number ?? 0) * 4).rounded() / 4,
                haloBlur: l.haloBlur.value(s).number ?? 0,
                spacing: l.kind == .water ? min(spacing, 0.15) : spacing,
                line: l.line,
                width: l.width,
                after: l.after
            ),
            stand(l, s, size),
            l.rank.value(s).number ?? 0
        )
    }

    private func stand(_ l: Layer, _ s: GroundStyle.Scene, _ size: Double) -> NameStand {
        var out = NameStand()
        guard !l.isLine else { return out }
        if case let .text(side) = l.side.value(s) {
            if side.hasSuffix("left") { out.anchor.x = 0 } else if side.hasSuffix("right") { out.anchor.x = 1 }
            if side.hasPrefix("top") { out.anchor.y = 0 } else if side.hasPrefix("bottom") { out.anchor.y = 1 }
        }
        if let away = l.away {
            // (as MapLibre has it: that far from the place, whichever side the text is on, counted from where its letters stand)
            let way = SIMD2(1, 1) - out.anchor * 2, k = away / max(1, (way.x * way.x + way.y * way.y).squareRoot())
            out.moved = SIMD2(way.x * k, way.y * (k - 7.0 / 24)) * size
        } else if case let .list(m) = l.moved.value(s), m.count == 2, let x = m[0].number,
                  let y = m[1].number
        { out.moved = SIMD2(
            x,
            y
        ) * size }
        if case let .text(spot) = l.spot.value(s), !spot.isEmpty,
           (l.spotOpacity.value(s).number ?? 0) > 0.05 { out.spot = spot }
        return out
    }
}
