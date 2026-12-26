import CoreLocation
import Foundation
import simd
@testable import Old
@testable import Santiago

func now() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) * 1e3 + Double(t.tv_nsec) / 1e6 }
let new = Santiago.TunnelIndex(Santiago.TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!), old = Old.TunnelIndex(Old.TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/old.bin")))!)

// The fullest, again and again, for the profile.
if ProcessInfo.processInfo.environment["PROFILE_ONLY"] != nil {
    let data = LandTests.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
    let k = Santiago.LandGrid.key(17, CLLocationCoordinate2D(latitude: 46.7159, longitude: 8.6140)), r = Santiago.LandGrid.rect(k), blob = try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob()
    for _ in 0..<40 { let c = new.changes(in: r, level: 17); _ = Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: blob, k) }
    exit(0)
}

// The land after the cuts: the same as before?
var asked = 0, other = 0, far = 0, most = 0.0, tiles = 0, triangles = (0, 0), hidden = (0, 0), skirts = 0.0
for i in stride(from: 0, to: new.file.fronts.count, by: CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1])! : 40) {
    let f = new.file.fronts[i], g = old.file.fronts[i]
    guard f.at == g.at, f.top == g.top, f.left == g.left, f.rightEnd == g.rightEnd else { continue }
    for level in [14, 16, 17] {
        let k = Santiago.LandGrid.key(level, f.place), r = Santiago.LandGrid.rect(k), q = Old.TileKey(level, Int(k.x), Int(k.y)), o = Old.LandGrid.rect(q), own = Santiago.LocalFrame(f.place)
        let data = LandTests.tile(48, low: Float(f.sea - 80), high: Float(f.sea + 200), normals: true) { x, y in
            let m = SIMD2(r.west + x * r.width - own.x, own.y - r.south + y * r.height) / own.metre, w = simd_dot(m, f.inward)
            return f.sea + (w < 0.5 ? max(-70, w * 0.02) : min(190, f.top + 0.3 + (w - 0.5) * 0.6))
        }
        let c = new.changes(in: r, level: level), a = Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob(), k)
        let b = Old.LandCut.apply(old.cuts(in: o, level: level), tubes: old.tubes(in: o, level: level), to: try Old.LandMesh(Old.QuantizedMesh(data), q).blob(), q)
        let ma = Santiago.LandMesh(a)!, mb = Old.LandMesh(b)!, sa = Santiago.LandSheet(k, a)!, sb = Old.LandSheet(q, b)!
        tiles += 1
        triangles = (triangles.0 + ma.drawn / 3, triangles.1 + mb.drawn / 3)
        hidden = (hidden.0 + Int(ma.parts[16].first) - ma.drawn, hidden.1 + Int(mb.parts[16].first) - mb.drawn)
        skirts = max(skirts, abs(Double(ma.parts[16].count) - Double(mb.parts[16].count)))
        for y in 0..<60 { for x in 0..<60 {
            let u = (Double(x) + 0.37) / 60, v = (Double(y) + 0.61) / 60, d = Double(abs(sa.spot(u, v)!.height - sb.spot(u, v)!.height))
            asked += 1; if d > 0.05 { other += 1 }; if d > 0.11 { far += 1 }; if d > most { most = d; print("  so far at most \(d) m at \(k.level) \(k.x) \(k.y) \(u) \(v)") }
        } }
    }
}
print("\(tiles) tiles: \(other) of \(asked) heights are more than 5 cm other than before, \(far) more than 11 cm, at most \(most) m; triangles \(triangles), corners left out \(hidden), skirts at most \(skirts) corners other")

/// How much longer all tiles with cuts take at their first opening than without: every so many of them.
if CommandLine.arguments.count > 2 {
    var keys: [Santiago.TileKey: Int] = [:]
    for f in new.file.fronts { for level in 14...17 { keys[Santiago.LandGrid.key(level, f.place)] = level } }
    let data = LandTests.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
    var all: [Int: [(ratio: Double, cuts: Int)]] = [:], full: [(Double, String)] = []
    for (n, (k, level)) in keys.sorted(by: { ($0.value, $0.key.x, $0.key.y) < ($1.value, $1.key.x, $1.key.y) }).enumerated() where n % 12 == 0 {
        let r = Santiago.LandGrid.rect(k)
        var a = Double.infinity, b = a, cuts = 0
        for _ in 0..<6 {
            var t = now(); _ = Santiago.LandSheet(k, try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob()); a = min(a, now() - t)
            t = now(); let blob = try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob(), c = new.changes(in: r, level: level); _ = Santiago.LandSheet(k, Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: blob, k)); b = min(b, now() - t)
            cuts = c.cuts.count
        }
        let c = new.changes(in: r, level: level).cuts, was = old.cuts(in: Old.LandGrid.rect(Old.TileKey(level, Int(k.x), Int(k.y))), level: level).count
        let raw = try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob(), mesh = Santiago.LandMesh(raw)!
        var steps: [String] = [], counts = [mesh.drawn / 3]
        if b / a > 1.7 { for i in c.indices { let d = Santiago.LandMesh(Santiago.LandCut.apply(Array(c[...i]), to: raw, k))!; counts.append(Int(d.parts[16].first) / 3); let s = c[i].rect; steps.append("\(c[i].inner.count)c \(Int(s.width * 4e7 * 0.69))x\(Int(s.height * 4e7 * 0.69)) +\(counts[i + 1] - counts[i])") } }
        full.append((b / a, "level \(level) at \(String(format: "%.4f %.4f", atan(sinh(.pi * (1 - r.north - r.south))) * 180 / .pi, (r.west + r.east) * 180 - 180)): \(String(format: "%.2f", a)) → \(String(format: "%.2f", b)) ms, \(was) → \(c.count) cuts: \(c.filter { $0.least != nil }.count) behind and over, \(c.filter { $0.most != nil && !$0.mouth.isEmpty }.count) ways in, \(c.filter { $0.most != nil && $0.mouth.isEmpty }.count) pieces of galleries and tubes; triangles \(counts[0]) → \(counts.last!): \(steps.joined(separator: ", "))"))
        all[level, default: []].append((b / a, cuts))
    }
    for f in full.sorted(by: { $0.0 > $1.0 }).prefix(8) { print("tiles: \(String(format: "%.2f", f.0)) times, \(f.1)") }
    for (level, v) in all.sorted(by: { $0.key < $1.key }) {
        let r = v.map(\.ratio).sorted(), c = v.map(\.cuts).sorted()
        print("tiles: level \(level), \(r.filter { $0 > 1.3 }.count) over 1.3, \(String(format: "%.3f", r.reduce(0, +) / Double(r.count))) on average, \(v.count) of them with \(c[c.count / 2]) cuts in the middle and up to \(c[c.count - 1]): \(String(format: "%.2f in the middle, %.2f at nine of ten, %.2f at most", r[r.count / 2], r[r.count * 9 / 10], r[r.count - 1])) times")
    }
}

// How long a tile takes from its bytes to its heights, and from the disk.
for (name, level, lat, lon) in [("Erstfeld to Amsteg", 14, 46.7632, 8.6594), ("Zürich, Milchbuck", 14, 47.3925, 8.5405), ("Zürich, main station", 15, 47.3780, 8.5360), ("Göschenen", 15, 46.6665, 8.5890), ("Göschenen", 17, 46.6717, 8.5924), ("Bern", 16, 46.9490, 7.4370)] {
    let k = Santiago.LandGrid.key(level, CLLocationCoordinate2D(latitude: lat, longitude: lon)), r = Santiago.LandGrid.rect(k), q = Old.TileKey(level, Int(k.x), Int(k.y)), o = Old.LandGrid.rect(q)
    let data = LandTests.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
    func least(_ n: Int = 40, _ some: () throws -> Void) rethrows -> Double { var t = Double.infinity; for _ in 0..<n { let a = now(); try some(); t = min(t, now() - a) }; return t }
    let blob = try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob(), was = try Old.LandMesh(Old.QuantizedMesh(data), q).blob()
    let decode = try least { _ = try Santiago.LandMesh(Santiago.QuantizedMesh(data), k).blob() }, sheet = least { _ = Santiago.LandSheet(k, blob) }
    let before = least { _ = Old.LandCut.apply(old.cuts(in: o, level: level), tubes: old.tubes(in: o, level: level), to: was, q) }
    let find = least { _ = new.changes(in: r, level: level) }, after = least { let c = new.changes(in: r, level: level); _ = Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: blob, k) }
    let c = new.changes(in: r, level: level), cut = Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: blob, k), read = least { _ = Santiago.LandMesh(blob) }, write = try least { _ = try Santiago.LandMesh(blob)!.blob() }
    let more = least { _ = Santiago.LandSheet(k, cut) }
    func n(_ v: Double) -> String { String(format: "%.2f", v) }
    print("\(name), level \(level), \(c.cuts.count) cuts: decode \(n(decode)) + heights \(n(sheet)) ms; cut before \(n(before)), now \(n(after)) (of it finding \(n(find)), reading \(n(read)), reading and writing \(n(write))), heights then \(n(more)); first opening \(n((decode + sheet + before) / (decode + sheet))) → \(n((decode + more + after) / (decode + sheet))), from the disk \(n((sheet + before) / sheet)) → \(n((more + after) / sheet)) times")
}
