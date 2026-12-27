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
let index = TunnelIndex(TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!), shores = ShoreIndex(ShoreFile(try Data(contentsOf: URL(fileURLWithPath: "data/shores.bin")))!), args = CommandLine.arguments
func quays(_ k: TileKey) -> [ShoreLine] { shores.lines(in: LandGrid.rect(k), level: Int(k.level)) }
func now() -> UInt64 { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec) }
let wave = T.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
// (steps of all heights, askew, some of them as steep as swisstopo's)
let steps = T.tile(100, low: 400, high: 1500, normals: true) { x, y in let a = x * 37 + y * 11 + sin(y * 60), b = y * 23 - x * 5; return 700 + 120 * x + 14 * (a.rounded(.down) + min(1, (a - a.rounded(.down)) * 6)) / 6 + 5 * (b.rounded(.down) + min(1, (b - b.rounded(.down)) * 9)) }
var keys: [TileKey] = []
do {
    var seen = Set<TileKey>()
    for (n, i) in stride(from: 0, to: index.file.fronts.count, by: 12).enumerated() { let k = LandGrid.key(14 + n % 4, index.file.fronts[i].place); if seen.insert(k).inserted { keys.append(k) } }
}
// Along all quays; and what lies round the middle of three towns at a lake.
let towns: [(name: String, keys: [TileKey])] = [("Zürich", 47.3664, 8.5413), ("Luzern", 47.0517, 8.3093), ("Genève", 46.2054, 6.1503)].map { t in
    var all: [TileKey] = []
    for l in [15, 16, 17] {
        let k = LandGrid.key(l, CLLocationCoordinate2D(latitude: t.1, longitude: t.2)), n = l - 14
        for y in -n...n { for x in -n...n { let k = TileKey(l, Int(k.x) + x, Int(k.y) + y); if !quays(k).isEmpty { all.append(k) } } }
    }
    return (t.0, all)
}
func alongAll() -> [TileKey] {
    var seen = Set(keys), out: [TileKey] = []
    for (n, i) in stride(from: 0, to: shores.file.points.count, by: 211).enumerated() { let p = shores.file.points[i].at, k = LandGrid.key(15 + n % 3, CLLocationCoordinate2D(latitude: Double(p.y) / ShoreFile.unit, longitude: Double(p.x) / ShoreFile.unit)); if seen.insert(k).inserted { out.append(k) } }
    // (and fronts of tunnels beside one)
    for f in index.file.fronts { for l in [15, 16, 17] { let k = LandGrid.key(l, f.place); if !quays(k).isEmpty, !index.changes(in: LandGrid.rect(k), level: l).0.isEmpty, seen.insert(k).inserted { out.append(k) } } }
    for t in towns { for k in t.keys where seen.insert(k).inserted { out.append(k) } }
    return out
}
let along = alongAll()
let fullest = LandGrid.key(14, CLLocationCoordinate2D(latitude: 46.7632, longitude: 8.6594))
func name(_ k: TileKey) -> String { "\(k.level)-\(k.x)-\(k.y)" }
func real(_ k: TileKey) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/\(name(k)).terrain")) }
func hash(_ d: Data) -> String { var h: UInt64 = 14695981039346656037; d.withUnsafeBytes { for b in $0 { h = (h ^ UInt64(b)) &* 1099511628211 } }; return String(h, radix: 16) }
/// Without and with cuts: milliseconds; and to find them.
func time(_ key: TileKey, _ data: Data, _ rounds: Int, _ hasTunnels: Bool = true) throws -> SIMD4<Double> {
    let r = LandGrid.rect(key)
    var best = SIMD4<Double>(repeating: .infinity)
    for _ in 0..<rounds { for isCut in [false, true] {
        let a = now(), blob = try LandMesh(QuantizedMesh(data), key).blob(), b = now()
        let c = isCut && hasTunnels ? index.changes(in: r, level: Int(key.level)) : ([], []), q = isCut ? quays(key) : [], d = now()
        let new = LandCut.apply(c.0, tubes: c.1, shores: q, to: blob, key), e = now(), sheet = LandSheet(key, new)!, f = now()
        precondition(sheet.corners > 0)
        if isCut { best.y = min(best.y, Double(f - a) / 1e6); best.z = min(best.z, Double(d - b) / 1e6); best.w = min(best.w, Double(e - d) / 1e6) } else { best.x = min(best.x, Double(f - a) / 1e6) }
    } }
    return best
}
func say(_ what: String, _ all: [(key: TileKey, data: Data)], _ hasTunnels: Bool = true) throws {
    let some = try all.map { (key: $0.key, data: $0.data, t: try time($0.key, $0.data, 3, hasTunnels)) }, sum = some.reduce(SIMD4<Double>.zero) { $0 + $1.t }
    print(String(format: "TIME %@ %d tiles: %.3f times on average, %.2f to %.2f ms, %.3f to find, %.3f to apply", what, all.count, sum.y / sum.x, sum.x / Double(all.count), sum.y / Double(all.count), sum.z / Double(all.count), sum.w / Double(all.count)))
    let worst = try some.sorted { $0.t.y / $0.t.x > $1.t.y / $1.t.x }.prefix(12).map { (key: $0.key, t: try time($0.key, $0.data, 11, hasTunnels)) }.sorted { $0.t.y / $0.t.x > $1.t.y / $1.t.x }
    for w in worst.prefix(6) { print("TIME \(what) worst " + String(format: "%.2f (%.2f to %.2f ms; %.2f to find, %.2f to apply)", w.t.y / w.t.x, w.t.x, w.t.y, w.t.z, w.t.w), name(w.key), index.changes(in: LandGrid.rect(w.key), level: Int(w.key.level)).0.count, "cuts", quays(w.key).reduce(0) { $0 + $1.points.count }, "places of quays") }
}
switch args[1] {
case "keys": for k in Set(keys + along + [fullest]) { print(k.level, k.x, k.y) }
case "hash":
    var out = ""
    var count = (all: 0, quays: 0, moved: 0, both: 0)
    let each = Int(ProcessInfo.processInfo.environment["EACH"] ?? "1")!
    for (i, k) in (keys + [fullest] + along).enumerated() where i % each == 0 {
        let q = quays(k), c = index.changes(in: LandGrid.rect(k), level: Int(k.level))
        for (n, d) in [("wave", wave), ("steps", steps), ("real", real(k))] { if let d {
            let blob = try LandMesh(QuantizedMesh(d), k).blob(), new = LandCut.apply(c.0, tubes: c.1, shores: q, to: blob, k)
            out += "\(i > keys.count ? "along" : "front") \(name(k)) \(n) \(c.0.count) \(q.count) \(hash(new.data))\n"
            // (a quay alone, too: then nothing else is asked for)
            if !q.isEmpty { let only = LandCut.apply([], shores: q, to: blob, k); out += "alone \(name(k)) \(n) 0 \(q.count) \(hash(only.data))\n"; count.quays += 1; if new.count == 5 { count.moved += 1; if !c.0.isEmpty { count.both += 1 } } }
            count.all += 1
        } }
    }
    try out.write(toFile: args[2], atomically: true, encoding: .utf8)
    print("HASH", count, towns.map { "\($0.name) \($0.keys.count)" })
    print("HASH", out.split(separator: "\n").count, "tiles, of them swisstopo's own", out.split(separator: "\n").filter { $0.contains("real") }.count)
case "time":
    try say("wave", keys.map { ($0, wave) })
    try say("real", keys.compactMap { k in real(k).map { (k, $0) } })
    let some = along.compactMap { k in real(k).map { (key: k, data: $0) } }
    func hasCuts(_ k: TileKey) -> Bool { !index.changes(in: LandGrid.rect(k), level: Int(k.level)).0.isEmpty }
    try say("quays", some.filter { !hasCuts($0.key) }, false)
    try say("both", some.filter { hasCuts($0.key) })
    for t in towns { try say(t.name, t.keys.compactMap { k in real(k).map { (key: k, data: $0) } }) }
    for (n, d) in [("wave", wave), ("real", real(fullest) ?? wave)] { let t = try time(fullest, d, 11); print("TIME \(n) fullest " + String(format: "%.2f (%.2f to %.2f ms; %.2f to find, %.2f to apply)", t.y / t.x, t.x, t.y, t.z, t.w)) }
case "one":
    // one <level-x-y> <rounds> <wave or real>: only the cutting
    let p = args[2].split(separator: "-").map { Int($0)! }, k = TileKey(p[0], p[1], p[2]), blob = try LandMesh(QuantizedMesh(args[4] == "real" ? real(k)! : wave), k).blob(), c = index.changes(in: LandGrid.rect(k), level: p[0])
    var n = 0, u = rusage()
    getrusage(0, &u)
    let was = u.ru_minflt
    for _ in 0..<Int(args[3])! { n += LandCut.apply(c.0, tubes: c.1, shores: quays(k), to: blob, k).bytes }
    getrusage(0, &u)
    print("ONE", n, c.0.count, "cuts", u.ru_minflt - was, "minflt")
case "ring":
    // a landmark's ground of so many corners over the ways of the fullest tiles; and heights that are no number
    for n in [8, 32, 33, 60, 300] {
        var out: [UInt64] = [], best = [Double](), with = 0
        for f in [(46.7632, 8.6594), (46.6655, 8.588), (47.3925, 8.5405), (46.0707, 6.9492)] { for l in [14, 16] {
            let at = CLLocationCoordinate2D(latitude: f.0, longitude: f.1), near = index.file.fronts.min { abs($0.place.latitude - f.0) + abs($0.place.longitude - f.1) < abs($1.place.latitude - f.0) + abs($1.place.longitude - f.1) }!
            let k = LandGrid.key(l, near.place), c = index.changes(in: LandGrid.rect(k), level: l), frame = LocalFrame(near.place), sea = Double(near.sea); _ = at
            let ground = LandCut(most: sea + 12, least: sea - 6, frame, (0..<n).map { let a = Double($0) / Double(n) * 2 * .pi, r = 55 + 9 * sin(a * 7) + 2 * cos(a * 31); return SIMD2(r * cos(a), r * sin(a)) })!
            for (m, d) in [("wave", wave), ("steps", steps)] {
                let blob = try LandMesh(QuantizedMesh(d), k).blob(); var t = Double.infinity, h = ""
                for i in 0..<41 { let a = now(); let new = LandCut.apply(c.0 + [ground], tubes: c.1, to: blob, k); t = min(t, Double(now() - a) / 1e6); if i == 0 { h = hash(new.data) } }
                best.append(t); with += c.0.count; out.append(UInt64(h, radix: 16)!)
            }
        } }
        print("RING \(n) corners, \(with) cuts: " + String(format: "%.3f ms to apply on average, at most %.3f", best.reduce(0, +) / Double(best.count), best.max()!), String(out.reduce(0) { ($0 ^ $1) &* 1099511628211 }, radix: 16))
    }
    for v in [Double.nan, .infinity, -.infinity] {
        let k = LandGrid.key(14, index.file.fronts[0].place), frame = LocalFrame(index.file.fronts[0].place), blob = try LandMesh(QuantizedMesh(wave), k).blob()
        for (m, l) in [(v, nil), (nil, v)] as [(Double?, Double?)] {
            guard v.isNaN || (m ?? 1) > 0 && (l ?? -1) < 0, let c = LandCut(most: m, least: l, frame, [SIMD2(-40, -30), SIMD2(50, -30), SIMD2(50, 40), SIMD2(-40, 40)]) else { continue }
            print("RING \(v)", m == nil ? "least" : "most", hash(LandCut.apply([c], to: blob, k).data))
        }
    }
default: break
}
