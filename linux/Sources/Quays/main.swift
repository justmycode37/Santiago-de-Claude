import CoreLocation
import Foundation
import simd
@testable import Santiago
// Quays count <tiles> <level> [bridge ends]: what the quays do to the land's tiles in a folder (land-<level>-<x>-<y>). Quays scene <tiles> <level> <places> <out>: the land round some places, before and after
let words = Array(CommandLine.arguments.dropFirst()), folder = words[1], level = Int(words[2])!
let shores = ShoreIndex(ShoreFile(try! Data(contentsOf: URL(fileURLWithPath: "data/shores.bin")))!), tunnels = TunnelIndex(TunnelFile(try! Data(contentsOf: URL(fileURLWithPath: "../ios/Santiago/Resources/Data/Map/tunnels.bin")))!)
nonisolated func raw(_ folder: String, _ k: TileKey) -> TileBlob? { (try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/land-\(k.level)-\(k.x)-\(k.y)"))).flatMap { d in try? LandMesh(QuantizedMesh(d), k).blob() } }
nonisolated func made(_ blob: TileBlob, _ k: TileKey, _ lines: [ShoreLine], _ tunnels: TunnelIndex) -> TileBlob {
    let c = tunnels.changes(in: LandGrid.rect(k), level: Int(k.level))
    return LandCut.apply(c.cuts, tubes: c.tubes, shores: lines, to: blob, k)
}
nonisolated func ms(_ body: () -> Void) -> Double { var best = Double.infinity; for _ in 0..<3 { let t = DispatchTime.now().uptimeNanoseconds; body(); best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6) }; return best }
/// Edges that lie on one triangle only, though not on the tile's edge: by place, for a quay's face has points of its own.
nonisolated func open(_ m: LandMesh) -> Int {
    var edges: [SIMD4<UInt16>: Int] = [:]
    for t in stride(from: 0, to: m.drawn, by: 3) {
        let c = (0..<3).map { m.points[Int(m.triangles[t + $0])] }
        if (0..<3).contains(where: { c[$0].x == c[($0 + 1) % 3].x && c[$0].y == c[($0 + 1) % 3].y }) { continue }
        for k in 0..<3 { let a = c[k], b = c[(k + 1) % 3]; edges[(a.x, a.y) < (b.x, b.y) ? SIMD4(a.x, a.y, b.x, b.y) : SIMD4(b.x, b.y, a.x, a.y), default: 0] += 1 }
    }
    return edges.count { e in e.value != 2 && !(e.key.x == e.key.z && (e.key.x == 0 || e.key.x == 32767) || e.key.y == e.key.w && (e.key.y == 0 || e.key.y == 32767)) }
}
/// Pairs of points at one place that are not as high.
nonisolated func torn(_ m: LandMesh) -> Int {
    var at: [SIMD2<UInt16>: UInt16] = [:], n = 0
    for p in m.points where p.x & 0x8000 == 0 { if let h = at[SIMD2(p.x, p.y)] { if abs(Float(h) - Float(p.h)) / 65535 * m.range > 0.1 { n += 1 } } else { at[SIMD2(p.x, p.y)] = p.h } }
    return n
}
func f(_ v: Double, _ n: Int = 2) -> String { String(format: "%.\(n)f", v) }

if words[0] == "faces" {
    // Quays faces <tiles> <level> <places>: what on a quay's face is not as light as the face, and what its corners turn to in the blend with the coarser tile
    for l in try! String(contentsOfFile: words[3], encoding: .utf8).split(separator: "\n") {
        let w = l.split(separator: " "), middle = CLLocationCoordinate2D(latitude: Double(w[1])!, longitude: Double(w[2])!), own = LocalFrame(middle), k = LandGrid.key(level, middle)
        var odd: [(Double, String)] = [], faces = 0, corners = 0, flat: [(Double, String)] = [], turned: [(Double, String)] = [], other: [(Double, String)] = [], reverse: [(Double, String)] = []
        for i in -1...1 { for j in -1...1 {
            let q = TileKey(level, Int(k.x) + i, Int(k.y) + j), up = LandGrid.parent(q), r = LandGrid.rect(q)
            let lines = shores.lines(in: r, level: level)
            guard !lines.isEmpty, let blob = raw(folder, q), let mesh = LandMesh(made(blob, q, lines, tunnels)), let sheet = LandSheet(q, made(blob, q, lines, tunnels)) else { continue }
            func at(_ p: LandMesh.Point) -> SIMD3<Double> { SIMD3(((r.west + Double(p.x & 0x7fff) / 32767 * r.width) - own.x) / own.metre, (own.y - (r.north + Double(p.y & 0x7fff) / 32767 * r.height)) / own.metre, Double(mesh.low) + Double(p.h) / 65535 * Double(mesh.range)) }
            func away(_ p: SIMD3<Double>) -> Double {
                var best = 1e9
                for l in lines { for n in 0..<l.points.count - 1 {
                    let a = SIMD2((l.points[n].at.x - own.x) / own.metre, (own.y - l.points[n].at.y) / own.metre), b = SIMD2((l.points[n + 1].at.x - own.x) / own.metre, (own.y - l.points[n + 1].at.y) / own.metre), d = b - a, e = SIMD2(p.x, p.y) - a
                    let t = max(0, min(1, simd_dot(e, d) / simd_length_squared(d)))
                    best = min(best, simd_distance(e, d * t))
                } }
                return best
            }
            func spot(_ p: SIMD3<Double>) -> String { let c = own.place(SIMD2(p.x, p.y)); return "\(String(format: "%.6f, %.6f", c.latitude, c.longitude)) h \(f(p.z))" }
            for t in stride(from: 0, to: mesh.drawn, by: 3) {
                let c = (0..<3).map { mesh.points[Int(mesh.triangles[t + $0])] }, p = c.map(at), m = (p[0] + p[1] + p[2]) / 3
                guard max(abs(m.x), abs(m.y)) < 150, away(m) < 0.4 else { continue }
                let u = p[1] - p[0], v = p[2] - p[0], n = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x), area = simd_length(n) / 2, plan = abs(n.z) / 2, front = (n.x * n.x + n.y * n.y).squareRoot() / 2
                guard front > plan * 0.5 || c.contains(where: { $0.wall == 2 }) else { continue }
                if c.allSatisfy({ $0.wall == 2 }) { faces += 1; continue }
                guard front > 0.002 else { continue }
                odd.append((front, "\(spot(m)): front \(f(front, 3)) plan \(f(plan, 4)) area \(f(area, 3)) walls \(c.map { Int($0.wall) }) heights \(p.map { f($0.z) }) away \(p.map { f(away($0), 3) })"))
            }
            guard let over = raw(folder, up).flatMap({ LandSheet(up, made($0, up, shores.lines(in: LandGrid.rect(up), level: level - 1), tunnels)) }) else { print("no tile above"); continue }
            let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
            defer { out.deallocate() }
            _ = sheet.write(to: out, above: over)
            for n in 0..<min(sheet.points, mesh.points.count) {
                let q = mesh.points[n], p = at(q)
                guard q.x & 0x8000 == 0, max(abs(p.x), abs(p.y)) < 150, away(p) < 0.5 else { continue }
                let own = SIMD2(Double(q.lean.x), Double(q.lean.y)) / 127, v = out[n], to = SIMD2(Double(v.leanAbove.x), Double(v.leanAbove.y)) / 127, text = "\(spot(p)) away \(f(away(p), 3)) own \(f(own.x)) \(f(own.y)) → \(f(to.x)) \(f(to.y)), step \(f(Double(v.step)))"
                if q.wall == 2, simd_length(own) > 0.5 {
                    corners += 1
                    if simd_length(to) < 0.6 { flat.append((1 - simd_length(to), text)) } else if simd_dot(own, to) / simd_length(own) / simd_length(to) < 0.9 { turned.append((1 - simd_dot(own, to), text)) } else if v.leanAbove.x & 1 != q.lean.x & 1 || v.leanAbove.y & 1 != q.lean.y & 1 { other.append((0, text)) }
                } else if simd_length(own) < 0.3, simd_length(to) > 0.6 { reverse.append((simd_length(to), text)) }
            }
        } }
        print("== \(w[0]) level \(level): \(faces) triangles of faces, \(odd.count) steep ones that are none; \(corners) corners of faces: in the blend \(flat.count) go flat, \(turned.count) turn, \(other.count) are another kind of wall; \(reverse.count) flat ones beside go steep")
        for (name, v) in [("odd", odd), ("flat", flat), ("turned", turned), ("other", other), ("reverse", reverse)] { for o in v.sorted(by: { $0.0 > $1.0 }).prefix(3) { print("  \(name) \(o.1)") } }
        // (and all within some metres)
        for (name, v) in [("odd", odd), ("flat", flat), ("turned", turned), ("other", other), ("reverse", reverse)] { for o in v {
            let c = o.1.split(separator: " "), p = SIMD2((Double(c[1])! - Double(w[2])!) * 75400, (Double(c[0].dropLast())! - Double(w[1])!) * 111200)
            if simd_length(p) < 32, o.0 > 0.004 { print("  near \(name) \(f(p.x, 1)) \(f(p.y, 1)): \(o.1)") }
        } }
    }
} else if words[0] == "count" {
    let names = try! FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasPrefix("land-\(level)-") }.sorted(), lock = NSLock()
    struct One { var key: TileKey, old: LandSheet, new: LandSheet, lines: [ShoreLine], took: (Double, Double), triangles: (Int, Int), points: (Int, Int), open: (Int, Int), torn: (Int, Int) }
    nonisolated(unsafe) var all: [TileKey: One] = [:]
    let start = Date()
    DispatchQueue.concurrentPerform(iterations: names.count) { [shores, tunnels, folder] i in
        let w = names[i].split(separator: "-").map { Int($0) ?? 0 }, k = TileKey(w[1], w[2], w[3])
        let lines = shores.lines(in: LandGrid.rect(k), level: Int(k.level))
        guard !lines.isEmpty, let blob = raw(folder, k) else { return }
        let a = made(blob, k, [], tunnels), b = made(blob, k, lines, tunnels), took = (ms { _ = made(blob, k, [], tunnels) }, ms { _ = made(blob, k, shores.lines(in: LandGrid.rect(k), level: Int(k.level)), tunnels) })
        guard let m = LandMesh(a), let n = LandMesh(b), let old = LandSheet(k, a), let new = LandSheet(k, b) else { return }
        let one = One(key: k, old: old, new: new, lines: lines, took: took, triangles: (m.triangles.count / 3, n.triangles.count / 3), points: (m.points.count, n.points.count), open: (open(m), open(n)), torn: (torn(m), torn(n)))
        lock.withLock { all[k] = one }
    }
    let some = all.values.sorted { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }, n = Double(some.count)
    func most(_ v: [Double]) -> String { let s = v.sorted(); return s.isEmpty ? "none" : "p50 \(f(s[s.count / 2])), p95 \(f(s[s.count * 95 / 100])), most \(f(s.last!))" }
    print("== level \(level): \(names.count) tiles, \(some.count) with a quay (\(f(Date().timeIntervalSince(start), 0)) s)")
    print("triangles a tile: before \(some.reduce(0) { $0 + $1.triangles.0 } / max(1, some.count)), after \(some.reduce(0) { $0 + $1.triangles.1 } / max(1, some.count)); more: \(most(some.map { Double($0.triangles.1 - $0.triangles.0) }))")
    print("points a tile: before \(some.reduce(0) { $0 + $1.points.0 } / max(1, some.count)), after \(some.reduce(0) { $0 + $1.points.1 } / max(1, some.count)); over 65,535: before \(some.count { $0.points.0 > 65535 }), after \(some.count { $0.points.1 > 65535 })")
    print("ms a tile: before \(most(some.map(\.took.0))); after \(most(some.map(\.took.1)))")
    print("tiles with open edges: before \(some.count { $0.open.0 > 0 }) (\(some.reduce(0) { $0 + $1.open.0 })), after \(some.count { $0.open.1 > 0 }) (\(some.reduce(0) { $0 + $1.open.1 })); torn: before \(some.reduce(0) { $0 + $1.torn.0 }), after \(some.reduce(0) { $0 + $1.torn.1 })")
    for o in some.sorted(by: { $0.open.1 - $0.open.0 > $1.open.1 - $1.open.0 }).prefix(5) where o.open.1 > o.open.0 { print("  open: \(o.key.x) \(o.key.y): \(o.open)") }
    // Two tiles at the edge between them.
    var apart: ([Double], [Double]) = ([], []), worst: [(Double, String)] = []
    for a in some { for (dx, dy) in [(1, 0), (0, 1)] {
        guard let b = all[TileKey(level, Int(a.key.x) + dx, Int(a.key.y) + dy)] else { continue }
        let r = LandGrid.rect(a.key), q = LandGrid.rect(b.key)
        var far = (0.0, 0.0)
        for i in 1..<400 {
            let t = Double(i) / 400, u: (Double, Double), v: (Double, Double)
            if dx == 1 { let x = r.east, y = r.north + r.height * t; u = (1, (y - r.north) / r.height); v = ((x - q.west) / q.width, (y - q.north) / q.height) } else { u = (t, r.north > q.north ? 0 : 1); v = (t, r.north > q.north ? 1 : 0) }
            func height(_ s: LandSheet, _ p: (Double, Double)) -> Double? { s.spot(max(0, min(1, p.0)), max(0, min(1, p.1))).map { Double($0.height) } }
            if let h = height(a.old, u), let k = height(b.old, v) { far.0 = max(far.0, abs(h - k)) }
            if let h = height(a.new, u), let k = height(b.new, v) { far.1 = max(far.1, abs(h - k)) }
        }
        apart.0.append(far.0); apart.1.append(far.1); worst.append((far.1 - far.0, "\(a.key.x) \(a.key.y) \(dx) \(dy): \(f(far.0)) → \(f(far.1))"))
    } }
    print("at the edge of two tiles, metres apart: before \(most(apart.0)); after \(most(apart.1)); more than 5 cm: \(apart.0.count { $0 > 0.05 }) → \(apart.1.count { $0 > 0.05 }) of \(apart.0.count)")
    for w in worst.sorted(by: { $0.0 > $1.0 }).prefix(6) where w.0 > 0.02 { print("  \(w.1)") }
    // Along the walls: how far the land is off before them and behind them.
    func height(_ p: SIMD2<Double>, _ new: Bool) -> Double? {
        let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * p.y))) * 180 / .pi, longitude: p.x * 360 - 180))
        return all[k].flatMap { (new ? $0.new : $0.old).spot(mercator: p.x, p.y).map { Double($0.height) } }
    }
    var off: [Double: ([Double], [Double])] = [:], spots: [(Double, Double, Double, String, SIMD2<Double>, SIMD2<Double>)] = []
    for w in shores.file.walls {
        let p = shores.file.points[w.points].map { (at: SIMD2(LocalFrame.x(Double($0.at.x) / ShoreFile.unit), LocalFrame.y(Double($0.at.y) / ShoreFile.unit)), v: $0) }
        var from = 0.0
        let long = zip(p, p.dropFirst()).map { a, b in simd_distance(a.at, b.at) * LocalFrame.equatorM / cosh(.pi * (1 - 2 * a.at.y)) }, whole = long.reduce(0, +)
        for i in 0..<p.count - 1 {
            defer { from += long[i] }
            let metre = cosh(.pi * (1 - 2 * p[i].at.y)) / LocalFrame.equatorM, d = simd_normalize(p[i + 1].at - p[i].at), right = SIMD2(-d.y, d.x)
            for s in stride(from: 0.5, to: long[i], by: 1) {
                guard w.isClosed || from + s > 2 && from + s < whole - 2 else { continue }
                let t = s / long[i], m = p[i].at + (p[i + 1].at - p[i].at) * t, level = Double(p[i].v.level) * (1 - t) + Double(p[i + 1].v.level) * t, high = Double(p[i].v.high) * (1 - t) + Double(p[i + 1].v.high) * t
                for away in [-1.5, -0.8, -0.3, 0.4, 0.8, 1.5] {
                    let q = m + right * away * metre, want = away < 0 ? level : level + high
                    guard let a = height(q, false), let b = height(q, true) else { continue }
                    off[away, default: ([], [])].0.append(a - want); off[away]!.1.append(b - want)
                    if abs(away) == 0.4 || away == -0.3 { let c = LocalFrame(CLLocationCoordinate2D(latitude: 0, longitude: 0)).place(SIMD2(q.x - LocalFrame.x(0), LocalFrame.y(0) - q.y) * LocalFrame.equatorM); spots.append((abs(b - want), a - want, b - want, "\(String(format: "%.5f, %.5f", c.latitude, c.longitude)) at \(away)", m, right * metre)) }
                }
            }
        }
    }
    print("along the walls, metres from the edge (less than nothing: over the water): how far the land is from where it should be")
    for (away, v) in off.sorted(by: { $0.key < $1.key }) {
        func part(_ v: [Double], _ by: Double) -> String { f(100 * Double(v.count { away < 0 ? $0 > by : $0 < -by }) / Double(max(1, v.count)), 1) + " %" }
        print("  \(f(away, 1)): \(v.0.count) places; \(away < 0 ? "too high" : "too low") by 0.3 m: \(part(v.0, 0.3)) → \(part(v.1, 0.3)), by 0.8 m: \(part(v.0, 0.8)) → \(part(v.1, 0.8))")
    }
    print("worst after"); for s in spots.sorted(by: { $0.0 > $1.0 }).prefix(12) { print("  \(s.3): \(f(s.1)) → \(f(s.2))") }
    // What lies there: right across the worst, half a metre a step, and the lines near it as this level has them.
    var shown: [SIMD2<Double>] = []
    for s in spots.sorted(by: { $0.0 > $1.0 }) where s.0 > 0.5 && shown.count < 8 {
        let metre = simd_length(s.5)
        if shown.contains(where: { simd_distance($0, s.4) < metre * 30 }) { continue }
        shown.append(s.4)
        let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * s.4.y))) * 180 / .pi, longitude: s.4.x * 360 - 180))
        print("  \(s.3), tile \(k.x) \(k.y)")
        for new in [false, true] {
            var row = new ? "    after " : "    before"
            for i in -8...8 { row += " " + (height(s.4 + s.5 * (Double(i) / 2), new).map { f($0, 1) } ?? "-") }
            print(row)
        }
        for l in shores.lines(in: LandGrid.rect(k), level: level) { for i in 0..<l.points.count - 1 {
            let p = l.points[i], q = l.points[i + 1], a = (p.at - s.4) / metre, b = (q.at - s.4) / metre, d = b - a, t = max(0, min(1, -simd_dot(a, d) / simd_length_squared(d))), away = simd_length(a + d * t)
            if away < 6 { print("    line \(i) of \(l.points.count): \(f(a.x)) \(f(a.y)) → \(f(b.x)) \(f(b.y)), \(f(away)) away; level \(f(p.level)) high \(f(p.high)) \(f(q.high)) land \(f(p.land)) \(f(q.land))") }
        } }
    }
    if words.count > 3 {
        // Where bridges come to the land.
        var moved: [(Double, String)] = [], n = 0, better = 0, worse: [(Double, String)] = []
        for l in try! String(contentsOfFile: words[3], encoding: .utf8).split(separator: "\n") {
            let w = l.split(separator: " "), p = SIMD2(LocalFrame.x(Double(w[1])!), LocalFrame.y(Double(w[0])!))
            guard let a = height(p, false), let b = height(p, true) else { continue }
            n += 1
            let deck = Double(w[3])!, off = (abs(a - deck), abs(b - deck))
            if off.1 < off.0 - 0.3 { better += 1 } else if off.1 > off.0 + 0.3 { worse.append((off.1 - off.0, "\(w[0]), \(w[1]) \(w[2]): \(f(a)) → \(f(b)) (deck \(w[3]))")) }
            if abs(b - a) > 0.05 { moved.append((abs(b - a), "\(w[0]), \(w[1]) \(w[2]): \(f(a)) → \(f(b)) (deck \(w[3]))")) }
        }
        print("bridges' ends on these tiles: \(n); the land there moves by more than 5 cm at \(moved.count), 0.3 m at \(moved.count { $0.0 > 0.3 }), 1 m at \(moved.count { $0.0 > 1 })")
        for m in moved.sorted(by: { $0.0 > $1.0 }).prefix(8) { print("  \(m.1)") }
        print("nearer to the deck by more than 0.3 m: \(better); further from it: \(worse.count)")
        for m in worse.sorted(by: { $0.0 > $1.0 }).prefix(20) { print("  \(m.1)") }
    }
    // Where a tunnel's or a gallery's cut lies on a tile with a quay: what is cut stays as it was without that.
    var (ways, spotsIn, movedIn, footMoved) = (0, 0, [(Double, String)](), [(Double, String)]())
    for o in some {
        let r = LandGrid.rect(o.key)
        for c in tunnels.changes(in: r, level: Int(o.key.level)).cuts where c.rect.meets(r) {
            ways += 1
            let metre = cosh(.pi * (1 - r.north - r.south)) / LocalFrame.equatorM
            var y = c.rect.north
            while y < c.rect.south { defer { y += 0.4 * metre }
                var x = c.rect.west
                while x < c.rect.east { defer { x += 0.4 * metre }
                    guard x > r.west, x < r.east, y > r.north, y < r.south else { continue }
                    var isIn = false, a = c.inner[c.inner.count - 1]
                    for b in c.inner { if (a.y > y) != (b.y > y), x < a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x) { isIn.toggle() }; a = b }
                    guard isIn, let h = o.old.spot(mercator: x, y).map({ Double($0.height) }), let g = o.new.spot(mercator: x, y).map({ Double($0.height) }) else { continue }
                    spotsIn += 1
                    if abs(g - h) > 0.05 {
                        let p = LocalFrame(CLLocationCoordinate2D(latitude: 0, longitude: 0)).place(SIMD2(x - 0.5, 0.5 - y) * LocalFrame.equatorM), t = "\(String(format: "%.5f, %.5f", p.latitude, p.longitude)): \(f(h)) → \(f(g))"
                        if c.foot == nil { movedIn.append((abs(g - h), t)) } else { footMoved.append((abs(g - h), t)) }
                    }
                }
            }
        }
    }
    print("tunnels' cuts on these tiles: \(ways), \(spotsIn) places in them; other than without the quays by more than 5 cm: \(movedIn.count) in ways in, \(footMoved.count) before and behind walls")
    for m in movedIn.sorted(by: { $0.0 > $1.0 }).prefix(8) { print("  way \(m.1)") }
    for m in footMoved.sorted(by: { $0.0 > $1.0 }).prefix(8) { print("  foot \(m.1)") }
    if words.count > 4 {
        // The trees: what stood on the quay as swisstopo's mesh had it, and lies over the water now.
        var n = 0, down: [(Double, String)] = [], up = 0
        for name in try! FileManager.default.contentsOfDirectory(atPath: words[4]) {
            let w = name.split(separator: "-").compactMap { Int($0) }
            guard w.count == 2, let d = try? Data(contentsOf: URL(fileURLWithPath: "\(words[4])/\(name)")), let t = try? TreeFile(d, TileKey(TreeGrid.level, w[0], w[1])) else { continue }
            let r = TreeGrid.rect(TileKey(TreeGrid.level, w[0], w[1]))
            for i in t.trees {
                let p = SIMD2(r.west + Double(i.x) / 65535 * r.width, r.north + Double(i.y) / 65535 * r.height)
                guard let a = height(p, false), let b = height(p, true) else { continue }
                n += 1
                if b < a - 0.3 { let c = LocalFrame(CLLocationCoordinate2D(latitude: 0, longitude: 0)).place(SIMD2(p.x - 0.5, 0.5 - p.y) * LocalFrame.equatorM); down.append((a - b, "\(String(format: "%.6f, %.6f", c.latitude, c.longitude)): \(f(a)) → \(f(b)), \(i.tall / 4) m tall")) } else if b > a + 0.3 { up += 1 }
            }
        }
        print("trees on these tiles: \(n); the land there is lower by more than 0.3 m at \(down.count), 1 m at \(down.count { $0.0 > 1 }); higher by more than 0.3 m at \(up)")
        for m in down.sorted(by: { $0.0 > $1.0 }).prefix(12) { print("  \(m.1)") }
    }
} else {
    for l in try! String(contentsOfFile: words[3], encoding: .utf8).split(separator: "\n") {
        let w = l.split(separator: " "), middle = CLLocationCoordinate2D(latitude: Double(w[1])!, longitude: Double(w[2])!), own = LocalFrame(middle), k = LandGrid.key(level, middle)
        for (name, on) in [("before", false), ("after", true)] {
            var out: [Float] = []
            for i in -3...3 { for j in -3...3 {
                let q = TileKey(level, Int(k.x) + i, Int(k.y) + j), r = LandGrid.rect(q)
                guard let blob = raw(folder, q), let mesh = LandMesh(made(blob, q, on ? shores.lines(in: r, level: level) : [], tunnels)) else { continue }
                for t in stride(from: 0, to: mesh.drawn, by: 3) {
                    let c = (0..<3).map { n -> [Float] in
                        let p = mesh.points[Int(mesh.triangles[t + n])], x = r.west + Double(p.x & 0x7fff) / 32767 * r.width, y = r.north + Double(p.y & 0x7fff) / 32767 * r.height
                        return [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), mesh.low + Float(p.h) / 65535 * mesh.range, Float(p.lean.x) / 127, Float(p.lean.y) / 127, Float(p.wall) / 3]
                    }
                    if c.contains(where: { abs($0[0]) < 130 && abs($0[1]) < 130 }) { for v in c { out += v } }
                }
            } }
            try! out.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "\(words[4])/\(w[0])-\(level)-\(name).bin")) }
            print(w[0], level, name, out.count / 18, "triangles")
        }
    }
}
