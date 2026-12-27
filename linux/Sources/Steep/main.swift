import CoreLocation
import Foundation
import simd
@testable import Santiago
// Steep: how steeply the short last piece of a bridge, and what is before it, come to the land (data/gaps.txt: piece, end, metres the land is off there, whether it is such a piece); and whether what drives there is on the deck as it is drawn
nonisolated struct Gap: Sendable { var piece: Int, end: Int, off: Double, isShort: Bool }
nonisolated struct Found: Sendable { var id: UInt32, end: Int, at: CLLocationCoordinate2D, isRoad: Bool, off: Double, steep = 0.0, step = 0.0, apart = 0.0, apartAt = 0.0, seen = 0 }
let clock = ContinuousClock(), file = BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: "data/bridges.bin")))!
nonisolated(unsafe) var made: BridgeIndex?
let marks = Set(try! String(contentsOfFile: "data/landmarks.txt", encoding: .utf8).split(separator: "\n").map { UInt64($0, radix: 16)! << 16 })
print("the index is made in", (0..<9).map { _ in clock.measure { made = BridgeIndex(file, modelled: marks) } }.min()!)
let index = made!
let gaps = try! String(contentsOfFile: "data/gaps.txt", encoding: .utf8).split(separator: "\n").map { l in let w = l.split(separator: " "); return Gap(piece: Int(w[0])!, end: Int(w[1])!, off: Double(w[2])!, isShort: w[3] == "1") }
/// The land: at an end and behind it so high as it is there, as far as that is the nearest one.
nonisolated struct Land: Sendable {
    static let n = 2_700_000.0
    var grid: [SIMD2<Int32>: [(p: SIMD2<Double>, z: Double, out: SIMD2<Double>)]] = [:]
    init(_ file: BridgeFile, _ gaps: [Gap]) {
        for g in gaps { let r = file.pieces[g.piece].points, q = file.points[g.end == 0 ? r.lowerBound : r.upperBound - 1], c = BridgeFile.place(q), p = SIMD2(LocalFrame.x(c.longitude), LocalFrame.y(c.latitude)) * Self.n
            let b = BridgeFile.place(file.points[g.end == 0 ? r.lowerBound + 1 : r.upperBound - 2]), v = p - SIMD2(LocalFrame.x(b.longitude), LocalFrame.y(b.latitude)) * Self.n
            grid[SIMD2(Int32(p.x), Int32(p.y)), default: []].append((p, Double(q.z) / 100 + g.off - 0.06, simd_length(v) > 0 ? v / simd_length(v) : v)) }
    }
    func at(_ x: Double, _ y: Double) -> Double? {
        let p = SIMD2(x, y) * Self.n, k = SIMD2(Int32(p.x), Int32(p.y)); var best: Double?, far = 0.6
        for i in Int32(-1)...1 { for j in Int32(-1)...1 { for o in grid[SIMD2(k.x + i, k.y + j)] ?? [] { let d = simd_distance(o.p, p); if d < far, simd_dot(p - o.p, o.out) > -0.05 { (best, far) = (o.z, d) } } } }
        return best
    }
}
let swaps = index.squares(of: marks)
let land = Land(file, gaps), of = Dictionary(grouping: gaps.filter(\.isShort)) { $0.piece }
/// The pieces that begin or end at a place, for the way back from an end.
nonisolated func key(_ p: BridgeFile.Point) -> SIMD2<Int32> { SIMD2(p.x, p.y) }
let meets: [SIMD2<Int32>: [Int]] = { var m: [SIMD2<Int32>: [Int]] = [:]; for (i, p) in file.pieces.enumerated() { m[key(file.points[p.points.lowerBound]), default: []].append(i); m[key(file.points[p.points.upperBound - 1]), default: []].append(i) }; return m }()
nonisolated func look(_ index: BridgeIndex, _ land: Land, _ meets: [SIMD2<Int32>: [Int]], _ key0: TileKey, _ low: Double, _ gaps: [Gap], _ swaps: Set<UInt32>) -> [Found] {
    let file = index.file, meshes = [true, false].map { BridgeMesh(index, key0, isLong: $0, swaps: swaps) { x, y in land.at(x, y) ?? low } }, frame = meshes[0].frame
    var faces: [[SIMD3<Double>]] = [], grid: [SIMD2<Int>: [Int]] = [:]
    for m in meshes { for l in ([0] + m.swaps.map(\.plain)).filter({ $0 < m.runs.count }).map({ m.runs[$0][BridgeMesh.Layer.solid.rawValue] }) { for t in stride(from: l.lowerBound, to: l.upperBound, by: 3) {
        let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
        guard v.allSatisfy({ $0.nz > 60 }) else { continue }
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
            if i > -1e-6, j > -1e-6, i + j < 1 + 1e-6 { let h = c[0].z + (c[1].z - c[0].z) * i + (c[2].z - c[0].z) * j; if h < z + 0.75, h > z - 2.7 { best = max(best ?? -1e9, h) } }
        }
        return best
    }
    return gaps.compactMap { g in
        func line(_ i: Int, _ e: Int) -> [SIMD3<Double>] { let l = file.points[file.pieces[i].points].map { q -> SIMD3<Double> in let m = frame.metres(BridgeFile.place(q)); return SIMD3(m.x, m.y, Double(q.z) / 100) }; return e == 0 ? l : l.reversed() }
        let p = file.pieces[g.piece], joint = file.points[g.end == 0 ? p.points.upperBound - 1 : p.points.lowerBound]
        var way = line(g.piece, g.end)
        let others = (meets[SIMD2(joint.x, joint.y)] ?? []).filter { $0 != g.piece && abs(line($0, 0)[0].z - Double(joint.z) / 100) < 40 }
        if others.count == 1, let o = others.first { let r = file.pieces[o].points, e = file.points[r.lowerBound].x == joint.x && file.points[r.lowerBound].y == joint.y ? 0 : 1; way += line(o, e).dropFirst() }
        let l = BridgeMesh.Line(way, [.zero])
        guard l.points.count > 1 else { return nil }
        var f = Found(id: p.id, end: g.end, at: frame.place(SIMD2(l.points[0].x, l.points[0].y)), isRoad: [.motorway, .road, .lane].contains(p.way), off: g.off), last: [(Double, Double)] = []
        for s in stride(from: 0.1, to: min(26, l.length), by: 0.25) {
            let at = l.at(s), q = SIMD2(at.p.x, at.p.y)
            guard let t = top(q, at.p.z) else { continue }
            let up = t - at.p.z
            f.seen += 1
            if let b = last.last, s - b.0 < 0.3 { f.step = max(f.step, abs(up - b.1)) }
            if let b = last.last(where: { $0.0 <= s - 0.99 }), s - b.0 < 1.3 { f.steep = max(f.steep, abs(up - b.1) / (s - b.0)) }
            last.append((s, up))
            if f.isRoad, s > 0.3, let r = index.on(.roads, at: frame.place(q), toward: -at.d) {
                let h = index.height(r, at: frame.place(q)) { c in land.at(LocalFrame.x(c.longitude), LocalFrame.y(c.latitude)) ?? low }
                if swaps.contains(p.id) || swaps.contains(file.pieces[r.piece].id) { print(String(format: "LOOK %08x s %.2f z %.2f drawn %.2f driven %.2f piece %08x height %.2f gap %.2f toLand %.2f end %d length %.2f land %.2f", p.id, s, at.p.z, t, h, file.pieces[r.piece].id, r.height, index.gap(r) { c in land.at(LocalFrame.x(c.longitude), LocalFrame.y(c.latitude)) ?? low }, r.toLand, r.end, r.length, land.at(LocalFrame.x(frame.place(q).longitude), LocalFrame.y(frame.place(q).latitude)) ?? low)) }
                if abs(h - t) > f.apart, abs(h - t) < 3 { (f.apart, f.apartAt) = (abs(h - t), s) }
            }
        }
        return f.seen > 3 ? f : nil
    }
}
let cells = index.cells.map { ($0.key, Double($0.value.low) - 6, $0.value.pieces.map(Int.init).filter { of[$0] != nil }) }.filter { !$0.2.isEmpty }, lock = NSLock()
nonisolated(unsafe) var all: [Found] = []
DispatchQueue.concurrentPerform(iterations: cells.count) { [index, land, meets, cells, of, swaps] k in let r = look(index, land, meets, cells[k].0, cells[k].1, cells[k].2.flatMap { of[$0]! }, swaps[cells[k].0] ?? []); lock.withLock { all += r } }
for (name, l) in [("all short last pieces", all), ("of roads", all.filter(\.isRoad))] {
    print("\(name): \(l.count); they come to the land steeper than 1 in 7: \(l.count { $0.steep > 1 / 7.0 }), 1 in 4: \(l.count { $0.steep > 0.25 }), 1 in 2: \(l.count { $0.steep > 0.5 }); a step of more than 0.15 m within 0.25 m: \(l.count { $0.step > 0.15 })")
}
let r = all.filter(\.isRoad)
print("what drives there is off what is drawn by more than 0.1 m: \(r.count { $0.apart > 0.1 }), 0.2 m: \(r.count { $0.apart > 0.2 }), 0.5 m: \(r.count { $0.apart > 0.5 })")
func say(_ f: Found) { print(String(format: "  %.5f, %.5f %08x %d off %.2f: steep %.2f, step %.2f, apart %.2f at %.1f", f.at.latitude, f.at.longitude, f.id, f.end, f.off, f.steep, f.step, f.apart, f.apartAt)) }
print("steepest roads"); r.sorted { $0.steep > $1.steep }.prefix(12).forEach(say)
print("furthest apart"); r.sorted { $0.apart > $1.apart }.prefix(12).forEach(say)
try! all.sorted { ($0.id, $0.end) < ($1.id, $1.end) }.map { f in String(format: "%08x %d %.5f %.5f %d %.2f %.3f %.3f %.3f %.1f", f.id, f.end, f.at.latitude, f.at.longitude, f.isRoad ? 1 : 0, f.off, f.steep, f.step, f.apart, f.apartAt) }.joined(separator: "\n").write(toFile: "out/steep.txt", atomically: true, encoding: .utf8)
