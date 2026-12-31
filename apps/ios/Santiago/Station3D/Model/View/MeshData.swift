import Foundation
import simd

/// Triangles (or lines) as they go to the graphics card: positions in scene metres (x east, y up, z south), flat normals,
/// linear colours. `extra`: x = the height that decides whether the cutaway takes a point (its own, or its stairs' foot);
/// y = 1 for the skin of something solid, whose inside is drawn as a cut face.
nonisolated struct MeshData: Sendable {
    typealias V3 = SIMD3<Float>
    typealias Colour = SIMD4<Float>

    var positions: [V3] = []
    var normals: [V3] = []
    var colours: [Colour] = []
    var extra: [SIMD2<Float>] = []
    var uv: [SIMD2<Float>] = []
    var indices: [UInt32] = []
    var isEmpty: Bool { indices.isEmpty }

    mutating func triangle(_ a: V3, _ b: V3, _ c: V3, _ colour: Colour) {
        let i = UInt32(positions.count), n = normalize(cross(b - a, c - a))
        for p in [a, b, c] {
            positions.append(p); normals.append(n); colours.append(colour); uv.append(.zero); extra.append(SIMD2(
                p.y,
                0
            ))
        }
        indices += [i, i + 1, i + 2]
    }
    mutating func append(_ other: MeshData) {
        let first = UInt32(positions.count)
        positions += other.positions; normals += other.normals; colours += other.colours
        extra += other.extra; uv += other.uv
        indices += other.indices.map { first + $0 }
    }
    /// A flat round plate.
    mutating func disc(radius r: Float, _ colour: Colour, segments n: Int) {
        func rim(_ k: Int) -> V3 {
            let a = Float(k) / Float(n) * 2 * .pi
            return V3(cos(a), 0, -sin(a)) * r
        }
        for k in 0 ..< n { triangle(.zero, rim(k), rim(k + 1), colour) }
    }
}

/// sRGB hex values to the linear colours the scene is lit in.
nonisolated enum LinearColour {
    static func channel(_ v: Float) -> Float {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    static func hex(_ h: UInt32, alpha: Float = 1) -> SIMD4<Float> {
        SIMD4(
            channel(Float((h >> 16) & 255) / 255),
            channel(Float((h >> 8) & 255) / 255),
            channel(Float(h & 255) / 255),
            alpha
        )
    }
    static func mix(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
        a + (b - a) * t
    }
}
