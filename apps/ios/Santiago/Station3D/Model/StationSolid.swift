import Foundation

nonisolated extension Station3D {
    /// The companion for the 3D view (`stations3d/<key>.solid.js`): the station as one building at true heights —
    /// floor slabs with the wells cut out, walls, rooms, shop pins, stairs, escalators and lifts. Every `z` is metres
    /// above level 0 (not a level number).
    struct Solid: Sendable {
        /// rings[0] is the outline, the others are holes (wells, pillars).
        struct Slab: Sendable { var level: Double; var z: Double; var rings: [[XY]] }

        /// "wall": an indoor wall; "edge": the kerb at the edge of a floor; "rail": the railing round a well.
        struct Wall: Sendable { var level: Double; var z: Double; var line: [XY]; var kind: String }

        struct Room: Sendable {
            var level: Double; var z: Double; var ring: [XY]; var name: String; var kind: String; var height: Double
        }

        struct Pin: Sendable {
            var level: Double; var z: Double; var x: Double; var y: Double; var name: String; var kind: String
        }

        /// Stairs, escalators and ramps (`pts`: x, y and height in metres), lifts (`xy`, `zs`: the floors' heights).
        struct Connector: Sendable {
            var kind: String
            var pts: [SIMD3<Double>] = []
            var width: Double = 1.5
            var dir: String?
            var levels: [Double] = []
            var steep = false
            var steps: Int?
            var xy: XY?
            var zs: [Double] = []
        }

        /// `z`: the height of the track bed.
        struct Track: Sendable { var z: Double; var line: [XY]; var kind: String? }

        /// "platform", "place", "sector", "entrance", "room".
        struct Label: Sendable {
            var kind: String; var text: String; var x: Double; var y: Double; var z: Double; var ref: String?
        }

        /// Massing for context; base / top in metres.
        struct Shell: Sendable {
            var kind: String; var ring: [XY]; var holes: [[XY]] =
                []; var base: Double; var top: Double; var name: String
        }

        /// What the walk-through needs besides: the walls of the halls and passages, the ground between them that is
        /// solid, pillars and the roofs over the platforms.
        struct Inside: Sendable {
            struct Wall: Sendable { var level: Double; var line: [XY] }
            struct Block: Sendable { var level: Double; var ring: [XY]; var top: Double? }
            var walls: [Wall] = []
            var fills: [Block] = []
            var pillars: [Block] = []
            var canopies: [Block] = []
        }

        var key: String
        var name: String
        var levels: [Level]
        var slabs: [Slab] = []
        var walls: [Wall] = []
        var rooms: [Room] = []
        var pins: [Pin] = []
        var connectors: [Connector] = []
        var tracks: [Track] = []
        /// How deep the track bed lies below the platforms of a level, where it is not 1.1 m.
        var trackBedDepths: [Int: Double] = [:]
        var labels: [Label] = []
        var shell: [Shell] = []
        var inside: Inside?
        var attribution: [String] = []
    }
}

nonisolated extension Station3D {
    /// Only the geometry used by the router. Rust selects barriers and matches track heights to levels.
    struct Floor: Encodable, Sendable {
        struct Level: Encodable, Sendable { var id: Double, z: Double }
        struct Slab: Encodable, Sendable { var level: Double, rings: [[XY]] }
        struct Block: Encodable, Sendable { var level: Double, ring: [XY] }
        struct Wall: Encodable, Sendable { var level: Double, line: [XY], kind: String? }
        struct Track: Encodable, Sendable { var z: Double, line: [XY] }
        struct Inside: Encodable, Sendable { var pillars: [Block], walls: [Wall] }

        let levels: [Level], slabs: [Slab], rooms: [Block], walls: [Wall], tracks: [Track], av: Inside?

        init(_ s: Solid) {
            levels = s.levels.map { .init(id: $0.id, z: $0.z) }
            slabs = s.slabs.map { .init(level: $0.level, rings: $0.rings) }
            rooms = s.rooms.map { .init(level: $0.level, ring: $0.ring) }
            walls = s.walls.map { .init(level: $0.level, line: $0.line, kind: $0.kind) }
            tracks = s.tracks.map { .init(z: $0.z, line: $0.line) }
            av = s.inside.map { inside in
                Inside(
                    pillars: inside.pillars.map { .init(level: $0.level, ring: $0.ring) },
                    walls: inside.walls.map { .init(level: $0.level, line: $0.line, kind: nil) }
                )
            }
        }
    }
}

nonisolated extension Station3D.Solid {
    /// Its numbers are those of a station. Asked once, when the file is read.
    var isPlausible: Bool {
        typealias B = Station3D.Bounds
        guard B.areLevels(levels), trackBedDepths.values.allSatisfy({ B.isHeight($0) }) else { return false }
        // (counted once its places are known to be near)
        var cells = 0.0
        for s in slabs {
            guard B.isLevel(s.level), B.isHeight(s.z), s.rings.allSatisfy({ B.areNear($0) }) else { return false }
            cells += s.rings.reduce(0) { $0 + B.cells(of: $1, closed: true) }
        }
        for w in walls {
            guard B.isLevel(w.level), B.isHeight(w.z), B.areNear(w.line) else { return false }
            cells += B.cells(of: w.line)
        }
        for r in rooms {
            guard B.isLevel(r.level), B.isHeight(r.z), B.isHeight(r.height), B.areNear(r.ring) else { return false }
            cells += B.cells(of: r.ring, closed: true)
        }
        for p in pins { guard B.isLevel(p.level), B.isHeight(p.z),
                              B.isNear(Station3D.XY(p.x, p.y)) else { return false }
        }
        for c in connectors {
            guard B.isWidth(c.width), B.isNear(c.xy ?? .zero),
                  (0 ... B.steps).contains(c.steps ?? 0) else { return false }
            guard c.pts.allSatisfy({ B.isNear(Station3D.XY($0.x, $0.y)) && B.isHeight($0.z) }) else { return false }
            guard c.levels.allSatisfy({ B.isLevel($0) }), c.zs.allSatisfy({ B.isHeight($0) }) else { return false }
            cells += B.cells(of: c.pts.map { Station3D.XY($0.x, $0.y) })
        }
        for t in tracks {
            guard B.isHeight(t.z), B.areNear(t.line) else { return false }
            cells += B.cells(of: t.line)
        }
        for l in labels { guard B.isHeight(l.z), B.isNear(Station3D.XY(l.x, l.y)) else { return false } }
        for s in shell {
            guard B.isHeight(s.base), B.isHeight(s.top), B.areNear(s.ring),
                  s.holes.allSatisfy({ B.areNear($0) }) else { return false }
            cells += B.cells(of: s.ring, closed: true) + s.holes.reduce(0) { $0 + B.cells(of: $1, closed: true) }
        }
        guard let inside else { return cells <= B.cells }
        for w in inside.walls {
            guard B.isLevel(w.level), B.areNear(w.line) else { return false }
            cells += B.cells(of: w.line)
        }
        for b in inside.fills + inside.pillars + inside.canopies {
            guard B.isLevel(b.level), B.isHeight(b.top ?? 0), B.areNear(b.ring) else { return false }
            cells += B.cells(of: b.ring, closed: true)
        }
        return cells <= B.cells
    }
}

// MARK: - Decoding

private nonisolated extension KeyedDecodingContainer {
    func number(_ key: Key, _ other: Double = 0) -> Double {
        (try? decodeIfPresent(Double.self, forKey: key)) ?? other
    }
    func text(_ key: Key,
              _ other: String = "") -> String
    {
        (try? decodeIfPresent(LooseString.self, forKey: key))?.value ?? other
    }
    func list<T: Decodable>(_ key: Key,
                            _ type: T.Type = T.self) -> [T]
    {
        (try? decodeIfPresent([T].self, forKey: key)) ?? []
    }
    func rings(_ key: Key) -> [[Station3D.XY]] {
        (try? decodeIfPresent([[[Double]]].self, forKey: key))?.map { $0.compactMap(Station3D.XY.from) } ?? []
    }
}

private nonisolated enum Keys: String, CodingKey {
    case key, name, levels, slabs, walls, rooms, pins, connectors, tracks, trackBedDepths, labels, shell, av,
         attribution
    case level, z, rings, line, kind, ring, height, x, y, pts, width, dir, steep, steps, xy, zs, text, ref, holes, base,
         top
    case fills, pillars, canopies
}

nonisolated extension Station3D.Solid.Slab: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(level: c.number(.level), z: c.number(.z), rings: c.rings(.rings))
    }
}

nonisolated extension Station3D.Solid.Wall: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            level: c.number(.level),
            z: c.number(.z),
            line: try c.decodeXYs(.line) ?? [],
            kind: c.text(.kind, "wall")
        )
    }
}

nonisolated extension Station3D.Solid.Room: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            level: c.number(.level),
            z: c.number(.z),
            ring: try c.decodeXYs(.ring) ?? [],
            name: c.text(.name),
            kind: c.text(.kind, "room"),
            height: c.number(.height, 2.6)
        )
    }
}

nonisolated extension Station3D.Solid.Pin: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            level: c.number(.level),
            z: c.number(.z),
            x: c.number(.x),
            y: c.number(.y),
            name: c.text(.name),
            kind: c.text(.kind, "shop")
        )
    }
}

nonisolated extension Station3D.Solid.Connector: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(kind: c.text(.kind))
        pts = c.list(.pts, [Double].self).compactMap { $0.count >= 3 ? SIMD3($0[0], $0[1], $0[2]) : nil }
        width = c.number(.width, 1.5)
        dir = try? c.decodeIfPresent(String.self, forKey: .dir)
        levels = c.list(.levels)
        steep = (try? c.decodeIfPresent(Bool.self, forKey: .steep)) ?? false
        steps = try? c.decodeIfPresent(Int.self, forKey: .steps)
        xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(Station3D.XY.from)
        zs = c.list(.zs)
    }
}

nonisolated extension Station3D.Solid.Track: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            z: c.number(.z),
            line: try c.decodeXYs(.line) ?? [],
            kind: try? c.decodeIfPresent(String.self, forKey: .kind)
        )
    }
}

nonisolated extension Station3D.Solid.Label: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(kind: c.text(.kind, "place"), text: c.text(.text), x: c.number(.x), y: c.number(.y), z: c.number(.z),
                  ref: (try? c.decodeIfPresent(LooseString.self, forKey: .ref))?.value)
    }
}

nonisolated extension Station3D.Solid.Shell: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            kind: c.text(.kind, "building"),
            ring: try c.decodeXYs(.ring) ?? [],
            holes: c.rings(.holes),
            base: c.number(.base),
            top: c.number(.top, 10),
            name: c.text(.name)
        )
    }
}

nonisolated extension Station3D.Solid.Inside.Wall: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(level: c.number(.level), line: try c.decodeXYs(.line) ?? [])
    }
}

nonisolated extension Station3D.Solid.Inside.Block: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            level: c.number(.level),
            ring: try c.decodeXYs(.ring) ?? [],
            top: try? c.decodeIfPresent(Double.self, forKey: .top)
        )
    }
}

nonisolated extension Station3D.Solid.Inside: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(walls: c.list(.walls), fills: c.list(.fills), pillars: c.list(.pillars), canopies: c.list(.canopies))
    }
}

nonisolated extension Station3D.Solid: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let key = try c.decode(String.self, forKey: .key)
        self.init(
            key: key,
            name: c.text(.name, key),
            levels: LevelNumbers.numbered(c.list(.levels, Station3D.Level.self).sorted { $0.id < $1.id }, at: key)
        )
        slabs = c.list(.slabs); walls = c.list(.walls); rooms = c.list(.rooms); pins = c.list(.pins)
        connectors = c.list(.connectors); tracks = c.list(.tracks); labels = c.list(.labels); shell = c.list(.shell)
        inside = try? c.decodeIfPresent(Inside.self, forKey: .av)
        attribution = c.list(.attribution)
        for (level, depth) in (try? c.decodeIfPresent([String: Double].self, forKey: .trackBedDepths)) ?? [:] {
            if let l = Int(level) { trackBedDepths[l] = depth }
        }
    }
}
