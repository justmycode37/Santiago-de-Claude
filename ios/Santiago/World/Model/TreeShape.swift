import Foundation
import simd

/// The forms of trees, as if of clay: four plump crowns of two or three lumps on a short trunk, two rounded cones, two bushes. Smooth all over: each point's way up is the
/// surface's own, not that of its triangles.
///
/// All forms of one fineness have the same triangles and only their points differ, so a tile's trees of all kinds are one draw.
nonisolated enum TreeShape {
    static let leafy = 0..<4, firs = 4..<6, bushes = 6..<8, forms = 8

    /// A fir in widths of its crown (its half): its height, how high the middle of its lower ball is, the size of both balls, and from which way up on its surface is the upper one's.
    static let high: Float = 4.2, low: Float = 0.42
    static let cone: [(foot: Float, tip: Float, turn: Float)] = [(1, 0.27), (0.92, 0.35)].map { ($0.0, $0.1, ($0.0 - $0.1) / (high - $0.1 - low)) }

    /// How far a crown reaches at most, in its widths.
    static let bulge = 1.2

    struct Point: BitwiseCopyable, Sendable {
        /// x and y in widths of the crown (its half), z in heights of the tree, from the ground.
        var at: SIMD4<Float>
        var up: SIMD4<Float>
    }
    /// The finenesses, from near to far. The uppermost ring is close to the tip, or few triangles would make a point of it.
    static let near = (sides: 16, rings: [26, 52, 78, 105, 131, 157] as [Float], trunk: 6), middle = (sides: 12, rings: [38, 76, 116, 152] as [Float], trunk: 5), coarse = (sides: 10, rings: [52, 97, 148] as [Float], trunk: 3)

    /// - Parameters: sides: round the crown; at: its rings, degrees from its foot (0) to its tip (180); trunk: sides of the trunk
    struct Mesh: Sendable { var points: [Point], each: Int, triangles: [UInt16] }

    static func mesh(sides: Int, at: [Float], trunk: Int) -> Mesh {
        let rings = at.count
        let each = 2 + rings * sides + trunk * 2
        var points: [Point] = []
        points.reserveCapacity(each * forms)
        let triCount = (2 * sides * rings + 2 * trunk) * 3
        var triangles: [UInt16] = []
        triangles.reserveCapacity(triCount)

        // Precompute trunk cos/sin once across all 8 forms
        var trunkSide: [SIMD3<Float>] = []
        trunkSide.reserveCapacity(trunk)
        for s in 0..<trunk {
            let a = Float(s) / Float(trunk) * (2 * .pi)
            trunkSide.append(SIMD3(cos(a), sin(a), 0))
        }

        let invSides = (2 * Float.pi) / Float(sides)
        let d: Float = 0.01
        for f in 0..<forms {
            points.append(Point(at: SIMD4(crown(f, 0, 0), 0), up: SIMD4(0, 0, -1, 0)))
            for r in 1...rings {
                let t = at[r - 1] * (Float.pi / 180)
                let halfShift: Float = (r & 1) == 1 ? 0.5 : 0
                for s in 0..<sides {
                    let a = (Float(s) + halfShift) * invSides
                    let n = simd_cross(crown(f, t, a + d) - crown(f, t, a - d), crown(f, t + d, a) - crown(f, t - d, a))
                    points.append(Point(at: SIMD4(crown(f, t, a), 0), up: SIMD4(simd_normalize(n), 0)))
                }
            }
            points.append(Point(at: SIMD4(crown(f, .pi, 0), 0), up: SIMD4(0, 0, 1, 0)))
            let isLeafy = f < 4
            let z0: Float = isLeafy ? -0.08 : 0.3
            let r0: Float = isLeafy ? 0.23 : 0
            let r1: Float = isLeafy ? 0.15 : 0
            for s in 0..<trunk {
                let side = trunkSide[s]
                points.append(Point(at: SIMD4(side.x * r0, side.y * r0, z0, 1), up: SIMD4(side, 0)))
                points.append(Point(at: SIMD4(side.x * r1, side.y * r1, 0.3, 1), up: SIMD4(side, 0)))
            }
        }

        @inline(__always) func point(_ r: Int, _ s: Int) -> UInt16 { UInt16(1 + (r - 1) * sides + s % sides) }
        let tip = UInt16(1 + rings * sides)
        for s in 0..<sides {
            triangles.append(0); triangles.append(point(1, s + 1)); triangles.append(point(1, s))
            for r in 1..<rings {
                let k = r & 1
                let a = point(r, s), b = point(r, s + 1), c = point(r + 1, s + k), e = point(r + 1, s + 1 + k)
                triangles.append(a); triangles.append(b); triangles.append(c)
                triangles.append(b); triangles.append(e); triangles.append(c)
            }
            triangles.append(point(rings, s)); triangles.append(point(rings, s + 1)); triangles.append(tip)
        }
        for s in 0..<trunk {
            let a = tip + 1 + UInt16(s * 2), b = tip + 1 + UInt16((s + 1) % trunk * 2)
            triangles.append(a); triangles.append(b); triangles.append(a + 1)
            triangles.append(b); triangles.append(b + 1); triangles.append(a + 1)
        }
        return Mesh(points: points, each: each, triangles: triangles)
    }

    @inline(__always) private static func pow9(_ e: Float) -> Float {
        let e2 = e * e
        let e4 = e2 * e2
        return e4 * e4 * e
    }

    /// The surface of a crown. - Parameters: t: 0 its foot … π its tip; a: round it
    @inline(__always) static func crown(_ form: Int, _ t: Float, _ a: Float) -> SIMD3<Float> {
        let st = sin(t), ct = cos(t), sa = sin(a), ca = cos(a)
        let d = SIMD3(st * ca, st * sa, -ct)
        if form >= 4 && form < 6 {
            let c = cone[form - 4], isTip = d.z > c.turn, ball = isTip ? c.tip : c.foot
            let wide = st * ball * (1 + 0.035 * sin(2 * a + Float(form)))
            return SIMD3(ca * wide, sa * wide, isTip ? 1 - (1 - d.z) * ball / high : (low + d.z * ball * (d.z < 0 ? 0.5 : 1)) / high)
        }
        if form >= 6 {
            let r = st * (1 + (form == 6 ? 0.07 : 0.05) * sin(Float(form - 4) * a + 1) * st)
            return SIMD3(ca * r, sa * r, d.z < 0 ? d.z * 0.12 : d.z * (1 - 0.06 * sin(3 * a) * st))
        }
        // Lumps pressed into each other (unrolled, zero heap array allocation, fast pow9!)
        @inline(__always) func lump(_ cx: Float, _ cy: Float, _ cz: Float, _ rSqMinusCSq: Float) -> Float {
            let b = d.x * cx + d.y * cy + d.z * cz
            let disc = b * b + rSqMinusCSq
            let e = b + (disc > 0 ? disc.squareRoot() : 0)
            return pow9(e)
        }
        var sum: Float
        switch form {
        case 0:
            // (0,0,0) r=1 -> 1.0; (0.30,0.12,0.42) r=0.74 -> 0.5476 - 0.2808 = 0.2668; (-0.34,-0.2,0.16) r=0.78 -> 0.6084 - 0.1812 = 0.4272
            sum = 1.0 + lump(0.30, 0.12, 0.42, 0.74 * 0.74 - (0.30 * 0.30 + 0.12 * 0.12 + 0.42 * 0.42))
                + lump(-0.34, -0.2, 0.16, 0.78 * 0.78 - (0.34 * 0.34 + 0.2 * 0.2 + 0.16 * 0.16))
        case 1:
            sum = 1.0 + lump(-0.18, 0.3, 0.48, 0.72 * 0.72 - (0.18 * 0.18 + 0.3 * 0.3 + 0.48 * 0.48))
        case 2:
            let e0: Float = 0.98
            sum = pow9(e0) + lump(0.40, -0.1, 0.05, 0.72 * 0.72 - (0.40 * 0.40 + 0.1 * 0.1 + 0.05 * 0.05))
                + lump(-0.16, 0.2, 0.5, 0.7 * 0.7 - (0.16 * 0.16 + 0.2 * 0.2 + 0.5 * 0.5))
        default:
            sum = 1.0 + lump(0.1, -0.12, 0.4, 0.8 * 0.8 - (0.1 * 0.1 + 0.12 * 0.12 + 0.4 * 0.4))
        }
        let rad = pow(sum, Float(1.0 / 9.0))
        let xyScale = (1 - 0.1 * d.z) * 0.95 * rad
        let pz = d.z * 0.95 * rad
        return SIMD3(d.x * xyScale, d.y * xyScale, 0.25 + (pz + 0.95) * (0.75 / (0.95 + 1.22)))
    }
}
