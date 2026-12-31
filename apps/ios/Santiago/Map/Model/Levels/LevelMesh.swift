import Foundation
import simd

/// One floor of a station, as the shared rules make it (docs/world-levels.md): where one looks into it.
nonisolated struct LevelFloor: Sendable {
    /// Metres between two points of the fields.
    static let cell = 1.0
    let field: LevelField
    /// The middles of squares of 24 m that lie in the outline.
    let cover: [SIMD2<Double>]
}
