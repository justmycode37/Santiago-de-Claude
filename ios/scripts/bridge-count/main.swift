import CoreLocation
import Foundation
import simd
let f = BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!
let i = BridgeIndex(f)
for (name, lat, lon) in [("Zürich", 47.3787, 8.5390), ("Bern", 46.9489, 7.4391), ("Basel", 47.5474, 7.5896)] {
    let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
    var jobs: [(TileKey, Bool, Double)] = [], all = 0, bytes = 0
    for (k, c) in i.cells {
        let dx = max(0, max(c.rect.west - at.x, at.x - c.rect.east)) / at.metre, dy = max(0, max(c.rect.north - at.y, at.y - c.rect.south)) / at.metre, away = (dx * dx + dy * dy).squareRoot()
        for isLong in [true, false] where away < (isLong ? 6000 : 1500) { jobs.append((k, isLong, c.low - 6)) }
    }
    #if TALLY
    tally = [:]
    #endif
    var best = Double.infinity
    for _ in 0..<7 {
        all = 0; bytes = 0
        let t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for (k, l, low) in jobs { let m = BridgeMesh(i, k, isLong: l) { _, _ in low }; all += m.indices.count / 3; bytes += m.vertices.count * 16 + m.indices.count * 4 }
        best = min(best, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t) / 1e6)
        #if TALLY
        break
        #endif
    }
    print("\(name): \(jobs.count) meshes, \(all) triangles, \(bytes >> 10) KB, best \(String(format: "%.1f", best)) ms")
    #if TALLY
    for (n, k) in tally.sorted(by: { $0.value.ns > $1.value.ns }) { print("   \(n): \(k.n) triangles, \(k.ns / 1000) us") }
    #endif
}
