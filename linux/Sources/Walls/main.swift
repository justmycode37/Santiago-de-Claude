import CoreLocation
import Foundation
import simd
@testable import Santiago
// Metres of parapet over the whole country, and how many of them stand on a road: with deck of a road 0.6 m to both sides (on no land: more than are drawn where the land is as high)
let f = BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!, i = BridgeIndex(f)
nonisolated struct Found: Sendable { var all = 0.0, bad = 0.0, slab = 0.0, onSlab: [(CLLocationCoordinate2D, Double)] = [], at: [(CLLocationCoordinate2D, Double)] = [], all4: [Float] = [], where2: [Int32] = [], sides: [SIMD2<Double>] = [], tops: [SIMD3<Double>] = [] }
/// Metres in the plane, the same for all meshes: a deck beside another one is often in another mesh.
nonisolated func plane(_ c: CLLocationCoordinate2D) -> SIMD2<Double> { SIMD2((c.longitude - 8.2) * 76200, (c.latitude - 46.8) * 111320) }
nonisolated func look(_ i: BridgeIndex, _ key: TileKey, _ low: Double) -> Found {
    var out = Found()
    for isLong in [true, false] {
        let m = BridgeMesh(i, key, isLong: isLong) { _, _ in low }
        func at(_ v: BridgeMesh.Vertex) -> SIMD3<Double> { SIMD3(Double(v.x) * m.step, Double(v.y) * m.step, m.base + Double(v.z) * m.step) }
        var decks: [SIMD2<Int32>: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)]] = [:]
        func box(_ x: Double, _ y: Double) -> SIMD2<Int32> { SIMD2(Int32((x / 8).rounded(.down)), Int32((y / 8).rounded(.down))) }
        for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.nz > 60 && $0.tone < BridgeMesh.body }) else { continue }
            let p = v.map(at), l = box(min(p[0].x, p[1].x, p[2].x), min(p[0].y, p[1].y, p[2].y)), h = box(max(p[0].x, p[1].x, p[2].x), max(p[0].y, p[1].y, p[2].y))
            for y in l.y...h.y { for x in l.x...h.x { decks[SIMD2(x, y), default: []].append((p[0], p[1], p[2])) } }
        }
        func isOn(_ q: SIMD2<Double>, _ z: Double) -> Bool {
            (decks[box(q.x, q.y)] ?? []).contains { t in
                let u = t.1 - t.0, w = t.2 - t.0, d = u.x * w.y - u.y * w.x, v = q - SIMD2(t.0.x, t.0.y)
                guard abs(d) > 1e-6 else { return false }
                let s = (v.x * w.y - v.y * w.x) / d, r = (u.x * v.y - u.y * v.x) / d
                return s >= 0 && r >= 0 && s + r <= 1 && abs(t.0.z + u.z * s + w.z * r - z) < 0.5
            }
        }
        // (any top, a slab's too)
        let tops = Tops(m)
        for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.nz > 60 && $0.tone <= BridgeMesh.body }) else { continue }
            for p in v.map(at) { let g = plane(m.frame.place(SIMD2(p.x, p.y))); out.tops.append(SIMD3(g.x, g.y, p.z)) }
        }
        // (all parapets and railings, metre by metre, and whether there is nothing 0.5 m beyond one side of it: for fences.py)
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v[0].tone == BridgeMesh.fence || v[0].tone == BridgeMesh.railing else { continue }
            let p = v.map(at)
            for (a, b) in [(0, 1), (1, 2), (2, 0)] where v[a].tone == v[b].tone && v[a].edge == 0 && v[b].edge == 0 {
                let d = SIMD2(p[b].x - p[a].x, p[b].y - p[a].y), l = simd_length(d)
                guard l > 0.4 else { continue }
                let n = max(1, Int(l.rounded(.up))), side = SIMD2(d.y, -d.x) / l
                for k in 0..<n {
                    let q = p[a] + (p[b] - p[a]) * ((Double(k) + 0.5) / Double(n)), c = SIMD2(q.x, q.y), w = m.frame.place(c)
                    out.where2 += [Int32(w.longitude * 1e7), Int32(w.latitude * 1e7)]
                    out.all4 += [Float(q.z), 0]
                    out.sides += [plane(m.frame.place(c + side * 0.5)), plane(m.frame.place(c - side * 0.5))]
                }
            }
        }
        for t in stride(from: m.part(.near).lowerBound, to: m.part(.near).upperBound, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }, p = v.map(at)
            for (a, b) in [(0, 1), (1, 2), (2, 0)] where [v[a], v[b]].allSatisfy({ $0.tone == BridgeMesh.fence && $0.edge == 0 && abs(Int($0.nz)) < 10 }) {
                let d = SIMD2(p[b].x - p[a].x, p[b].y - p[a].y), l = simd_length(d)
                // (its faces to both sides count half each)
                guard l > 0.4 else { continue }
                let n = max(1, Int(l.rounded())), side = SIMD2(d.y, -d.x) / l * 0.6
                out.all += l / 2
                for k in 0..<n {
                    let q = p[a] + (p[b] - p[a]) * ((Double(k) + 0.5) / Double(n)), c = SIMD2(q.x, q.y)
                    if tops.isOn(c + side, q.z), tops.isOn(c - side, q.z) { out.slab += l / Double(n) / 2; out.onSlab.append((m.frame.place(c), l / Double(n) / 2)) }
                    if isOn(c + side, q.z), isOn(c - side, q.z) { out.bad += l / Double(n) / 2; out.at.append((m.frame.place(c), l / Double(n) / 2)) }
                }
            }
        }
    }
    return out
}
nonisolated struct Tops {
    var decks: [SIMD2<Int32>: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)]] = [:]
    static func box(_ x: Double, _ y: Double) -> SIMD2<Int32> { SIMD2(Int32((x / 8).rounded(.down)), Int32((y / 8).rounded(.down))) }
    init(_ m: BridgeMesh) {
        for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.nz > 60 && $0.tone <= BridgeMesh.body }) else { continue }
            let p = v.map { SIMD3(Double($0.x) * m.step, Double($0.y) * m.step, m.base + Double($0.z) * m.step) }, l = Self.box(min(p[0].x, p[1].x, p[2].x), min(p[0].y, p[1].y, p[2].y)), h = Self.box(max(p[0].x, p[1].x, p[2].x), max(p[0].y, p[1].y, p[2].y))
            for y in l.y...h.y { for x in l.x...h.x { decks[SIMD2(x, y), default: []].append((p[0], p[1], p[2])) } }
        }
    }
    init(points q: [SIMD3<Double>]) {
        for i in stride(from: 0, to: q.count, by: 3) {
            let p = [q[i], q[i + 1], q[i + 2]], l = Self.box(min(p[0].x, p[1].x, p[2].x), min(p[0].y, p[1].y, p[2].y)), h = Self.box(max(p[0].x, p[1].x, p[2].x), max(p[0].y, p[1].y, p[2].y))
            for y in l.y...h.y { for x in l.x...h.x { decks[SIMD2(x, y), default: []].append((p[0], p[1], p[2])) } }
        }
    }
    /// Whether there is a top there, no more than 0.6 m lower.
    func near(_ q: SIMD2<Double>, _ z: Double) -> Bool {
        (decks[Self.box(q.x, q.y)] ?? []).contains { t in
            let u = t.1 - t.0, w = t.2 - t.0, d = u.x * w.y - u.y * w.x, v = q - SIMD2(t.0.x, t.0.y)
            guard abs(d) > 1e-6 else { return false }
            let s = (v.x * w.y - v.y * w.x) / d, r = (u.x * v.y - u.y * v.x) / d, h = t.0.z + u.z * s + w.z * r
            return s >= -1e-6 && r >= -1e-6 && s + r <= 1 + 1e-6 && h > z - 0.62 && h < z + 1
        }
    }
    func isOn(_ q: SIMD2<Double>, _ z: Double) -> Bool {
        (decks[Self.box(q.x, q.y)] ?? []).contains { t in
            let u = t.1 - t.0, w = t.2 - t.0, d = u.x * w.y - u.y * w.x, v = q - SIMD2(t.0.x, t.0.y)
            guard abs(d) > 1e-6 else { return false }
            let s = (v.x * w.y - v.y * w.x) / d, r = (u.x * v.y - u.y * v.x) / d
            return s >= 0 && r >= 0 && s + r <= 1 && abs(t.0.z + u.z * s + w.z * r - z) < 0.6
        }
    }
}
let cells = Array(i.cells), lock = NSLock(); var found: [Found] = []
nonisolated(unsafe) var all: [Found] = []
DispatchQueue.concurrentPerform(iterations: cells.count) { [i, cells] k in let r = look(i, cells[k].key, Double(cells[k].value.low) - 6); lock.withLock { all.append(r) } }
found = all
var spots: [SIMD2<Int32>: (CLLocationCoordinate2D, Double)] = [:]
for r in found { for (c, l) in r.at { spots[SIMD2(Int32(c.latitude * 2000), Int32(c.longitude * 1400)), default: (c, 0)].1 += l } }
print(Int(found.reduce(0) { $0 + $1.all }), "m of parapet,", Int(found.reduce(0) { $0 + $1.bad }), "m on a road at", spots.values.count { $0.1 > 1.5 }, "places")
for s in spots.values.sorted(by: { $0.1 > $1.1 }).prefix(12) { print(String(format: "  %.1f m at %.5f, %.5f", s.1, s.0.latitude, s.0.longitude)) }
var slabs: [SIMD2<Int32>: (CLLocationCoordinate2D, Double)] = [:]
for r in found { for (c, l) in r.onSlab { slabs[SIMD2(Int32(c.latitude * 2000), Int32(c.longitude * 1400)), default: (c, 0)].1 += l } }
print(Int(found.reduce(0) { $0 + $1.slab }), "m with a deck or a slab to both sides, at", slabs.values.count { $0.1 > 1.5 }, "places")
for s in slabs.values.sorted(by: { $0.1 > $1.1 }).prefix(14) { print(String(format: "  %.1f m at %.5f, %.5f", s.1, s.0.latitude, s.0.longitude)) }

// (over all meshes: whether there is no top within 0.6 m of height half a metre beyond one side of it)
let every = Tops(points: found.flatMap(\.tops)), sides = found.flatMap(\.sides); var what = found.flatMap(\.all4); let n = what.count / 2, parts = 64
what.withUnsafeMutableBufferPointer { b in
    nonisolated(unsafe) let b = b
    DispatchQueue.concurrentPerform(iterations: parts) { [sides, every] k in
        for i in n * k / parts..<n * (k + 1) / parts { let z = Double(b[2 * i]); b[2 * i + 1] = every.near(sides[2 * i], z) && every.near(sides[2 * i + 1], z) ? 0 : 1 }
    }
}
try! found.flatMap(\.where2).withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/fence-where.bin")) }
try! what.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/fence-what.bin")) }
