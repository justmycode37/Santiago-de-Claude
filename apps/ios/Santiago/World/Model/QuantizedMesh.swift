import Foundation

/// One of swisstopo's terrain tiles as it comes: a mesh of triangles in the format "quantized-mesh 1.0" (Cesium's), already unpacked
/// from gzip by the network.
nonisolated struct QuantizedMesh: Sendable {
    enum Failure: Error { case damaged }

    /// Metres above the sea.
    var low: Float, high: Float
    /// 0…32767 from west to east, from south to north, and from `low` to `high`.
    var u: [UInt16], v: [UInt16], h: [UInt16]
    var triangles: [UInt32]
    /// The way up of the land at each point, in the earth's own axes (x to Greenwich, z to the north pole); none when the tile has none.
    var normals: [SIMD3<Float>]
    /// Straight up in the middle of the tile, in the same axes.
    var sky = SIMD3<Float>(0, 0, 1)

    static let full: Float = 32767
    /// Triangles at most: seven times as many as the largest tile has.
    static let most = 500_000

    let source: Data

    init(_ data: Data) throws {
        source = data
        var batch = SceneBatch(5)
        batch.append(data)
        guard batch.prepare() else { throw Failure.damaged }
        low = batch.read()
        high = batch.read()
        let count = Int(batch.read() as UInt32)
        sky = SIMD3(batch.read(), batch.read(), batch.read())
        u = batch.array(count)
        v = batch.array(count)
        h = batch.array(count)
        let corners = Int(batch.read() as UInt32)
        triangles = batch.array(corners)
        let normalCount = Int(batch.read() as UInt32)
        normals = batch.array(normalCount)
    }
}
