import CoreLocation
import Foundation
import simd
let f = BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!
let i = BridgeIndex(f)
func time(_ body: () -> Void) -> Double {
    var best = Double.infinity
    #if TALLY
    let n = 1
    #else
    let n = 9
    #endif
    for _ in 0..<n { let t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); body(); best = min(best, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t) / 1e6) }
    return best
}
for (name, lat, lon) in [("Zürich", 47.3787, 8.5390), ("Bern", 46.9489, 7.4391), ("Basel", 47.5474, 7.5896)] {
    let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
    var jobs: [(TileKey, Bool, Double, Double)] = []
    for (k, c) in i.cells {
        let dx = max(0, max(c.rect.west - at.x, at.x - c.rect.east)) / at.metre, dy = max(0, max(c.rect.north - at.y, at.y - c.rect.south)) / at.metre, away = (dx * dx + dy * dy).squareRoot()
        for isLong in [true, false] where away < (isLong ? 6000 : 1500) { jobs.append((k, isLong, c.low - 6, away)) }
    }
    // Near ones, all with all of it; those further away; all as the app has them.
    for (what, from, to) in [("near", -1.0, 2300.0), ("far", 2300, 1e9), ("all", -1, 1e9)] {
        #if TALLY
        tally = [:]
        #endif
        var all = 0, bytes = 0, asked = 0, n = 0
        let ms = time {
            (all, bytes, asked, n) = (0, 0, 0, 0)
            for (k, l, low, away) in jobs where away >= from && away < to {
                #if OLD
                let m = BridgeMesh(i, k, isLong: l) { _, _ in asked += 1; return low }
                #else
                let m = BridgeMesh(i, k, isLong: l, isWhole: away < 2300) { _, _ in asked += 1; return low }
                #endif
                n += 1; all += m.indices.count / 3; bytes += m.vertices.count * 16 + m.indices.count * 4
            }
        }
        print("\(name) \(what): \(n) meshes, \(all) triangles, \(bytes >> 10) KB, land asked \(asked) times, best \(String(format: "%.1f", ms)) ms")
        #if TALLY
        for (n, k) in tally.sorted(by: { $0.value.ns > $1.value.ns }) { print("   \(n): \(k.n) triangles, \(k.ns / 1000) us") }
        #endif
    }
}
