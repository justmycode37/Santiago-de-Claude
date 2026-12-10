import SceneKit
import UIKit

/// Builds the station as one building at true heights from its 3D companion (src/station3d-solid.ts, simplified):
/// floor slabs with the wells cut out, walls, kerbs and railings, rooms and shop pins, stairs with their steps,
/// escalators (navy up, tang down), lifts as glass shafts, tracks with rails, and the buildings round it as faint
/// massing. Each floor's pieces sit in a node of their own (`levelNodes`) so a floor filter can lift away what is
/// above. The structure is built at true heights; the view stretches it upwards with the node's scale.
nonisolated enum StationSceneBuilder {
    /// The nodes of a built station.
    final class Built: @unchecked Sendable {
        let structure = SCNNode()
        /// Level id → the node holding that floor (slabs, walls, rooms, the connectors that start there, tracks).
        var levelNodes: [Double: SCNNode] = [:]
        let shell = SCNNode()
        /// Labels in true metres (x, y north, z height) with their level, to be placed by the overlay.
        var labels: [(text: String, kind: String, xy: Station3D.XY, z: Double, level: Double)] = []
        /// The extent of the floors (model metres): minX, minY, maxX, maxY, minZ, maxZ.
        var bounds = (minX: 0.0, minY: 0.0, maxX: 0.0, maxY: 0.0, minZ: 0.0, maxZ: 0.0)
    }

    static func nearestLevel(_ z: Double, _ levels: [Station3D.Level]) -> Double {
        levels.min { abs($0.z - z) < abs($1.z - z) }?.id ?? 0
    }

    static func build(_ solid: Station3D.Solid, colors C: StationColors) -> Built {
        let out = Built()
        let levels = solid.levels
        func container(_ level: Double) -> SCNNode {
            let id = levels.min { abs($0.id - level) < abs($1.id - level) }?.id ?? level.rounded()
            if let n = out.levelNodes[id] { return n }
            let n = SCNNode()
            n.name = "level \(id)"
            out.levelNodes[id] = n
            out.structure.addChildNode(n)
            return n
        }
        var batches: [Double: [String: StationMesh]] = [:]
        func add(_ level: Double, _ key: String, _ f: (inout StationMesh) -> Void) {
            let id = levels.min { abs($0.id - level) < abs($1.id - level) }?.id ?? level.rounded()
            var m = batches[id, default: [:]][key] ?? StationMesh()
            f(&m)
            batches[id, default: [:]][key] = m
        }

        // floors: SCNShape keeps the wells (holes) open
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        var minZ = Double.infinity, maxZ = -Double.infinity
        let floorMat = C.material(C.floor, alpha: 0.96)
        for slab in solid.slabs where !slab.rings.isEmpty && slab.rings[0].count >= 3 {
            let path = UIBezierPath()
            for ring in slab.rings where ring.count >= 3 {
                path.move(to: CGPoint(x: ring[0].x, y: ring[0].y))
                for p in ring.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: p.y)) }
                path.close()
                for p in ring { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
            }
            path.usesEvenOddFillRule = true
            path.flatness = 0.5
            let shape = SCNShape(path: path, extrusionDepth: 0.3)
            shape.materials = [floorMat]
            let node = SCNNode(geometry: shape)
            node.eulerAngles.x = -.pi / 2
            node.position.y = Float(slab.z - 0.15)
            container(slab.level).addChildNode(node)
            minZ = min(minZ, slab.z); maxZ = max(maxZ, slab.z)
        }
        if !minX.isFinite { minX = -100; maxX = 100; minY = -100; maxY = 100; minZ = 0; maxZ = 0 }
        out.bounds = (minX, minY, maxX, maxY, minZ, maxZ)

        // walls, kerbs and railings
        for w in solid.walls where w.line.count >= 2 {
            switch w.kind {
            case "edge": add(w.level, "kerb") { $0.wall(w.line, w.z, w.z + 0.25) }
            case "rail": add(w.level, "glass") { $0.wall(w.line, w.z, w.z + 1.0) }
            default: add(w.level, "wall") { $0.wall(w.line, w.z, w.z + 2.6) }
            }
        }
        // rooms (shops, services) as low blocks, pins as small markers
        for r in solid.rooms where r.ring.count >= 3 {
            let key = r.kind == "food" ? "food" : r.kind == "service" || r.kind == "toilets" ? "service" : "shop"
            add(r.level, key) { $0.prism(r.ring, y0: r.z, y1: r.z + min(r.height, 2.6)) }
            if !r.name.isEmpty {
                let c = r.ring.reduce(Station3D.XY.zero, +) / Double(r.ring.count)
                out.labels.append((r.name, "room", c, r.z + 2.8, r.level))
            }
        }
        for p in solid.pins {
            let key = p.kind == "food" ? "food" : p.kind == "service" || p.kind == "toilets" ? "service" : "shop"
            add(p.level, key) { $0.cube(at: Station3D.XY(p.x, p.y), size: 0.7, y0: p.z + 1.6) }
        }

        // stairs, escalators, ramps, lifts: in the floor where they start
        for c in solid.connectors {
            if c.kind == "elevator" {
                guard let xy = c.xy, let lo = c.zs.min(), let hi = c.zs.max() else { continue }
                let base = nearestLevel(lo, levels)
                add(base, "lift") { $0.box(from: xy - Station3D.XY(0.9, 0), to: xy + Station3D.XY(0.9, 0), width: 1.8, y0: lo, y1: hi + 2.4) }
                for z in c.zs { add(base, "liftStop") { $0.box(from: xy - Station3D.XY(1.0, 0), to: xy + Station3D.XY(1.0, 0), width: 2.0, y0: z, y1: z + 0.08) } }
                continue
            }
            guard c.pts.count >= 2 else { continue }
            let base = nearestLevel(c.pts.map(\.z).min() ?? 0, levels)
            let path = c.pts.map { StationMesh.V(Float($0.x), Float($0.z), Float(-$0.y)) }
            switch c.kind {
            case "escalator":
                let key = c.dir == "up" ? "escUp" : c.dir == "down" ? "escDown" : "escAny"
                add(base, key) { $0.ribbon(path, width: Float(max(1.0, c.width)), lift: 0.05) }
                add(base, "glass") { m in
                    for i in 1..<c.pts.count {
                        for s in [-1.0, 1.0] {
                            let a = offsetPoint(c.pts[i - 1], c.pts[i], s * max(1.0, c.width) / 2, atStart: true)
                            let b = offsetPoint(c.pts[i - 1], c.pts[i], s * max(1.0, c.width) / 2, atStart: false)
                            m.quad(StationMesh.V(Float(a.x), Float(a.z), Float(-a.y)), StationMesh.V(Float(b.x), Float(b.z), Float(-b.y)),
                                   StationMesh.V(Float(b.x), Float(b.z + 0.95), Float(-b.y)), StationMesh.V(Float(a.x), Float(a.z + 0.95), Float(-a.y)))
                        }
                    }
                }
            case "stairs" where !c.steep:
                add(base, "stairs") { m in stairs(&m, c) }
            default:
                add(base, c.kind == "ramp" ? "ramp" : "stairs") { $0.ribbon(path, width: Float(max(1.0, c.width)), lift: 0.03) }
            }
        }

        // tracks: bed and rails
        for t in solid.tracks where t.line.count >= 2 {
            let level = nearestLevel(t.z + 1.1, levels)
            let gauge = t.kind == "narrow_gauge" ? 0.5 : 0.72
            let path = t.line.map { StationMesh.p($0, t.z) }
            add(level, "track") { $0.ribbon(path, width: t.kind == "tram" ? 2.2 : 2.8) }
            if t.kind != "tram" {
                for s in [-gauge, gauge] {
                    let rail = offsetLine(t.line, s).map { StationMesh.p($0, t.z + 0.18) }
                    add(level, "rail") { $0.ribbon(rail, width: 0.12) }
                }
            }
        }

        // labels: platforms, places, entrances (sectors are named along the way only)
        for l in solid.labels where l.kind != "sector" && !l.text.isEmpty {
            out.labels.append((l.text, l.kind, Station3D.XY(l.x, l.y), l.z + (l.kind == "platform" ? 2.2 : 3.2), nearestLevel(l.z, levels)))
        }

        // materials per kind
        let mats: [String: SCNMaterial] = [
            "wall": C.material(C.wall, alpha: 0.55, depthWrite: false),
            "kerb": C.material(C.floorEdge),
            "glass": C.material(C.navy, alpha: 0.16, depthWrite: false),
            "shop": C.material(C.tang, alpha: 0.55, depthWrite: false),
            "food": C.material(C.rose, alpha: 0.55, depthWrite: false),
            "service": C.material(C.navy, alpha: 0.5, depthWrite: false),
            "lift": C.material(C.navy, alpha: 0.22, depthWrite: false),
            "liftStop": C.material(C.navy, alpha: 0.5),
            "escUp": C.material(C.navy),
            "escDown": C.material(C.tang),
            "escAny": C.material(C.stairs),
            "stairs": C.material(C.stairs),
            "ramp": C.material(C.stairs),
            "track": C.material(C.track),
            "rail": C.material(C.rail),
        ]
        let translucent: Set<String> = ["wall", "glass", "shop", "food", "service", "lift"]
        for (level, byKey) in batches {
            for (key, mesh) in byKey {
                guard let mat = mats[key], let n = mesh.node(mat, name: key) else { continue }
                if translucent.contains(key) { n.renderingOrder = 10 }
                container(level).addChildNode(n)
            }
        }

        // the buildings round it, faint
        var shell = StationMesh()
        for s in solid.shell where s.kind == "building" && s.ring.count >= 3 {
            shell.prism(s.ring, y0: s.base, y1: s.top)
        }
        if let n = shell.node(C.material(C.shell, alpha: 0.10, depthWrite: false), name: "shell") {
            n.renderingOrder = 20
            out.shell.addChildNode(n)
        }
        out.structure.addChildNode(out.shell)
        return out
    }

    /// Stairs as a solid flight: each step a tread and a riser, strings along both sides.
    private static func stairs(_ m: inout StationMesh, _ c: Station3D.Solid.Connector) {
        guard c.pts.count >= 2 else { return }
        let w = max(1.0, c.width)
        let rise = abs((c.pts.last?.z ?? 0) - (c.pts.first?.z ?? 0))
        let total = max(1, min(c.steps ?? Int(((rise.isFinite ? min(rise, 500) : 0) / 0.17).rounded()), 5000))
        var lens: [Double] = []
        for i in 1..<c.pts.count { lens.append(hypot(c.pts[i].x - c.pts[i - 1].x, c.pts[i].y - c.pts[i - 1].y)) }
        let sum = max(lens.reduce(0, +), 0.01)
        guard sum.isFinite, sum < 1e5 else { return } // (not a flight of stairs: the counts below would not be numbers)
        for i in 1..<c.pts.count {
            let a = c.pts[i - 1], b = c.pts[i]
            let dz = b.z - a.z
            if abs(dz) < 0.05 { m.ribbon([StationMesh.V(Float(a.x), Float(a.z), Float(-a.y)), StationMesh.V(Float(b.x), Float(b.z), Float(-b.y))], width: Float(w)); continue }
            // treads never under 28 cm in plan (finer ones alias from afar)
            let n = max(1, min(Int((Double(total) * lens[i - 1] / sum).rounded()), Int(lens[i - 1] / 0.28)))
            let dx = (b.x - a.x) / Double(n), dy = (b.y - a.y) / Double(n), sz = dz / Double(n)
            let len = hypot(dx, dy)
            guard len > 1e-4 else { continue }
            let nx = -dy / len * w / 2, ny = dx / len * w / 2
            for k in 0..<n {
                let x0 = a.x + dx * Double(k), y0 = a.y + dy * Double(k)
                let x1 = x0 + dx, y1 = y0 + dy
                // going up: riser at the start of the step, then its tread; going down: tread, then the drop
                let zt = dz > 0 ? a.z + sz * Double(k + 1) : a.z + sz * Double(k)
                let zr0 = a.z + sz * Double(k), zr1 = a.z + sz * Double(k + 1)
                let p = { (x: Double, y: Double, z: Double) in StationMesh.V(Float(x), Float(z), Float(-y)) }
                m.quad(p(x0 - nx, y0 - ny, zt), p(x1 - nx, y1 - ny, zt), p(x1 + nx, y1 + ny, zt), p(x0 + nx, y0 + ny, zt))
                let rx = dz > 0 ? x0 : x1, ry = dz > 0 ? y0 : y1
                m.quad(p(rx + nx, ry + ny, zr0), p(rx - nx, ry - ny, zr0), p(rx - nx, ry - ny, zr1), p(rx + nx, ry + ny, zr1))
            }
            // strings: a sloping band on either side under the steps
            for s in [-1.0, 1.0] {
                let ox = -(b.y - a.y) / max(lens[i - 1], 1e-4) * w / 2 * s, oy = (b.x - a.x) / max(lens[i - 1], 1e-4) * w / 2 * s
                let p = { (x: Double, y: Double, z: Double) in StationMesh.V(Float(x), Float(z), Float(-y)) }
                let lo = min(a.z, b.z)
                m.quad(p(a.x + ox, a.y + oy, a.z + 0.25), p(b.x + ox, b.y + oy, b.z + 0.25), p(b.x + ox, b.y + oy, max(lo, b.z - 0.35)), p(a.x + ox, a.y + oy, max(lo, a.z - 0.35)))
            }
        }
    }

    private static func offsetPoint(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ off: Double, atStart: Bool) -> SIMD3<Double> {
        let dx = b.x - a.x, dy = b.y - a.y, l = max(hypot(dx, dy), 1e-6)
        let p = atStart ? a : b
        return SIMD3(p.x - dy / l * off, p.y + dx / l * off, p.z)
    }

    /// A polyline moved sideways by `off` metres (left of its direction for a positive value).
    static func offsetLine(_ line: [Station3D.XY], _ off: Double) -> [Station3D.XY] {
        guard line.count >= 2 else { return line }
        return line.indices.map { i in
            let a = line[max(0, i - 1)], b = line[min(line.count - 1, i + 1)]
            let d = b - a, l = max(d.length, 1e-6)
            return line[i] + Station3D.XY(-d.y, d.x) / l * off
        }
    }
}
