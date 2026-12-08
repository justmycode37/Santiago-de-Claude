import SceneKit
import UIKit

/// Triangles collected for one SceneKit geometry: many small pieces (walls, steps, tracks) drawn as one draw call.
/// Positions are scene coordinates: x = east, y = up, z = south (model y = north is scene −z).
nonisolated struct StationMesh {
    typealias V = SIMD3<Float>
    private(set) var positions: [V] = []
    private(set) var normals: [V] = []
    private(set) var indices: [UInt32] = []

    var isEmpty: Bool { indices.isEmpty }

    /// A model point (x east, y north) at height h → scene coordinates.
    static func p(_ xy: Station3D.XY, _ h: Double) -> V { V(Float(xy.x), Float(h), Float(-xy.y)) }

    mutating func tri(_ a: V, _ b: V, _ c: V) {
        var n = simd_cross(b - a, c - a)
        let l = simd_length(n)
        n = l > 1e-9 ? n / l : V(0, 1, 0)
        let base = UInt32(positions.count)
        positions += [a, b, c]
        normals += [n, n, n]
        indices += [base, base + 1, base + 2]
    }

    mutating func quad(_ a: V, _ b: V, _ c: V, _ d: V) {
        tri(a, b, c)
        tri(a, c, d)
    }

    /// A vertical wall along a model polyline from height y0 to y1.
    mutating func wall(_ line: [Station3D.XY], _ y0: Double, _ y1: Double) {
        guard line.count >= 2 else { return }
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            if (b - a).length < 0.05 { continue }
            quad(StationMesh.p(a, y0), StationMesh.p(b, y0), StationMesh.p(b, y1), StationMesh.p(a, y1))
        }
    }

    /// A flat band of `width` along a 3D path (scene coordinates), facing up.
    mutating func ribbon(_ path: [V], width: Float, lift: Float = 0) {
        guard path.count >= 2 else { return }
        for i in 1..<path.count {
            let a = path[i - 1] + V(0, lift, 0), b = path[i] + V(0, lift, 0)
            var d = V(b.x - a.x, 0, b.z - a.z)
            let l = simd_length(d)
            if l < 1e-4 { continue }
            d /= l
            let side = V(-d.z, 0, d.x) * (width / 2)
            quad(a + side, b + side, b - side, a - side)
        }
    }

    /// A box between two model points at a height, `width` across, from y0 to y1.
    mutating func box(from a: Station3D.XY, to b: Station3D.XY, width: Double, y0: Double, y1: Double) {
        let d = b - a, l = d.length
        guard l > 1e-3 else { return }
        let n = Station3D.XY(-d.y, d.x) / l * (width / 2)
        let c = [a - n, b - n, b + n, a + n]
        let lo = c.map { StationMesh.p($0, y0) }, hi = c.map { StationMesh.p($0, y1) }
        quad(hi[0], hi[1], hi[2], hi[3])
        quad(lo[3], lo[2], lo[1], lo[0])
        for i in 0..<4 {
            let j = (i + 1) % 4
            quad(lo[i], lo[j], hi[j], hi[i])
        }
    }

    /// A small upright box round a point (pins, markers).
    mutating func cube(at xy: Station3D.XY, size: Double, y0: Double) {
        box(from: xy - Station3D.XY(size / 2, 0), to: xy + Station3D.XY(size / 2, 0), width: size, y0: y0, y1: y0 + size)
    }

    /// A prism over a simple ring: its sides and its top (and bottom when `bottom`).
    mutating func prism(_ ring: [Station3D.XY], y0: Double, y1: Double, top: Bool = true, bottom: Bool = false) {
        guard ring.count >= 3 else { return }
        var closed = ring
        if let f = closed.first, let l = closed.last, (f - l).length < 1e-6 { closed.removeLast() }
        wall(closed + [closed[0]], y0, y1)
        if top || bottom {
            let tris = StationMesh.triangulate(closed)
            for t in tris {
                // counter-clockwise in the model's plan faces up in the scene
                if top { tri(StationMesh.p(closed[t.0], y1), StationMesh.p(closed[t.1], y1), StationMesh.p(closed[t.2], y1)) }
                if bottom { tri(StationMesh.p(closed[t.0], y0), StationMesh.p(closed[t.2], y0), StationMesh.p(closed[t.1], y0)) }
            }
        }
    }

    /// A round tube along a path (scene coordinates).
    mutating func tube(_ path: [V], radius: Float, sides: Int = 8) {
        guard path.count >= 2 else { return }
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i]
            let d = b - a
            let l = simd_length(d)
            if l < 1e-4 { continue }
            let t = d / l
            let ref: V = abs(t.y) > 0.9 ? V(1, 0, 0) : V(0, 1, 0)
            let u = simd_normalize(simd_cross(t, ref)), w = simd_cross(t, u)
            func ring(_ c: V) -> [V] {
                (0..<sides).map { k in
                    let ang = Float(k) / Float(sides) * 2 * .pi
                    return c + (u * cos(ang) + w * sin(ang)) * radius
                }
            }
            let ra = ring(a), rb = ring(b)
            for k in 0..<sides {
                let j = (k + 1) % sides
                quad(ra[k], ra[j], rb[j], rb[k])
            }
        }
    }

    /// A flat arrowhead lying on the way at p, pointing along d (horizontal).
    mutating func chevron(at p: V, dir: V, size: Float) {
        var d = V(dir.x, 0, dir.z)
        let l = simd_length(d)
        guard l > 1e-4 else { return }
        d /= l
        let side = V(-d.z, 0, d.x)
        tri(p + d * size, p - d * size * 0.6 + side * size * 0.8, p - d * size * 0.6 - side * size * 0.8)
    }

    func geometry(_ material: SCNMaterial) -> SCNGeometry? {
        guard !indices.isEmpty else { return nil }
        let pos = SCNGeometrySource(vertices: positions.map { SCNVector3($0.x, $0.y, $0.z) })
        let nor = SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) })
        let el = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let g = SCNGeometry(sources: [pos, nor], elements: [el])
        g.materials = [material]
        return g
    }

    func node(_ material: SCNMaterial, name: String? = nil) -> SCNNode? {
        guard let g = geometry(material) else { return nil }
        let n = SCNNode(geometry: g)
        n.name = name
        return n
    }

    // MARK: - Triangulation

    /// Ear clipping of a simple polygon (no holes); a ring that cannot be clipped falls back to a fan.
    static func triangulate(_ ring: [Station3D.XY]) -> [(Int, Int, Int)] {
        let n = ring.count
        guard n >= 3 else { return [] }
        // (clipping is cubic at worst: a very long outline is closed as a fan)
        if n > 300 { return (1..<(n - 1)).map { (0, $0, $0 + 1) } }
        var area = 0.0
        for i in 0..<n { let a = ring[i], b = ring[(i + 1) % n]; area += a.x * b.y - b.x * a.y }
        var idx = Array(0..<n)
        if area < 0 { idx.reverse() }   // counter-clockwise
        var out: [(Int, Int, Int)] = []
        func cross(_ o: Station3D.XY, _ a: Station3D.XY, _ b: Station3D.XY) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        func inside(_ p: Station3D.XY, _ a: Station3D.XY, _ b: Station3D.XY, _ c: Station3D.XY) -> Bool {
            cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
        }
        var guardCount = 0
        while idx.count > 3 && guardCount < n * n {
            guardCount += 1
            var clipped = false
            for i in 0..<idx.count {
                let i0 = idx[(i + idx.count - 1) % idx.count], i1 = idx[i], i2 = idx[(i + 1) % idx.count]
                let a = ring[i0], b = ring[i1], c = ring[i2]
                if cross(a, b, c) <= 1e-12 { continue }
                var ear = true
                for j in idx where j != i0 && j != i1 && j != i2 {
                    if inside(ring[j], a, b, c) { ear = false; break }
                }
                if ear {
                    out.append((i0, i1, i2))
                    idx.remove(at: i)
                    clipped = true
                    break
                }
            }
            if !clipped { break }
        }
        if idx.count == 3 { out.append((idx[0], idx[1], idx[2])) }
        else if idx.count > 3 { for k in 1..<(idx.count - 1) { out.append((idx[0], idx[k], idx[k + 1])) } }
        return out
    }
}

/// The palette for the 3D view, resolved for light or dark (SceneKit does not follow dynamic colours).
nonisolated struct StationColors: Sendable {
    let dark: Bool

    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }

    var navy: UIColor { StationColors.rgb(dark ? 0x4A6AA3 : 0x344D77) }
    var rose: UIColor { StationColors.rgb(0xC55A82) }
    var sun: UIColor { StationColors.rgb(0xFFD34B) }
    var tang: UIColor { StationColors.rgb(0xFF7241) }
    /// System-like neutrals.
    var background: UIColor { dark ? StationColors.rgb(0x111318) : StationColors.rgb(0xEEF0F3) }
    var floor: UIColor { dark ? StationColors.rgb(0x3A3F48) : StationColors.rgb(0xD5D9DF) }
    var floorEdge: UIColor { dark ? StationColors.rgb(0x5A606B) : StationColors.rgb(0xA9AFB8) }
    var wall: UIColor { dark ? StationColors.rgb(0x6B717C) : StationColors.rgb(0x8E949D) }
    var stairs: UIColor { dark ? StationColors.rgb(0x8A909A) : StationColors.rgb(0xB8BDC5) }
    var track: UIColor { dark ? StationColors.rgb(0x22252B) : StationColors.rgb(0x6E7178) }
    var rail: UIColor { dark ? StationColors.rgb(0x9AA0AA) : StationColors.rgb(0x4A4D52) }
    var shell: UIColor { dark ? StationColors.rgb(0x7A808A) : StationColors.rgb(0x9097A2) }
    var text: UIColor { dark ? .white : StationColors.rgb(0x1C1F24) }
    var label: UIColor { dark ? StationColors.rgb(0x1C1F24, 0.85) : UIColor(white: 1, alpha: 0.9) }

    func material(_ color: UIColor, alpha: CGFloat = 1, lit: Bool = true, doubleSided: Bool = true, depthWrite: Bool = true) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color.withAlphaComponent(alpha)
        m.lightingModel = lit ? .lambert : .constant
        m.isDoubleSided = doubleSided
        if alpha < 1 {
            m.transparencyMode = .aOne
            m.writesToDepthBuffer = depthWrite
            m.blendMode = .alpha
        }
        return m
    }
}
