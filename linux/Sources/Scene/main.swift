import CoreLocation
import Foundation
import simd
import Tiles
@testable import Santiago
// Scene: what stands within 90 m of each place of data/places.txt, as triangles: x, y, z, kind (0 land, 1 deck, 2 laid, 3 tunnel), normal, beside, edge, share, tone
let bridges = BridgeIndex(BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: "data/bridges.bin")))!), tunnels = TunnelIndex(TunnelFile(try! Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!), tiles = Tiles("data/tiles", 18, "data/tunnels.bin")
for l in try String(contentsOfFile: "data/places.txt", encoding: .utf8).split(separator: "\n") {
    let w = l.split(separator: " "), middle = CLLocationCoordinate2D(latitude: Double(w[1])!, longitude: Double(w[2])!), own = LocalFrame(middle), k = LandGrid.key(18, middle)
    var out: [Float] = []
    func add(_ c: [[Float]]) { if c.contains(where: { abs($0[0]) < 90 && abs($0[1]) < 90 }) { for v in c { out += v } } }
    for i in -3...3 { for j in -3...3 {
        let q = TileKey(18, Int(k.x) + i, Int(k.y) + j), r = LandGrid.rect(q)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/18-\(q.x)-\(q.y).terrain")) else { continue }
        let c = tunnels.changes(in: r, level: 18), mesh = LandMesh(LandCut.apply(c.cuts, tubes: c.tubes, to: try LandMesh(QuantizedMesh(data), q).blob(), q))!
        for t in stride(from: 0, to: mesh.drawn, by: 3) { add((0..<3).map { n in
            let p = mesh.points[Int(mesh.triangles[t + n])], x = r.west + Double(p.x & 0x7fff) / 32767 * r.width, y = r.north + Double(p.y & 0x7fff) / 32767 * r.height
            return [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), mesh.low + Float(p.h) / 65535 * mesh.range, 0, 0, 0, 1, 0, 0, 0, 0]
        }) }
    } }
    let cx = own.x, cy = own.y
    for (key, cell) in bridges.cells where cell.rect.west < cx + 100 * own.metre && cell.rect.east > cx - 100 * own.metre && cell.rect.north < cy + 100 * own.metre && cell.rect.south > cy - 100 * own.metre {
        for isLong in [true, false] {
            let m = BridgeMesh(bridges, key, isLong: isLong, tunnels: tunnels, rough: { x, y in tiles.off(x, y) }) { x, y in tiles.height(x, y) }
            for (layer, kind) in [(BridgeMesh.Layer.solid, Float(1)), (.near, 4), (.laid, 2)] { let l = m.part(layer); for t in stride(from: l.lowerBound, to: l.upperBound, by: 3) { add((0..<3).map { n in
                let v = m.vertices[Int(m.indices[t + n])], x = m.frame.x + Double(v.x) * m.step * m.frame.metre, y = m.frame.y - Double(v.y) * m.step * m.frame.metre
                return [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), Float(m.base + Double(v.z) * m.step), kind, Float(v.nx) / 127, Float(v.ny) / 127, Float(v.nz) / 127, Float(v.beside) / 100, Float(v.edge) / 100, Float(v.high) / 100, Float(v.tone)]
            }) } }
        }
    }
    let n = Double(1 << 13), tx = Int(LocalFrame.x(middle.longitude) * n), ty = Int(LocalFrame.y(middle.latitude) * n)
    for i in -1...1 { for j in -1...1 {
        let q = TileKey(13, tx + i, ty + j)
        guard tunnels.cells[q] != nil else { continue }
        let m = TunnelMesh(tunnels, q)
        for t in stride(from: 0, to: m.indices.count, by: 3) { add((0..<3).map { n in
            let v = m.vertices[Int(m.indices[t + n])], x = m.frame.x + Double(v.x) * m.step * m.frame.metre, y = m.frame.y - Double(v.y) * m.step * m.frame.metre
            return [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), Float(m.base + Double(v.z) * m.step), 3, Float(v.nx) / 127, Float(v.ny) / 127, Float(v.nz) / 127, 0, 0, 0, Float(v.tone)]
        }) }
    } }
    try out.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(w[0]).bin")) }
    print("\(w[0]): \(out.count / 33) triangles, the land \(tiles.height(own.x, own.y) ?? 0) m")
}
