import Foundation
import simd

/// All floors of a station as triangles (docs/world-levels.md), as the shared rules make them: at true heights, and open above.
nonisolated struct LevelMesh: Sendable {
    /// One floor: its triangles, of what is solid and of what is glass (corners of `indices`).
    struct Floor: Sendable {
        let id: Double, z: Double
        /// The ground between its corridors: under its floor, or under its tracks.
        let soil: Double
        /// How high the ground goes on beside the floor: a man's height over it, cut through there as the walls are; on the street to its foot.
        let top: Double
        let solid: Range<Int>, glass: Range<Int>
        /// What one looks into.
        let field: LevelField
        /// Where there is no such ground: on its floors and tracks, and where a flight goes up or down. None over the street.
        let room: LevelField?
        /// How far it is on it to the next thing that stands there: a wall, a block, a flight up.
        let near: LevelField
        /// The floors its stairs lead down to, from the lowest on; of one above the street all between that and it.
        let under: [Int]
        /// Its outline, for the cut round it (`LevelRim`).
        let rings: LevelRings
        /// The middles of squares of 24 m that lie in the outline.
        let cover: [SIMD2<Double>]
    }

    /// Metres of one step: enough for 1 km either way.
    static let step = 1.0 / 32
    /// Metres between two points of the fields.
    static let cell = 1.0

    let vertices: [LevelVertex], indices: [UInt32], floors: [Floor]
    var bytes: Int { vertices.count * MemoryLayout<LevelVertex>.stride + indices.count * 4 }
}

/// The edge of a floor's place as closed lines: how many points each has, x, y and the way inwards at each point, and at each three places (x, y) whose land its cut asks for.
nonisolated struct LevelRings: Sendable {
    let sizes: [UInt32], points: [Float], asked: [Float]
}
