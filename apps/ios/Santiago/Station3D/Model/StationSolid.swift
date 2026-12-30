import Foundation

nonisolated extension Station3D {
    /// The companion for the 3D view (`stations3d/<key>.solid.js`): the station as one building at true heights —
    /// floor slabs with the wells cut out, walls, rooms, shop pins, stairs, escalators and lifts. Every `z` is metres
    /// above level 0 (not a level number).
    struct Solid: Codable, Sendable {
        /// rings[0] is the outline, the others are holes (wells, pillars).
        struct Slab: Codable, Sendable { var level: Double; var z: Double; var rings: [[XY]] }

        /// "wall": an indoor wall; "edge": the kerb at the edge of a floor; "rail": the railing round a well.
        struct Wall: Codable, Sendable { var level: Double; var z: Double; var line: [XY]; var kind: String }

        struct Room: Codable, Sendable {
            var level: Double; var z: Double; var ring: [XY]; var name: String; var kind: String; var height: Double
        }

        struct Pin: Codable, Sendable {
            var level: Double; var z: Double; var x: Double; var y: Double; var name: String; var kind: String
        }

        /// Stairs, escalators and ramps (`pts`: x, y and height in metres), lifts (`xy`, `zs`: the floors' heights).
        struct Connector: Codable, Sendable {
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
        struct Track: Codable, Sendable { var z: Double; var line: [XY]; var kind: String? }

        /// "platform", "place", "sector", "entrance", "room".
        struct Label: Codable, Sendable {
            var kind: String; var text: String; var x: Double; var y: Double; var z: Double; var ref: String?
        }

        /// Massing for context; base / top in metres.
        struct Shell: Codable, Sendable {
            var kind: String; var ring: [XY]; var holes: [[XY]] =
                []; var base: Double; var top: Double; var name: String
        }

        /// What the walk-through needs besides: the walls of the halls and passages, the ground between them that is
        /// solid, pillars and the roofs over the platforms.
        struct Inside: Codable, Sendable {
            struct Wall: Codable, Sendable { var level: Double; var line: [XY] }
            struct Block: Codable, Sendable { var level: Double; var ring: [XY]; var top: Double? }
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
        private enum CodingKeys: String, CodingKey {
            case key, name, levels, slabs, walls, rooms, pins, connectors, tracks, trackBedDepths, labels, shell,
                 attribution
            case inside = "av"
        }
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
