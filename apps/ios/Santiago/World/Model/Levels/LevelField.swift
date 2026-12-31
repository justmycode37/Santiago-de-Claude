import Foundation
import simd

/// A grid over a station that says of each place how far inside an outline it lies, metres (below 0: outside). What is left out of the world while a level is looked at is where it is above 0,
/// and as a picture (`bytes`) it is what the shaders ask: read between its points it has edges far finer than its cells. The shared rules make it; here it is only read, for each vehicle in each frame.
nonisolated struct LevelField: Sendable {
    /// The middle of the first cell, and how far one is from the next; metres.
    let low: SIMD2<Double>, cell: Double
    let width: Int, height: Int
    /// One a cell, 128 at the edge: `reach` metres to either side.
    let bytes: [UInt8]

    /// How many metres on either side of the edge the picture tells apart.
    static let reach: Float = 6
    /// Metres before a level's rim over which there is less and less of what goes away there, the vehicles.
    static let soft: Float = 2.5

    init(low: SIMD2<Double>, cell: Double, width: Int, height: Int, bytes: [UInt8]) {
        (self.low, self.cell, self.width, self.height, self.bytes) = (low, cell, width, height, bytes)
    }

    /// From its first cell's outer corner to its last one's.
    var size: SIMD2<Double> { SIMD2(Double(width), Double(height)) * cell }
    var corner: SIMD2<Double> { low - cell / 2 }
    func place(_ i: Int, _ j: Int) -> SIMD2<Double> {
        low + SIMD2(Double(i), Double(j)) * cell
    }
    private func metres(_ k: Int) -> Float {
        (Float(bytes[k]) - 128) / 127 * Self.reach
    }

    /// Between the cells as the graphics chip reads it.
    func at(_ p: SIMD2<Double>) -> Float {
        let q = (p - low) / cell, x = min(max(q.x, 0), Double(width - 1)), y = min(max(q.y, 0), Double(height - 1))
        let i = min(width - 2, Int(x)), j = min(height - 2, Int(y)), f = Float(x - Double(i)), g = Float(y - Double(j)),
            k = j * width + i
        return (metres(k) * (1 - f) + metres(k + 1) * f) * (1 - g) +
            (metres(k + width) * (1 - f) + metres(k + width + 1) * f) * g
    }
    /// - Returns: false also beside the grid
    func contains(_ p: SIMD2<Double>) -> Bool {
        let q = p - corner
        return q.x >= 0 && q.y >= 0 && q.x < size.x && q.y < size.y && at(p) > 0
    }
}
