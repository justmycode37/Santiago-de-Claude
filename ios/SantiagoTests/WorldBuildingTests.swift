// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// swisstopo's buildings: from the file to what the graphics chip gets.
@Suite struct WorldBuildingTests {
    /// A small tile near the Rhine, the one the web app is tested with.
    private static let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630)
    private static func tile() throws -> Data { try Data(contentsOf: RepoFiles.root.appendingPathComponent("tools/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm")) }

    @Test func aTileBecomesBuildings() throws {
        let file = try BuildingFile(Self.tile()), made = BuildingMesh(file, origin: Self.cell.middle)
        let m = try #require(made)
        #expect(!m.infos.isEmpty && m.infos.count == m.keys.count && m.infos.count == m.middles.count)
        #expect(m.keys.allSatisfy { $0 != 0 })
        // Every number points at something that is there.
        for p in m.parts {
            for (span, count) in [(p.near, m.indices.count), (p.middle, m.indices.count), (p.far, m.indices.count), (p.block, m.indices.count), (p.vertices, m.vertices.count), (p.infos, m.infos.count),
                                  (p.edges, m.edges.count), (p.feet, m.feet.count)] { #expect(span.range.upperBound <= count) }
            for s in [p.near, p.middle, p.far, p.block] {
                #expect(s.count % 3 == 0)
                #expect(m.indices[s.range].allSatisfy { UInt32($0) < p.vertices.count })
            }
            #expect(m.edges[p.edges.range].allSatisfy { UInt32($0) < p.vertices.count })
            #expect(m.vertices[p.vertices.range].allSatisfy { UInt32($0.building & ~BuildingVertex.foot) < p.infos.count })
            // Coarser is never more.
            #expect(p.near.count >= p.middle.count && p.middle.count >= p.far.count && p.block.count > 0)
        }
        // They stand in their cell, on land that is there, and are as high as houses are.
        for (i, at) in zip(m.infos, m.middles) {
            #expect(simd_length(at) < Float(Self.cell.size) * 1.5)
            #expect(i.top - i.foot > 1 && i.top - i.foot < 150)
            #expect((200...2000).contains(m.head.level + Double(i.foot)))
        }
    }

    @Test func itComesBackFromTheDiskAsItWas() throws {
        let made = try BuildingMesh(BuildingFile(Self.tile()), origin: Self.cell.middle)
        let m = try #require(made)
        let back = try TileBlob(m.blob().data)
        #expect(back.read(BuildingMesh.Block.vertices.rawValue, as: BuildingVertex.self) { Array($0) } == m.vertices)
        #expect(back.read(BuildingMesh.Block.indices.rawValue, as: UInt16.self) { Array($0) } == m.indices)
        #expect(back.read(BuildingMesh.Block.keys.rawValue, as: UInt64.self) { Array($0) } == m.keys)
    }

    /// A download that broke off, or one with wrong bytes: an error or other buildings, never a crash.
    @Test(arguments: 0..<8) func aDamagedFileDoesNoHarm(_ part: Int) throws {
        let good = try [UInt8](Self.tile())
        var random = SplitMix(state: UInt64(part) &+ 7)
        for _ in 0..<60 {
            var bad = good
            if Bool.random(using: &random) { bad.removeLast(Int.random(in: 1..<bad.count, using: &random)) }
            for _ in 0..<Int.random(in: 0...6, using: &random) where !bad.isEmpty {
                bad[Int.random(in: bad.indices, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            _ = (try? BuildingFile(Data(bad))).flatMap { BuildingMesh($0, origin: Self.cell.middle) }.flatMap { try? $0.blob() }
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test func aBuildingsNumber() {
        #expect(BuildingMesh.key("ID_0A1B2C3D-4E5F-6789-ABCD-000000000000") == 0x0A1B_2C3D_4E5F)
        #expect(BuildingMesh.key("{0A1B2C3D-4E5F-6789-ABCD-000000000000}") == 0x0A1B_2C3D_4E5F)
        #expect(BuildingMesh.key("a house") == 0 && BuildingMesh.key(nil) == 0)
    }

    @Test func stationsAreFound() throws {
        let some = StationBuildings(Data([0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 1, 0, 0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F]))
        #expect(some.count == 3 && some.contains(5) && some.contains(256) && some.contains(0x0A1B_2C3D_4E5F))
        #expect(!some.contains(0) && !some.contains(6) && !some.contains(.max))
        // The app's own list is sorted, or the search would miss some.
        let data = try Data(contentsOf: RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Data/Map/station-buildings.bin")), all = StationBuildings(data)
        #expect(all.count > 2000)
        let keys = stride(from: 0, to: data.count, by: 6).map { i in data[i..<i + 6].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        #expect(keys.allSatisfy(all.contains))
    }

    @Test func theCellsRoundAPlace() throws {
        let set = BuildingSets.built.sets[0], bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let own = try #require(set.cell(at: bern))
        #expect(own.distance(to: bern) == 0)
        let round = set.cells(round: bern, radius: 500)
        #expect(round.contains(own) && round.allSatisfy { $0.distance(to: bern) <= 500 } && Set(round).count == round.count)
        #expect(set.cells(round: CLLocationCoordinate2D(latitude: 10, longitude: 10), radius: 500).isEmpty)
    }

    @Test func aLevelStaysAtItsBorder() {
        let focal = 1300.0, border = BuildingDetail.reach(focal: focal, tight: 1)
        #expect(BuildingDetail.level(away: 100, focal: focal, tight: 1, now: nil) == .near)
        #expect(BuildingDetail.level(away: border.middle + 50, focal: focal, tight: 1, now: nil) == .middle)
        #expect(BuildingDetail.level(away: border.far + 50, focal: focal, tight: 1, now: nil) == .far)
        #expect(BuildingDetail.level(away: border.block + 50, focal: focal, tight: 1, now: nil) == .block)
        // Just past the border, or just before it, it keeps the one it has.
        #expect(BuildingDetail.level(away: border.middle * 1.04, focal: focal, tight: 1, now: .near) == .near)
        #expect(BuildingDetail.level(away: border.middle * 0.96, focal: focal, tight: 1, now: .middle) == .middle)
        #expect(BuildingDetail.level(away: border.far * 0.96, focal: focal, tight: 1, now: .far) == .far)
    }

    @Test func tooManyTrianglesBringTheCoarserLevelsNearer() {
        let cells = (0..<100).map { (away: 100.0 + Double($0) * 20, triangles: SIMD4<Int32>(9000, 3000, 500, 200)) }
        func sum(_ t: Double) -> Int { cells.reduce(0) { $0 + Int($1.triangles[BuildingDetail.level(away: $1.away, focal: 1300, tight: t, now: nil).rawValue]) } }
        let t = BuildingDetail.tight(cells, focal: 1300, most: 260_000, now: 1)
        #expect(t < 1 && sum(t) <= 260_000)
        // Asked again it stays, and opens up when they are gone.
        #expect(BuildingDetail.tight(cells, focal: 1300, most: 260_000, now: t) == t)
        #expect(BuildingDetail.tight([], focal: 1300, most: 260_000, now: t) == 1)
    }

    @Test func aFadeIsFinishedBeforeTheNext() {
        var f = BuildingFade()
        #expect(f.isGone(0))
        f.go(to: .far, at: 1)
        let early = f.go(to: .near, at: 1.1)
        #expect(!early && f.level == .far && f.isMoving(1.1) && f.share(1.125) == 0.5)
        f.go(to: .near, at: 1.3)
        #expect(f.level == .near && f.before == .far)
        f.go(to: nil, at: 2)
        #expect(!f.isGone(2.1) && f.isGone(2.3))
    }
}
