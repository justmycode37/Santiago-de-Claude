import Foundation

/// What the shared viewer found out about a station while it built it (engine/rust/crates/rules/src/architecture/viewer).
nonisolated struct StationWorld: Decodable, Sendable {
    typealias XY = Station3D.XY

    /// A name in the station. How it is said and looks is up to the view.
    struct Label: Decodable, Sendable {
        let kind: String, text: String
        let x: Double, y: Double, z: Double, level: Double
        /// Metres over the floor, in the scene.
        let up: Float
        let priority: Int
        /// Only from this near; 0: from everywhere.
        let near: Float
        /// The closed room it is in.
        let room: Int?
    }
    /// The line one walks. Only the viewer reads its rows.
    struct Way: Codable, Sendable {
        let rows: [[Double]], jump: [Double]
        /// Along the platform where the way ends.
        let axis: XY?
    }
    /// The floors and the part of them round the way.
    struct Focus: Decodable, Sendable { let levels: Set<Double> }
    /// What hides a label on a floor: x, y, x, y and what it is.
    struct Walls: Decodable, Sendable {
        let level: Double, lines: [[Double]]
        init(from decoder: any Decoder) throws {
            var row = try decoder.unkeyedContainer()
            level = try row.decode(Double.self)
            lines = try row.decode([[Double]].self)
        }
    }

    var groups: [StationViewer.Group] = []
    var labels: [Label] = []
    var walls: [Walls] = []
    var way: Way?
    var focus: Focus?
}
