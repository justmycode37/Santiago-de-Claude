import Foundation
import simd

/// The forms of trees, as if of clay: four plump crowns of two or three lumps on a short trunk, two rounded cones, two bushes. Smooth all over: each point's way up is the
/// surface's own, not that of its triangles.
///
/// All forms of one fineness have the same triangles and only their points differ, so a tile's trees of all kinds are one draw.
nonisolated enum TreeShape {
    static let leafy = 0 ..< 4, firs = 4 ..< 6, bushes = 6 ..< 8, forms = 8

    /// A fir in widths of its crown (its half): its height, how high the middle of its lower ball is, the size of both balls, and from which way up on its surface is the upper one's.
    static let high: Float = 4.2, low: Float = 0.42
    static let cone: [(foot: Float, tip: Float, turn: Float)] = [(1, 0.27), (0.92, 0.35)].map { (
        $0.0,
        $0.1,
        ($0.0 - $0.1) / (high - $0.1 - low)
    ) }

    /// How far a crown reaches at most, in its widths.
    static let bulge = 1.2

    struct Point: BitwiseCopyable, Sendable {
        /// x and y in widths of the crown (its half), z in heights of the tree, from the ground.
        var at: SIMD4<Float>
        var up: SIMD4<Float>
    }
    /// The finenesses, from near to far. The uppermost ring is close to the tip, or few triangles would make a point of it.
    static let near = (sides: 16, rings: [26, 52, 78, 105, 131, 157] as [Float], trunk: 6), middle = (
        sides: 12,
        rings: [38, 76, 116, 152] as [Float],
        trunk: 5
    ), coarse = (sides: 10, rings: [52, 97, 148] as [Float], trunk: 3)
    static let film = (sides: 40, rings: (1 ... 19).map { Float($0) * 9 }, trunk: 14)

    /// - Parameters: sides: round the crown; at: its rings, degrees from its foot (0) to its tip (180); trunk: sides of the trunk
    struct Mesh: Sendable { var points: [Point], each: Int, triangles: [UInt16] }

    static func mesh(sides: Int, at: [Float], trunk: Int) -> Mesh {
        let rings = at.count
        var points: [Point] = [], triangles: [UInt16] = []
        for f in 0 ..< forms {
            points.append(Point(at: SIMD4(crown(f, 0, 0), 0), up: SIMD4(0, 0, -1, 0)))
            for r in 1 ... rings { for s in 0 ..< sides {
                // (each ring is turned by half a side)
                let t = at[r - 1] / 180 * .pi, a = (Float(s) + Float(r % 2) * 0.5) / Float(sides) * 2 * .pi,
                    d: Float = 0.01
                let n = simd_cross(crown(f, t, a + d) - crown(f, t, a - d), crown(f, t + d, a) - crown(f, t - d, a))
                points.append(Point(at: SIMD4(crown(f, t, a), 0), up: SIMD4(simd_normalize(n), 0)))
            } }
            points.append(Point(at: SIMD4(crown(f, .pi, 0), 0), up: SIMD4(0, 0, 1, 0)))
            for s in 0 ..< trunk {
                let a = Float(s) / Float(trunk) * 2 * .pi, side = SIMD3(cos(a), sin(a), 0),
                    has: Float = leafy.contains(f) ? 1 : 0
                // (short and thick, wider at its foot and sunk into the ground; the others have theirs inside)
                points.append(Point(
                    at: SIMD4(side * 0.23 * has + SIMD3(0, 0, has > 0 ? -0.08 : 0.3), 1),
                    up: SIMD4(side, 0)
                ))
                points.append(Point(at: SIMD4(side * 0.15 * has + SIMD3(0, 0, 0.3), 1), up: SIMD4(side, 0)))
            }
        }
        func point(_ r: Int, _ s: Int) -> UInt16 {
            UInt16(1 + (r - 1) * sides + s % sides)
        }
        let tip = UInt16(1 + rings * sides)
        for s in 0 ..< sides {
            triangles += [0, point(1, s + 1), point(1, s)]
            for r in 1 ..< rings {
                let k = r % 2
                triangles += [
                    point(r, s),
                    point(r, s + 1),
                    point(r + 1, s + k),
                    point(r, s + 1),
                    point(r + 1, s + 1 + k),
                    point(r + 1, s + k)
                ]
            }
            triangles += [point(rings, s), point(rings, s + 1), tip]
        }
        for s in 0 ..< trunk {
            let a = tip + 1 + UInt16(s * 2), b = tip + 1 + UInt16((s + 1) % trunk * 2)
            triangles += [a, b, a + 1, b, b + 1, a + 1]
        }
        return Mesh(points: points, each: points.count / forms, triangles: triangles)
    }

    /// The surface of a crown. - Parameters: t: 0 its foot … π its tip; a: round it
    static func crown(_ form: Int, _ t: Float, _ a: Float) -> SIMD3<Float> {
        let d = SIMD3(sin(t) * cos(a), sin(t) * sin(a), -cos(t))
        if firs.contains(form) {
            // A rounded cone: what a large ball near the ground and a small one at the tip have between them. Few points are enough, for each lies where the surface looks its way.
            let c = cone[form - firs.lowerBound], isTip = d.z > c.turn, ball = isTip ? c.tip : c.foot,
                wide = sin(t) * ball * (1 + 0.035 * sin(2 * a + Float(form)))
            return SIMD3(
                cos(a) * wide,
                sin(a) * wide,
                isTip ? 1 - (1 - d.z) * ball / high : (low + d.z * ball * (d.z < 0 ? 0.5 : 1)) / high
            )
        }
        if bushes.contains(form) {
            let r = sin(t) * (1 + (form == 6 ? 0.07 : 0.05) * sin(Float(form - 4) * a + 1) * sin(t))
            return SIMD3(cos(a) * r, sin(a) * r, d.z < 0 ? d.z * 0.12 : d.z * (1 - 0.06 * sin(3 * a) * sin(t)))
        }
        // Lumps pressed into each other: as far as the furthest of them reaches, with a soft fold between two.
        let lumps: [(SIMD3<Float>, Float)] = switch form {
        case 0: [(.zero, 1), (SIMD3(0.30, 0.12, 0.42), 0.74), (SIMD3(-0.34, -0.2, 0.16), 0.78)]
        case 1: [(.zero, 1), (SIMD3(-0.18, 0.3, 0.48), 0.72)]
        case 2: [(.zero, 0.98), (SIMD3(0.40, -0.1, 0.05), 0.72), (SIMD3(-0.16, 0.2, 0.5), 0.7)]
        default: [(.zero, 1), (SIMD3(0.1, -0.12, 0.4), 0.8)]
        }
        var sum: Float = 0
        for (c, r) in lumps { let b = simd_dot(d, c),
                                  e = b + max(0, b * b - simd_length_squared(c) + r * r).squareRoot(); sum += pow(
                                      e,
                                      9
                                  )
        }
        var p = d * pow(sum, 1 / 9)
        // (heavier below than above)
        p *= SIMD3(1 - 0.1 * d.z, 1 - 0.1 * d.z, 1) * 0.95
        return SIMD3(p.x, p.y, 0.25 + (p.z + 0.95) / (0.95 + 1.22) * 0.75)
    }
}
