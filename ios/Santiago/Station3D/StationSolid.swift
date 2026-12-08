import Foundation

nonisolated extension Station3D {
    /// The companion for the 3D view (`stations3d/<key>.solid.js`): the station as one building at true heights —
    /// floor slabs with the wells cut out, walls, rooms, shop pins, stairs, escalators and lifts. Every `z` is metres
    /// above level 0 (not a level number).
    struct Solid: Decodable, Sendable {
        struct Slab: Decodable, Sendable {
            var level: Double
            var z: Double
            /// rings[0] is the outline, the others are holes (wells, pillars).
            var rings: [[XY]]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                level = (try? c.decode(Double.self, forKey: .level)) ?? 0
                z = (try? c.decode(Double.self, forKey: .z)) ?? 0
                rings = (try? c.decode([[[Double]]].self, forKey: .rings))?.map { $0.compactMap(XY.from) } ?? []
            }
            private enum CodingKeys: String, CodingKey { case level, z, rings }
        }

        /// "wall": an indoor wall; "edge": the kerb at the edge of a floor; "rail": the railing round a well.
        struct Wall: Decodable, Sendable {
            var level: Double
            var z: Double
            var line: [XY]
            var kind: String
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                level = (try? c.decode(Double.self, forKey: .level)) ?? 0
                z = (try? c.decode(Double.self, forKey: .z)) ?? 0
                line = try c.decodeXYs(.line) ?? []
                kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "wall"
            }
            private enum CodingKeys: String, CodingKey { case level, z, line, kind }
        }

        struct Room: Decodable, Sendable {
            var level: Double
            var z: Double
            var ring: [XY]
            var name: String
            var kind: String
            var height: Double
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                level = (try? c.decode(Double.self, forKey: .level)) ?? 0
                z = (try? c.decode(Double.self, forKey: .z)) ?? 0
                ring = try c.decodeXYs(.ring) ?? []
                name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
                kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "room"
                height = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? 2.6
            }
            private enum CodingKeys: String, CodingKey { case level, z, ring, name, kind, height }
        }

        struct Pin: Decodable, Sendable {
            var level: Double
            var z: Double
            var x: Double
            var y: Double
            var name: String
            var kind: String
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                level = (try? c.decode(Double.self, forKey: .level)) ?? 0
                z = (try? c.decode(Double.self, forKey: .z)) ?? 0
                x = (try? c.decode(Double.self, forKey: .x)) ?? 0
                y = (try? c.decode(Double.self, forKey: .y)) ?? 0
                name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
                kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "shop"
            }
            private enum CodingKeys: String, CodingKey { case level, z, x, y, name, kind }
        }

        /// Stairs, escalators and ramps (`pts`: x, y and height in metres), lifts (`xy`, `zs`: the floors' heights).
        struct Connector: Decodable, Sendable {
            var kind: String
            var pts: [SIMD3<Double>]
            var width: Double
            var dir: String?
            var levels: [Double]
            var steep: Bool
            var steps: Int?
            var xy: XY?
            var zs: [Double]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
                pts = (try? c.decodeIfPresent([[Double]].self, forKey: .pts))?.compactMap { $0.count >= 3 ? SIMD3($0[0], $0[1], $0[2]) : nil } ?? []
                width = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 1.5
                dir = try? c.decodeIfPresent(String.self, forKey: .dir)
                levels = (try? c.decodeIfPresent([Double].self, forKey: .levels)) ?? []
                steep = (try? c.decodeIfPresent(Bool.self, forKey: .steep)) ?? false
                steps = try? c.decodeIfPresent(Int.self, forKey: .steps)
                xy = (try? c.decodeIfPresent([Double].self, forKey: .xy)).flatMap(XY.from)
                zs = (try? c.decodeIfPresent([Double].self, forKey: .zs)) ?? []
            }
            private enum CodingKeys: String, CodingKey { case kind, pts, width, dir, levels, steep, steps, xy, zs }
        }

        /// `z`: the height of the track bed.
        struct Track: Decodable, Sendable {
            var z: Double
            var line: [XY]
            var kind: String?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                z = (try? c.decode(Double.self, forKey: .z)) ?? 0
                line = try c.decodeXYs(.line) ?? []
                kind = try? c.decodeIfPresent(String.self, forKey: .kind)
            }
            private enum CodingKeys: String, CodingKey { case z, line, kind }
        }

        /// "platform", "place", "sector", "entrance", "room".
        struct Label: Decodable, Sendable {
            var kind: String
            var text: String
            var x: Double
            var y: Double
            var z: Double
            var ref: String?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                kind = (try? c.decode(String.self, forKey: .kind)) ?? "place"
                text = (try? c.decode(LooseString.self, forKey: .text))?.value ?? ""
                x = (try? c.decode(Double.self, forKey: .x)) ?? 0
                y = (try? c.decode(Double.self, forKey: .y)) ?? 0
                z = (try? c.decode(Double.self, forKey: .z)) ?? 0
                ref = (try? c.decodeIfPresent(LooseString.self, forKey: .ref))?.value
            }
            private enum CodingKeys: String, CodingKey { case kind, text, x, y, z, ref }
        }

        /// Massing for context; base / top in metres.
        struct Shell: Decodable, Sendable {
            var kind: String
            var ring: [XY]
            var base: Double
            var top: Double
            var name: String
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                kind = (try? c.decode(String.self, forKey: .kind)) ?? "building"
                ring = try c.decodeXYs(.ring) ?? []
                base = (try? c.decodeIfPresent(Double.self, forKey: .base)) ?? 0
                top = (try? c.decodeIfPresent(Double.self, forKey: .top)) ?? 10
                name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            }
            private enum CodingKeys: String, CodingKey { case kind, ring, base, top, name }
        }

        var key: String
        var name: String
        var levels: [Level]
        var slabs: [Slab]
        var walls: [Wall]
        var rooms: [Room]
        var pins: [Pin]
        var connectors: [Connector]
        var tracks: [Track]
        var labels: [Label]
        var shell: [Shell]
        var attribution: [String]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? key
            levels = ((try? c.decodeIfPresent([Level].self, forKey: .levels)) ?? []).sorted { $0.id < $1.id }
            slabs = (try? c.decodeIfPresent([Slab].self, forKey: .slabs)) ?? []
            walls = (try? c.decodeIfPresent([Wall].self, forKey: .walls)) ?? []
            rooms = (try? c.decodeIfPresent([Room].self, forKey: .rooms)) ?? []
            pins = (try? c.decodeIfPresent([Pin].self, forKey: .pins)) ?? []
            connectors = (try? c.decodeIfPresent([Connector].self, forKey: .connectors)) ?? []
            tracks = (try? c.decodeIfPresent([Track].self, forKey: .tracks)) ?? []
            labels = (try? c.decodeIfPresent([Label].self, forKey: .labels)) ?? []
            shell = (try? c.decodeIfPresent([Shell].self, forKey: .shell)) ?? []
            attribution = (try? c.decodeIfPresent([String].self, forKey: .attribution)) ?? []
        }
        private enum CodingKeys: String, CodingKey { case key, name, levels, slabs, walls, rooms, pins, connectors, tracks, labels, shell, attribution }
    }
}
