// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The mouths of tunnels: their file, the land that opens for them, and what is built of them.
struct TunnelTests {
    static let whole: TunnelIndex? = (try? RepoFiles.data("ios/Santiago/Resources/Data/Map/tunnels.bin")).flatMap(TunnelFile.init).map(TunnelIndex.init)


    @Test func probeTime() throws {
        let index = try #require(Self.whole), data = LandTests.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
        func time(_ key: TileKey, _ rounds: Int) throws -> SIMD3<Double> {
            let r = LandGrid.rect(key)
            var best = SIMD3<Double>(repeating: .infinity)
            for _ in 0..<rounds { for isCut in [false, true] {
                let a = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), blob = try LandMesh(QuantizedMesh(data), key).blob(), b = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let c = isCut ? index.changes(in: r, level: Int(key.level)) : ([], []), d = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let sheet = try #require(LandSheet(key, LandCut.apply(c.0, tubes: c.1, to: blob, key))), e = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                #expect(sheet.corners > 0 && b >= a)
                if isCut { best.y = min(best.y, Double(e - a) / 1e6); best.z = min(best.z, Double(d - b) / 1e6) } else { best.x = min(best.x, Double(e - a) / 1e6) }
            } }
            return best
        }
        var keys: [TileKey] = [], seen = Set<TileKey>()
        for (n, i) in stride(from: 0, to: index.file.fronts.count, by: 12).enumerated() { let k = LandGrid.key(14 + n % 4, index.file.fronts[i].place); if seen.insert(k).inserted { keys.append(k) } }
        let all = try keys.map { (key: $0, t: try time($0, 3)) }
        var line = ""
        for level in 14...17 { let some = all.filter { Int($0.key.level) == level }.map(\.t), x = some.reduce(SIMD3<Double>.zero, +) / Double(some.count); line += String(format: "; level %d: %d tiles, %.2f ms, %.2f with, %.2f of it to find the cuts", level, some.count, x.x, x.y, x.z) }
        let sum = all.reduce(SIMD3<Double>.zero) { $0 + $1.t }, worst = try all.sorted { $0.t.y / $0.t.x > $1.t.y / $1.t.x }.prefix(12).map { (key: $0.key, t: try time($0.key, 9)) }.sorted { $0.t.y / $0.t.x > $1.t.y / $1.t.x }
        print(String(format: "tunnels: time %d tiles, %.3f times on average", all.count, sum.y / sum.x) + line)
        print("tunnels: worst " + worst.prefix(6).map { String(format: "%.2f (%.2f to %.2f ms, %.2f to find, %d/%d/%d)", $0.t.y / $0.t.x, $0.t.x, $0.t.y, $0.t.z, Int($0.key.level), Int($0.key.x), Int($0.key.y)) }.joined(separator: ", "))
        let full = try time(LandGrid.key(14, CLLocationCoordinate2D(latitude: 46.7632, longitude: 8.6594)), 9)
        print(String(format: "tunnels: fullest %.2f (%.2f to %.2f ms, %.2f to find)", full.y / full.x, full.x, full.y, full.z))
    }
}
