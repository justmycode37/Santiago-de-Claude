// LOGIC_TEST
import CoreLocation
import CryptoKit
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// swisstopo's buildings: from the file to what the graphics chip gets.
@Suite struct WorldBuildingTests {
    /// A small tile near the Rhine, the one the web app is tested with.
    private static let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630)
    private static func tile() throws
        -> Data
    {
        try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
    }

    @Test func aTileBecomesBuildings() throws {
        let file = try BuildingFile(Self.tile()), made = try BuildingMesh(file, origin: Self.cell.middle)
        let m = try #require(made)
        #expect(!m.infos.isEmpty && m.infos.count == m.keys.count && m.infos.count == m.middles.count)
        #expect(m.keys.allSatisfy { $0 != 0 })
        // Every number points at something that is there.
        for p in m.parts {
            for (span, count) in [
                (p.near, m.indices.count),
                (p.middle, m.indices.count),
                (p.far, m.indices.count),
                (p.block, m.indices.count),
                (p.vertices, m.vertices.count),
                (p.infos, m.infos.count)
            ] { #expect(span.range.upperBound <= count) }
            for s in [p.near, p.middle, p.far, p.block] {
                #expect(s.count % 3 == 0)
                #expect(m.indices[s.range].allSatisfy { UInt32($0) < p.vertices.count })
            }
            #expect(m.vertices[p.vertices.range]
                .allSatisfy { UInt32($0.building & ~BuildingVertex.foot) < p.infos.count })
            // Coarser is never more.
            #expect(p.near.count >= p.middle.count && p.middle.count >= p.far.count && p.block.count > 0)
        }
        // They stand in their cell, on land that is there, and are as high as houses are.
        for (i, at) in zip(m.infos, m.middles) {
            #expect(simd_length(at) < Float(Self.cell.size) * 1.5)
            #expect(i.top - i.foot > 1 && i.top - i.foot < 150)
            #expect((200 ... 2000).contains(m.head.level + Double(i.foot)))
        }
    }

    /// The covered bridge over the Rhine at Bad Säckingen, in a tile without a single height of the ground: its walls went down into the river as far as the lower joint, and its roof was twisted, for only its lowest corners went with them.
    @Test func aCoveredBridgeDoesNotReachDownIntoTheRiver() throws {
        let set = BuildingSets.built.sets[0], cell = BuildingCell(set, 955, 1789)
        let data = try RepoFiles.data("apps/ios/SantiagoTests/Fixtures/covered-bridge.b3dm"),
            file = try BuildingFile(data)
        #expect(file.table.kind == ["Bruecke gedeckt", "Bruecke gedeckt"] && file.table.ground.allSatisfy { $0 == nil })
        let made = try BuildingMesh(file, origin: cell.middle), m = try #require(made)
        #expect(m.infos.count == 2 && m.infos
            .allSatisfy { $0.flags & BuildingInfo.floats != 0 && $0.top - $0.foot < 9 })
        let p = try #require(m.parts.first)
        for v in m.vertices[p.vertices.range] {
            let own = m.infos[p.infos.range.lowerBound + Int(v.building & ~BuildingVertex.foot)]
            #expect(v.building & BuildingVertex.foot == 0 && Float(v.z) / 10 > own.foot - 0.1)
        }
        for level in [p.near, p.middle, p.far] { #expect(level.count > 100) }
        // The way the map itself takes, from the download to the disk, makes the same.
        let blob = try #require(try BuildingSource(sets: .built).decode(data, TileKey(set.level, 955, 1789)))
        #expect(blob.read(BuildingMesh.Block.vertices.rawValue, as: BuildingVertex.self) { Array($0) } == m.vertices)
    }

    /// A covered bridge that is filed as an ordinary house: walls that end over the water were taken for walls that stand higher up on a slope, and went 12 m down. On the list only the lowest corners do. And a house that is not on it is the same with it and without.
    @Test func aBridgeFiledAsAHouseHangsNoWallsIntoTheRiver() throws {
        let set = BuildingSets.built.sets[0], bridge = BuildingCell(set, 955, 1789).middle
        var data = try RepoFiles.data("apps/ios/SantiagoTests/Fixtures/covered-bridge.b3dm")
        while let r = data.range(of: Data("Bruecke gedeckt".utf8)) { data.replaceSubrange(
            r,
            with: Data("Gebaeude Einzel".utf8)
        ) }
        let file = try BuildingFile(data)
        #expect(file.table.kind == ["Gebaeude Einzel", "Gebaeude Einzel"])
        /// At how many places something goes down into the ground, and the whole mesh.
        func feet(_ hung: Set<UInt32>) throws -> (feet: Int, all: BuildingMesh) {
            let made = try BuildingMesh(file, origin: bridge, hung: hung), m = try #require(made),
                p = try #require(m.parts.first)
            return (
                Set(m.vertices[p.vertices.range].filter { $0.building & BuildingVertex.foot != 0 }.map { SIMD2(
                    $0.x,
                    $0.y
                ) }).count,
                m
            )
        }
        let plain = try feet([]), other = try feet([0x13D7FD8D]), hung = try feet([0x62E48E33])
        #expect(
            hung.feet > 0 && hung.feet < plain.feet,
            "\(plain.feet) corners go down, \(hung.feet) of them on the list"
        )
        #expect(other.all.vertices == plain.all.vertices && other.all.indices == plain.all.indices)
        for (name, x, y) in [("roofs-of-their-own", 221, 878), ("silos", 1236, 1123)] {
            let house = try BuildingFile(RepoFiles.data("apps/ios/SantiagoTests/Fixtures/\(name).b3dm")),
                at = BuildingCell(
                    set,
                    x,
                    y
                ).middle
            let made = try BuildingMesh(house, origin: at), bare = try BuildingMesh(house, origin: at, hung: [])
            let with = try #require(made), without = try #require(bare)
            #expect(with.vertices == without.vertices, "\(name)")
            #expect(with.indices == without.indices, "\(name)")
            #expect(with.infos.map { $0.flags } == without.infos.map { $0.flags }, "\(name)")
        }
    }

    /// Open roofs whose ground nobody knows, or that lie on it by the table: a flat one went down as a whole and was gone, one with a slope was twisted, for only its lowest corners went. So did the roofs of six houses in Moudon that are solids of
    /// their own, in a tile without a single height of the ground. What has a wall does go down, a silo too, whose faces are no wider than a roof is thick.
    @Test func aRoofWithoutWallsStaysUpAndASiloStands() throws {
        let set = BuildingSets.built.sets[0]
        var open = 0, roofs = 0, walls = 0, silos = 0
        for (name, x, y) in [
            ("open-roof-flat", 620, 1122),
            ("open-roof-gable", 635, 1163),
            ("roofs-of-their-own", 221, 878),
            ("silos", 1236, 1123)
        ] {
            let file = try BuildingFile(RepoFiles.data("apps/ios/SantiagoTests/Fixtures/\(name).b3dm")),
                table = file.table
            let m = try #require(try BuildingMesh(file, origin: BuildingCell(set, x, y).middle)),
                p = try #require(m.parts.first)
            try #require(m.parts.count == 1 && m.infos.count == table.kind.count)
            var feet = [Int](repeating: 0, count: m.infos.count), low = [Float](
                repeating: .infinity,
                count: m.infos.count
            )
            for v in m.vertices[p.vertices.range] {
                let i = Int(v.building & ~BuildingVertex.foot)
                feet[i] += v.building & BuildingVertex.foot == 0 ? 0 : 1
                low[i] = min(low[i], Float(v.z) / 10)
            }
            for i in m.infos.indices where table.kind[i] != "Bruecke gedeckt" {
                // (swisstopo writes the name of such a roof in braces, that of what stands under it without)
                let isOpen = table.kind[i] == "Offenes Gebaeude",
                    isRoof = isOpen || table.name[i]?.hasPrefix("ID_{") == true, reach = m.infos[i].top - low[i]
                #expect(
                    (feet[i] == 0) == isRoof && (isRoof ? reach < 9 : reach > 12),
                    "\(name) \(i): \(feet[i]) feet, \(reach) m from its top to its lowest point"
                )
                #expect((m.infos[i].flags & BuildingInfo.floats != 0) == isRoof)
                if isOpen { open += 1 } else if isRoof { roofs += 1 }
                else if table.kind[i] == "Lagertank" { silos += 1 } else { walls += 1 }
            }
        }
        #expect(open == 5 && roofs == 6 && walls == 8 && silos == 1)
    }

    @Test func itComesBackFromTheDiskAsItWas() throws {
        let made = try BuildingMesh(BuildingFile(Self.tile()), origin: Self.cell.middle)
        let m = try #require(made)
        let back = try TileBlob(m.blob().data)
        #expect(back.read(BuildingMesh.Block.vertices.rawValue, as: BuildingVertex.self) { Array($0) } == m.vertices)
        #expect(back.read(BuildingMesh.Block.indices.rawValue, as: UInt16.self) { Array($0) } == m.indices)
        #expect(back.read(BuildingMesh.Block.keys.rawValue, as: UInt64.self) { Array($0) } == m.keys)
    }

    /// Exact byte-for-byte equivalence against the baseline decoder (`6fc6dc282`) on the repository fixture.
    @Test func matchesBaselineFixtureOutput() throws {
        func sha256Hex(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let file = try BuildingFile(Self.tile())
        var fileBytes = Data()
        var mid = file.middle
        withUnsafeBytes(of: &mid) { fileBytes.append(contentsOf: $0) }
        for m in file.meshes {
            m.mesh.positions.withUnsafeBytes { fileBytes.append(contentsOf: $0) }
            m.mesh.corners.withUnsafeBytes { fileBytes.append(contentsOf: $0) }
            m.mesh.batches.withUnsafeBytes { fileBytes.append(contentsOf: $0) }
        }
        for s in file.table.kind { fileBytes.append(contentsOf: (s ?? "\0").utf8); fileBytes.append(0xff) }
        for s in file.table.name { fileBytes.append(contentsOf: (s ?? "\0").utf8); fileBytes.append(0xff) }
        for v in file.table.top { var x = v ?? .nan; withUnsafeBytes(of: &x) { fileBytes.append(contentsOf: $0) } }
        for v in file.table.ground { var x = v ?? .nan; withUnsafeBytes(of: &x) { fileBytes.append(contentsOf: $0) } }
        #expect(file.meshes.count == 2)
        #expect(sha256Hex(fileBytes) == "b84d778970d1821c3bfce13b74b556ed0af2afcff74dc3e63b25265bafb6ff7d")

        let mesh = try #require(try BuildingMesh(file, origin: Self.cell.middle))
        let blob = try mesh.blob().data
        #expect(mesh.vertices.count == 616 && mesh.indices.count == 2883 && mesh.infos.count == 3 && mesh.parts
            .count == 1)
        #expect(blob.count == 13_440)
        #expect(sha256Hex(blob) == "c3321e60ed2735c38ccd4763c285817556936dcea7ca57ba26066899e800a3a9")

        // Wide (> 500 m) sb2_0 fixture pinned against the same `6fc6dc282` baseline (deterministic face pass).
        // (It holds roads and one line of a railway or cableway, no houses, and is in neither set the app asks. Its mesh is as in the baseline but for that line, solid 0: it has no wall, and so no feet any more.)
        let wideData = try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("shared/fixtures/swissbuildings3d-sb2_0-9-388-299.b3dm"))
        let wideCell = BuildingCell(BuildingSets.built.sets[1], 388, 299)
        let wideFile = try BuildingFile(wideData)
        var wideFileBytes = Data()
        var wideMid = wideFile.middle
        withUnsafeBytes(of: &wideMid) { wideFileBytes.append(contentsOf: $0) }
        for m in wideFile.meshes {
            m.mesh.positions.withUnsafeBytes { wideFileBytes.append(contentsOf: $0) }
            m.mesh.corners.withUnsafeBytes { wideFileBytes.append(contentsOf: $0) }
            m.mesh.batches.withUnsafeBytes { wideFileBytes.append(contentsOf: $0) }
        }
        for s in wideFile.table.kind { wideFileBytes.append(contentsOf: (s ?? "\0").utf8); wideFileBytes.append(0xff) }
        for s in wideFile.table.name { wideFileBytes.append(contentsOf: (s ?? "\0").utf8); wideFileBytes.append(0xff) }
        for v in wideFile.table
            .top { var x = v ?? .nan; withUnsafeBytes(of: &x) { wideFileBytes.append(contentsOf: $0) } }
        for v in wideFile.table
            .ground { var x = v ?? .nan; withUnsafeBytes(of: &x) { wideFileBytes.append(contentsOf: $0) } }
        #expect(wideFile.meshes.count == 2)
        #expect(sha256Hex(wideFileBytes) == "691fec37e8ada807f1743797e2a11831d828b19c4df455d99243ea9f7ac12390")

        let wideMesh = try #require(try BuildingMesh(wideFile, origin: wideCell.middle))
        let wideBlob = try wideMesh.blob().data
        #expect(wideMesh.infos.count == 143 && wideMesh.parts
            .count == 1) // (the number of corners and indices stands in the blob, and so in its hash)
        #expect(wideBlob.count == 121_712)
        #expect(sha256Hex(wideBlob) == "107a3fcd8a76367d8b2a5af85aa7ce6cc6b70a59da96909defbe76e9ff84f777")
    }

    /// A download that broke off, or one with wrong bytes: an error or other buildings, never a crash.
    @Test(arguments: 0 ..< 8) func aDamagedFileDoesNoHarm(_ part: Int) throws {
        let good = try [UInt8](Self.tile())
        var random = SplitMix(state: UInt64(part) &+ 7)
        for _ in 0 ..< 60 {
            var bad = good
            if Bool.random(using: &random) { bad.removeLast(Int.random(in: 1 ..< bad.count, using: &random)) }
            for _ in 0 ..< Int.random(in: 0 ... 6, using: &random) where !bad.isEmpty {
                bad[Int.random(in: bad.indices, using: &random)] = UInt8.random(in: 0 ... 255, using: &random)
            }
            _ = (try? BuildingFile(Data(bad))).flatMap { try? BuildingMesh($0, origin: Self.cell.middle) }
                .flatMap { try? $0.blob() }
        }
    }

    /// A corner a thousand kilometres away is a broken number: the tile is left out, not measured.
    @Test func aTileWithCornersFarAwayIsRefused() throws {
        var bad = try Self.tile()
        let at = try #require(bad.range(of: Data("RTC_CENTER".utf8))?.upperBound),
            digit = try #require(bad[at...].firstIndex { (0x30 ... 0x39).contains($0) })
        bad[digit] = bad[digit] == 0x39 ? 0x31 : 0x39
        let file = try BuildingFile(bad)
        #expect(throws: BuildingFile.Failure.self) { try BuildingMesh(file, origin: Self.cell.middle) }
    }

    /// Numbers far too large where the file has its measures: no whole number is made of them.
    @Test(arguments: 0 ..< 4) func hugeNumbersDoNoHarm(_ part: Int) throws {
        let good = try [UInt8](Self.tile())
        var random = SplitMix(state: UInt64(part) &+ 70)
        for _ in 0 ..< 120 {
            var bad = good
            let i = Int.random(in: 0 ..< bad.count - 4, using: &random)
            for (k, b) in withUnsafeBytes(
                of: [Float.infinity, .greatestFiniteMagnitude, .nan, 3e9][part].bitPattern.littleEndian,
                Array.init
            ).enumerated() { bad[i + k] = b }
            _ = (try? BuildingFile(Data(bad))).flatMap { try? BuildingMesh($0, origin: Self.cell.middle) }
                .flatMap { try? $0.blob() }
        }
    }

    /// Nodes that name each other would be gone through some 10^16 times.
    @Test func aRingOfNodesIsRefused() throws {
        let nodes = (0 ..< 8).map { _ in #"{"children":[0,1,2,3,4,5,6,7]}"# }.joined(separator: ","), text = #"{"scenes":[{"nodes":[0]}],"nodes":[\#(nodes)]}"#
        let json = Data(text.utf8)
        func words(_ v: [Int]) -> Data {
            v.reduce(into: Data()) { d, n in
                withUnsafeBytes(of: UInt32(n).littleEndian) { d.append(contentsOf: $0) }
            }
        }
        let file = Data("b3dm".utf8) + words([1, 28 + 28 + json.count, 0, 0, 0, 0]) + Data("glTF".utf8) + words([
            2,
            28 + json.count,
            json.count
        ]) + Data("JSON".utf8) + json + words([0, 0x004e_4942])
        #expect(throws: BuildingFile.Failure.damaged) { try BuildingFile(file) }
    }

    // MARK: Made anew

    /// - Parameter sets: each by its name, or by the whole of what the list says of where it is
    nonisolated private static func list(_ sets: [String]) -> Data {
        let children = sets.map { $0.contains("/") ? $0 : "20270131/\($0)/tileset.json" }
            .map { #"{"content":{"uri":"\#($0)"}}"# }
        return Data(#"{"root":{"children":[\#(children.joined(separator: ","))]}}"#.utf8)
    }

    @Test func onlyAnAnswerWithBothSetsIsKept() async throws {
        let name = "santiago-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: name) }
        func ask(_ sets: [String]) async -> BuildingSets? {
            await BuildingSets.ask({ url in
                if url.absoluteString == BuildingSet.root { return (Self.list(sets), 200) }
                return (Data(#"{"root":{"boundingVolume":{"region":[0.11,0.79,0.16,0.83,100,3000]}}}"#.utf8), 200)
            }, { UserDefaults(suiteName: name)! })
        }
        let half = await ask(["sb3_0"])
        #expect(half == nil && BuildingSets.last(UserDefaults(suiteName: name)!) == .built)
        let whole = try #require(await ask(["sb2_0", "sb3_0"]))
        #expect(whole.isWhole && whole.sets[0].name == "sb3_0" && whole.sets[0].base
            .contains("20270131") && BuildingSets.last(UserDefaults(suiteName: name)!) == whole)
        #expect(!whole.hasGrid(of: .built) && whole.hasGrid(of: whole))
        // The version is of both days: a new one of either is another.
        var other = BuildingSets.built
        other.sets[1].base = other.sets[1].base.replacing("20261116", with: "20261201")
        #expect(other.day != BuildingSets.built.day && BuildingSource(sets: other)
            .version != BuildingSource(sets: .built).version && other.hasGrid(of: .built))
    }

    /// A list that says one of the sets is on another server is not followed there: that set is none, so there is no answer. One more that is elsewhere changes nothing.
    @Test func aSetOnAnotherServerIsNotAskedFor() async throws {
        nonisolated final class Asked: @unchecked Sendable { var urls: [String] = [] }
        let name = "santiago-\(UUID().uuidString)", asked = Asked(), there = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/20270131/"
        defer { UserDefaults().removePersistentDomain(forName: name) }
        func ask(_ sets: [String]) async -> BuildingSets? {
            asked.urls = []
            return await BuildingSets.ask({ url in
                asked.urls.append(url.absoluteString)
                if url.absoluteString == BuildingSet.root { return (Self.list(sets), 200) }
                return (Data(#"{"root":{"boundingVolume":{"region":[0.11,0.79,0.16,0.83,100,3000]}}}"#.utf8), 200)
            }, { UserDefaults(suiteName: name)! })
        }
        for elsewhere in [
            "https://x.example/20270131/sb2_0/tileset.json",
            "http://3d.geo.admin.ch/20270131/sb2_0/tileset.json",
            "//x.example/sb2_0/tileset.json"
        ] {
            let none = await ask(["sb3_0", elsewhere])
            #expect(none == nil && asked.urls == [BuildingSet.root, there + "sb3_0/tileset.json"], "\(elsewhere)")
            let both = await ask(["sb3_0", "sb2_0", elsewhere.replacing("sb2_0", with: "sb4_0")])
            #expect(
                both?.isWhole == true && asked
                    .urls == [BuildingSet.root, there + "sb3_0/tileset.json", there + "sb2_0/tileset.json"],
                "\(elsewhere)"
            )
        }
    }

    /// A set that cannot be the one of its name is neither taken from a list nor from what was kept: its cells would be nowhere, or its files somebody else's.
    @Test func aSetThatCannotBeIsNotTaken() throws {
        let built = BuildingSets.built, name = "santiago-\(UUID().uuidString)",
            defaults = try #require(UserDefaults(suiteName: name))
        defer { UserDefaults().removePersistentDomain(forName: name) }
        #expect(built.isWhole)
        func last(_ change: (inout BuildingSet) -> Void,
                  of set: Int = 0) throws -> (kept: BuildingSets, last: BuildingSets)
        {
            var kept = built
            change(&kept.sets[set])
            defaults.set(try JSONEncoder().encode(kept), forKey: "santiago.world.buildings")
            return (kept, BuildingSets.last(defaults))
        }
        // One that has moved to another day and grown over the whole country is taken.
        let grown = try last {
            $0.base = $0.base.replacing("20261116", with: "20270301"); $0.west = 5.9; $0.east = 10.6; $0.north = 47.9
        }
        #expect(grown.last == grown.kept && grown.last != built)
        // The older one is taken however little of the country is left to it, until its cells would be smaller than the finest there may be.
        let left = try last({ ($0.west, $0.south, $0.east, $0.north) = (8.4, 45.85, 9.2, 46.55) }, of: 1)
        #expect(left.last == left.kept && left.last != built)
        #expect(try last({ ($0.west, $0.east) = (8.4, 8.6) }, of: 1).last == built)
        let wrong: [(inout BuildingSet) -> Void] = [
            { $0.level = 62 }, { $0.level = 9 }, { $0.level = -1 }, { $0.name = "sb4_0" },
            { $0.east = $0.west }, { $0.east = $0.west + 1e-30 }, { ($0.west, $0.east) = (8, 8 + 1e-14) }, { (
                $0.south,
                $0.north
            ) = (46.81, 46.81 + 1e-14) }, { ($0.west, $0.east) = ($0.east, $0.west) },
            { $0.west = -180 }, { $0.north = 90 }, { $0.south = 1e300 }, { ($0.west, $0.east) = (8, 8.99) },
            { $0.west = 2.9 }, { $0.south = 42.9 }, { $0.east = 14.1 }, { $0.north = 51.1 },
            { $0.base = "https://example.com/20261116/sb3_0/" }, { $0.base = "http://3d.geo.admin.ch/20261116/sb3_0/" },
            { $0.base = "https://3d.geo.admin.ch.example.com/sb3_0/" }, { $0.base = "https://3d.geo.admin.ch" },
            { $0.base = "" },
        ]
        for (i, change) in wrong.enumerated() { #expect(try last(change).last == built, "\(i)") }

        // The same of a list. (As they are now, in radians, they are what the app was built with.)
        func set(
            _ region: String,
            url: String = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/20261116/sb3_0/tileset.json"
        ) -> BuildingSet? {
            BuildingSet(
                name: "sb3_0",
                url: url,
                list: Data(#"{"root":{"boundingVolume":{"region":[\#(region)]}}}"#.utf8)
            )
        }
        let now = "0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662,0,0"
        #expect(set(now) == built.sets[0])
        for region in [
            "0,0.7996,1e-30,0.8343,0,0",
            "0.1124,0.7996,1e300,0.8343,0,0",
            "0.14,0.7996,0.1400000001,0.8343,0,0",
            "-3,-1.5,3,1.5,0,0"
        ] { #expect(set(region) == nil, "\(region)") }
        #expect(set(now, url: "https://example.com/20261116/sb3_0/tileset.json") == nil)
    }

    /// A range that goes beyond the last number of its kind is one that ends beyond everything there is, so a file with it is refused.
    @Test func aRangeBeyondAllNumbersIsOne() {
        var s = BuildingMesh.Span(7 ..< 12)
        #expect(s.range == 7 ..< 12)
        (s.start, s.count) = (.max, 1)
        #expect(s.range == 4_294_967_295 ..< 4_294_967_296)
        (s.start, s.count) = (.max, .max)
        #expect(s.range.upperBound == 8_589_934_590)
    }

    /// Something of ours stands there: the plain one goes by its number, and by its place where the survey numbers it anew.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func whatIsReplacedIsHidden() throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init))
        let made = try #require(try BuildingMesh(BuildingFile(Self.tile()), origin: Self.cell.middle)),
            store = BuildingStore(sets: .built), key = TileKey(
                Self.cell.level,
                Int(Self.cell.key.x),
                Int(Self.cell.key.y)
            )
        #expect(try store.put(key, made.blob(), gpu, now: 0))
        let c = try #require(store.cells[key]), frame = LocalFrame(Self.cell.middle)
        func hidden() -> [Int] {
            c.flags.indices.filter { c.flags[$0] & BuildingInfo.hidden != 0 }
        }
        let m = SIMD2<Double>(c.middles[0]), a = m - 1.5, b = m + 1.5
        let place = try #require(Footprint(frame, [(a, SIMD2(b.x, a.y), b), (a, b, SIMD2(a.x, b.y))])),
            mine = c.keys.indices.filter { place.contains(frame.place(SIMD2<Double>(c.middles[$0]))) }
        #expect(mine.contains(0))
        store.replacing = ["a": Replacing(keys: [c.keys[1]], place: place)]
        #expect(hidden() == c.keys.indices.filter { c.keys[$0] == c.keys[1] }, "its number is there: nothing else goes")
        store.replacing = ["a": Replacing(keys: [42], place: place)]
        #expect(hidden() == mine)
        store.replacing = [:]
        #expect(hidden().isEmpty)
    }

    /// The tile is let go of while its corners are read for a station's levels: its memory is nobody else's until that is done.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aCellThatIsReadIsNotGivenAway() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init)),
            made = try #require(try BuildingMesh(
                BuildingFile(Self.tile()),
                origin: Self.cell.middle
            ))
        let store = BuildingStore(sets: .built), key = TileKey(
            Self.cell.level,
            Int(Self.cell.key.x),
            Int(Self.cell.key.y)
        )
        #expect(try store.put(key, made.blob(), gpu, now: 0))
        let c = try #require(store.cells[key]), used = gpu.arena.used
        let field = LevelField(low: SIMD2(-40, -40), high: SIMD2(40, 40), cell: 1), o = WorldOpening(
            id: 1,
            frame: LocalFrame(Self.cell.middle),
            fields: [field]
        )
        let reading = Task { await store.floors(of: c, by: o, gpu) }
        // (right behind it in the main thread's queue: the reading has begun, and cannot have ended however slow the computer is)
        await Task {
            store.clear(gpu)
            gpu.arena.sweep(finished: .max)
            #expect(gpu.arena.used == used, "it is read just now")
        }.value
        #expect(await reading.value == nil)
        gpu.arena.sweep(finished: .max)
        #expect(gpu.arena.used < used)
        #expect(await store.floors(of: c, by: o, gpu) == nil)
    }

    /// A frame on its way reads what is said of the houses: what is new goes into a copy.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func whatAFrameReadsIsNotWrittenOver() throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init)),
            made = try #require(try BuildingMesh(
                BuildingFile(Self.tile()),
                origin: Self.cell.middle
            ))
        let store = BuildingStore(sets: .built), key = TileKey(
            Self.cell.level,
            Int(Self.cell.key.x),
            Int(Self.cell.key.y)
        )
        #expect(try store.put(key, made.blob(), gpu, now: 0))
        let c = try #require(store.cells[key]), was = c.flags, at = c.infos
        func said(_ i: (buffer: any MTLBuffer, offset: Int)) -> [UInt32] {
            let l = (i.buffer.contents() + i.offset)
                .assumingMemoryBound(to: BuildingInfo.self); return was.indices.map { l[$0].flags }
        }
        c.read()
        c.open(was.map { _ in 1 }, gpu)
        #expect(said(at) == was && c.flags == was.map { $0 & 0xffff | 1 << 16 } && c.flags == said(c.infos))
        // (nobody has seen these yet)
        let now = c.infos
        c.open(was.map { _ in 2 }, gpu)
        #expect(c.infos.buffer === now.buffer && c.infos.offset == now.offset && c.flags.allSatisfy { $0 >> 16 == 2 })
    }

    /// What is asked for: all that is seen and not there, the nearest first, and no more than there is use for.
    @Test func theNearestCellsAreAskedForFirst() throws {
        let set = BuildingSets.built.sets[0], bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        var anchor = WorldAnchor()
        let f = anchor.frame(
            for: MapCamera(middle: bern, zoom: 14.5, pitch: 58, bearing: 40, size: CGSize(width: 402, height: 874)),
            scale: 3,
            time: 0,
            step: 0
        ) { _ in 540 }.0
        let ground = BuildingChoice.Ground(set, f, land: 540)
        // The short way of measuring is right to a hundredth.
        for c in set.cells(round: bern, radius: 4000) {
            let low = f.anchor.metres(CLLocationCoordinate2D(latitude: c.south, longitude: c.west)),
                high = f.anchor.metres(CLLocationCoordinate2D(
                    latitude: c.north,
                    longitude: c.east
                ))
            let p = simd_clamp(SIMD2(f.eye.x, f.eye.y), low, high),
                away = simd_length(SIMD3(p.x, p.y, f.up(540)) - f.eye), short = ground.away(
                    Int(c.key.x),
                    Int(c.key.y)
                )
            #expect(abs(short.eye - away) < 1 + away * 0.01 && abs(short.middle - c.distance(to: bern)) < 1 + short
                .middle * 0.01)
        }
        func ask(_ most: Int, _ known: Set<TileKey> = []) -> [TileQueue.Wish] {
            BuildingChoice.wishes(
                f,
                [set],
                .init(most: most),
                reach: BuildingChoice.reach,
                land: 540,
                isKnown: known.contains
            )
        }
        let all = ask(.max), few = ask(50)
        #expect(all.count > 300 && few.count == 50 && few.map(\.rank) == all.map(\.rank).sorted().prefix(50).map { $0 })
        let there = Set(few.map(\.key)), next = ask(50, there)
        #expect(next.count == 50 && there.isDisjoint(with: next.map(\.key)) && next[0].rank >= few[49].rank)
    }

    /// Never more draws than there may be: the farthest cells give way, and come back only when there is clearly room.
    @Test func theDrawsStayWithinTheirNumber() {
        let away = (0 ..< 500).map { 100 + Double($0 * 37 % 500) * 10 }
        let r = BuildingDetail.within(away, most: 200, now: .infinity)
        #expect(away.count { $0 <= r } == 200)
        #expect(BuildingDetail.within(Array(away.prefix(400)), most: 200, now: r) == r, "a few fewer: nothing changes")
        #expect(BuildingDetail.within(Array(away.prefix(150)), most: 200, now: r) == .infinity)
        #expect(BuildingDetail.within(away, most: 0, now: .infinity) == 0 && BuildingDetail.within(
            [],
            most: 200,
            now: 0
        ) == .infinity)
    }

    @Test func aFootprintHasItsShape() throws {
        let f = LocalFrame(Self.cell.middle), p = try #require(Footprint(
            f,
            [(SIMD2(0, 0), SIMD2(20, 0), SIMD2(0, 20))]
        ))
        #expect(p.contains(f.place(SIMD2(5, 5))) && !p.contains(f.place(SIMD2(15, 15))) && !p.contains(f.place(SIMD2(
            -3,
            5
        ))) && !p.contains(CLLocationCoordinate2D(latitude: 0, longitude: 0)))
        #expect(p.isNear(f.place(SIMD2(30, 0)), SIMD2(12, 1)) && !p.isNear(f.place(SIMD2(30, 0)), SIMD2(5, 5)))
        #expect(Footprint(f, []) == nil && Footprint(f, [(SIMD2(.nan, 0), SIMD2(1, 0), SIMD2(0, 1))]) == nil)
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
        let data = try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("apps/ios/Santiago/Resources/Data/Map/station-buildings.bin")),
            all = StationBuildings(data)
        #expect(all.count > 2000)
        let keys = stride(from: 0, to: data.count, by: 6)
            .map { i in data[i ..< i + 6].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        #expect(keys.allSatisfy(all.contains))
    }

    @Test func theCellsRoundAPlace() throws {
        let set = BuildingSets.built.sets[0], bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let own = try #require(set.cell(at: bern))
        #expect(own.distance(to: bern) == 0)
        let round = set.cells(round: bern, radius: 500)
        #expect(round.contains(own) && round.allSatisfy { $0.distance(to: bern) <= 500 } && Set(round).count == round
            .count)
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
        let cells = (0 ..< 100).map { (away: 100.0 + Double($0) * 20, triangles: SIMD4<Int32>(9000, 3000, 500, 200)) }
        func sum(_ t: Double) -> Int {
            cells.reduce(0) { $0 + Int($1.triangles[BuildingDetail.level(
                away: $1.away,
                focal: 1300,
                tight: t,
                now: nil
            ).rawValue]) }
        }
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

    /// New houses grow out of the ground; with Reduce Motion they fade in, as one level does into another.
    @Test func newHousesGrowOrFade() {
        var f = BuildingFade()
        f.go(to: .far, at: 1)
        #expect(f.coming(1.125, isCalm: false) == (1, 0.25) && f.coming(1.125, isCalm: true) == (0.5, 0))
        #expect(f.coming(1.3, isCalm: false) == (1, 0) && f.coming(1.3, isCalm: true) == (1, 0))
        f.go(to: .near, at: 2)
        #expect(f.coming(2.125, isCalm: false) == (0.5, 0))
    }

    /// Periodic `choose()` refreshes while standing still (e.g. fading houses) must not blink `BuildingPart.isReady` to `false`, while moving to a new view still waits for `wish()`.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func periodicChooseDoesNotBlinkIsReady() throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "building-c2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = BuildingPart(sets: .built)

        let made = try #require(try BuildingMesh(BuildingFile(Self.tile()), origin: Self.cell.middle))
        let key = TileKey(Self.cell.level, Int(Self.cell.key.x), Int(Self.cell.key.y))
        #expect(try part.store.put(key, made.blob(), gpu, now: 10.0))

        let cam = MapCamera(
            middle: Self.cell.middle,
            zoom: 16.0,
            pitch: 60,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        )
        let anchor = LocalFrame(Self.cell.middle)
        func frame(_ time: Double) -> WorldFrame {
            WorldFrame(
                cam,
                anchor: anchor,
                shift: made.head.level,
                rise: 1,
                scale: 3,
                time: time
            )
        }
        // Mark every other cell in this view as known-empty so `wish()` finds zero missing near cells.
        for w in BuildingChoice.wishes(
            frame(10.0),
            part.store.sets.sets,
            BuildingChoice.Limits(),
            reach: BuildingChoice.reach,
            land: made.head.level,
            isKnown: part.store.isKnown
        ) {
            #expect(part.store.put(w.key, nil, gpu, now: 10.0))
        }

        // Frame 0: initial `choose()` runs (must not claim ready before initial `wish()`).
        _ = part.prepare(frame(10.0), ctx)
        #expect(!part.isReady)

        // Frame 1: initial `wish()` completes while the building is still fading in (`moving == true` -> `isStale = true`).
        _ = part.prepare(frame(10.016), ctx)
        #expect(part.isReady)

        // Frame 2: 0.12 s later on the same stationary camera, periodic `choose()` runs again; `isReady` must NOT blink `false`.
        _ = part.prepare(frame(10.12), ctx)
        #expect(part.isReady, "periodic choose on a stationary camera must not blink BuildingPart.isReady to false")

        // Frame 3: `wish()` runs after periodic `choose()`; `isReady` stays `true`.
        _ = part.prepare(frame(10.136), ctx)
        #expect(part.isReady)

        // Frame 4: jumping to a new view (Bern, where cells are unknown) must clear `isReady` until the next `wish()`.
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let bernFrame = WorldFrame(
            MapCamera(middle: bern, zoom: 16.0, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(bern),
            shift: 540,
            rise: 1,
            scale: 3,
            time: 10.30
        )
        _ = part.prepare(bernFrame, ctx)
        #expect(!part.isReady, "moving to an unloaded view must wait for wish before claiming isReady")
        feed.rest()
    }

    /// Jumping to an unloaded view less than 0.1 s after the last `choose()` (while `choose` is still throttled) must mark `isReady == false` immediately rather than staying `true` until the throttle expires.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func cameraJumpMarksNotReadyImmediatelyBeforeChooseThrottle() throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "building-jump-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = BuildingPart(sets: .built)

        let made = try #require(try BuildingMesh(BuildingFile(Self.tile()), origin: Self.cell.middle))
        let key = TileKey(Self.cell.level, Int(Self.cell.key.x), Int(Self.cell.key.y))
        #expect(try part.store.put(key, made.blob(), gpu, now: 10.0))

        let cam = MapCamera(
            middle: Self.cell.middle,
            zoom: 16.0,
            pitch: 60,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        )
        let anchor = LocalFrame(Self.cell.middle)
        func frame(_ time: Double) -> WorldFrame {
            WorldFrame(
                cam,
                anchor: anchor,
                shift: made.head.level,
                rise: 1,
                scale: 3,
                time: time
            )
        }
        for w in BuildingChoice.wishes(
            frame(10.0),
            part.store.sets.sets,
            BuildingChoice.Limits(),
            reach: BuildingChoice.reach,
            land: made.head.level,
            isKnown: part.store.isKnown
        ) {
            #expect(part.store.put(w.key, nil, gpu, now: 10.0))
        }

        _ = part.prepare(frame(10.0), ctx)
        _ = part.prepare(frame(10.016), ctx)
        #expect(part.isReady)

        // Jump to Bern only 0.03 s after `choose()` at t = 10.0 (< 0.1 s throttle): `isReady` must drop to `false` on this very frame.
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let bernFrame = WorldFrame(
            MapCamera(middle: bern, zoom: 16.0, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(bern),
            shift: 540,
            rise: 1,
            scale: 3,
            time: 10.03
        )
        _ = part.prepare(bernFrame, ctx)
        #expect(!part.isReady, "jumping < 0.1 s after choose must clear BuildingPart.isReady immediately")
        feed.rest()
    }

    /// In a big town some house far away is copied to the graphics chip in nearly every frame: the world does not wait for that, but it does for one nearby.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func onlyHousesNearbyAreWaitedFor() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let made = try #require(try BuildingMesh(BuildingFile(Self.tile()), origin: Self.cell.middle)),
            blob = try made.blob()
        let cam = MapCamera(
            middle: Self.cell.middle,
            zoom: 16.0,
            pitch: 60,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        ), anchor = LocalFrame(Self.cell.middle)
        func frame(_ time: Double) -> WorldFrame {
            WorldFrame(
                cam,
                anchor: anchor,
                shift: made.head.level,
                rise: 1,
                scale: 3,
                time: time
            )
        }

        for isNear in [false, true] {
            let gpu = try #require(WorldGPU(device)),
                folder = FileManager.default.temporaryDirectory.appending(path: "building-near-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) }), ctx = WorldContext(
                gpu: gpu,
                feed: feed
            ),
                part = BuildingPart(sets: .built)
            // (as the part sees them without any land)
            let all = BuildingChoice.wishes(
                frame(10),
                part.store.sets.sets,
                BuildingChoice.Limits(),
                reach: BuildingChoice.reach,
                land: made.head.level,
                cellHeights: { _, _, _, _ in nil },
                isKnown: part.store.isKnown
            )
            let one = try #require(isNear ? all.min { $0.rank < $1.rank } : all.max { $0.rank < $1.rank }).key
            // (all but this one are known to be empty)
            for w in all where w.key != one { #expect(part.store.put(w.key, nil, gpu, now: 10)) }
            _ = part.prepare(frame(10), ctx)
            _ = part.prepare(frame(10.016), ctx)
            #expect(part.hasNear == !isNear, "it is still to be loaded")

            // (it is copied beside the main thread, and nothing here lets that come back)
            part.store.putAsync(one, blob, gpu, now: { 10.1 }, onFull: { Issue.record("no room") }, done: {})
            #expect(part.store.isBusy)
            // (what is wished for is chosen anew: that one is not asked for twice)
            ctx.quality.calls -= 1
            for t in [10.12, 10.136] { _ = part.prepare(frame(t), ctx) }
            #expect(part.hasNear)
            #expect(part.isReady == !isNear)
            feed.rest()
        }
    }
}
