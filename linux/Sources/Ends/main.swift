import CoreLocation
import Foundation
import simd
import Tiles
@testable import Santiago
// Ends: where a deck comes to the land right before a step of that (data/ends.txt: piece, end, whether the rule of version 14 holds there and a tunnel's front is near), what is laid on the land there
let index = BridgeIndex(BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: "data/bridges.bin")))!), level = Int(CommandLine.arguments.dropFirst().first ?? "17")!, tiles = Tiles("data/tiles", level, "data/tunnels.bin"), file = index.file
let tunnels = TunnelIndex(TunnelFile(try! Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!)
nonisolated struct End: Sendable { var piece: Int, end: Int, kind: String }
/// (a copy of the app's `mouth`, which the old code has in another shape)
nonisolated extension BridgeMesh {
    func tubeAhead(_ way: BridgeFile.Way?, z: Double, upTo far: Double, _ place: (Double) -> SIMD2<Double>) -> Double? {
        guard let tunnels else { return nil }
        let file = tunnels.file, end = place(0), x = frame.x + end.x * frame.metre, y = frame.y - end.y * frame.metre
        var last: (at: Double, isIn: Bool)?, next: Double?
        let isRail = way.flatMap { $0 == .tram ? nil : $0 == .rail || $0 == .narrow }
        for i in tunnels.fronts(in: MercatorRect(west: x, north: y, east: x, south: y), room: 45) {
            let front = file.fronts[i], middle = frame.metres(front.place), inward = front.inward
            for hole in file.holes[front.holes] where isRail == nil || hole.way.isRail == isRail {
                let floor = file.points[hole.line.lowerBound], tip = middle + SIMD2(floor.x, floor.y)
                // (not one on another storey)
                guard abs(front.sea + floor.z - z) < 3 else { continue }
                // (the way may come to it askew, and in a bend)
                var s = 0.0, go = 0.0
                for _ in 0..<3 {
                    go = simd_dot(place(s + 0.5) - place(s - 0.5), inward)
                    guard abs(go) > 0.5 else { break }
                    s = max(-30, min(30, s + simd_dot(tip - place(s), inward) / go))
                }
                guard abs(go) > 0.5, simd_distance(place(s), tip) < hole.wide / 2 else { continue }
                if s <= 0, s > last?.at ?? -25 { last = (s, go > 0) } else if s > 0, s < far, go > 0 { next = min(next ?? s, s) }
            }
        }
        return last.flatMap { $0.isIn ? $0.at : nil } ?? next
    }
}
nonisolated struct Found: Sendable { var kind: String, at: CLLocationCoordinate2D, id: UInt32, end: Int, up = 0.0, stands = 0.0, gap: Double?, over = 0.0, triangles = 0, past: Double? = nil, up1 = 0.0 }
let ends = try! String(contentsOfFile: "data/ends.txt", encoding: .utf8).split(separator: "\n").map { l in let w = l.split(separator: " "); return End(piece: Int(w[0])!, end: Int(w[1])!, kind: String(w[2])) }
let of = Dictionary(grouping: ends) { $0.piece }
let cells = index.cells.map { ($0.key, $0.value.pieces.map(Int.init).filter { of[$0] != nil }) }.filter { !$0.1.isEmpty }, lock = NSLock()
nonisolated(unsafe) var all: [Found] = [], laid = 0, time = 0.0
nonisolated func look(_ index: BridgeIndex, _ tiles: Tiles, _ tunnels: TunnelIndex, _ key: TileKey, _ ends: [End]) -> ([Found], Int, Double) {
    let file = index.file, start = Date(), meshes = [true, false].map { BridgeMesh(index, key, isLong: $0, tunnels: tunnels, rough: { x, y in tiles.off(x, y) }) { x, y in tiles.height(x, y) } }, took = Date().timeIntervalSince(start), frame = meshes[0].frame
    func ground(_ p: SIMD2<Double>) -> Double? { tiles.height(frame.x + p.x * frame.metre, frame.y - p.y * frame.metre) }
    var faces: [[SIMD3<Double>]] = [], grid: [SIMD2<Int>: [Int]] = [:]
    for m in meshes { let l = m.part(.laid); for t in stride(from: l.lowerBound, to: l.upperBound, by: 3) {
        let c = (0..<3).map { k -> SIMD3<Double> in let v = m.vertices[Int(m.indices[t + k])]; return SIMD3(Double(v.x) * m.step, Double(v.y) * m.step, m.base + Double(v.z) * m.step) }
        let a = c.reduce(c[0]) { simd_min($0, $1) }, b = c.reduce(c[0]) { simd_max($0, $1) }
        for i in Int((a.x / 16).rounded(.down))...Int((b.x / 16).rounded(.down)) { for j in Int((a.y / 16).rounded(.down))...Int((b.y / 16).rounded(.down)) { grid[SIMD2(i, j), default: []].append(faces.count) } }
        faces.append(c)
    } }
    var out: [Found] = []
    for e in ends {
        let p = file.pieces[e.piece], pts = file.points[p.points].map { q -> SIMD3<Double> in let m = frame.metres(BridgeFile.place(q)); return SIMD3(m.x, m.y, Double(q.z) / 100) }
        let line = BridgeMesh.Line(pts, [.zero])
        guard line.points.count > 1 else { continue }
        let at = line.at(e.end == 0 ? 0 : line.length), o = at.d * (e.end == 0 ? -1 : 1), right = SIMD2(o.y, -o.x), half = Double(p.width) / 2
        var f = Found(kind: e.kind, at: frame.place(SIMD2(at.p.x, at.p.y)), id: p.id, end: e.end, gap: nil), near: Set<Int> = []
        for i in -1...1 { for j in -1...1 { near.formUnion(grid[SIMD2(Int((at.p.x / 16).rounded(.down)) + i, Int((at.p.y / 16).rounded(.down)) + j)] ?? []) } }
        // (its own: from a little before the end to 10 m behind it, as wide as it is and its pavements)
        let own = near.map { faces[$0] }.filter { c in c.allSatisfy { let s = simd_dot(SIMD2($0.x - at.p.x, $0.y - at.p.y), o); return s > -4 && s < 11 && abs($0.z - at.p.z) < 14 } && c.contains { abs(simd_dot(SIMD2($0.x - at.p.x, $0.y - at.p.y), right)) < half + 1 } }
        guard !own.isEmpty else { continue }
        f.triangles = own.count
        for c in own {
            let z = c.map(\.z), rise = z.max()! - z.min()!, n = simd_cross(c[1] - c[0], c[2] - c[0]), l = simd_length(n)
            f.up = max(f.up, z.max()! - at.p.z)
            if rise > 0.8, l > 0, abs(n.z) / l < 0.75 { f.stands = max(f.stands, rise) }
        }
        func top(_ q: SIMD2<Double>) -> Double? {
            var best: Double?
            for c in own {
                let u = SIMD2(c[1].x - c[0].x, c[1].y - c[0].y), w = SIMD2(c[2].x - c[0].x, c[2].y - c[0].y), v = SIMD2(q.x - c[0].x, q.y - c[0].y), det = u.x * w.y - u.y * w.x
                guard abs(det) > 1e-9 else { continue }
                let i = (v.x * w.y - v.y * w.x) / det, j = (u.x * v.y - u.y * v.x) / det
                if i > -1e-6, j > -1e-6, i + j < 1 + 1e-6 { best = max(best ?? -1e9, c[0].z + (c[1].z - c[0].z) * i + (c[2].z - c[0].z) * j) }
            }
            return best
        }
        // How far before the step in the land it ends, and how far behind that: in the middle and at a third of its width to both sides.
        var gaps: [Double] = []
        for x in [-half * 0.7, 0, half * 0.7] {
            var last = ground(SIMD2(at.p.x, at.p.y) + right * x), foot: Double?
            for s in stride(from: 0.1, through: 8.0, by: 0.1) {
                guard let now = ground(SIMD2(at.p.x, at.p.y) + o * s + right * x), let was = last else { last = nil; continue }
                if now - was > 0.6, now > at.p.z + 0.6 { foot = s - 0.1; break }
                last = now
            }
            guard let foot, foot > 0.2, (ground(SIMD2(at.p.x, at.p.y) + o * (foot + 1.2) + right * x) ?? 0) > at.p.z + 2 else { continue }
            var reach = 0.0
            for s in stride(from: 0.0, through: 9.0, by: 0.1) { if top(SIMD2(at.p.x, at.p.y) + o * s + right * x) != nil { reach = s } }
            gaps.append(foot - reach)
            f.over = max(f.over, reach - foot)
        }
        if !gaps.isEmpty { f.gap = gaps.max()! }
        // The tunnel's own front: how far the road goes on past it, or (less than none) ends before it, at three places across.
        var past: [Double] = []
        for x in [-half * 0.7, 0, half * 0.7] {
            guard let front = meshes[0].tubeAhead(p.way, z: at.p.z, upTo: 8, { s in SIMD2(at.p.x, at.p.y) + o * s + right * x }), front > 0.5 else { continue }
            var reach = 0.0
            for s in stride(from: 0.0, through: 12.0, by: 0.1) { if let z = top(SIMD2(at.p.x, at.p.y) + o * s + right * x) { reach = s; f.up1 = max(f.up1, z - at.p.z) } }
            past.append(reach - front)
        }
        if let most = past.max(), let least = past.min() { f.past = most > 0.3 ? most : least }
        out.append(f)
    }
    return (out, meshes.map { $0.part(.laid).count / 3 }.reduce(0, +), took)
}
DispatchQueue.concurrentPerform(iterations: cells.count) { [index, tiles, tunnels, cells, of] k in
    let r = look(index, tiles, tunnels, cells[k].0, cells[k].1.flatMap { of[$0]! }); lock.withLock { all += r.0; laid += r.1; time += r.2 }
}
print("\(cells.count) squares, \(laid) triangles on the land, \(String(format: "%.1f", time)) s for their meshes")
for (name, kinds) in [("at a tunnel's front", ["01", "11"]), ("before another step", ["10"]), ("the others", ["00"])] {
    let a = all.filter { kinds.contains($0.kind) }, g = a.compactMap(\.gap).sorted()
    print("\(name): \(a.count) ends, \(a.reduce(0) { $0 + $1.triangles }) triangles; something laid stands up: \(a.count { $0.stands > 0 }), by more than 2 m: \(a.count { $0.stands > 2 }); it reaches more than 1.5 m above the deck: \(a.count { $0.up > 1.5 }), 3 m: \(a.count { $0.up > 3 })")
    if !g.isEmpty { print("   before a step: \(g.count); it ends before that by \(g[g.count / 2].formatted(.number.precision(.fractionLength(2)))) m in the median, more than 1 m: \(g.count { $0 > 1 }), 2 m: \(g.count { $0 > 2 }); behind it by more than 0.3 m: \(a.count { $0.over > 0.3 }), 1 m: \(a.count { $0.over > 1 })") }
}
let fronted = all.filter { $0.past != nil }, off = fronted.map { $0.past! }.sorted()
if !off.isEmpty { print("a tunnel's own front within 8 m behind the end: \(fronted.count); the road goes on past it by more than 0.3 m: \(off.count { $0 > 0.3 }), 1 m: \(off.count { $0 > 1 }), 3 m: \(off.count { $0 > 3 }); ends before it by more than 0.5 m: \(off.count { $0 < -0.5 }), 1 m: \(off.count { $0 < -1 }); goes up by more than 1.5 m on the way: \(fronted.count { $0.up1 > 1.5 })") }
func say(_ l: [Found], _ n: Int) { for f in l.prefix(n) { print(String(format: "  %.5f, %.5f %08x %d kind ", f.at.latitude, f.at.longitude, f.id, f.end) + f.kind + String(format: ": stands %.2f, up %.2f, gap %.2f, over %.2f", f.stands, f.up, f.gap ?? -9, f.over)) } }
print("what stands up most"); say(all.sorted { $0.stands > $1.stands }, 25)
print("what ends too soon"); say(all.filter { $0.gap != nil }.sorted { $0.gap! > $1.gap! }, 25)
try! all.sorted { ($0.id, $0.end) < ($1.id, $1.end) }.map { f in String(format: "%08x %d %.5f %.5f ", f.id, f.end, f.at.latitude, f.at.longitude) + f.kind + String(format: " %.2f %.2f %.2f %.2f %d", f.stands, f.up, f.gap ?? -9, f.over, f.triangles) }.joined(separator: "\n").write(toFile: "out/ends-\(level).txt", atomically: true, encoding: .utf8)
print("past a tunnel's front")
for f in fronted.sorted(by: { $0.past! > $1.past! }).prefix(8) + fronted.sorted(by: { $0.past! < $1.past! }).prefix(6) { print(String(format: "  %.5f, %.5f %08x %d: %.2f m past it, up %.2f", f.at.latitude, f.at.longitude, f.id, f.end, f.past!, f.up1)) }
