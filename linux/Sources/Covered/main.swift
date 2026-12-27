import CoreLocation
import Foundation
import simd
import Tiles
@testable import Santiago
// Covered: where the land lies over a deck that should be on it or over it, away from its ends: metres of ways, by how much, with the land's tiles that are there
let index = BridgeIndex(BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: "data/bridges.bin")))!), tiles = Tiles("data/tiles", 17, "data/tunnels.bin")
let tunnels = TunnelIndex(TunnelFile(try! Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!)
nonisolated struct Found: Sendable { var id: UInt32, way: BridgeFile.Way, isOnBody: Bool, at: CLLocationCoordinate2D, seen = 0.0, near = 0.0, far = 0.0, most = 0.0, deep = SIMD4<Double>.zero, length = 0.0 }
nonisolated func look(_ index: BridgeIndex, _ tiles: Tiles, _ tunnels: TunnelIndex, _ key: TileKey, _ pieces: [Int]) -> [Found] {
    let file = index.file, n = Double(1 << Int(key.level)), y = (Double(key.y) + 0.5) / n, frame = LocalFrame(CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: (Double(key.x) + 0.5) / n * 360 - 180))
    func ground(_ p: SIMD2<Double>) -> Double? { tiles.height(frame.x + p.x * frame.metre, frame.y - p.y * frame.metre) }
    let lines = pieces.map { i in BridgeMesh.Line(file.points[file.pieces[i].points].map { q -> SIMD3<Double> in let m = frame.metres(BridgeFile.place(q)); return SIMD3(m.x, m.y, Double(q.z) / 100) }, [.zero]) }
    guard lines.contains(where: { l in l.points.contains { ground(SIMD2($0.x, $0.y)) != nil } }) else { return [] }
    let meshes = [true, false].map { BridgeMesh(index, key, isLong: $0, tunnels: tunnels, rough: { x, y in tiles.off(x, y) }) { x, y in tiles.height(x, y) } }
    var faces: [[SIMD3<Double>]] = [], grid: [SIMD2<Int>: [Int]] = [:]
    for m in meshes { for l in [m.part(.solid), m.part(.laid)] { for t in stride(from: l.lowerBound, to: l.upperBound, by: 3) {
        let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
        guard v.allSatisfy({ $0.nz > 40 }) else { continue }
        let c = v.map { SIMD3(Double($0.x) * m.step, Double($0.y) * m.step, m.base + Double($0.z) * m.step) }, a = c.reduce(c[0]) { simd_min($0, $1) }, b = c.reduce(c[0]) { simd_max($0, $1) }
        for i in Int((a.x / 8).rounded(.down))...Int((b.x / 8).rounded(.down)) { for j in Int((a.y / 8).rounded(.down))...Int((b.y / 8).rounded(.down)) { grid[SIMD2(i, j), default: []].append(faces.count) } }
        faces.append(c)
    } } }
    func top(_ q: SIMD2<Double>, _ z: Double) -> Double? {
        var best: Double?
        for f in grid[SIMD2(Int((q.x / 8).rounded(.down)), Int((q.y / 8).rounded(.down)))] ?? [] {
            let c = faces[f], u = SIMD2(c[1].x - c[0].x, c[1].y - c[0].y), w = SIMD2(c[2].x - c[0].x, c[2].y - c[0].y), v = SIMD2(q.x - c[0].x, q.y - c[0].y), det = u.x * w.y - u.y * w.x
            guard abs(det) > 1e-9 else { continue }
            let i = (v.x * w.y - v.y * w.x) / det, j = (u.x * v.y - u.y * v.x) / det
            if i > -1e-6, j > -1e-6, i + j < 1 + 1e-6 { let h = c[0].z + (c[1].z - c[0].z) * i + (c[2].z - c[0].z) * j; if h < z + 4, h > z - 2.7 { best = max(best ?? -1e9, h) } }
        }
        return best
    }
    var out: [Found] = []
    for (i, l) in zip(pieces, lines) where l.points.count > 1 && l.length > 3 {
        let p = file.pieces[i], ends = SIMD2(p.goesOn.first ? 1e9 : 0, p.goesOn.last ? 1e9 : 0)
        var f = Found(id: p.id, way: p.way, isOnBody: p.body != nil, at: frame.place(SIMD2(l.points[0].x, l.points[0].y)), length: l.length)
        for s in stride(from: 0.5, to: l.length, by: 1) {
            let a = l.at(s), right = SIMD2(a.d.y, -a.d.x), toEnd = min(ends.x + s, ends.y + l.length - s)
            guard toEnd > 3 else { continue }
            var over = -1.0, n = 0
            for x in [-0.4, 0, 0.4] {
                let q = SIMD2(a.p.x, a.p.y) + right * (x * Double(p.width))
                guard let g = ground(q), let t = top(q, a.p.z) else { continue }
                n += 1; over = max(over, g - t)
            }
            guard n > 0 else { continue }
            f.seen += 1
            guard over > 0.02, over < 6 else { continue }
            if toEnd < 24 { f.near += 1 } else { f.far += 1 }
            f.deep[over < 0.3 ? 0 : over < 1 ? 1 : over < 2.5 ? 2 : 3] += 1
            if over > f.most { f.most = over; f.at = frame.place(SIMD2(a.p.x, a.p.y)) }
        }
        if f.seen > 0 { out.append(f) }
    }
    return out
}
let cells = index.cells.map { ($0.key, $0.value.pieces.map(Int.init)) }, lock = NSLock()
nonisolated(unsafe) var all: [Found] = []
DispatchQueue.concurrentPerform(iterations: cells.count) { [index, tiles, tunnels, cells] k in let r = look(index, tiles, tunnels, cells[k].0, cells[k].1); lock.withLock { all += r } }
for (name, l) in [("all ways", all), ("roads", all.filter { [.motorway, .road, .lane].contains($0.way) }), ("rails", all.filter { [.rail, .narrow, .tram].contains($0.way) }), ("on a slab", all.filter(\.isOnBody))] {
    let d = l.reduce(SIMD4<Double>.zero) { $0 + $1.deep }
    print("\(name): \(l.count) pieces, \(Int(l.reduce(0) { $0 + $1.seen })) m looked at; under the land 3 to 24 m from an end \(Int(l.reduce(0) { $0 + $1.near })) m, further in \(Int(l.reduce(0) { $0 + $1.far })) m; by up to 0.3 m \(Int(d.x)) m, 1 m \(Int(d.y)) m, 2.5 m \(Int(d.z)) m, more \(Int(d.w)) m; pieces with more than 4 m of it: \(l.count { $0.near + $0.far > 4 })")
}
func say(_ f: Found) { print(String(format: "  %.5f, %.5f %08x way %d body %d: %.0f m near, %.0f m far of %.0f, at most %.2f", f.at.latitude, f.at.longitude, f.id, f.way.rawValue, f.isOnBody ? 1 : 0, f.near, f.far, f.length, f.most)) }
all.sorted { $0.near + $0.far > $1.near + $1.far }.prefix(30).forEach(say)
try! all.filter { $0.near + $0.far > 0 }.sorted { $0.id < $1.id }.map { f in String(format: "%08x %.5f %.5f %d %d %.0f %.0f %.0f %.2f %.0f %.0f %.0f %.0f", f.id, f.at.latitude, f.at.longitude, f.way.rawValue, f.isOnBody ? 1 : 0, f.near, f.far, f.length, f.most, f.deep.x, f.deep.y, f.deep.z, f.deep.w) }.joined(separator: "\n").write(toFile: "out/covered.txt", atomically: true, encoding: .utf8)
