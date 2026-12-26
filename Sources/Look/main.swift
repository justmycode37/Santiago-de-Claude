import CoreLocation
import Foundation
import simd
@testable import Old
@testable import Santiago
let new = Santiago.TunnelIndex(Santiago.TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!), old = Old.TunnelIndex(Old.TunnelFile(try Data(contentsOf: URL(fileURLWithPath: "data/tunnels.bin")))!)

func dumpSantiago(_ index: Santiago.TunnelIndex, _ name: String, _ lat: Double, _ lon: Double) throws {
    let middle = CLLocationCoordinate2D(latitude: lat, longitude: lon), own = Santiago.LocalFrame(middle), k = Santiago.LandGrid.key(17, middle)
    var land: [Float] = [], front: [Float] = []
    for i in -1...1 { for j in -1...1 {
        let q = Santiago.TileKey(17, Int(k.x) + i, Int(k.y) + j), r = Santiago.LandGrid.rect(q)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/17-\(q.x)-\(q.y).terrain")) else { continue }
        let c = index.changes(in: r, level: 17), mesh = Santiago.LandMesh(Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: try Santiago.LandMesh(Santiago.QuantizedMesh(data), q).blob(), q))!
        for t in 0..<mesh.drawn {
            let p = mesh.points[Int(mesh.triangles[t])], x = r.west + Double(p.x & 0x7fff) / 32767 * r.width, y = r.north + Double(p.y) / 32767 * r.height
            land += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), mesh.low + Float(p.h) / 65535 * mesh.range, Float(p.lean.x) / 127, Float(p.lean.y) / 127]
        }
    } }
    let n = Double(1 << 13), cx = Int(Santiago.LocalFrame.x(lon) * n), cy = Int(Santiago.LocalFrame.y(lat) * n)
    for i in -1...1 { for j in -1...1 {
        let q = Santiago.TileKey(13, cx + i, cy + j)
        guard index.cells[q] != nil else { continue }
        let mesh = Santiago.TunnelMesh(index, q)
        for i in mesh.indices {
            let v = mesh.vertices[Int(i)], x = mesh.frame.x + Double(v.x) * mesh.step * mesh.frame.metre, y = mesh.frame.y - Double(v.y) * mesh.step * mesh.frame.metre
            front += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), Float(mesh.base + Double(v.z) * mesh.step), Float(v.nx) / 127, Float(v.ny) / 127, Float(v.nz) / 127, Float(v.tone), Float(v.high) / 10]
        }
    } }
    try land.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-Santiago-land.bin")) }
    try front.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-Santiago-front.bin")) }
    print("Santiago \(name): \(land.count / 15) triangles of land, \(front.count / 24) of fronts")
}

func dumpRaw(_ index: Santiago.TunnelIndex, _ name: String, _ lat: Double, _ lon: Double) throws {
    let middle = CLLocationCoordinate2D(latitude: lat, longitude: lon), own = Santiago.LocalFrame(middle), k = Santiago.LandGrid.key(17, middle)
    var land: [Float] = [], front: [Float] = []
    for i in -1...1 { for j in -1...1 {
        let q = Santiago.TileKey(17, Int(k.x) + i, Int(k.y) + j), r = Santiago.LandGrid.rect(q)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/17-\(q.x)-\(q.y).terrain")) else { continue }
        let c = (cuts: [Santiago.LandCut](), tubes: [[SIMD2<Double>]]()), mesh = Santiago.LandMesh(Santiago.LandCut.apply(c.cuts, tubes: c.tubes, to: try Santiago.LandMesh(Santiago.QuantizedMesh(data), q).blob(), q))!
        for t in 0..<mesh.drawn {
            let p = mesh.points[Int(mesh.triangles[t])], x = r.west + Double(p.x & 0x7fff) / 32767 * r.width, y = r.north + Double(p.y) / 32767 * r.height
            land += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), mesh.low + Float(p.h) / 65535 * mesh.range, Float(p.lean.x) / 127, Float(p.lean.y) / 127]
        }
    } }
    try land.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-Raw-land.bin")) }
}

func dumpOld(_ index: Old.TunnelIndex, _ name: String, _ lat: Double, _ lon: Double) throws {
    let middle = CLLocationCoordinate2D(latitude: lat, longitude: lon), own = Old.LocalFrame(middle), k = Old.LandGrid.key(17, middle)
    var land: [Float] = [], front: [Float] = []
    for i in -1...1 { for j in -1...1 {
        let q = Old.TileKey(17, Int(k.x) + i, Int(k.y) + j), r = Old.LandGrid.rect(q)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "data/tiles/17-\(q.x)-\(q.y).terrain")) else { continue }
        let c = index.changes(in: r, level: 17), mesh = Old.LandMesh(Old.LandCut.apply(c.cuts, tubes: c.tubes, to: try Old.LandMesh(Old.QuantizedMesh(data), q).blob(), q))!
        for t in 0..<mesh.drawn {
            let p = mesh.points[Int(mesh.triangles[t])], x = r.west + Double(p.x & 0x7fff) / 32767 * r.width, y = r.north + Double(p.y) / 32767 * r.height
            land += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), mesh.low + Float(p.h) / 65535 * mesh.range, Float(p.lean.x) / 127, Float(p.lean.y) / 127]
        }
    } }
    let n = Double(1 << 13), cx = Int(Old.LocalFrame.x(lon) * n), cy = Int(Old.LocalFrame.y(lat) * n)
    for i in -1...1 { for j in -1...1 {
        let q = Old.TileKey(13, cx + i, cy + j)
        guard index.cells[q] != nil else { continue }
        let mesh = Old.TunnelMesh(index, q)
        for i in mesh.indices {
            let v = mesh.vertices[Int(i)], x = mesh.frame.x + Double(v.x) * mesh.step * mesh.frame.metre, y = mesh.frame.y - Double(v.y) * mesh.step * mesh.frame.metre
            front += [Float((x - own.x) / own.metre), Float((own.y - y) / own.metre), Float(mesh.base + Double(v.z) * mesh.step), Float(v.nx) / 127, Float(v.ny) / 127, Float(v.nz) / 127, Float(v.tone), Float(v.high) / 10]
        }
    } }
    try land.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-Old-land.bin")) }
    try front.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "out/\(name)-Old-front.bin")) }
    print("Old \(name): \(land.count / 15) triangles of land, \(front.count / 24) of fronts")
}

try FileManager.default.createDirectory(atPath: "out", withIntermediateDirectories: true)
for (name, lat, lon) in [("gubrist", 47.41581, 8.44220), ("stadelhofen", 47.36759, 8.54769), ("axen", 46.95771, 8.61624)] { try dumpSantiago(new, name, lat, lon); try dumpRaw(new, name, lat, lon); try dumpOld(old, name, lat, lon) }
