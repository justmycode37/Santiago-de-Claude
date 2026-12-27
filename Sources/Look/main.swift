import CoreLocation
import Foundation
import simd
@testable import Santiago
let index = TunnelIndex(TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!)

let bridges = BridgeIndex(BridgeFile(try Data(contentsOf: URL(fileURLWithPath: "data/bridges.bin")))!)

/// Land: x, y, z, lean x, lean y, wall, class (0 drawn, 1 hidden step, 2 skirt, 3 lid). Fronts: x, y, z, normal, tone, high, face or beside/edge (3).
func dump(_ name: String, _ lat: Double, _ lon: Double) throws {
    let middle = CLLocationCoordinate2D(latitude: lat, longitude: lon), own = LocalFrame(middle), k = LandGrid.key(18, middle)
    var land: [Float] = [], above: [Float] = [], front: [Float] = [], sheets: [LandSheet] = [], decks: [Float] = []
    for i in -3...3 { for j in -2...2 {
        let q = TileKey(18, Int(k.x) + i, Int(k.y) + j), r = LandGrid.rect(q)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/18-\(q.x)-\(q.y).terrain")) else { print("no tile \(q)"); continue }
        let c = index.changes(in: r, level: 18), mesh = LandMesh(LandCut.apply(c.cuts, tubes: c.tubes, to: try LandMesh(QuantizedMesh(data), q).blob(), q))!
        let blob = LandCut.apply(c.cuts, tubes: c.tubes, to: try LandMesh(QuantizedMesh(data), q).blob(), q), up = LandGrid.parent(q), ur = LandGrid.rect(up), uc = index.changes(in: ur, level: 17)
        var coarse: LandSheet?
        if let d = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/17-\(up.x)-\(up.y).terrain")) { coarse = LandSheet(up, LandCut.apply(uc.cuts, tubes: uc.tubes, to: try LandMesh(QuantizedMesh(d), up).blob(), up)) } else { print("no tile \(up)") }
        let sheet = LandSheet(q, blob)!; sheets.append(sheet)
        let written = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
        _ = sheet.write(to: written, above: coarse)
        let skirt = Int(mesh.parts[16].first), lid = mesh.lids.lowerBound
        for t in 0..<mesh.triangles.count {
            let p = mesh.points[Int(mesh.triangles[t])], x = r.west + Double(p.x & 0x7fff) / 32767 * r.width, y = r.north + Double(p.y & 0x7fff) / 32767 * r.height
            land += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), mesh.low + Float(p.h) / 65535 * mesh.range, Float(p.lean.x) / 127, Float(p.lean.y) / 127, Float(p.wall), t < mesh.drawn ? 0 : t < skirt ? 1 : t < lid ? 2 : 3, Float(p.x & LandMesh.hang != 0 ? 1 : 0)]
            let w = written[Int(mesh.triangles[t])]
            above += [Float(w.step), Float(w.leanAbove.x) / 127, Float(w.leanAbove.y) / 127, Float((Int(w.leanAbove.x) & 1) * 2 + (Int(w.leanAbove.y) & 1))]
            // (as it was: the coarser tile just at the spot)
            let was = coarse?.spot(mercator: x, y); above += [was?.lean.x ?? 0, was?.lean.y ?? 0]
        }
    } }
    let n = Double(1 << 13), cx = Int(LocalFrame.x(lon) * n), cy = Int(LocalFrame.y(lat) * n)
    for i in -1...1 { for j in -1...1 {
        let q = TileKey(13, cx + i, cy + j)
        guard index.cells[q] != nil else { continue }
        let mesh = TunnelMesh(index, q)
        for i in mesh.indices {
            let v = mesh.vertices[Int(i)], x = mesh.frame.x + Double(v.x) * mesh.step * mesh.frame.metre, y = mesh.frame.y - Double(v.y) * mesh.step * mesh.frame.metre, f = v.face
            let isLining = v.tone & 15 == TunnelMesh.lining
            front += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), Float(mesh.base + Double(v.z) * mesh.step), Float(v.nx) / 127, Float(v.ny) / 127, Float(v.nz) / 127, Float(v.tone), Float(v.high) / 10,
                      isLining ? Float(f.x / 127) : Float(v.beside) / 100, isLining ? Float(f.y / 127) : Float(v.edge) / 100, isLining ? Float(f.z / 127) : 0]
        }
    } }
    let reader = BridgeLand(sheets).reader(), level = BridgeIndex.level, m = Double(1 << level), bx = Int(LocalFrame.x(lon) * m), by = Int(LocalFrame.y(lat) * m)
    for i in -1...1 { for j in -1...1 { for isLong in [true, false] {
        let q = TileKey(level, bx + i, by + j)
        guard bridges.cells[q] != nil else { continue }
        let mesh = BridgeMesh(bridges, q, isLong: isLong, tunnels: index, rough: { _, _ in nil }, land: reader)
        for l in BridgeMesh.Layer.allCases { for n in mesh.part(l) {
            let v = mesh.vertices[Int(mesh.indices[n])], x = mesh.frame.x + Double(v.x) * mesh.step * mesh.frame.metre, y = mesh.frame.y - Double(v.y) * mesh.step * mesh.frame.metre
            decks += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), Float(mesh.base + Double(v.z) * mesh.step), Float(v.nx) / 127, Float(v.ny) / 127, Float(v.nz) / 127, Float(Int(v.tone) + 32), Float(l.rawValue), Float(v.high), 0, 0]
        } }
    } } }
    try decks.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-decks.bin")) }
    try land.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-land.bin")) }
    try above.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-above.bin")) }
    try front.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-front.bin")) }
    print("\(name): \(land.count / 24) triangles of land, \(front.count / 33) of fronts, \(decks.count / 33) of bridges")
}
try FileManager.default.createDirectory(atPath: "out", withIntermediateDirectories: true)
for l in try String(contentsOfFile: "data/places.txt", encoding: .utf8).split(separator: "\n") {
    let w = l.split(separator: " "); try dump(String(w[0]), Double(w[1])!, Double(w[2])!)
}
