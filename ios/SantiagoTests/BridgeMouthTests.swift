// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The openings of covered bridges: their file, and the faces they are drawn as.
struct BridgeMouthTests {
    static let whole = (try? RepoFiles.data("ios/Santiago/Resources/Data/Map/bridge-mouths.txt")).map { BridgeMouths(String(decoding: $0, as: UTF8.self)) }

    @Test func aLineReadsBack() throws {
        let m = BridgeMouths("7.4282275 46.9733576 486.62 205.5 4.67 2.32,4.20,4.10,1.07 0 4DEC9C32\n8.3108800 47.4727600 359.60 69.0 5.00 4.20 38 77159FC9\n")
        #expect(m.all.count == 2)
        let a = m.all[0], b = m.all[1]
        #expect(a.left == 2.32 && a.peak == 4.2 && a.right == 4.1 && a.apex == 1.07 && a.through == 0 && a.house == 0x4DEC9C32 && a.floor == 486.62 && a.wide == 4.67)
        #expect(b.left == 4.2 && b.peak == 4.2 && b.right == 4.2 && b.apex == 0 && b.through == 38)
        // (69°: to the east, and a little to the north)
        #expect(abs(b.out.x - 0.934) < 0.001 && abs(b.out.y - 0.358) < 0.001)
        #expect(m[BridgeMouths.square(b.place)] == [b] && m[TileKey(BridgeIndex.level, 0, 0)].isEmpty)
    }

    @Test(arguments: ["", "7.4 46.9", "7.4 46.9 486 205 4.6 4.2 0 house", "7.4 460.9 486 205 4.6 4.2 0 4DEC9C32", "7.4 46.9 nan 205 4.6 4.2 0 4DEC9C32", "7.4 46.9 486 205 4.6 4.2,4.3 0 4DEC9C32", "7.4 46.9 486 inf 4.6 4.2 0 4DEC9C32",
                      "7.4 46.9 486 205 0 4.2 0 4DEC9C32", "7.4 46.9 486 205 4.6 400 0 4DEC9C32", "7.4 46.9 486 205 4.6 4,4,4,9 0 4DEC9C32", "7.4 46.9 486 205 4.6 4.2 -3 4DEC9C32"]) func whatCannotBeIsLeftOut(_ line: String) {
        #expect(BridgeMouths(line + "\n8.31088 47.47276 359.60 69.0 5.00 4.20 38 77159FC9").all.count == 1)
    }

    /// The whole country's: nearly every covered bridge has its two ends, and each lies in a square whose bridges are drawn: only those are looked at.
    @Test func theCountrysAreThere() throws {
        let all = try #require(Self.whole).all, bridges = try #require(BridgeTests.whole), houses = Dictionary(grouping: all, by: \.house)
        #expect(all.count > 640 && houses.count > 325, "\(all.count) \(houses.count)")
        #expect(houses.values.filter { $0.count >= 2 }.count > 300)
        #expect(all.filter { bridges.cells[BridgeMouths.square($0.place)] == nil }.map(\.house) == [])
        // (Baden, Thun, Bern, Fribourg, Olten, Aarberg, and in the Emmental)
        for id in [0x77159FC9, 0x7F031E3A, 0x13E52B1D, 0x4DEC9C32, 0x7BD18372, 0x13D7FD8D, 0xBA497FD8, 0x1A394CB4] as [UInt32] {
            let two = try #require(houses[id]), far = two.flatMap { a in two.map { simd_dot(a.out, $0.out) } }.min() ?? 1
            #expect(two.count >= 2 && far < -0.4, "\(String(id, radix: 16)): \(two.count), \(far)")
        }
    }

    /// A landmark stands in place of its houses: an opening would hang before it in the air.
    @Test func noneIsWhereALandmarkStands() throws {
        struct File: Decodable { struct One: Decodable { var replaces: [String]? }; var landmarks: [One] }
        let gone = Set(try JSONDecoder().decode(File.self, from: RepoFiles.data("ios/Santiago/Resources/Landmarks/landmarks.json")).landmarks.flatMap { $0.replaces ?? [] }.compactMap { UInt32($0.dropFirst(3).prefix(8), radix: 16) })
        #expect(gone.count > 250)
        #expect(try #require(Self.whole).all.filter { gone.contains($0.house) || $0.house == 0xFFE549D1 }.map(\.house) == [])
    }

    /// Whatever runs over the bridge runs at an opening's floor, and there is room for it. (Some ways go below their bridge: those run on no deck there.)
    @Test func whatRunsThereGoesIn() throws {
        let all = try #require(Self.whole).all, bridges = try #require(BridgeTests.whole)
        var on = 0, off: [String] = []
        for m in all {
            let frame = LocalFrame(m.place), p = frame.place(m.out * -1.5)
            guard let s = bridges.carries([.roads, .paths, .rails], at: p, toward: m.out) else { continue }
            let up = bridges.height(s, at: p) { _ in nil } - m.floor
            guard abs(up) < 2.5 else { continue }
            on += 1
            if abs(up) > 0.7 { off.append("\(String(m.house, radix: 16)) \(up)") }
        }
        #expect(on > 480 && off.count < on / 50, "\(on), \(off.count) of them off: \(off.prefix(20))")
    }

    /// Two triangles, or three up to a gable, just before the wall, that look out of it; near by only, and in one of the square's two meshes.
    @Test func anOpeningIsAFaceOnItsWall() throws {
        let t = BridgeTests.self, index = try t.index([t.across]), key = BridgeIndex.key(t.middle, BridgeIndex.level), at = t.frame.place(SIMD2(60, 0))
        let flat = BridgeMouths.Mouth(place: at, floor: 540.5, out: SIMD2(1, 0), wide: 5, left: 4, peak: 4, right: 4, apex: 0, through: 120, house: 1)
        var gable = flat
        (gable.left, gable.peak, gable.right, gable.apex, gable.through) = (2.5, 4.2, 3, 0.5, 0)
        func faces(_ some: [BridgeMouths.Mouth], isWhole: Bool = true) -> (all: Int, corners: [(p: SIMD3<Double>, v: BridgeMesh.Vertex)]) {
            let m = BridgeMesh(index, key, isLong: true, isWhole: isWhole, mouths: some) { _, _ in 510 }, c = t.corners(m), near = m.runs.flatMap { $0[BridgeMesh.Layer.near.rawValue] }.map { c[Int(m.indices[$0])] }
            return (m.indices.filter { m.vertices[Int($0)].tone == BridgeMesh.mouth }.count, near.filter { $0.v.tone == BridgeMesh.mouth })
        }
        #expect(faces([]).all == 0 && faces([flat], isWhole: false).all == 0)
        let one = faces([flat]), two = faces([gable])
        #expect(one.all == 6 && one.corners.count == 6 && two.all == 9 && two.corners.count == 9)
        for c in one.corners + two.corners {
            #expect(abs(c.p.x - 60.05) < 0.04 && abs(c.p.y) < 2.54 && c.v.nx == 127 && c.v.ny == 0 && c.v.edge == 250)
            // (to the right for whoever stands before it and looks in: he looks to the west, so to the north)
            #expect(abs(Double(c.v.beside) / 100 - c.p.y) < 0.04 && abs(Double(c.v.high) / 10 - (c.p.z - 540.5)) < 0.08)
        }
        #expect(one.corners.allSatisfy { $0.v.nz == Int8(120 / BridgeMesh.deep * 127) } && two.corners.allSatisfy { $0.v.nz == 0 })
        func top(_ some: [(p: SIMD3<Double>, v: BridgeMesh.Vertex)], _ y: Double) -> Double { (some.filter { abs($0.p.y - y) < 0.05 }.map(\.p.z).max() ?? 0) - 540.5 }
        #expect(abs(top(one.corners, -2.5) - 4) < 0.04 && abs(top(one.corners, 2.5) - 4) < 0.04)
        #expect(abs(top(two.corners, -2.5) - 2.5) < 0.04 && abs(top(two.corners, 0.5) - 4.2) < 0.04 && abs(top(two.corners, 2.5) - 3) < 0.04)
        #expect(abs((one.corners.map(\.p.z).min() ?? 0) - (540.5 - BridgeMesh.below)) < 0.04)
    }

    /// The old wooden bridge of Baden, as the app makes it: the edge between two squares runs over it, and each has the opening on its side.
    @Test func badensBridgeIsOpen() throws {
        let mouths = try #require(Self.whole), index = try #require(BridgeTests.whole), own = mouths.all.filter { $0.house == 0x77159FC9 }
        #expect(own.count == 2)
        for o in own {
            let key = BridgeMouths.square(o.place), m = BridgeMesh(index, key, isLong: false, mouths: mouths[key]) { _, _ in 350 }, at = LocalFrame(o.place)
            let c = m.vertices.filter { $0.tone == BridgeMesh.mouth }.map { at.metres(m.frame.place(SIMD2(Double($0.x), Double($0.y)) * m.step)) }.filter { simd_length($0) < o.wide / 2 + 0.2 }
            // (in line with its wall, 5 cm before it)
            #expect(c.count == 4 && c.allSatisfy { abs(simd_dot($0, o.out) - BridgeMesh.before) < 0.05 }, "\(c)")
            #expect(m.low.z < o.floor && m.high.z > o.floor + 4)
        }
    }
}
