import CoreLocation
import Foundation
import simd
@testable import Santiago
// Perf keys | hash <old or new> | time | one <level/x/y> <rounds>
enum T {
    static func tile(_ n: Int, low: Float, high: Float, normals: Bool = false, _ land: (Double, Double) -> Double) -> Data {
        var d = Data()
        func add<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        for _ in 0..<3 { add(Double(0)) }
        add(low); add(high)
        for _ in 0..<7 { add(Double(0)) }
        let side = n + 1
        add(UInt32(side * side))
        func deltas(_ v: [Int]) { var last = 0; for x in v { let k = x - last; last = x; add(UInt16(k >= 0 ? k * 2 : -k * 2 - 1)) } }
        // The points in the order the triangles first use them: "high water mark" can name no other.
        var triangles: [Int] = [], order: [Int] = [], number = [Int](repeating: -1, count: side * side)
        for r in 0..<n { for c in 0..<n { let i = r * side + c; triangles += [i, i + 1, i + side, i + 1, i + side + 1, i + side] } }
        for t in triangles where number[t] < 0 { number[t] = order.count; order.append(t) }
        let at = order.map { (Double($0 % side) / Double(n), Double($0 / side) / Double(n)) }
        deltas(at.map { Int(($0.0 * 32767).rounded()) })
        deltas(at.map { Int(($0.1 * 32767).rounded()) })
        deltas(at.map { Int(((land($0.0, $0.1) - Double(low)) / Double(high - low) * 32767).rounded()) })
        add(UInt32(triangles.count / 3))
        var next = 0
        for t in triangles { let code = next - number[t]; add(UInt16(code)); if code == 0 { next += 1 } }
        for _ in 0..<4 { add(UInt32(0)) }
        if normals { add(UInt8(1)); add(UInt32(side * side * 2)); for _ in 0..<side * side { add(UInt8(255)); add(UInt8(127)) } }
        return d
    }
}
let index = TunnelIndex(TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!), args = CommandLine.arguments
func now() -> UInt64 { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec) }
let wave = T.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
// (steps of all heights, askew, some of them as steep as swisstopo's)
let steps = T.tile(100, low: 400, high: 1500, normals: true) { x, y in let a = x * 37 + y * 11 + sin(y * 60), b = y * 23 - x * 5; return 700 + 120 * x + 14 * (a.rounded(.down) + min(1, (a - a.rounded(.down)) * 6)) / 6 + 5 * (b.rounded(.down) + min(1, (b - b.rounded(.down)) * 9)) }
var keys: [TileKey] = []
do {
    var seen = Set<TileKey>()
    for (n, i) in stride(from: 0, to: index.file.fronts.count, by: 12).enumerated() { let k = LandGrid.key(14 + n % 4, index.file.fronts[i].place); if seen.insert(k).inserted { keys.append(k) } }
}
let fullest = LandGrid.key(14, CLLocationCoordinate2D(latitude: 46.7632, longitude: 8.6594))
func name(_ k: TileKey) -> String { "\(k.level)-\(k.x)-\(k.y)" }
func real(_ k: TileKey) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/\(name(k)).terrain")) }
func hash(_ d: Data) -> String { var h: UInt64 = 14695981039346656037; d.withUnsafeBytes { for b in $0 { h = (h ^ UInt64(b)) &* 1099511628211 } }; return String(h, radix: 16) }
/// Without and with cuts: milliseconds; and to find them.
func time(_ key: TileKey, _ data: Data, _ rounds: Int) throws -> SIMD4<Double> {
    let r = LandGrid.rect(key)
    var best = SIMD4<Double>(repeating: .infinity)
    for _ in 0..<rounds { for isCut in [false, true] {
        let a = now(), blob = try LandMesh(QuantizedMesh(data), key).blob(), b = now()
        let c = isCut ? index.changes(in: r, level: Int(key.level)) : ([], []), d = now()
        let new = LandCut.apply(c.0, tubes: c.1, to: blob, key), e = now(), sheet = LandSheet(key, new)!, f = now()
        precondition(sheet.corners > 0)
        if isCut { best.y = min(best.y, Double(f - a) / 1e6); best.z = min(best.z, Double(d - b) / 1e6); best.w = min(best.w, Double(e - d) / 1e6) } else { best.x = min(best.x, Double(f - a) / 1e6) }
    } }
    return best
}
func say(_ what: String, _ all: [(key: TileKey, data: Data)]) throws {
    let some = try all.map { (key: $0.key, data: $0.data, t: try time($0.key, $0.data, 3)) }, sum = some.reduce(SIMD4<Double>.zero) { $0 + $1.t }
    print(String(format: "TIME %@ %d tiles: %.3f times on average, %.2f to %.2f ms", what, all.count, sum.y / sum.x, sum.x / Double(all.count), sum.y / Double(all.count)))
    let worst = try some.sorted { $0.t.y / $0.t.x > $1.t.y / $1.t.x }.prefix(12).map { (key: $0.key, t: try time($0.key, $0.data, 11)) }.sorted { $0.t.y / $0.t.x > $1.t.y / $1.t.x }
    for w in worst.prefix(6) { print("TIME \(what) worst " + String(format: "%.2f (%.2f to %.2f ms; %.2f to find, %.2f to apply)", w.t.y / w.t.x, w.t.x, w.t.y, w.t.z, w.t.w), name(w.key), index.changes(in: LandGrid.rect(w.key), level: Int(w.key.level)).0.count, "cuts") }
}
/// What of the land's own walls has lost its tone though it stands as it did, and what of flat land has got a wall's: m², and where the most of it is.
func pale(_ stride_: Int) throws {
    var lost = (n: 0, area: 0.0), got = lost, tiles = 0, all = 0.0, worst: [(Double, String)] = [], worstGot = worst
    for i in stride(from: 0, to: index.file.fronts.count, by: stride_) { for level in [17, 18] {
        let k = LandGrid.key(level, index.file.fronts[i].place)
        guard let d = real(k) else { continue }
        let c = index.changes(in: LandGrid.rect(k), level: level), raw = try LandMesh(QuantizedMesh(d), k).blob()
        guard !c.0.isEmpty, let was = LandSheet(k, raw), let m = LandMesh(LandCut.apply(c.0, tubes: c.1, to: raw, k)) else { continue }
        tiles += 1
        let r = LandGrid.rect(k), metre = LocalFrame(index.file.fronts[i].place).metre, size = SIMD2(r.width, r.height) / metre
        func at(_ i: UInt32) -> SIMD3<Double> { let p = m.points[Int(i)]; return SIMD3(Double(p.x) / 32767 * size.x, Double(p.y) / 32767 * size.y, Double(m.low) + Double(p.h) / 65535 * Double(m.range)) }
        var j = 0
        while j < m.triangles.count {
            let t = (m.triangles[j], m.triangles[j + 1], m.triangles[j + 2]); j += 3
            let q = (m.points[Int(t.0)], m.points[Int(t.1)], m.points[Int(t.2)])
            if (q.0.x | q.1.x | q.2.x) & LandMesh.hang != 0 { continue }
            let a = at(t.0), b = at(t.1), c = at(t.2), n = simd_cross(b - a, c - a), area = simd_length(n) / 2, up = abs(n.z) / max(1e-9, 2 * area), mid = (a + b + c) / 3
            guard area > 0.002 else { continue }
            let wall = Double(q.0.wall + q.1.wall + q.2.wall) / 3
            // (as it stood: its corners and its middle lie on the tile's own land)
            func isOn(_ p: SIMD3<Double>) -> Bool { was.spot(p.x / size.x, p.y / size.y).map { abs(Double($0.height) - p.z) < 0.04 } ?? false }
            guard let s = was.spot(mid.x / size.x, mid.y / size.y), abs(Double(s.height) - mid.z) < 0.04, isOn(a), isOn(b), isOn(c) else { continue }
            func place() -> String { let l = (atan(sinh(.pi * (1 - 2 * (r.north + mid.y / size.y * r.height)))) * 180 / .pi, (r.west + mid.x / size.x * r.width) * 360 - 180); return String(format: "%.6f,%.6f level %d area %.2f high %.2f wall %.1f for %.1f", l.0, l.1, level, area, max(a.z, b.z, c.z) - min(a.z, b.z, c.z), wall, Double(s.wall)) }
            if up < 0.5, s.wall > 1.4 { all += area; if wall < Double(s.wall) - 0.5 { lost.n += 1; lost.area += area; worst.append((area * (Double(s.wall) - wall), place())) } }
            if up > 0.8, wall > Double(s.wall) + 0.5 { got.n += 1; got.area += area; worstGot.append((area, place())) }
        }
    } }
    print(String(format: "PALE %d tiles, walls as they stood %.0f m²; lost their tone %d pieces, %.1f m²; flat with a wall's tone %d pieces, %.1f m²", tiles, all, lost.n, lost.area, got.n, got.area))
    for w in worst.sorted(by: { $0.0 > $1.0 }).prefix(14) { print("PALE lost", w.1) }
    for w in worstGot.sorted(by: { $0.0 > $1.0 }).prefix(6) { print("PALE got", w.1) }
}
switch args[1] {
case "palekeys": var s = Set<TileKey>(); for i in stride(from: 0, to: index.file.fronts.count, by: Int(args[2])!) { for l in [17, 18] { s.insert(LandGrid.key(l, index.file.fronts[i].place)) } }; for k in s { print(k.level, k.x, k.y) }
case "pale": try pale(Int(args[2])!)
case "keys": for k in Set(keys + [fullest]) { print(k.level, k.x, k.y) }
case "hash":
    var out = ""
    for k in keys + [fullest] {
        let c = index.changes(in: LandGrid.rect(k), level: Int(k.level))
        for (n, d) in [("wave", wave), ("steps", steps), ("real", real(k))] { if let d { out += "\(name(k)) \(n) \(c.0.count) \(hash(LandCut.apply(c.0, tubes: c.1, to: try LandMesh(QuantizedMesh(d), k).blob(), k).data))\n" } }
    }
    try out.write(toFile: args[2], atomically: true, encoding: .utf8)
    print("HASH", out.split(separator: "\n").count, "tiles, of them swisstopo's own", out.split(separator: "\n").filter { $0.contains("real") }.count)
case "time":
    try say("wave", keys.map { ($0, wave) })
    try say("real", keys.compactMap { k in real(k).map { (k, $0) } })
    for (n, d) in [("wave", wave), ("real", real(fullest) ?? wave)] { let t = try time(fullest, d, 11); print("TIME \(n) fullest " + String(format: "%.2f (%.2f to %.2f ms; %.2f to find, %.2f to apply)", t.y / t.x, t.x, t.y, t.z, t.w)) }
case "one":
    // one <level-x-y> <rounds> <wave or real>: only the cutting
    let p = args[2].split(separator: "-").map { Int($0)! }, k = TileKey(p[0], p[1], p[2]), blob = try LandMesh(QuantizedMesh(args[4] == "real" ? real(k)! : wave), k).blob(), c = index.changes(in: LandGrid.rect(k), level: p[0])
    var n = 0, u = rusage()
    getrusage(0, &u)
    let was = u.ru_minflt
    for _ in 0..<Int(args[3])! { n += LandCut.apply(c.0, tubes: c.1, to: blob, k).bytes }
    getrusage(0, &u)
    print("ONE", n, c.0.count, "cuts", u.ru_minflt - was, "minflt")
default: break
}
