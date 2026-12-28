import Foundation

/// The layout of a station without a 3D model (`stations3d/layouts/<first five digits>.json`): platforms, tracks,
/// stairs and roofs as mapped, at schematic heights, with no walking graph. Its key is "rail-<uic>"
/// (station-route.ts `loadRailLayout`).
nonisolated enum StationLayout {
    static func isKey(_ key: String) -> Bool {
        key.range(of: #"^rail-85\d{5}$"#, options: .regularExpression) != nil
    }
    static func key(uic: String) -> String {
        "rail-\(uic)"
    }
    static func uic(ofKey key: String) -> String? {
        isKey(key) ? String(key.dropFirst(5)) : nil
    }
    /// The file a station's layout is in.
    static func pack(ofUic uic: String) -> String {
        "layouts/\(uic.prefix(5)).json"
    }

    enum Failure: Error { case noStation, noLevel }

    /// A tuple of the packed format: mixed numbers, strings and nested lists.
    private enum Item: Decodable {
        case number(Double), text(String), list([Item]), null
        init(from decoder: Decoder) throws {
            if var c = try? decoder.unkeyedContainer() {
                var out: [Item] = []
                while !c.isAtEnd { out.append(try c.decode(Item.self)) }
                self = .list(out)
                return
            }
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Double.self) { self = .number(v) }
            else if let s = try? c.decode(String.self) { self = .text(s) }
            else { self = .null }
        }
        var number: Double { if case .number(let v) = self { v } else { 0 } }
        var text: String { if case .text(let s) = self { s } else { "" } }
        var list: [Item] { if case .list(let l) = self { l } else { [] } }
        var xy: Station3D.XY? { Station3D.XY.from(list.map(\.number)) }
        var line: [Station3D.XY] { list.compactMap(\.xy) }
        var rings: [[Station3D.XY]] { list.map(\.line) }
        subscript(i: Int) -> Item {
            let l = list; return i < l.count ? l[i] : .null
        }
    }

    private struct Station: Decodable {
        var name: String
        var origin: [Double]
        var bbox: [Double]
        var levels: [Double]
        var slabs: [Item]
        var tracks: [Item]
        var rooms: [Item]
        var walls: [Item]
        var stairs: [Item]
        var lifts: [Item]
        var labels: [Item]
        var evidence: [String]
        var outlineSources: [String]?
    }

    /// Only the one station of the pack is decoded.
    private struct Pack: Decodable {
        var built: String
        var station: Station?
        private enum Keys: String, CodingKey { case built, stations }
        private struct Uic: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) {
                self.stringValue = stringValue
            }
            init?(intValue: Int) {
                nil
            }
        }
        static let wanted = CodingUserInfoKey(rawValue: "uic")!
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            built = (try? c.decode(String.self, forKey: .built)) ?? ""
            let uic = decoder.userInfo[Pack.wanted] as? String ?? ""
            station = try c.nestedContainer(keyedBy: Uic.self, forKey: .stations).decodeIfPresent(
                Station.self,
                forKey: Uic(stringValue: uic)
            )
        }
    }

    /// What is said of how a layout is drawn. (Put into words when it is shown: the language can change while the layout is kept.)
    enum Note: String, Hashable, Sendable {
        case outline, kerb, axis, length, paving, none, swissTLM3D, heights, construction

        /// What the platforms are drawn from, the best of it first; the raw value is the tag in the file.
        static let evidence: [Note] = [.outline, .kerb, .axis, .length, .paving]

        var text: String {
            switch self {
            case .outline: String(localized: "Mapped platform outlines")
            case .kerb: String(localized: "Platform edges shown at schematic width")
            case .axis: String(localized: "Mapped platform lines shown at schematic width")
            case .length: String(localized: "ATLAS platform length · Position and width schematic")
            case .paving: String(localized: "Trackside paving traced from aerial imagery · Platform boundary unknown")
            case .none: String(localized: "Platform outlines unavailable · Boarding locations shown")
            case .swissTLM3D: String(localized: "Includes swissTLM3D")
            case .heights: String(localized: "Heights are schematic")
            case .construction: String(localized: "Includes track mapped under construction")
            }
        }
    }

    static func decode(_ data: Data, uic: String) throws -> (Station3D.Model, Station3D.Solid) {
        let dec = JSONDecoder()
        dec.userInfo[Pack.wanted] = uic
        let pack = try dec.decode(Pack.self, from: data)
        guard let s = pack.station else { throw Failure.noStation }
        // (the steps of a stair are counted from its levels)
        guard s.levels.allSatisfy({ Station3D.Bounds.isLevel($0) }),
              s.stairs.allSatisfy({ Station3D.Bounds.isLevel($0[0].number) && Station3D.Bounds.isLevel($0[1].number) })
        else { throw Failure.noLevel }
        func zAt(_ level: Double) -> Double {
            level * 4.5
        }
        func has(_ tag: String) -> Bool {
            s.evidence.contains(tag)
        }
        let sources = s.outlineSources ?? []
        let key = key(uic: uic)
        let levels = s.levels.sorted().map { Station3D.Level(id: $0, z: zAt($0), name: "") }
        var attribution = ["© OpenStreetMap contributors (ODbL)", "ATLAS · opentransportdata.swiss"]
        if has("paving") { attribution.append("SWISSIMAGE · © swisstopo") }
        if has("survey") { attribution.append("SBB Open Data · BehiG platform edges") }
        attribution += sources

        var solid = Station3D.Solid(key: key, name: s.name, levels: levels)
        solid.attribution = attribution
        solid.slabs = s.slabs.map { .init(level: $0[0].number, z: zAt($0[0].number), rings: $0[1].rings) }
        solid.walls = s.walls
            .map { .init(level: $0[0].number, z: zAt($0[0].number), line: $0[1].line, kind: $0[2].text) }
        solid.labels = s.labels.map {
            .init(
                kind: $0[4].text.isEmpty ? "platform" : $0[4].text,
                text: $0[3].text,
                x: $0[1].number,
                y: $0[2].number,
                z: zAt($0[0].number),
                ref: nil
            )
        }
        solid.tracks = s.tracks.map { t in
            let kind = t[2].text
            return .init(z: zAt(t[0].number) - (kind == "tram" ? 0 : 1.1), line: t[1].line,
                         kind: ["narrow_gauge", "tram", "light_rail"].contains(kind) ? kind : nil)
        }
        solid.connectors = s.lifts.compactMap { l in
            l[0].xy.map { Station3D.Solid.Connector(kind: "elevator", xy: $0, zs: l[1].list.map { zAt($0.number) }) }
        }
        for st in s.stairs {
            let from = st[0].number, to = st[1].number, line = st[2].line, kind = st[3].text
            var along = [0.0]
            for i in line.indices.dropFirst() { along.append(along[i - 1] + (line[i] - line[i - 1]).length) }
            guard let len = along.last, len > 0, line.count > 1 else { continue }
            solid.connectors.append(.init(
                kind: kind,
                pts: line.indices.map { SIMD3(line[$0].x, line[$0].y, zAt(from + (to - from) * along[$0] / len)) },
                width: 2,
                levels: [min(from, to), max(from, to)],
                steps: kind == "stairs" ? max(2, Int(StationRouter.jsRound(abs(zAt(to) - zAt(from)) / 0.17))) : nil
            ))
        }
        for r in s.rooms {
            let level = r[0].number, rings = r[1].rings, kind = r[3].text, height = r[4].number
            guard let ring = rings.first else { continue }
            if kind == "room" {
                solid.rooms.append(.init(
                    level: level,
                    z: zAt(level),
                    ring: ring,
                    name: r[2].text,
                    kind: kind,
                    height: height
                ))
            } else {
                solid.shell.append(.init(
                    kind: kind,
                    ring: ring,
                    holes: Array(rings.dropFirst()),
                    base: kind == "roof" ? zAt(level) + height - 0.35 : zAt(level),
                    top: zAt(level) + height,
                    name: r[2].text
                ))
            }
        }

        var note = [Note.evidence.first { has($0.rawValue) } ?? .none]
        if sources.contains(where: { $0.contains("swissTLM3D") }) { note.append(.swissTLM3D) }
        note.append(.heights)
        if has("construction") { note.append(.construction) }
        let b = s.bbox.count == 4 ? SIMD4(s.bbox[0], s.bbox[1], s.bbox[2], s.bbox[3]) : nil
        let model = Station3D.Model(
            key: key,
            name: s.name,
            origin: Station3D.XY.from(s.origin) ?? .zero,
            uics: [uic],
            levels: levels,
            graph: .init(nodes: [], edges: []),
            bbox: b,
            built: pack.built,
            attribution: attribution,
            layout: note
        )
        return (model, solid)
    }
}
