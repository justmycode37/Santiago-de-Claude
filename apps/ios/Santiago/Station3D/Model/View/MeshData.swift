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
    /// While set, points take this as their cut height.
    var cutHeight: Float?
    var solid = false

    private mutating func point(_ p: V3, _ n: V3, _ c: Colour, _ t: SIMD2<Float>) {
        positions.append(p); normals.append(n); colours.append(c); uv.append(t)
        extra.append(SIMD2(cutHeight ?? p.y, solid ? 1 : 0))
    }

    mutating func triangle(
        _ a: V3,
        _ b: V3,
        _ c: V3,
        _ colour: Colour,
        normal: V3? = nil,
        uv t: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) = (.zero, .zero, .zero)
    ) {
        let x = cross(b - a, c - a), l = length(x)
        if l < 1e-9 { return }
        let n = normal ?? x / l, i = UInt32(positions.count)
        point(a, n, colour, t.0); point(b, n, colour, t.1); point(c, n, colour, t.2)
        indices += [i, i + 1, i + 2]
    }
    /// a → b → c → d round the face.
    mutating func quad(
        _ a: V3,
        _ b: V3,
        _ c: V3,
        _ d: V3,
        _ colour: Colour,
        normal: V3? = nil,
        uv t: [SIMD2<Float>]? = nil
    ) {
        let x = cross(b - a, c - a) + cross(c - a, d - a), l = length(x)
        if l < 1e-9 { return }
        let n = normal ?? x / l, i = UInt32(positions.count)
        for (k, p) in [a, b, c, d].enumerated() { point(p, n, colour, t?[k] ?? .zero) }
        indices += [i, i + 1, i + 2, i, i + 2, i + 3]
    }
    mutating func line(_ a: V3, _ b: V3, _ colour: Colour) {
        let i = UInt32(positions.count)
        point(a, V3(0, 1, 0), colour, .zero); point(b, V3(0, 1, 0), colour, .zero)
        indices += [i, i + 1]
    }
    mutating func append(_ m: MeshData) {
        let i = UInt32(positions.count)
        positions += m.positions; normals += m.normals; colours += m.colours; extra += m.extra; uv += m.uv
        indices += m.indices.map { $0 + i }
    }

    // MARK: - Shapes

    mutating func box(_ centre: V3, _ size: V3, yaw: Float = 0, _ colour: Colour) {
        let h = size / 2, cs = cos(yaw), sn = sin(yaw)
        func p(_ x: Float, _ y: Float, _ z: Float) -> V3 {
            centre + V3(
                x * h.x * cs + z * h.z * sn,
                y * h.y,
                -x * h.x * sn + z * h.z * cs
            )
        }
        quad(p(-1, 1, 1), p(1, 1, 1), p(1, 1, -1), p(-1, 1, -1), colour)
        quad(p(-1, -1, -1), p(1, -1, -1), p(1, -1, 1), p(-1, -1, 1), colour)
        quad(p(-1, -1, 1), p(1, -1, 1), p(1, 1, 1), p(-1, 1, 1), colour)
        quad(p(1, -1, -1), p(-1, -1, -1), p(-1, 1, -1), p(1, 1, -1), colour)
        quad(p(1, -1, 1), p(1, -1, -1), p(1, 1, -1), p(1, 1, 1), colour)
        quad(p(-1, -1, -1), p(-1, -1, 1), p(-1, 1, 1), p(-1, 1, -1), colour)
    }
    /// The twelve edges of an upright box.
    mutating func boxEdges(_ centre: V3, _ size: V3, _ colour: Colour) {
        let h = size / 2, c = [V3(-1, 0, -1), V3(1, 0, -1), V3(1, 0, 1), V3(-1, 0, 1)].map { centre + $0 * h }
        for k in 0 ..< 4 {
            let a = c[k], b = c[(k + 1) % 4], up = V3(0, h.y, 0)
            line(a - up, b - up, colour); line(a + up, b + up, colour); line(a - up, a + up, colour)
        }
    }
    /// A bar between two points, square in section.
    mutating func bar(_ a: V3, _ b: V3, _ w: Float, _ colour: Colour) {
        let d = b - a, l = length(d)
        if l < 1e-4 { return }
        let f = d / l, s = normalize(abs(f.y) > 0.99 ? V3(1, 0, 0) : cross(f, V3(0, 1, 0))) * (w / 2),
            u = normalize(cross(
                s,
                f
            )) * (w / 2)
        for (p, q) in [(s, u), (u, -s), (-s, -u), (-u, s)] { quad(a + p + q, b + p + q, b + p - q, a + p - q, colour) }
    }
    /// A flat strip of ground from a to b, `w` wide.
    mutating func band(_ a: V3, _ b: V3, _ w: Float, lift: Float = 0, _ colour: Colour, uvLength: Float = 1) {
        let d = b - a, flat = hypot(d.x, d.z)
        if flat < 1e-4 { return }
        let s = V3(-d.z, 0, d.x) / flat * (w / 2), up = V3(0, lift, 0), l = length(d) / uvLength
        quad(
            a + s + up,
            b + s + up,
            b - s + up,
            a - s + up,
            colour,
            uv: [SIMD2(0, 0), SIMD2(0, l), SIMD2(1, l), SIMD2(1, 0)]
        )
    }
    /// A flat strip along a line (`offset`: beside it), its corners closed.
    mutating func ribbon(_ line: [V3], _ w: Float, offset: Float = 0, lift: Float = 0, _ colour: Colour) {
        var pts: [V3] = []
        for p in line where pts.last.map({ hypot(p.x - $0.x, p.z - $0.z) > 0.05 }) ?? true { pts.append(p) }
        guard pts.count > 1 else { return }
        func across(_ i: Int) -> V3 {
            let d = pts[i + 1] - pts[i]; return V3(-d.z, 0, d.x) / hypot(d.x, d.z)
        }
        let sides = pts.indices.map { i -> V3 in
            let a = across(max(0, i - 1)), b = across(min(pts.count - 2, i)), m = a + b, l = length(m)
            return l < 0.2 ? b : m / l * min(2, 2 / l)
        }
        for i in 0 ..< (pts.count - 1) {
            let a = pts[i] + V3(0, lift, 0), b = pts[i + 1] + V3(0, lift, 0), s = sides[i], t = sides[i + 1],
                o = offset + w / 2, n = offset - w / 2
            quad(a + s * o, b + t * o, b + t * n, a + s * n, colour)
        }
    }
    mutating func ring(_ c: V3, inner: Float, outer: Float, _ colour: Colour, segments n: Int = 24) {
        for k in 0 ..< n {
            let a = Float(k) / Float(n) * 2 * .pi, b = Float(k + 1) / Float(n) * 2 * .pi
            let p = V3(cos(a), 0, -sin(a)), q = V3(cos(b), 0, -sin(b))
            if inner > 0 { quad(c + p * inner, c + p * outer, c + q * outer, c + q * inner, colour) } else { triangle(
                c,
                c + p * outer,
                c + q * outer,
                colour
            ) }
        }
    }
    mutating func cylinder(_ foot: V3, radius r: Float, height h: Float, _ colour: Colour, segments n: Int = 20) {
        let up = V3(0, h, 0)
        ring(foot + up, inner: 0, outer: r, colour, segments: n)
        for k in 0 ..< n {
            let a = Float(k) / Float(n) * 2 * .pi, b = Float(k + 1) / Float(n) * 2 * .pi
            let p = foot + V3(cos(a), 0, -sin(a)) * r, q = foot + V3(cos(b), 0, -sin(b)) * r
            quad(p, q, q + up, p + up, colour)
        }
    }
    mutating func sphere(_ c: V3, radius r: Float, _ colour: Colour, around n: Int = 12, down m: Int = 8) {
        func p(_ i: Int, _ j: Int) -> V3 {
            let a = Float(i) / Float(n) * 2 * .pi, t = Float(j) / Float(m) * .pi
            return V3(sin(t) * cos(a), cos(t), sin(t) * sin(a))
        }
        let o = UInt32(positions.count)
        for j in 0 ... m { for i in 0 ... n { let q = p(i, j); point(c + q * r, q, colour, .zero) } }
        let w = UInt32(n + 1)
        for j in 0 ..< UInt32(m) { for i in 0 ..< UInt32(n) { let a = o + j * w + i; indices += [
            a,
            a + 1,
            a + w + 1,
            a,
            a + w + 1,
            a + w
        ] } }
    }
    /// A round tube along a line, its joints bent half way.
    mutating func tube(_ line: [V3], radius r: Float, _ colour: Colour, sides n: Int = 10) {
        var pts: [V3] = []
        for p in line where pts.last.map({ distance($0, p) > 0.01 }) ?? true { pts.append(p) }
        guard pts.count > 1 else { return }
        let o = UInt32(positions.count)
        var side = V3(1, 0, 0)
        for i in pts.indices {
            let d0 = i > 0 ? normalize(pts[i] - pts[i - 1]) : normalize(pts[1] - pts[0]),
                d1 = i + 1 < pts.count ? normalize(pts[i + 1] - pts[i]) : d0
            var d = d0 + d1
            d = length(d) < 1e-3 ? d0 : normalize(d)
            // (kept level where it can be, and carried on where it goes straight up)
            let level = cross(d, V3(0, 1, 0))
            side = length(level) > 0.05 ? normalize(level) : normalize(side - d * dot(side, d))
            let up = normalize(cross(side, d)), widen = min(1.6, 1 / max(0.5, dot(d, d0)))
            for k in 0 ..< n {
                let a = Float(k) / Float(n) * 2 * .pi, q = side * cos(a) * widen + up * sin(a)
                point(pts[i] + q * r, normalize(q), colour, .zero)
            }
        }
        let w = UInt32(n)
        for i in 0 ..< UInt32(pts.count - 1) {
            for k in 0 ..< w { let a = o + i * w + k, b = o + i * w + (k + 1) % w; indices += [
                a,
                b + w,
                b,
                a,
                a + w,
                b + w
            ] }
        }
    }

    /// A flat area; `up` its side seen.
    mutating func area(_ rings: [[V3]], up: Bool = true, _ colour: Colour, uvScale: Float = 0) {
        guard let outer = rings.first, outer.count > 2 else { return }
        let flat = rings.map { $0.map { SIMD2(Double($0.x), Double(-$0.z)) } }
        let n = V3(0, up ? 1 : -1, 0)
        let corners = Triangulation.triangles(flat)
        var vertices: [SIMD2<Double>: UInt32] = [:]
        for i in stride(from: 0, to: corners.count, by: 3) {
            for j in (up ? [0, 1, 2] : [0, 2, 1]) {
                let xy = corners[i + j]
                if let vertex = vertices[xy] {
                    indices.append(vertex)
                } else {
                    let vertex = UInt32(positions.count), p = V3(Float(xy.x), outer[0].y, -Float(xy.y))
                    vertices[xy] = vertex
                    point(p, n, colour, SIMD2(p.x, p.z) * uvScale)
                    indices.append(vertex)
                }
            }
        }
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
    static func dim(_ a: SIMD4<Float>, _ k: Float) -> SIMD4<Float> {
        SIMD4(a.x * k, a.y * k, a.z * k, a.w)
    }
}
