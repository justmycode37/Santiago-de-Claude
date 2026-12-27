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

// wallkeys <part> <parts> <level or 0: those of the time> | walls …
let file = index.file, part = Int(args[2])!, parts = Int(args[3])!, level = Int(args[4])!
func at(_ p: SIMD2<Double>) -> TileKey { LandGrid.key(level, CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * p.y))) * 180 / .pi, longitude: p.x * 360 - 180)) }
var mine = level == 0 ? (part == 0 ? keys : []) : Array(Set(file.fronts.filter { Int(($0.place.longitude * 200).rounded(.down)) % parts == part }.flatMap { f -> [TileKey] in
    let own = LocalFrame(f.place)
    return [(0.0, 0.0), (12, 12), (12, -12), (-12, 12), (-12, -12)].map { at(SIMD2(own.x + $0.0 * own.metre, own.y + $0.1 * own.metre)) }
}))
mine.sort { ($0.level, $0.x, $0.y) < ($1.level, $1.x, $1.y) }
if args[1] == "wallkeys" { for k in mine { print(k.level, k.x, k.y) }; exit(0) }
var steep = 0
for k in mine {
    guard let d = real(k) else { continue }
    let c = index.changes(in: LandGrid.rect(k), level: Int(k.level))
    _ = LandCut.apply(c.0, tubes: c.1, to: try LandMesh(QuantizedMesh(d), k).blob(), k)
}
// The front each is nearest to, and where that is from it: so far in, so far beside its nearest opening's edge.
struct Place { let front: Int, inside: Double, beside: Double, f: Found }
let cells = Dictionary(grouping: file.fronts.indices) { SIMD2<Int>(Int(LocalFrame(file.fronts[$0].place).x * 200_000), Int(LocalFrame(file.fronts[$0].place).y * 200_000)) }
let all: [Place] = found.compactMap { x in
    let c = SIMD2(Int(x.at.x * 200_000), Int(x.at.y * 200_000))
    var best: Place?, away = Double.infinity
    for dx in -1...1 { for dy in -1...1 { for n in cells[SIMD2(c.x + dx, c.y + dy)] ?? [] {
        let f = file.fronts[n], own = LocalFrame(f.place), p = SIMD2((x.at.x - own.x) / own.metre, (own.y - x.at.y) / own.metre)
        for m in file.holes[f.holes].compactMap({ TunnelMouth(file, f, $0) }) {
            let v = simd_dot(p, f.right), u = simd_dot(p, f.inward), d = simd_length(SIMD2(u, max(0, abs(v - m.middle) - m.half)))
            if d < away { away = d; best = Place(front: n, inside: u, beside: abs(v - m.middle) - m.half, f: x) }
        }
    } } }
    return best
}
let (near, far) = (all.filter { $0.inside > -2.5 && $0.beside < 0.6 }, all.filter { !($0.inside > -2.5 && $0.beside < 0.6) })
func sum(_ a: [Place]) -> String { String(format: "%d pieces, %.1f m2, with the foot lit %d", a.count, a.reduce(0) { $0 + $1.f.area }, a.filter(\.f.isLow).count) }
print("WALLS level", level, "tiles", mine.count, "| before the mouths:", sum(near), "| elsewhere:", sum(far))
let by = Dictionary(grouping: far, by: \.front).mapValues { $0.reduce(0) { $0 + $1.f.area } }.sorted { $0.value > $1.value }
for (n, area) in by.prefix(12) {
    let a = far.filter { $0.front == n }.max { $0.f.area < $1.f.area }!, f = file.fronts[n], lat = atan(sinh(.pi * (1 - 2 * a.f.at.y))) * 180 / .pi
    print(String(format: "WALL %.1f m2 front %d at %.6f %.6f, %d pieces, the largest %.1f high, foot %.1f over the way, %.1f in, %.1f beside, tile %d/%d/%d, front %.6f %.6f", area, n, lat, a.f.at.x * 360 - 180, far.filter { $0.front == n }.count, a.f.rise, a.f.foot - f.sea, a.inside, a.beside, Int(a.f.key.level), Int(a.f.key.x), Int(a.f.key.y), f.place.latitude, f.place.longitude))
}
