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

        /// `z`: the height of the track bed; `level`: the floor it runs through.
        struct Track: Codable, Sendable { var z: Double; var line: [XY]; var kind: String?; var level: Double }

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
        /// The ids of the floors one can look at, the lowest first; empty where there is nothing to choose.
        var offered: [Double] = []
        /// Metres above the sea of level 0, where that is measured and not worked out from its rails.
        var street: Double?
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
            case key, name, levels, offered, street, slabs, walls, rooms, pins, connectors, tracks, trackBedDepths,
                 labels, shell,
                 attribution
            case inside = "av"
        }
        var inside: Inside?
        var attribution: [String] = []
    }
}

nonisolated extension Station3D.Solid {
    func slabs(at level: Double) -> [Slab] {
        slabs.filter { $0.level == level && !$0.rings.isEmpty }
    }
    func level(ofHeight z: Double) -> Double {
        levels.min { abs($0.z - z) < abs($1.z - z) }?.id ?? 0
    }
    func bedDepth(_ level: Double) -> Double {
        trackBedDepths[Int(level.rounded())] ?? 1.1
    }
}
