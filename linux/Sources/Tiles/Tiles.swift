import CoreLocation
import Foundation
import simd
@testable import Santiago
/// The land's tiles on the disk, opened at the tunnels' mouths as the app does.
public nonisolated final class Tiles: @unchecked Sendable {
    var sheets: [TileKey: LandSheet] = [:]
    let level: Int
    public init(_ folder: String, _ level: Int, _ tunnels: String) {
        self.level = level
        let index = TunnelIndex(TunnelFile(try! Data(contentsOf: URL(fileURLWithPath: tunnels)))!), lock = NSLock()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("\(level)-") }
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            let a = names[i].split(separator: ".")[0].split(separator: "-").map { Int($0)! }, k = TileKey(a[0], a[1], a[2])
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: folder + "/" + names[i])), let m = try? LandMesh(QuantizedMesh(d), k).blob() else { return }
            let c = index.changes(in: LandGrid.rect(k), level: level)
            guard let s = LandSheet(k, LandCut.apply(c.cuts, tubes: c.tubes, to: m, k)) else { return }
            lock.withLock { sheets[k] = s }
        }
        print("\(sheets.count) of \(names.count) tiles")
    }
    /// Metres the land may be off there.
    public func off(_ x: Double, _ y: Double) -> Double? {
        let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: x * 360 - 180))
        return sheets[k] == nil ? nil : LandGrid.nominal(level) * LandTree.share
    }
    /// Metres above the sea, at a place of Mercator's square.
    public func height(_ x: Double, _ y: Double) -> Double? {
        let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: x * 360 - 180))
        return sheets[k]?.spot(mercator: x, y).map { Double($0.height) }
    }
}
