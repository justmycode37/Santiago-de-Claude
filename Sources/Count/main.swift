import CoreLocation
import Foundation
import simd
@testable import Santiago
// The land right before the walls of all fronts, as the app cuts it, without and with `LandCut.Foot`: Count keys|run <part> <parts>
let index = TunnelIndex(TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!), file = index.file, part = Int(CommandLine.arguments[2])!, parts = Int(CommandLine.arguments[3])!
let level = 18, mine = file.fronts.indices.filter { Int((file.fronts[$0].place.longitude * 200).rounded(.down)) % parts == part }
struct Spot { let kind: Int, front: Int, along: Double, near: SIMD2<Double>, far: SIMD2<Double> }
/// Every half metre of a wall: a place right before it and one two metres before; kind 0: the front's own, 1: beside the way.
func spots(_ n: Int) -> [Spot] {
    let f = file.fronts[n], own = LocalFrame(f.place), mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }.sorted { $0.middle < $1.middle }
    guard let m = mouths.first else { return [] }
    func square(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(own.x + p.x * own.metre, own.y - p.y * own.metre) }
    var out: [Spot] = []
    for w in file.wings[f.wings] {
        let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), long = simd_distance(a, b), d = (b - a) / long, isRight = simd_dot(a, f.right) > m.middle
        var side = SIMD2(d.y, -d.x)
        if (simd_dot(side, f.right) > 0) == isRight { side = -side }
        var t = 0.25
        while t < long - 1 { let p = a + d * t; out.append(Spot(kind: 1, front: n, along: t, near: square(p + side * 0.15), far: square(p + side * 2))); t += 0.5 }
    }
    // (kind 2: beyond the walls beside the way, in the slope)
    let held = file.wings[f.wings].map { simd_dot(SIMD2($0.from.x, $0.from.y), f.right) }, left = held.filter { $0 < m.middle }.max() ?? -99, right = held.filter { $0 > m.middle }.min() ?? 99
    if !mouths.contains(where: \.isFree) {
        var t = -f.left + 0.25
        while t < f.rightEnd {
            if !mouths.contains(where: { abs(t - $0.middle) < $0.half + 0.3 }) { let p = f.right * t; out.append(Spot(kind: t < left || t > right ? 2 : 0, front: n, along: t, near: square(p - f.inward * 0.15), far: square(p - f.inward * 2))) }
            t += 0.5
        }
    }
    return out
}
func key(_ p: SIMD2<Double>) -> TileKey { let lat = atan(sinh(.pi * (1 - 2 * p.y))) * 180 / .pi; return LandGrid.key(level, CLLocationCoordinate2D(latitude: lat, longitude: p.x * 360 - 180)) }
let all = mine.map { (n: $0, spots: spots($0)) }
/// Every metre of a gallery's open edges: a place on it, a metre straight away from it, and the floor there.
struct Edge { let roof: Int, side: Int, at: SIMD2<Double>, out: SIMD2<Double>, floor: Double }
let edges: [Edge] = file.roofs.indices.filter { Int((file.roofs[$0].place.longitude * 200).rounded(.down)) % parts == part }.flatMap { n -> [Edge] in
    let r = file.roofs[n], own = LocalFrame(r.place), c = Array(file.corners[r.corners])
    var out: [Edge] = []
    for (side, isOpen) in [(0, r.isOpenLeft), (1, r.isOpenRight)] where isOpen {
        for i in 0..<(c.count - 1) {
            let a = side == 0 ? c[i].left : c[i].right, b = side == 0 ? c[i + 1].left : c[i + 1].right, o = side == 0 ? c[i].right : c[i].left, long = simd_distance(a, b)
            guard long > 0.2 else { continue }
            let d = (b - a) / long
            var q = SIMD2(d.y, -d.x)
            if simd_dot(q, a - o) < 0 { q = -q }
            var t = 0.5
            while t < long { let p = a + d * t; out.append(Edge(roof: n, side: side, at: SIMD2(own.x + p.x * own.metre, own.y - p.y * own.metre), out: SIMD2(q.x, -q.y) * own.metre, floor: r.sea + c[i].floor + (c[i + 1].floor - c[i].floor) * t / long)); t += 1 }
        }
    }
    return out
}
if CommandLine.arguments[1] == "spots" { countsTubes = true; for k in index.cells.keys { _ = TunnelMesh(index, k) }; print("OVER A TUBE:", overTubes.count, "fronts", overTubes.sorted().prefix(20)) }
if CommandLine.arguments[1] == "spotkeys" || CommandLine.arguments[1] == "spots" {
    let places = try String(contentsOfFile: "data/spots.txt", encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ").map { Double($0)! } }
    for l in places {
        let f = LocalFrame(CLLocationCoordinate2D(latitude: l[0], longitude: l[1])), p = SIMD2(f.x, f.y), k = key(p), r = LandGrid.rect(k), n = 0.6 * f.metre
        guard let o = [SIMD2(n, 0), SIMD2(-n, 0), SIMD2(0, n), SIMD2(0, -n)].map({ key(p + $0) }).first(where: { $0 != k }) else { print("none beside", l); continue }
        if CommandLine.arguments[1] == "spotkeys" { for k in [k, o] { print("\(k.level) \(k.x) \(k.y)") } } else { _ = r; print("SPOT", l); trace(k, o, p) }
    }
    exit(0)
}
// How much of the ground's picture is left out right before the mouths and the walls: `paintkeys` says the tiles, `paint` counts.
if CommandLine.arguments[1].hasPrefix("paint") {
    let level = Int(CommandLine.arguments[4])!
    func at(_ p: SIMD2<Double>) -> TileKey { let lat = atan(sinh(.pi * (1 - 2 * p.y))) * 180 / .pi; return LandGrid.key(level, CLLocationCoordinate2D(latitude: lat, longitude: p.x * 360 - 180)) }
    struct Ask { let front: Int, kind: Int, way: Int, at: SIMD2<Double>, floor: Double }
    var asks: [Ask] = []
    for n in mine {
        let f = file.fronts[n], own = LocalFrame(f.place), mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }
        func add(_ kind: Int, _ way: Int, _ p: SIMD2<Double>, _ floor: Double) { asks.append(Ask(front: n, kind: kind, way: way, at: SIMD2(own.x + p.x * own.metre, own.y - p.y * own.metre), floor: floor)) }
        for m in mouths { for w in stride(from: 0.05, through: 2.3, by: 0.15) { for v in stride(from: -m.half * 0.95, through: m.half * 0.95, by: 0.3) { add(0, Int(m.hole.way.rawValue), m.place(0, v) - f.inward * w, f.sea + m.line[0].z) } } }
        guard let m = mouths.first else { continue }
        for w in file.wings[f.wings] {
            let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), long = simd_distance(a, b), d = (b - a) / long, isRight = simd_dot(a, f.right) > m.middle
            var side = SIMD2(d.y, -d.x)
            if (simd_dot(side, f.right) > 0) == isRight { side = -side }
            for t in stride(from: 0.3, to: long - 1, by: 0.5) { for o in stride(from: 0.1, through: 2.3, by: 0.3) { add(1, 0, a + d * t + side * o, f.sea + m.line[0].z) } }
        }
    }
    if CommandLine.arguments[1] == "paintkeys" { print(Set(asks.map { at($0.at) }).map { "\($0.level) \($0.x) \($0.y)" }.sorted().joined(separator: "\n")); exit(0) }
    var sheets: [TileKey: LandSheet?] = [:], bad: [SIMD2<Int>: SIMD2<Int>] = [:], below = [0, 0], above = [0, 0]
    for a in asks {
        let k = at(a.at)
        if sheets[k] == nil {
            if sheets.count > 400 { sheets = [:] }
            if let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/\(k.level)-\(k.x)-\(k.y).terrain")), let blob = try? LandMesh(QuantizedMesh(data), k).blob() { let c = index.changes(in: LandGrid.rect(k), level: level); sheets[k] = .some(LandSheet(k, LandCut.apply(c.cuts, tubes: c.tubes, to: blob, k))) } else { sheets[k] = .some(nil) }
        }
        guard let s = sheets[k]!?.spot(mercator: a.at.x, a.at.y) else { continue }
        if s.wall > 2.4 || simd_length(s.lean) > 0.69 { if Double(s.height) < a.floor - 1 { below[a.kind] += 1 } else if Double(s.height) > a.floor + 0.5 { above[a.kind] += 1 } }
        bad[SIMD2(a.front, a.kind), default: .zero] &+= SIMD2(1, s.wall > 2.4 || simd_length(s.lean) > 0.69 ? 1 : 0)
    }
    for (kind, name) in [(0, "mouths"), (1, "walls")] {
        let some = bad.filter { $0.key.y == kind }, all = some.values.reduce(SIMD2<Int>.zero, &+)
        print("PAINT \(name) level \(level) part \(part): fronts \(some.count) places \(all.x) without \(all.y) over5 \(some.values.count { $0.y * 20 > $0.x }) over25 \(some.values.count { $0.y * 4 > $0.x }) below \(below[kind]) above \(above[kind]) worst \(some.sorted { $0.value.y * $1.value.x > $1.value.y * $0.value.x }.prefix(6).map { "\($0.key.x):\($0.value.y)/\($0.value.x)" }.joined(separator: " "))")
    }
    exit(0)
}
if CommandLine.arguments[1] == "keys" {
    var keys = Set<TileKey>()
    for a in all { for s in a.spots { keys.insert(key(s.near)); keys.insert(key(s.far)) } }
    for e in edges { for o in [-0.3, 3.0] { keys.insert(key(e.at + e.out * o)) } }
    print(keys.map { "\($0.level) \($0.x) \($0.y)" }.sorted().joined(separator: "\n")); exit(0)
}
struct Tile { let plain: LandSheet, set: LandSheet }
var tiles: [TileKey: Tile?] = [:], times = (plain: 0.0, set: 0.0), corners = (plain: 0, set: 0), feet = 0, made = 0
func now() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) * 1e3 + Double(t.tv_nsec) / 1e6 }
func tile(_ k: TileKey) -> Tile? {
    if let t = tiles[k] { return t }
    if tiles.count > 300 { tiles = [:] }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/\(k.level)-\(k.x)-\(k.y).terrain")), let blob = try? LandMesh(QuantizedMesh(data), k).blob() else { tiles[k] = .some(nil); return nil }
    let c = index.changes(in: LandGrid.rect(k), level: level), old = c.cuts.filter { $0.foot == nil }
    let t0 = now(), a = LandCut.apply(old, tubes: c.tubes, to: blob, k), t1 = now(), b = LandCut.apply(c.cuts, tubes: c.tubes, to: blob, k), t2 = now()
    times.plain += t1 - t0; times.set += t2 - t1; feet += c.cuts.count - old.count; made += 1
    guard let p = LandSheet(k, a), let s = LandSheet(k, b) else { print("broken \(k)"); tiles[k] = .some(nil); return nil }
    corners.plain += p.corners; corners.set += s.corners
    let t = Tile(plain: p, set: s); tiles[k] = t; return t
}
var traced = Set<Int32>()
/// Which of the cuts makes the difference between two tiles at a place of the edge between them: both with one more after the other; and what is there along the edge.
func trace(_ k: TileKey, _ o: TileKey, _ p: SIMD2<Double>) {
    func raw(_ k: TileKey) -> TileBlob? { (try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/\(k.level)-\(k.x)-\(k.y).terrain"))).flatMap { try? LandMesh(QuantizedMesh($0), k).blob() } }
    guard let a = raw(k), let b = raw(o) else { return }
    let c = index.changes(in: LandGrid.rect(k), level: level).cuts, d = index.changes(in: LandGrid.rect(o), level: level).cuts, rk = LandGrid.rect(k), ro = LandGrid.rect(o)
    let some = c.filter { $0.rect.meets(rk) && $0.rect.meets(ro) && $0.foot != nil }, metre = LocalFrame(CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * p.y))) * 180 / .pi, longitude: 0)).metre, isX = k.x != o.x
    func same(_ a: LandCut, _ b: LandCut) -> Bool { a.foot!.from == b.foot!.from && a.foot!.to == b.foot!.to }
    func profile(_ n: Int) -> [(Double, Double)] {
        let kept = Array(some.prefix(n)), x = c.filter { q in q.foot == nil || kept.contains { same($0, q) } }, y = d.filter { q in q.foot == nil || kept.contains { same($0, q) } }
        guard let u = LandSheet(k, LandCut.apply(x, to: a, k)), let v = LandSheet(o, LandCut.apply(y, to: b, o)) else { return [] }
        return (-12...12).map { i in let q = p + (isX ? SIMD2(0, 1) : SIMD2(1, 0)) * (Double(i) * 0.1 * metre); return (u.spot(mercator: q.x, q.y).map { Double($0.height) } ?? .nan, v.spot(mercator: q.x, q.y).map { Double($0.height) } ?? .nan) }
    }
    func show(_ s: [(Double, Double)]) -> String { s.map { String(format: "%.2f/%.2f", $0.0, $0.1) }.joined(separator: " ") }
    print("trace \(k) \(o) \(isX ? "x" : "y") \(some.count) feet, \(c.count(where: { $0.foot != nil })) and \(d.count(where: { $0.foot != nil }))")
    var last = profile(0); print("trace 0 \(show(last))")
    // What corners both have on that edge near there: how far along it, how high.
    func corners(_ key: TileKey, _ all: [LandCut], _ blob: TileBlob) -> String {
        guard let m = LandMesh(LandCut.apply(all, to: blob, key)) else { return "" }
        let r = LandGrid.rect(key), side: UInt16 = key == k ? (isX ? (o.x > k.x ? 32767 : 0) : (o.y > k.y ? 0 : 32767)) : (isX ? (o.x > k.x ? 0 : 32767) : (o.y > k.y ? 32767 : 0))
        var out: [(Double, Double, Int)] = []
        for i in Set(m.triangles) { let q = m.points[Int(i)], x = q.x & 0x7fff; guard q.x & LandMesh.hang == 0, (isX ? x : q.y) == side else { continue }
            let t = isX ? (r.north + Double(q.y) / 32767 * r.height - p.y) / metre : (r.west + Double(x) / 32767 * r.width - p.x) / metre
            if abs(t) < 3.2 { out.append((t, Double(m.low) + Double(q.h) / 65535 * Double(m.range), Int(q.wall))) } }
        return out.sorted { $0.0 < $1.0 }.map { String(format: "%.3f:%.2f(%d)", $0.0, $0.1, $0.2) }.joined(separator: " ")
    }
    for some in [c.filter { $0.foot == nil }, c] { print("corners A \(corners(k, some, a))") }
    for some in [d.filter { $0.foot == nil }, d] { print("corners B \(corners(o, some, b))") }
    if CommandLine.arguments[1] == "spots" { debugCut = true; print(" ALL A"); _ = LandCut.apply(c, to: a, k); print(" ALL B"); _ = LandCut.apply(d, to: b, o); debugCut = false }
    for n in 0..<some.count {
        let now = profile(n + 1), worse = zip(now, last).contains { abs($0.0.0 - $0.0.1) > abs($0.1.0 - $0.1.1) + 0.05 }
        if worse { let kept = some[n], x = c.filter { $0.foot == nil || same(kept, $0) }, y = d.filter { $0.foot == nil || same(kept, $0) }
            debugCut = true; print(" A"); _ = LandCut.apply(x, to: a, k); print(" B"); _ = LandCut.apply(y, to: b, o); debugCut = false }
        if worse { let f = some[n].foot!, u = (p - f.from) / metre, w = (f.to - f.from) / metre, o = f.out / metre; print(String(format: "trace %d back %d inside %.2f from (%.2f %.2f) to (%.2f %.2f) out (%.2f %.2f): %@", n + 1, f.back == nil ? 0 : 1, f.inside, -u.x, u.y, w.x - u.x, u.y - w.y, o.x, -o.y, show(now))) }
        last = now
    }
}
var lines = "", rise = [[Double]](repeating: [], count: 6), missing = 0, border = (places: 0, worse: 0, most: 0.0), seen = Set<TileKey>()
for a in all {
    for s in a.spots {
        guard let n = tile(key(s.near)), let f = tile(key(s.far)), let p = n.plain.spot(mercator: s.near.x, s.near.y), let q = f.plain.spot(mercator: s.far.x, s.far.y), let r = n.set.spot(mercator: s.near.x, s.near.y), let t = f.set.spot(mercator: s.far.x, s.far.y) else { missing += 1; continue }
        let before = Double(p.height - q.height), after = Double(r.height - t.height)
        rise[s.kind * 2].append(before); rise[s.kind * 2 + 1].append(after)
        lines += "\(s.front) \(s.kind) \(String(format: "%.2f %.2f %.2f %.2f", s.along, before, after, Double(t.height) - file.fronts[s.front].sea))\n"
    }
    // Where two tiles meet both have the same land.
    for k in Set(a.spots.map { key($0.near) }) where seen.insert(k).inserted {
        for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1)] {
            let o = TileKey(level, Int(k.x) + dx, Int(k.y) + dy), r = LandGrid.rect(k)
            guard let u = tile(k), let v = tile(o) else { continue }
            for i in 0...600 {
                let t = Double(i) / 600, x = dx == 0 ? r.west + r.width * t : dx > 0 ? r.east : r.west, y = dy == 0 ? r.north + r.height * t : LandGrid.rect(o).north > r.north ? r.south : r.north
                guard let a = u.plain.spot(mercator: x, y), let b = v.plain.spot(mercator: x, y), let c = u.set.spot(mercator: x, y), let d = v.set.spot(mercator: x, y) else { continue }
                border.places += 1
                let more = Double(abs(c.height - d.height) - abs(a.height - b.height))
                if more > 0.1 { border.worse += 1; do { let l = (x * 360 - 180, atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi); print("border \(l.1),\(l.0) \(more) front \(a), \(b) → \(c), \(d)".replacingOccurrences(of: "Spot", with: "").prefix(300)) } }
                border.most = max(border.most, more)
                if more > 0.1, traced.insert(k.x &* 31 &+ k.y &* 7 &+ Int32(i / 20)).inserted { trace(k, o, SIMD2(x, y)) }
            }
        }
    }
}
// Behind the walls beside a way: the wall's top and the land at some places behind its face, over the front's sea, and whether a way of some front lies there.
var backs = ""
for n in mine {
    let f = file.fronts[n], own = LocalFrame(f.place), mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }
    guard let m = mouths.min(by: { $0.middle < $1.middle }) else { continue }
    func square(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(own.x + p.x * own.metre, own.y - p.y * own.metre) }
    for (number, w) in file.wings[f.wings].enumerated() {
        let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), long = simd_distance(a, b), d = (b - a) / long, isRight = simd_dot(a, f.right) > m.middle
        var side = SIMD2(d.y, -d.x)
        if (simd_dot(side, f.right) > 0) == isRight { side = -side }
        var t = 0.25
        while t < long - 0.5 {
            let p = a + d * t, k = key(square(p))
            let ways = index.changes(in: LandGrid.rect(k), level: level).cuts.filter { $0.most != nil }
            var line = String(format: "%d %d %.2f %.2f %.2f", n, number, t, long, w.from.z + (w.to.z - w.from.z) * t / long)
            for back in [-0.15, 0.36, 0.5, 0.75, 1, 1.5, 2, 2.5, 3, 4, 5] {
                let q = square(p - side * back), h = tile(key(q))?.set.spot(mercator: q.x, q.y)?.height
                let isWay = back > 0.4 && ways.contains { c in var isIn = false; let r = c.inner; for i in r.indices { let u = r[i], v = r[(i + 1) % r.count]; if (u.y > q.y) != (v.y > q.y), q.x < (v.x - u.x) * (q.y - u.y) / (v.y - u.y) + u.x { isIn.toggle() } }; return isIn }
                line += h.map { String(format: " %.2f", Double($0) - f.sea) } ?? " nan"; line += isWay ? " 1" : " 0"
            }
            backs += line + "\n"; t += 0.5
        }
    }
}
// Beside the galleries' open edges: how far the land goes on as high as the floor, and how high it is 0.4 and 3 m outside; without and with.
var ledges = ""
for e in edges {
    func high(_ o: Double, _ isSet: Bool) -> Double? { let p = e.at + e.out * o; return tile(key(p)).flatMap { (isSet ? $0.set : $0.plain).spot(mercator: p.x, p.y) }.map { Double($0.height) - e.floor } }
    guard high(-0.3, true) != nil, high(3, true) != nil else { continue }
    var line = "\(e.roof) \(e.side)"
    for isSet in [false, true] {
        var far = 0.0
        while far < 3, let h = high(far, isSet), h > -1 { far += 0.05 }
        line += String(format: " %.2f %.2f %.2f %.2f", far, high(-0.3, isSet) ?? .nan, high(0.4, isSet) ?? .nan, high(3, isSet) ?? .nan)
    }
    ledges += line + "\n"
}
// The land over the drawn tops of the walls beside a way and of the front's own (as `TunnelMesh` has them): which wall, how far along it, the land without and with, over that top.
var tops = ""
for n in mine {
    let f = file.fronts[n], own = LocalFrame(f.place), mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }.sorted { $0.middle < $1.middle }
    guard let m = mouths.first else { continue }
    func look(_ kind: Int, _ number: Int, _ t: Double, _ p: SIMD2<Double>, _ z: Double) {
        let q = SIMD2(own.x + p.x * own.metre, own.y - p.y * own.metre)
        guard let l = tile(key(q)), let a = l.plain.spot(mercator: q.x, q.y), let b = l.set.spot(mercator: q.x, q.y) else { return }
        let (x, y) = (Double(a.height) - f.sea - z, Double(b.height) - f.sea - z)
        if y > 0.01, y > x + 0.01 { tops += String(format: "%d %d %d %.2f %.2f %.2f\n", n, kind, number, t, x, y) }
    }
    for (number, w) in file.wings[f.wings].enumerated() {
        let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), long = simd_distance(a, b), d = (b - a) / long, isRight = simd_dot(a, f.right) > m.middle
        var side = SIMD2(d.y, -d.x)
        if (simd_dot(side, f.right) > 0) == isRight { side = -side }
        let at = min(f.top, w.from.z)
        var t = 0.02
        while t < long { for back in [0.05, 0.2, 0.38] { look(1, number, t, a + d * t - side * back, at + (w.to.z - at) * t / long) }; t += 0.25 }
    }
    let a = max(-f.left, mouths.map { $0.middle - $0.half }.min()! - 0.9), b = min(f.rightEnd, mouths.map { $0.middle + $0.half }.max()! + 0.9)
    func top(_ v: Double) -> Double { v < a ? f.leftUp + (f.top - f.leftUp) * (v + f.left) / max(0.01, a + f.left) : v > b ? f.top + (f.rightUp - f.top) * (v - b) / max(0.01, f.rightEnd - b) : f.top }
    var v = -f.left + 0.02
    while v < f.rightEnd { for w in [-0.1, 0.05, 0.2, 0.32, 0.5, 0.68] { look(0, 0, v, f.right * v + f.inward * w, top(v)) }; v += 0.25 }
}
// Beside the galleries' open edges: where, the floor, and the land at some places outside of it, without and with.
var strips = ""
for (i, e) in edges.enumerated() {
    let place = { (p: SIMD2<Double>) -> (Double, Double) in (atan(sinh(.pi * (1 - 2 * p.y))) * 180 / .pi, p.x * 360 - 180) }, a = place(e.at), b = place(e.at + e.out)
    var line = String(format: "%d %d %.7f %.7f %.7f %.7f %.2f", e.roof, e.side, a.0, a.1, b.0, b.1, e.floor)
    for o in [0.3, 0.6, 0.9, 1.2, 1.5, 1.8, 2.1, 2.4, 2.7, 3.5] { let p = e.at + e.out * o, t = tile(key(p)); line += String(format: " %.2f %.2f", t?.plain.spot(mercator: p.x, p.y).map { Double($0.height) - e.floor } ?? .nan, t?.set.spot(mercator: p.x, p.y).map { Double($0.height) - e.floor } ?? .nan) }
    strips += line + "\n"; _ = i
}
try FileManager.default.createDirectory(atPath: "out", withIntermediateDirectories: true)
try tops.write(toFile: "out/tops-\(part).txt", atomically: true, encoding: .utf8)
try strips.write(toFile: "out/strips-\(part).txt", atomically: true, encoding: .utf8)
try backs.write(toFile: "out/back-\(part).txt", atomically: true, encoding: .utf8)
try ledges.write(toFile: "out/ledge-\(part).txt", atomically: true, encoding: .utf8)
try lines.write(toFile: "out/feet-\(part).txt", atomically: true, encoding: .utf8)
print("count: \(all.count) fronts, \(made) tiles, \(feet) feet, \(missing) places without land; \(times.plain) ms without, \(times.set) ms with; \(corners.plain / 3) and \(corners.set / 3) triangles; borders \(border.places) places, \(border.worse) worse by more than 10 cm, most \(border.most)")
