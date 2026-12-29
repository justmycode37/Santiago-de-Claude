// LOGIC_TEST
import CoreLocation
import CryptoKit
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The land: swisstopo's meshes read, heights on them, and which tiles are drawn. Without a network: the meshes are made here, in swisstopo's format.
@MainActor struct LandTests {
    /// A tile in the format "quantized-mesh": a grid of `n` × `n` squares over a land given by a function of 0…1 from the west and the south.
    static func tile(_ n: Int, low: Float, high: Float, normals: Bool = false,
                     _ land: (Double, Double) -> Double) -> Data
    {
        var d = Data()
        func add<T>(_ v: T) {
            withUnsafeBytes(of: v) { d.append(contentsOf: $0) }
        }
        for _ in 0 ..< 3 { add(Double(0)) }
        add(low); add(high)
        for _ in 0 ..< 7 { add(Double(0)) }
        let side = n + 1
        add(UInt32(side * side))
        func deltas(_ v: [Int]) {
            var last = 0; for x in v { let k = x - last; last = x; add(UInt16(k >= 0 ? k * 2 : -k * 2 - 1)) }
        }
        // The points in the order the triangles first use them: "high water mark" can name no other.
        var triangles: [Int] = [], order: [Int] = [], number = [Int](repeating: -1, count: side * side)
        for r in 0 ..< n { for c in 0 ..< n { let i = r * side + c; triangles += [
            i,
            i + 1,
            i + side,
            i + 1,
            i + side + 1,
            i + side
        ] } }
        for t in triangles where number[t] < 0 { number[t] = order.count; order.append(t) }
        let at = order.map { (Double($0 % side) / Double(n), Double($0 / side) / Double(n)) }
        deltas(at.map { Int(($0.0 * 32767).rounded()) })
        deltas(at.map { Int(($0.1 * 32767).rounded()) })
        deltas(at.map { Int(((land($0.0, $0.1) - Double(low)) / Double(high - low) * 32767).rounded()) })
        add(UInt32(triangles.count / 3))
        var next = 0
        for t in triangles { let code = next - number[t]; add(UInt16(code)); if code == 0 { next += 1 } }
        for _ in 0 ..< 4 { add(UInt32(0)) }
        if normals {
            add(UInt8(1)); add(UInt32(side * side * 2)); for _ in 0 ..< side *
                side { add(UInt8(255)); add(UInt8(127)) }
        }
        return d
    }

    /// The same of numbers as they are written: the points from the west and the south, each corner counted back from the highest so far, two bytes a point for its way up.
    static func tile(low: Float, high: Float, u: [Int], v: [Int], codes: [UInt16], normals: [UInt8] = []) -> Data {
        var d = Data(count: 24)
        func add<T>(_ v: T) {
            withUnsafeBytes(of: v) { d.append(contentsOf: $0) }
        }
        add(low); add(high)
        d.append(Data(count: 56))
        add(UInt32(u.count))
        for list in [u, v, u.map { _ in
            0
        }] { var last = 0; for x in list { let k = x - last; last = x; add(UInt16(k >= 0 ? k * 2 : -k * 2 - 1)) }
        }
        add(UInt32(codes.count / 3))
        codes.withUnsafeBytes { d.append(contentsOf: $0) }
        for _ in 0 ..< 4 { add(UInt32(0)) }
        if !normals.isEmpty { add(UInt8(1)); add(UInt32(normals.count)); d.append(contentsOf: normals) }
        return d
    }

    /// The phone keeps land tiles as they were decoded. Whoever changes what comes out of that raises `LandMesh.version`, or phones go on showing the old ones: version 14 did not, and the light notches on cliffs stayed.
    @Test func whatIsDecodedAnotherWayHasAnotherVersion() throws {
        var hash = SHA256()
        for level in [13, 17] {
            // (a slope, a quay, and a cliff right across, which also stands at the tile's edges)
            var data = Self.tile(40, low: 500, high: 1500, normals: true) { x, y in
                let slope = 600 + 300 * x + 40 * y * y, cliff = y > 0.3 + 0.2 * x ? 60.0 : 0, quay = x > 0.8 ? 3.0 : 0
                return slope + cliff + quay
            }
            // (its points look steeply to the east, each a little another way, as on a rock: only then the light along the edges has something to even out)
            let ways = data.count - 41 * 41 * 2
            for i in 0 ..< 41 * 41 { (data[ways + i * 2], data[ways + i * 2 + 1]) = (
                UInt8(99 + i * 7 % 25),
                UInt8(225 + i * 11 % 31)
            ) }
            let key = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
            hash.update(data: try LandMesh(QuantizedMesh(data), key).blob().data)
        }
        let now = hash.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(
            LandMesh.version == 9 && now == "8e479badc177653b56289150502be5d4c4450c4a1b127159255e73d6ee78496d",
            "a land tile is decoded another way than before: raise `LandMesh.version`, and write that number and this hash here: \(now)"
        )
    }

    @Test func anOctahedronUnfolds() {
        #expect(simd_distance(QuantizedMesh.unfold(255, 128), SIMD3(1, 0, 0)) < 0.02)
        #expect(simd_distance(QuantizedMesh.unfold(128, 128), SIMD3(0, 0, 1)) < 0.02)
        #expect(simd_distance(QuantizedMesh.unfold(0, 0), SIMD3(0, 0, -1)) < 0.02)
    }

    @Test func damagedTilesAreRefused() {
        #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(Data(count: 50)) }
        #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(Data(count: 200)) }
    }

    @Test func theTilesOfAPlace() {
        // (as asked of the server on 23 December 2026)
        #expect(LandGrid.key(13, CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442)) == TileKey(
            13,
            8530,
            6232
        ))
        let k = TileKey(13, 8530, 6232), r = LandGrid.rect(k)
        #expect(LandGrid.exists(k) && !LandGrid.exists(TileKey(10, 1037, 789)))
        for q in 0 ..< 4 {
            let c = LandGrid.child(k, q), s = LandGrid.rect(c)
            #expect(LandGrid.parent(c) == k)
            #expect(abs((q & 1 == 0 ? s.west - r.west : s.east - r.east)) < 1e-12)
            #expect(abs((q >> 1 == 0 ? s.north - r.north : s.south - r.south)) < 1e-12)
        }
    }

    static func sheet(
        _ k: TileKey,
        _ n: Int = 4,
        low: Float = 0,
        high: Float = 1000,
        _ land: (Double, Double) -> Double
    ) throws -> LandSheet {
        try #require(LandSheet(k, LandMesh(QuantizedMesh(tile(n, low: low, high: high, land)), k).blob()))
    }

    /// A mesh reads the land as it is, whichever tile the last place was on: also where finer ones lie over a part of one.
    @Test func aReaderFindsTheSameLand() throws {
        let k = TileKey(13, 8530, 6232), next = TileKey(13, 8531, 6232), fine = LandGrid.child(k, 1),
            finer = LandGrid.child(
                fine,
                2
            )
        let sheets = try [(k, 100.0), (next, 200), (fine, 300), (finer, 400)].map { key, z in try Self.sheet(
            key,
            high: 1000
        ) { x, y in z + 40 * x + 20 * y } }
        let land = BridgeLand(sheets), read = land.reader(), r = LandGrid.rect(k)
        var seen: Set<Int> = [], n = 0
        for i in 0 ..< 61 { for j in 0 ..< 17 {
            let x = r.west + r.width * (Double(i) / 30 - 0.05),
                y = r.north + r.height * (Double((j * 7) % 17) / 16 + 0.01), a = land.height(
                    x,
                    y
                ), b = read(x, y)
            #expect(a == b, "\(i), \(j)")
            if let a { seen.insert(Int(a / 100)); n += 1 }
        } }
        #expect(seen == [1, 2, 3, 4] && n > 700)
    }

    @Test func aTileIsReadAsItWasWritten() throws {
        let m = try QuantizedMesh(Self.tile(6, low: 400, high: 1400, normals: true) { x, y in 400 + 600 * x + 400 * y })
        #expect(m.u.count == 49 && m.triangles.count == 6 * 6 * 6 && m.normals.count == 49)
        for i in 0 ..< 49 {
            let h = 400 + Double(m.h[i]) / 32767 * 1000
            #expect(abs(h - (400 + 600 * Double(m.u[i]) / 32767 + 400 * Double(m.v[i]) / 32767)) < 0.1)
        }
    }

    /// Heights no mountain has, or upside down: refused, not made into slopes of no number.
    @Test func brokenHeightsAreRefused() {
        for (low, high) in [(-3e38, 3e38), (0, 20_000), (900, 100), (0, Float.nan), (-Float.infinity, 0)] as [(
            Float,
            Float
        )] {
            var d = Self.tile(3, low: 0, high: 100) { x, _ in 100 * x }
            d.replaceSubrange(24 ..< 32, with: [low, high].flatMap { v in withUnsafeBytes(of: v) { Array($0) } })
            #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(d) }
        }
    }

    /// What lies on the disk is not trusted either: a triangle with a corner that is not there.
    @Test func aKeptTileWithAWrongCornerIsRefused() throws {
        let k = TileKey(13, 8530, 6232), good = try LandMesh(
            QuantizedMesh(Self.tile(4, low: 0, high: 100) { x, _ in 100 * x }),
            k
        ).blob()
        #expect(LandSheet(k, good) != nil && good.size(3) > 40)
        var bad = good.data
        let at = good.offset(3)
        bad[at + 20] = 0xff; bad[at + 21] = 0xff
        #expect(try LandSheet(k, TileBlob(bad)) == nil)
    }

    /// Cut off anywhere, or with any byte wrong, a tile is refused or read: never a crash.
    @Test func brokenTilesDoNotCrash() {
        let good = Self.tile(5, low: 0, high: 100, normals: true) { x, _ in 100 * x }
        for n in stride(from: 0, to: good.count, by: 7) { _ = try? QuantizedMesh(good.prefix(n)) }
        for i in 0 ..< good
            .count
        {
            var d = good; d[i] = d[i] &+
                0x81; if let m = try? QuantizedMesh(d) { #expect(m.triangles.allSatisfy { Int($0) < m.u.count }) }
        }
    }

    /// Triangles that all lie on each other, each over the whole tile: its grid would have thousands of entries for each. The highest mountains' tile is far from that.
    @Test func trianglesOnEachOtherAreRefused() throws {
        let k = TileKey(13, 8530, 6232)
        func pile(_ n: Int) throws -> LandSheet? {
            var codes: [UInt16] = [0, 0, 0]
            for _ in 1 ..< n { codes += [3, 2, 1] }
            return LandSheet(
                k,
                try LandMesh(QuantizedMesh(Self.tile(
                    low: 0,
                    high: 0,
                    u: [0, 32767, 0],
                    v: [32767, 32767, 0],
                    codes: codes
                )), k).blob()
            )
        }
        #expect(try pile(40_000) == nil)
        #expect(try pile(100) != nil)
        let high = LandGrid.key(9, CLLocationCoordinate2D(latitude: 45.9764, longitude: 7.6586)),
            d = try #require(try Self.overview().tile(high))
        let s = try #require(LandSheet(high, LandMesh(QuantizedMesh(d), high).blob()))
        #expect(s.corners > 3000 && s.bytes / 4 < LandSheet.most / 50)
    }

    /// More triangles than any land has are not even read.
    @Test func farTooManyTrianglesAreRefused() throws {
        func many(_ n: Int) -> Data {
            Self.tile(
                low: 0,
                high: 0,
                u: [0, 32767, 0],
                v: [32767, 32767, 0],
                codes: [0, 0, 0] + [UInt16](repeating: 1, count: (n - 1) * 3)
            )
        }
        #expect(try QuantizedMesh(many(71_000)).triangles.count == 213_000)
        #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(many(QuantizedMesh.most + 1)) }
    }

    /// Heights between the points, on the mesh itself, within a metre: a slope even in degrees, asked for by its place on the map.
    @Test(arguments: [8, 11, 14]) func heightsWithinAMetre(_ level: Int) throws {
        let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)), n = Double(1 << level)
        let s = try Self.sheet(k, 32) { x, y in 1000 * (0.3 * x + 0.7 * y) }
        for i in 0 ... 20 { for j in 0 ... 20 {
            let (x, y) = (Double(i) / 20, Double(j) / 20)
            let lon = (Double(k.x) + x) / n * 180 - 180, lat = (Double(k.y) + y) / n * 180 - 90
            let h = try #require(s.spot(mercator: LocalFrame.x(lon), LocalFrame.y(lat))).height
            #expect(abs(Double(h) - 1000 * (0.3 * x + 0.7 * y)) < 1)
        } }
    }

    /// The vertices of a child know how far the parent is from them: with that step added they lie on it.
    @Test func aChildStartsOnItsParent() throws {
        let k = LandGrid.key(12, CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)), c = LandGrid.child(k, 2)
        let above = try Self.sheet(k, 4) { x, y in 500 + 400 * x * y },
            mine = try Self.sheet(c, 8) { x, y in 100 + 800 * x * (1 - y) }
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: mine.points)
        defer { out.deallocate() }
        let steps = mine.write(to: out, above: above)
        #expect(steps.most > 10 && steps.usual <= steps.most && steps.edge <= steps.most)
        for i in 0 ..< mine.points {
            let v = out[i], x = Double(v.x & 0x7fff) / 32767, y = Double(v.y) / 32767
            let h = mine.low + Float(v.h) / 65535 * mine.range + Float(v.step)
            let want = try #require(above.spot(
                mercator: mine.rect.west + x * mine.rect.width,
                mine.rect.north + y * mine.rect.height
            )).height
            #expect(abs(h - want) < 0.5)
        }
    }

    /// A parent whose triangles leave a part of it bare: beside them its lean goes on without end, and stays a number of a byte. On its triangles it is what it was.
    @Test func aParentThatIsNotWholeLeansNoFurtherThanItCan() throws {
        let k = LandGrid.key(12, CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)), c = LandGrid.child(k, 3)
        let mine = try Self.sheet(c, 8) { _, _ in 0 }
        func leans(_ parent: Data) throws -> [SIMD2<Int8>] {
            let above = try #require(LandSheet(k, LandMesh(QuantizedMesh(parent), k).blob()))
            return withUnsafeTemporaryAllocation(of: LandVertex.self, capacity: mine.points) { out in
                _ = mine.write(to: out.baseAddress!, above: above)
                return out.map(\.leanAbove)
            }
        }
        let bare = try leans(Self.tile(
            low: 500,
            high: 500,
            u: [0, 32767, 0],
            v: [32767, 32767, 0],
            codes: [0, 0, 0],
            normals: [128, 0, 128, 255, 128, 255]
        ))
        #expect(bare.allSatisfy { (-127 ... 127).contains($0.x) && (-127 ... 127).contains($0.y) } && bare
            .contains { $0.x == 126 })
        let whole = Self.tile(4, low: 0, high: 1, normals: true) { _, _ in 0 }, lean = try #require(LandMesh(
            QuantizedMesh(whole),
            k
        ).points.first).lean
        #expect(lean.x != 0 && lean.y != 0)
        #expect(try leans(whole).allSatisfy { $0 == lean })
    }

    /// A quay or a ramp of some metres in otherwise even land has next to no light of its own; a hillside keeps its.
    @Test func lowSlopesAreQuiet() throws {
        let k = TileKey(15, 34120, 24928)
        /// (as the tiles of these tests have it, every point is said to look to the side: what is left of that is the measured share)
        func lean(_ rise: Double, over width: Double) throws -> Float {
            var m = try LandMesh(
                QuantizedMesh(Self.tile(64, low: 400, high: 500, normals: true) { x, _ in 420 + rise * min(
                    1,
                    max(0, (x - 0.5) / width + 0.5)
                ) }),
                k
            ).points
            if rise > 10 { m = m.prefix(65 * 65).map { var p = $0; p.lean = .zero; return p }; LandMesh.calm(
                &m,
                try QuantizedMesh(Self.tile(64, low: 400, high: 500) { _, _ in 420 }).triangles,
                range: 100,
                wide: 418,
                tall: 611
            ) }
            let there = m.filter { $0.x < 0x8000 && abs(Int($0.x) - 16384) < 400 && $0.y > 4000 && $0.y < 28000 }
            #expect(there.count > 20)
            return there.map { simd_length(SIMD2(Float($0.lean.x), Float($0.lean.y)) / 127) }.max() ?? 0
        }
        let (quay, hill) = (try lean(4, over: 0.03), try lean(60, over: 0.3))
        #expect(quay < 0.12 && hill > 0.12)
    }

    // MARK: Walls

    private static let wallKey = LandGrid.key(18, CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4484))
    private static func wall(_ lean: SIMD2<Int8>) -> Int {
        LandMesh.Point(x: 0, y: 0, h: 0, lean: lean).wall
    }

    /// The two lowest bits of a way up say how much of a wall it stands in, and turn it by next to nothing.
    @Test func aWayUpCarriesItsWall() {
        let all = stride(from: Float(-1), through: 1, by: 0.01)
        #expect((0 ... 3).allSatisfy { wall in all.allSatisfy { x in
            let l = LandMesh.Point.lean(SIMD2(x, -x * 0.7), wall: wall)
            return Self
                .wall(l) == wall && simd_reduce_max(simd_abs(SIMD2<Float>(l) / 127 - SIMD2(x, -x * 0.7))) < 1.01 / 127
        } })
        #expect(LandMesh.Point.lean(SIMD2(.nan, .infinity)) == SIMD2(0, 126) && LandMesh.Point.lean(
            SIMD2(-.infinity, 9),
            wall: 3
        ) == SIMD2(-127, 127))
    }

    /// A wall is said to be one at its foot, and not at its upper edge, where the street is; nor is a kerb, a ramp or a hillside. (The tile is 52 m wide, a column 0.8 m.)
    @Test func aWallIsSaidToBeOne() throws {
        func walls(_ land: @escaping (Double) -> Double) throws -> [Int: Set<Int>] {
            var out: [Int: Set<Int>] = [:]
            for p in try LandMesh(
                QuantizedMesh(Self.tile(64, low: 500, high: 600, normals: true) { x, _ in land(x) }),
                Self.wallKey
            ).points where p.x < 0x8000 && p.y > 0 && p.y < 32767 {
                out[Int((Double(p.x) / 32767 * 64).rounded()), default: []].insert(p.wall)
            }
            return out
        }
        let quay = try walls { $0 <= 0.5 ? 510 : 500 }
        #expect(quay[32] == [0] && quay[33] == [3], "\(quay)")
        #expect(quay.filter { $0.key < 32 || $0.key > 38 }.values.allSatisfy { $0 == [0] }, "\(quay)")
        for (name, land) in [
            ("kerb", { $0 <= 0.5 ? 501.2 : 500 }),
            ("ramp", { 500 + 4 * min(1, max(0, ($0 - 0.4) / 0.2)) }),
            ("hillside", { 500 + 50 * $0 })
        ] as [(String, (Double) -> Double)] {
            let all = try walls(land)
            #expect(all.count == 65 && all.values.allSatisfy { $0 == [0] }, "\(name): \(all)")
        }
    }

    /// Two tiles say the same of the points they share, also where a wall runs from one into the other; otherwise its tone would have a seam there.
    @Test func twoTilesSayTheSameOfAWall() throws {
        let k = Self.wallKey, next = TileKey(18, Int(k.x) + 1, Int(k.y))
        func edge(_ k: TileKey, _ x: UInt16, from west: Double, low: Float) throws -> [SIMD2<Int>] {
            let m = try LandMesh(
                QuantizedMesh(Self.tile(64, low: low, high: 600, normals: true) { x, y in
                    y > 0.4 + 0.15 * (x + west) ? 509 : 500
                }),
                k
            )
            return m.points.filter { $0.x == x }.map { SIMD2(Int($0.y), $0.wall) }.sorted { $0.x < $1.x }
        }
        let a = try edge(k, 32767, from: 0, low: 480), b = try edge(next, 0, from: 1, low: 499)
        #expect(a.count == 65 && a == b && a.contains { $0.y == 3 }, "\(a) \(b)")
        #expect(a.first?.y == 0 && a.last?.y == 0, "in a corner four tiles meet")
    }

    /// On a cliff a tile's edge is as even as the rock beside it: a ledge between two points, which only the points on the edge have, is no light notch. On a slope, and beside the cliff, the ways up stay as they are.
    @Test func aCliffHasNoNotchesAtATilesEdge() {
        // (a point each 0.4 m of 52; two ledges as above the Axenstrasse's gallery)
        func line(_ way: (Int) -> Float) -> [(at: Float, way: SIMD2<Float>)] {
            (0 ... 130).map { (
                Float($0) / 130,
                SIMD2(-way($0), 0)
            ) }
        }
        let cliff = LandMesh.Walls.even(
            line { [60, 85].contains($0) ? 0.65 : [59, 61, 84].contains($0) ? 0.8 : $0 % 2 == 0 ? 0.95 : 0.99 },
            52
        ).map { -$0.x }
        #expect(cliff.min()! > 0.92 && cliff.max()! < 0.98, "\(cliff.min()!) to \(cliff.max()!)")
        #expect(zip(cliff, cliff.dropFirst()).allSatisfy { abs($0 - $1) < 0.02 })
        let hill = LandMesh.Walls.even(line { $0 % 3 == 0 ? 0.4 : 0.6 }, 52).map { -$0.x }
        #expect(hill.enumerated().allSatisfy { abs($0.element - ($0.offset % 3 == 0 ? 0.4 : 0.6)) < 1e-5 })
        let foot = LandMesh.Walls.even(line { $0 < 65 ? 0.02 : 0.97 }, 52).map { -$0.x }
        #expect(
            foot[..<62].allSatisfy { abs($0 - 0.02) < 0.01 } && foot[80...].allSatisfy { $0 > 0.95 },
            "\(foot[55 ..< 75])"
        )
        // One point, or several at one place, is no crash.
        #expect(LandMesh.Walls.even([(0.5, SIMD2(0.9, 0))], 52) == [SIMD2(0.9, 0)] && LandMesh.Walls.even(
            [(0.5, SIMD2(0.9, 0)), (0.5, SIMD2(0.8, 0))],
            0
        ).count == 2 && LandMesh.Walls.even([], 52).isEmpty)
    }

    /// What is said of a wall is there again when the tile is read from the disk, on its skirt, and in the finer tile that comes out of it.
    @Test func aWallGoesToTheDiskAndToTheFinerTile() throws {
        let k = LandGrid.parent(Self.wallKey), m = try LandMesh(
            QuantizedMesh(Self.tile(64, low: 500, high: 600, normals: true) { x, _ in x <= 0.25 ? 510 : 500 }),
            k
        )
        let blob = try m.blob(), again = try #require(LandMesh(blob))
        #expect(again.points.map(\.wall) == m.points.map(\.wall) && m.points.contains { $0.wall == 3 })
        #expect(m.points.contains { $0.x >= LandMesh.hang && $0.wall == 3 })
        let mine = try Self.sheet(LandGrid.child(k, 0), 32, low: 500, high: 600) { _, _ in 500 },
            above = try #require(LandSheet(
                k,
                blob
            ))
        let out = withUnsafeTemporaryAllocation(of: LandVertex.self, capacity: mine.points) { out in
            _ = mine.write(to: out.baseAddress!, above: above)
            return Array(out)
        }
        // (its middle is where the parent has a quarter of its width: there is the wall)
        #expect(out.allSatisfy { Self.wall($0.lean) == 0 })
        #expect(out.contains { Self.wall($0.leanAbove) == 3 } && out
            .allSatisfy { abs(Double($0.x & 0x7fff) / 32767 - 0.5) < 0.25 || Self.wall($0.leanAbove) == 0 })
    }

    /// Tests are not optimised, as the simulator's builds are: there too a big tile has to be ready in a moment (processor time, so other work on the Mac does not count).
    @Test func aBigTileIsQuickWithoutOptimising() throws {
        let k = LandGrid.key(11, CLLocationCoordinate2D(latitude: 46.56, longitude: 7.89)), c = LandGrid.child(k, 1)
        let above = try Self.sheet(k, 90) { x, y in 500 + 400 * sin(x * 9) * cos(y * 7) },
            mine = try Self.sheet(c, 90) { x, y in 500 + 400 * sin(x * 5) * cos(y * 4) }
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: mine.points)
        defer { out.deallocate() }
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        _ = mine.write(to: out, above: above)
        let took = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
        print("a tile of \(mine.points) points and \(mine.corners / 3) triangles took \(took) s")
        #expect(took < 0.5)
    }

    /// (Every other time the tiles are as flat as a lake's, two triangles each.)
    /// Whatever tiles are there, each place on the ground is drawn by exactly one of them: no hole, nothing twice.
    @Test(arguments: 0 ..< 6) func oneTileForEachPlace(_ seed: Int) throws {
        var random = Seeded(state: UInt64(seed) &* 7919 &+ 1)
        let at = CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)
        let camera = MapCamera(
            middle: at,
            zoom: 12.5,
            pitch: 60,
            bearing: Double(seed) * 60,
            size: CGSize(width: 402, height: 874)
        )
        let frame = WorldFrame(camera, anchor: LocalFrame(at), shift: 0, rise: 1, time: 100)
        var slots: [TileKey: LandSlot] = [:]
        func add(_ k: TileKey) throws {
            slots[k] = LandSlot(
                try Self.sheet(k, seed % 2 + 1, high: 1) { _, _ in 0 },
                steps: .init(),
                place: slots.count,
                born: 0
            )
        }
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
        var tree = LandTree()
        for _ in 0 ..< 14 {
            tree.choose(frame, error: 1, slots: slots, empty: [])
            for _ in 0 ..< 100 {
                guard let hit = frame.meet(
                    CGPoint(x: .random(in: 0 ..< 402, using: &random), y: .random(in: 300 ..< 874, using: &random)),
                    land: { _ in 0 }
                ) else { continue }
                let p =
                    SIMD2<Float>(SIMD2(frame.metres(hit.place, height: 0).x, frame.metres(hit.place, height: 0).y) -
                        SIMD2(
                            frame.eye.x,
                            frame.eye.y
                        ))
                let n = tree.places.count { t in
                    let q = SIMD2((p.x - t.place.x) / t.place.z, (t.place.y - p.y) / t.place.w)
                    return q.x >= 0 && q.x < 1 && q.y >= 0 && q
                        .y < 1 &&
                        (t.cut.x < -1.5 || (q.x >= t.cut.x && q.x < t.cut.z && q.y >= t.cut.y && q.y < t.cut.w))
                }
                #expect(n == 1)
            }
            // Some of what is missing comes, in any order.
            if tree.wishes.isEmpty { break }
            for w in tree.wishes where Bool.random(using: &random) && slots[w.key] == nil { try add(w.key) }
        }
        #expect(tree.tiles > 10 && tree.triangles <= LandTree.most)
    }

    /// In a flight the land is coarser, by small steps; when it is over it gets as fine as it was, and then no more frames are asked for.
    @Test func aFlightTakesCoarserLand() throws {
        let start = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.5)
        var slots: [TileKey: LandSlot] = [:], tree = LandTree(), before = 1.0, most = 1.0, longitude = start.longitude,
            i = 0
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { let k = TileKey(LandTree.first, x, y); slots[k] = LandSlot(
            try Self.sheet(k) { _, _ in 0 },
            steps: .init(),
            place: slots.count,
            born: 0
        ) } }
        func frame(_ step: Double) {
            longitude += step
            i += 1
            // (the anchor goes along, as in the app: that is no movement)
            let at = CLLocationCoordinate2D(latitude: start.latitude, longitude: longitude),
                anchor = CLLocationCoordinate2D(
                    latitude: start.latitude,
                    longitude: start.longitude + Double(i / 20) * 0.02
                )
            let camera = MapCamera(middle: at, zoom: 13, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
            tree.choose(
                WorldFrame(camera, anchor: LocalFrame(anchor), shift: 0, rise: 1, time: 100 + Double(i) / 60),
                error: 1,
                slots: slots,
                empty: []
            )
            #expect(tree.strain / before < 1.061 && tree.strain / before > 0.98)
            before = tree.strain
            most = max(most, before)
        }
        for _ in 0 ..< 60 { frame(0.00002) }
        #expect(tree.haste < 0.25 && most == 1, "a slow drag, \(tree.haste)")
        for _ in 0 ..< 60 { frame(0.0015) }
        #expect(tree.haste > 1 && abs(tree.strain - 1.6) < 0.01, "\(tree.haste)")
        for _ in 0 ..< 90 { frame(0) }
        #expect(tree.strain == 1 && !tree.moving)
    }

    /// In a shot of a film each place is drawn by the same tile from the first frame to the last, and none moves onto a coarser one.
    @Test func theLandOfAFilmKeepsItsShape() throws {
        let ends = [7.9, 7.93].map { CLLocationCoordinate2D(latitude: 46.6, longitude: $0) },
            anchor = LocalFrame(ends[0])
        let frames = ends.map { WorldFrame(
            MapCamera(middle: $0, zoom: 13.5, pitch: 60, bearing: 90, size: CGSize(width: 402, height: 874)),
            anchor: anchor,
            shift: 0,
            rise: 1,
            time: 100
        ) }
        /// How many of the places on the ground both see are drawn by tiles of two sizes.
        func changes(_ path: [(x: Double, y: Double, sea: Double)]) throws -> (changed: Int, of: Int) {
            var slots: [TileKey: LandSlot] = [:], random = Seeded(state: 11), changed = 0, of = 0
            let roots = LandGrid.bounds(LandTree.first)
            func add(_ k: TileKey) throws {
                slots[k] = LandSlot(
                    try Self.sheet(k) { _, _ in 0 },
                    steps: .init(),
                    place: slots.count,
                    born: 0
                )
            }
            for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
            var trees = [LandTree(), LandTree()]
            for i in 0 ..< 2 {
                trees[i].path = path
                for _ in 0 ..<
                    14
                {
                    trees[i].choose(frames[i], error: 1, slots: slots, empty: []); if trees[i].wishes
                        .isEmpty { break }; for w in trees[i].wishes where slots[w.key] == nil { try add(w.key) }
                }
            }
            // (once more, now that what the other one asked for is there as well)
            for i in 0 ..<
                2
            {
                trees[i].choose(frames[i], error: 1, slots: slots, empty: []); if !path
                    .isEmpty { #expect(trees[i].places.allSatisfy { $0.morph.x > 1e8 } && trees[i].strain == 1) }
            }
            for _ in 0 ..< 400 {
                guard let hit = frames[1].meet(
                    CGPoint(x: .random(in: 0 ..< 402, using: &random), y: .random(in: 300 ..< 874, using: &random)),
                    land: { _ in 0 }
                ) else { continue }
                let wide = (0 ..< 2).compactMap { i -> Float? in
                    let m = frames[i].metres(hit.place, height: 0) - frames[i].eye, p = SIMD2<Float>(
                        Float(m.x),
                        Float(m.y)
                    )
                    return trees[i].places.first { t in
                        let q = SIMD2((p.x - t.place.x) / t.place.z, (t.place.y - p.y) / t.place.w)
                        return q.x >= 0 && q.x < 1 && q.y >= 0 && q.y < 1 && q.x >= t.cut.x && q.x <= t.cut.z && q
                            .y >= t.cut.y && q.y <= t.cut.w
                    }?.place.z
                }
                if wide.count == 2 { of += 1; if abs(wide[0] / wide[1] - 1) > 0.01 { changed += 1 } }
            }
            return (changed, of)
        }
        let map = try changes([]), film = try changes(frames.map { (
            anchor.x + $0.eye.x * anchor.metre,
            anchor.y - $0.eye.y * anchor.metre,
            $0.eye.z
        ) })
        #expect(map.of > 50 && map.changed > 10, "\(map)")
        #expect(film.of > 50 && film.changed == 0, "\(film)")
    }

    /// Lighter land: under its triangles after a while, and the fine strokes on rock go little by little; then all of it comes back.
    @Test func lighterLandGoesAndComesBySmallSteps() throws {
        let at = CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9), camera = MapCamera(
            middle: at,
            zoom: 12.5,
            pitch: 60,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        )
        var slots: [TileKey: LandSlot] = [:], tree = LandTree(), time = 100.0
        // (every tile the view asks for, with so many triangles that they are too many for lighter land, and so few for the full one that it is as fine as it can be: from
        // 72 to 86 of 100 it stays as it is, wherever it comes from)
        let first = TileKey(LandTree.first, 0, 0), blob = try LandMesh(
            QuantizedMesh(Self.tile(44, low: 0, high: 1) { _, _ in 0 }),
            first
        ).blob()
        func add(_ k: TileKey) throws {
            slots[k] = LandSlot(
                try #require(LandSheet(k, blob)),
                steps: .init(),
                place: slots.count,
                born: 0
            )
        }
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
        func frame(_ isLight: Bool) {
            time += 1 / 60; tree.choose(
                WorldFrame(camera, anchor: LocalFrame(at), shift: 0, rise: 1, time: time),
                error: 1,
                isLight: isLight,
                slots: slots,
                empty: []
            )
        }
        for _ in 0 ..< 14 { frame(false); if tree.wishes.isEmpty { break }; for w in tree.wishes { try add(w.key) } }
        for _ in 0 ..< 60 { frame(false) }
        let full = tree.triangles
        #expect(
            full > Budget.light.land && Double(full) < 0.72 * Double(LandTree.most) && tree.strokes == 1,
            "\(full) in \(tree.tiles) tiles, \(slots.count) there, \(tree.strain)"
        )
        frame(true)
        #expect(tree.strokes > 0.9 && tree.strokes < 1 && tree.moving)
        for _ in 0 ..< 200 { frame(true) }
        #expect(
            tree.triangles <= Budget.light.land && tree.strokes == 0 && tree.places.allSatisfy { $0.morph.w == 0 },
            "\(tree.triangles)"
        )
        for _ in 0 ..< 300 { frame(false) }
        #expect(
            tree.triangles == full && tree.strokes == 1 && !tree.moving,
            "\(tree.triangles) of \(full), \(tree.strain), \(tree.wishes.count) wished for"
        )
    }

    struct Seeded: RandomNumberGenerator {
        var state: UInt64; mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+
                1442695040888963407; return state ^ state >> 29
        }
    }

    // MARK: The land in the app

    nonisolated static func overview() throws -> LandOverview {
        if let o = LandOverview.app { return o }
        let file = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { $0 + "/Map/land-overview.bin" } ?? ""
        return try #require(LandOverview(Data(contentsOf: URL(filePath: file))))
    }

    /// All of Switzerland down to level 9, each tile whole, and as high as the mountains are (coarse: a summit may be some 150 m too low).
    @Test func theOverviewIsWhole() throws {
        let o = try Self.overview()
        for level in LandTree
            .first ...
            9
        { let b = LandGrid.bounds(level); for x in b.x { for y in b.y { #expect(o.keys.contains(TileKey(
            level,
            x,
            y
        ))) } } }
        for k in o
            .keys
        { let d = try #require(o.tile(k)),
              m = try QuantizedMesh(d); #expect(m.normals.count == m.u.count && m.u.count > 3)
        }
        for (name, lat, lon, want, off) in [
            ("Bern", 46.9480, 7.4474, 540.0, 60.0),
            ("Zürich", 47.3779, 8.5403, 408, 60),
            ("Genève", 46.2044, 6.1432, 375, 60),
            ("Jungfraujoch", 46.5475, 7.9851, 3463, 300),
            ("Lugano", 46.0037, 8.9511, 273, 150)
        ] {
            let p = CLLocationCoordinate2D(latitude: lat, longitude: lon), k = LandGrid.key(9, p)
            let d = try #require(o.tile(k)), blob = try LandMesh(QuantizedMesh(d), k).blob(),
                s = try #require(LandSheet(
                    k,
                    blob
                ))
            let h = try #require(s.spot(mercator: LocalFrame.x(lon), LocalFrame.y(lat))).height
            #expect(abs(Double(h) - want) < off, "\(name) \(h)")
        }
    }

    @Test func aBrokenOverviewIsRefused() {
        #expect(LandOverview(Data()) == nil && LandOverview(Data(count: 100)) == nil)
        var d = Data("SNLO".utf8)
        for v: UInt32 in [1, 9, 2, 3, 28, 500] { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        #expect(LandOverview(d) == nil)
    }

    /// Predicted tiles in the `essential` (`WorldRenderer.isClear`) column receive direct priority (`rank < 6000`) while other predicted tiles stay behind near buildings (`rank >= 6000`), without changing the resting tile set or `strain`.
    @Test func landTreeEssentialColumnGetsDirectPriorityWithoutChangingRestingState() throws {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let camera = MapCamera(
            middle: zurich,
            zoom: 15.5,
            pitch: 55,
            bearing: 15,
            size: CGSize(width: 402, height: 874)
        )
        let frame = WorldFrame(camera, anchor: LocalFrame(zurich), shift: 408, rise: 1, time: 100)
        let first = TileKey(LandTree.first, 0, 0)
        let blob = try LandMesh(QuantizedMesh(Self.tile(4, low: 400, high: 420) { _, _ in 408 }), first).blob()
        var slots: [TileKey: LandSlot] = [:]
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x {
            let k = TileKey(LandTree.first, x, y)
            slots[k] = LandSlot(try #require(LandSheet(k, blob)), steps: .init(), place: slots.count, born: 0)
        } }
        // Seed bundled z6..z9 overview along Zürich's column; mark the entire column down to LandTree.last as `essential`.
        var essential: Set<TileKey> = []
        var col = LandGrid.key(LandTree.last, zurich)
        while col.level >= LandTree.first {
            essential.insert(col)
            if col.level <= 9 && slots[col] == nil {
                slots[col] = LandSlot(try #require(LandSheet(col, blob)), steps: .init(), place: slots.count, born: 0)
            }
            col = LandGrid.parent(col)
        }

        var withoutEss = LandTree()
        withoutEss.choose(frame, error: 1, slots: slots, empty: [], allowPredict: true)
        var withEss = LandTree()
        withEss.choose(frame, error: 1, slots: slots, empty: [], allowPredict: true, essential: essential)

        let targetWithout = try #require(withoutEss.wishes.first { essential.contains($0.key) && $0.key.level >= 14 })
        let targetWith = try #require(withEss.wishes.first { $0.key == targetWithout.key })
        #expect(
            targetWith.rank < 100 && targetWith.rank < targetWithout.rank,
            "with essential, target leaf in isClear column must get top direct rank (with=\(targetWith.rank) without=\(targetWithout.rank))"
        )
        let nonEssential = withEss.wishes.filter { $0.key.level >= 10 && !essential.contains($0.key) }
        #expect(
            !nonEssential.isEmpty && nonEssential.allSatisfy { $0.rank > targetWith.rank },
            "non-essential leaves must rank behind essential isClear column"
        )
        #expect(
            Set(withEss.wishes.map(\.key)) == Set(withoutEss.wishes.map(\.key)),
            "essential priority must not change which tiles are wished"
        )
    }

    /// For all 16 combinations of loaded children, every outer edge of every uncovered quadrant must be covered by a skirt run (`parts[16]`).
    @Test func clippedSubRectanglesEmitSkirtsForAllUncoveredOuterEdges() throws {
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let target = LandGrid.key(11, bern)
        let rect = LandGrid.rect(target)
        let midLat = atan(sinh(.pi * (1 - (rect.north + rect.south)))) * 180 / .pi
        let midLon = (rect.west + rect.east) * 180 - 180
        let center = CLLocationCoordinate2D(latitude: midLat, longitude: midLon)
        // Overhead view covering all four quadrants of `target` while requesting its z12 children.
        let camera = MapCamera(middle: center, zoom: 11.2, pitch: 0, bearing: 0, size: CGSize(width: 900, height: 900))
        let frame = WorldFrame(camera, anchor: LocalFrame(center), shift: 540, rise: 1, time: 100)

        let first = TileKey(LandTree.first, 0, 0)
        let blob = try LandMesh(QuantizedMesh(Self.tile(4, low: 500, high: 580) { _, _ in 540 }), first).blob()
        let baseSheet = try #require(LandSheet(target, blob))
        let skirt = baseSheet.parts[16]
        #expect(skirt.count > 0, "test tile must include a skirt part")

        // Load roots and ancestor chain down to `target`.
        var baseSlots: [TileKey: LandSlot] = [:]
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x {
            let k = TileKey(LandTree.first, x, y)
            baseSlots[k] = LandSlot(try #require(LandSheet(k, blob)), steps: .init(), place: baseSlots.count, born: 0)
        } }
        var chain: [TileKey] = []
        var cur = target
        while cur.level > LandTree.first { chain.append(cur); cur = LandGrid.parent(cur) }
        for k in chain.reversed() {
            if baseSlots[k] == nil {
                baseSlots[k] = LandSlot(
                    try #require(LandSheet(k, blob)),
                    steps: .init(),
                    place: baseSlots.count,
                    born: 0
                )
            }
        }
        let targetSlot = try #require(baseSlots[target])
        let targetPlace = targetSlot.place
        let waist = Float(targetSlot.waist)

        for mask in 0 ..< 16 {
            var slots = baseSlots
            for q in 0 ..< 4 where (mask & (1 << q)) != 0 {
                let c = LandGrid.child(target, q)
                slots[c] = LandSlot(try #require(LandSheet(c, blob)), steps: .init(), place: slots.count, born: 0)
            }
            var tree = LandTree()
            tree.choose(frame, error: 0.5, slots: slots, empty: [], allowPredict: false)
            // Collect every LandPlace.cut of `target` whose draw runs include the skirt index range (`parts[16]`).
            let skirtStart = Int(skirt.first), skirtEnd = skirtStart + Int(skirt.count)
            let skirtCuts: [SIMD4<Float>] = tree.runs.compactMap { run in
                guard run.place == targetPlace, run.first <= skirtStart,
                      run.first + run.count >= skirtEnd else { return nil }
                return tree.places[run.uniform].cut
            }
            if mask == 15 {
                #expect(skirtCuts.isEmpty, "when all 4 children are loaded, ancestor emits no runs")
                continue
            }
            for q in 0 ..< 4 where (mask & (1 << q)) == 0 {
                let uMid: Float = (q & 1) == 0 ? 0.25 : 0.75
                let vMid: Float = (q >> 1) == 0 ? waist * 0.5 : (waist + 1) * 0.5
                let hasSkirt = skirtCuts.contains { c in
                    let coversU = uMid >= c.x && uMid <= c.z
                    let coversV = vMid >= c.y && vMid <= c.w
                    let touchesHorizOuter = (q & 1) == 0 ? c.x <= 0 : c.z >= 1
                    let touchesVertOuter = (q >> 1) == 0 ? c.y <= 0 : c.w >= 1
                    return coversU && coversV && touchesHorizOuter && touchesVertOuter
                }
                #expect(
                    hasSkirt,
                    "mask=\(mask) quadrant q\(q): uncovered quadrant must have a skirt run covering both of its outer edges (cuts=\(skirtCuts))"
                )
            }
        }
    }

    /// Real Chasseral z9 overview tile `(9, 532, 390)` (summit 1606.6 m vs tighter box ~1284 m): visibility culling must use
    /// full ancestor nominal error so a peak reaching into the bottom of the view is never hidden from `wishes`.
    @Test func peakReachingIntoViewFromCoarseOverviewIsNotCulled() throws {
        let overview = try Self.overview()
        let chasseralKey = TileKey(9, 532, 390)
        let raw = try #require(overview.tile(chasseralKey))
        let blob = try LandMesh(QuantizedMesh(raw), chasseralKey).blob()
        let chasseralSheet = try #require(LandSheet(chasseralKey, blob))

        // Build slots with z6 roots + z7..z9 chain down to `(9, 532, 390)` using real overview data.
        var slots: [TileKey: LandSlot] = [:]
        for lvl in LandTree.first ... 9 {
            let b = LandGrid.bounds(lvl)
            for y in b.y { for x in b.x {
                let k = TileKey(lvl, x, y)
                if k == chasseralKey {
                    slots[k] = LandSlot(chasseralSheet, steps: .init(), place: slots.count, born: 0)
                } else if lvl == LandTree.first || (lvl < 9 && LandGrid.parent(chasseralKey, up: 9 - lvl) == k) {
                    if let d = overview.tile(k), let b2 = try? LandMesh(QuantizedMesh(d), k).blob(), let s2 = LandSheet(
                        k,
                        b2
                    ) {
                        slots[k] = LandSlot(s2, steps: .init(), place: slots.count, born: 0)
                    }
                }
            } }
        }
        // Position camera looking south so Chasseral (47.133° N, 7.059° E) lies in the foreground near the bottom of the screen:
        // its coarse z9 part top (~1284 m) drops below the bottom frustum edge (`y > height`) while the real summit (1606.6 m) reaches into view (`0 <= y <= height`).
        let peak = CLLocationCoordinate2D(latitude: 47.133, longitude: 7.059)
        var testedCase = false
        for latOff in stride(from: -0.025, through: 0.025, by: 0.005) where !testedCase {
            let mid = CLLocationCoordinate2D(latitude: peak.latitude + latOff, longitude: peak.longitude)
            let anchor = LocalFrame(mid)
            let pM = anchor.metres(peak)
            for shift in stride(from: 1000.0, through: 2400.0, by: 100.0) {
                let cam = MapCamera(
                    middle: mid,
                    zoom: 14.2,
                    pitch: 60,
                    bearing: 180,
                    size: CGSize(width: 402, height: 874)
                )
                let frame = WorldFrame(cam, anchor: anchor, shift: shift, rise: 1, time: 100)
                let pLow = frame.point(SIMD3(pM.x, pM.y, frame.up(1284.0)))
                let pHigh = frame.point(SIMD3(pM.x, pM.y, frame.up(1606.6)))
                // Require 1284 m to lie below the bottom of the screen (or behind near plane) while 1606.6 m sits cleanly inside the screen.
                guard let pHigh, pHigh.y >= 0, pHigh.y <= frame.size.height, pHigh.x >= 0,
                      pHigh.x <= frame.size.width else { continue }
                if let pLow, pLow.y <= frame.size.height { continue }
                var tree = LandTree()
                tree.choose(frame, error: 0.5, slots: slots, empty: [], allowPredict: true)
                let chasseralWishes = tree.wishes.filter { w in
                    w.key.level > 9 && LandGrid.parent(w.key, up: Int(w.key.level) - 9) == chasseralKey
                }
                #expect(
                    !chasseralWishes.isEmpty,
                    "latOff=\(latOff) shift=\(shift): Chasseral peak (1606.6 m) is in view and must wish fine descendants under (9,532,390)"
                )
                testedCase = true
                break
            }
        }
        #expect(
            testedCase,
            "must exercise a camera angle where 1284 m is below the frustum while Chasseral's 1606.6 m summit is visible"
        )
    }

    /// The lowest and the highest of a part of a tile, wherever it is cut: nothing of the land there is beyond them, and some of it is as low and as high; the same from a tile that was kept on the disk.
    @Test func theHeightsOfAPartAreThoseOfAllOfIt() throws {
        let k = TileKey(11, 2132, 1562),
            sheet = try Self.sheet(k, 16, high: 2000) { 1000 + 900 * sin($0 * 23) * cos($1 * 19) }
        var all = [LandVertex](
            repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
            count: sheet.points
        )
        let blob = try all.withUnsafeMutableBufferPointer { try LandStore.bake(
            sheet,
            $0.baseAddress!,
            sheet.write(to: $0.baseAddress!, above: nil),
            aboveLevel: 10
        ) }, kept = try #require(LandStore.unbake(k, blob))
        var random = Seeded(state: 5)
        for _ in 0 ..< 40 {
            let w = Double.random(in: 0.01 ... 0.4, using: &random), x = Double.random(in: 0 ... 1 - w, using: &random),
                y = Double.random(
                    in: 0 ... 1 - w,
                    using: &random
                )
            let found = try #require(sheet.heights(x, y, x + w, y + w)), again = try #require(kept.heights(
                x,
                y,
                x + w,
                y + w
            ))
            #expect(abs(found.low - again.low) < 0.1 && abs(found.high - again.high) < 0.1, "\(found), \(again)")
            var (low, high) = (Float.infinity, -Float.infinity)
            for i in 0 ... 60 { for j in 0 ... 60 { let h = try #require(sheet.spot(
                x + w * Double(i) / 60,
                y + w * Double(j) / 60
            )).height; (low, high) = (min(low, h), max(high, h)) } }
            // (between two of the points looked at it may rise by as much as there is of its slope over half their distance)
            let more = Float(w / 120 * 2 * 900 * 23 * 1.5) + 0.1
            #expect(
                found.low <= low + 0.1 && found.high >= high - 0.1 && low - found.low < more && found
                    .high - high < more,
                "\(found) and \(low)…\(high) in \(w)"
            )
        }
        #expect(sheet.heights(0.5, 0.5, 0.5, 0.6) == nil)
    }

    /// A peak that stands between the points at which a coarse tile is asked for the land of one that is not there (its corners and its middle): the tile below the screen's edge is fetched all the same when the peak reaches onto it.
    @Test func aPeakBetweenTheSamplesIsNotLeftOut() throws {
        let place = CLLocationCoordinate2D(latitude: 46.62, longitude: 7.96), k = LandGrid.key(9, place),
            degrees = 180.0 / 512
        // (the tile's 64 × 64 squares are two of a tile of level 14 each way: the peak stands in the middle of the edge between two of those)
        let peak = CLLocationCoordinate2D(
            latitude: Double(k.y) * degrees - 90 + 32 / 64.0 * degrees,
            longitude: Double(k.x) * degrees - 180 + 33 / 64.0 * degrees
        )
        var slots: [TileKey: LandSlot] = [:]
        for level in LandTree
            .first ...
            9
        {
            let b = LandGrid.bounds(level); for y in b
                .y
            { for x in b.x where level == LandTree.first || LandGrid.parent(
                k,
                up: 9 - level
            ) == TileKey(level, x, y) {
                let t = TileKey(level, x, y), isIt = level == 9, sheet = try Self.sheet(
                    t,
                    isIt ? 64 : 2,
                    low: 499,
                    high: 1500
                ) { (x: Double, y: Double) -> Double in
                    guard isIt else { return 500 }
                    let away: Double = max(abs(x * 64 - 33), abs(y * 64 - 32))
                    return max(500, 1500 - 1000 * away)
                }
                slots[t] = LandSlot(sheet, steps: .init(), place: slots.count, born: 0)
            } }
        }
        let near = LandGrid.key(14, CLLocationCoordinate2D(latitude: peak.latitude - 0.001, longitude: peak.longitude)),
            sheet = try #require(slots[k]?.sheet), r = LandGrid.rect(near)
        let mid = SIMD2((r.west + r.east) / 2, (r.north + r.south) / 2), places = [
            SIMD2(r.west, r.north),
            SIMD2(r.east, r.north),
            SIMD2(r.west, r.south),
            SIMD2(r.east, r.south),
            mid
        ]
        let around: [Float] = places.compactMap { sheet.spot(mercator: $0.x, $0.y)?.height }
        try #require(
            around.count == 5 && around.allSatisfy { $0 < 510 },
            "the peak is seen at one of the points: \(around)"
        )
        var seen = 0
        for north in stride(from: 0.012, through: 0.030, by: 0.0005) {
            let middle = CLLocationCoordinate2D(latitude: peak.latitude + north, longitude: peak.longitude),
                anchor = LocalFrame(middle)
            let frame = WorldFrame(
                MapCamera(middle: middle, zoom: 14.2, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874)),
                anchor: anchor,
                shift: 500,
                rise: 1,
                time: 100
            )
            // Its land at the points asked, and as much more as the coarse tile may be off, is below the screen; the peak is on it.
            func at(_ x: Double, _ y: Double, _ h: Double) -> SIMD3<Double> {
                SIMD3(
                    (x - anchor.x) / anchor.metre,
                    (anchor.y - y) / anchor.metre,
                    frame.up(h)
                )
            }
            guard let p = frame.point(frame.metres(peak, height: 1500)), p.y < frame.size.height - 5, p.y > 0,
                  !frame.sees(
                      low: at(r.west, r.south, 340),
                      high: at(r.east, r.north, 670)
                  ) else { continue }
            var tree = LandTree()
            tree.choose(frame, error: 1, slots: slots, empty: [])
            #expect(
                tree.wishes
                    .contains { $0.key.level >= 14 && LandGrid.parent($0.key, up: Int($0.key.level) - 14) == near },
                "\(north): \(p), \(tree.wishes.count) wishes"
            )
            seen += 1
        }
        #expect(seen > 0, "no camera shows the peak alone")
    }

    /// What the tiles that are not there are asked for with, in the mountains and in the plain: with the highest land of a coarse tile's sixteenth many below and beside the screen would come too, with that of the place itself hardly more than with
    /// five points of it. And a tree that has asked before chooses the same as a new one.
    @Test(arguments: [
        ("Lauterbrunnen", 46.5935, 7.9091, 14.2, 60.0, 180.0, 800.0), (
            "Zermatt",
            46.0207,
            7.7491,
            15.0,
            60.0,
            200.0,
            1600.0
        ), ("Grindelwald", 46.6242, 8.0414, 15.5, 55.0, 150.0, 1050.0),
        ("Bern", 46.948, 7.447, 15.5, 55.0, 90.0, 540.0), ("Zürich", 47.3779, 8.5402, 15.5, 60.0, 15.0, 408.0),
    ])
    func onlyWhatMayBeSeenIsFetched(
        _ name: String,
        _ latitude: Double,
        _ longitude: Double,
        _ zoom: Double,
        _ pitch: Double,
        _ bearing: Double,
        _ ground: Double
    ) throws {
        let o = try Self.overview(), middle = CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            anchor = LocalFrame(middle)
        let frame = WorldFrame(
            MapCamera(middle: middle, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(
                width: 402,
                height: 874
            )),
            anchor: anchor,
            shift: ground,
            rise: 1,
            time: 100
        )
        let eye = anchor.place(SIMD2(frame.eye.x, frame.eye.y)), home = LandGrid.key(9, eye)
        var slots: [TileKey: LandSlot] = [:]
        for t in o.keys {
            let over = LandGrid.parent(home, up: 9 - Int(t.level)), east = abs(Int(t.x) - Int(over.x)),
                north = abs(Int(t.y) - Int(over.y))
            guard Int(t.level) == LandTree.first || east <= 1 && north <= 1 else { continue }
            let blob = try LandMesh(QuantizedMesh(try #require(o.tile(t))), t).blob()
            slots[t] = LandSlot(
                try #require(LandSheet(t, blob)),
                steps: .init(),
                place: slots.count,
                born: 0,
                serial: UInt64(slots.count + 1)
            )
        }
        // Tiles of level 16 as near as they are fetched, by the three ways to say how high their land may be.
        let reach = LandTree.reach(16, error: 1, focal: frame.focal), centre = LandGrid.key(16, eye),
            off = Float(LandGrid.nominal(9))
        var points = 0, whole = 0, sixteenth = 0, missed = 0
        for x in Int(centre.x) - 24 ... Int(centre.x) + 24 { for y in Int(centre.y) - 16 ... Int(centre.y) + 16 {
            let t = TileKey(16, x, y), r = LandGrid.rect(t)
            guard let slot = slots[LandGrid.parent(t, up: 7)], let sheet = slot.sheet else { continue }
            let from = SIMD2(
                (r.west - slot.rect.west) / slot.rect.width,
                (r.north - slot.rect.north) / slot.rect.height
            ), to = SIMD2((r.east - slot.rect.west) / slot.rect.width, (r.south - slot.rect.north) / slot.rect.height)
            let west = (r.west - anchor.x) / anchor.metre, east = (r.east - anchor.x) / anchor.metre,
                south = (anchor.y - r.south) / anchor.metre, north = (anchor.y - r.north) / anchor.metre
            func sees(_ low: Float, _ high: Float) -> Bool {
                frame.sees(
                    low: SIMD3(west, south, frame.up(Double(low))),
                    high: SIMD3(east, north, frame.up(Double(high)))
                )
            }
            let middle = (from + to) / 2,
                five: [Float] = [from, SIMD2(to.x, from.y), SIMD2(from.x, to.y), to, middle].compactMap { sheet.spot(
                    $0.x,
                    $0.y
                )?.height }
            let all = try #require(sheet.heights(from.x, from.y, to.x, to.y)), low = try #require(five.min()),
                high = try #require(five.max())
            let centre = SIMD3((west + east) / 2, (south + north) / 2, frame.up(Double(five[4])))
            guard simd_length(centre - frame.eye) < reach + 150 else { continue }
            let a = SIMD2<Float>(from * 32767), b = SIMD2<Float>(to * 32767),
                big = slot.parts[..<16]
                .filter { $0.count > 0 && $0.west < b.x && $0.east > a.x && $0.north < b.y && $0.south > a.y }
            let isIn = sees(all.low - off, all.high + off)
            let isInByPoints = sees(low - off, high + off), lowest = big.map(\.low).min() ?? slot.low,
                highest = big.map(\.high).max() ?? slot.low + slot.range
            points += isInByPoints ? 1 : 0
            whole += isIn ? 1 : 0
            sixteenth += sees(lowest - off, highest + off) ? 1 : 0
            missed += !isInByPoints && sees(all.low, all.high) ? 1 : 0
        } }
        var tree = LandTree(), fresh = LandTree()
        tree.choose(frame, error: 1, slots: slots, empty: [])
        let first = tree.wishes.map(\.key)
        tree.choose(frame, error: 1, slots: slots, empty: [])
        fresh.choose(frame, error: 1, slots: slots, empty: [])
        #expect(tree.wishes.map(\.key) == first && fresh.wishes.map(\.key) == first && !first.isEmpty)
        print(
            "TILES \(name): of level 16 \(points) by five points (\(missed) of them wrongly left out), \(whole) by all the land there, \(sixteenth) by the coarse tile's sixteenth; \(first.count) wishes"
        )
        #expect(
            whole >= points && whole <= sixteenth && Double(whole) <= Double(points) * 1.15 + 2,
            "\(points), \(whole), \(sixteenth)"
        )
    }

    /// Neighbouring slots of different levels along interior cuts of a clipped parent (quarter cuts `u = 0.5`/`v = waist`
    /// and sixteenth cuts `u = 0.25`/`v = 0.25`, including the exact `world:46.58101,7.94815,16.9,64,75` scene tiles) must
    /// leave zero sky gap from any eye above the land: surface + outer skirts alone leak sky rays under the clipped edge,
    /// while `tree.innerCuts` + `LandMesh.innerSkirt` seal 100% of rays with minimal triangle and CPU cost.
    @Test func clippedParentInnerCutsSealQuarterAndSixteenthSeamsWithNoSkyGap() throws {
        struct TileData {
            var slot: LandSlot
            var vertices: [LandVertex]
            var indices: Data
            var short: Bool
            var corners: Int
        }

        func makeTile(_ key: TileKey, place: Int, serial: UInt64, grid: Int = 8, low: Float = 1200, high: Float = 1500,
                      born: Double = 0, above: LandSheet? = nil,
                      _ surface: (Double, Double) -> Double) throws -> TileData
        {
            let blob = try LandMesh(QuantizedMesh(Self.tile(grid, low: low, high: high, surface)), key).blob()
            let sheet = try #require(LandSheet(key, blob))
            var verts = [LandVertex](
                repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
                count: sheet.points
            )
            let steps = verts.withUnsafeMutableBufferPointer { buf in
                sheet.write(to: buf.baseAddress!, above: above)
            }
            var idxData = Data()
            sheet.blob.read(3, as: UInt8.self) { idxData = Data($0) }
            let slot = LandSlot(
                sheet,
                steps: steps,
                place: place,
                born: born,
                serial: serial,
                aboveLevel: above.map { Int($0.key.level) }
            )
            return TileData(slot: slot, vertices: verts, indices: idxData, short: sheet.short, corners: sheet.corners)
        }

        // Exact `LandShader.landVertex` position and `clip_distance[4]` evaluation.
        struct ShaderVert { var p: SIMD3<Double>; var clip: SIMD4<Double> }
        func evalVertex(_ v: LandVertex, _ t: LandPlace) -> ShaderVert {
            let fx = Double(v.x & 0x7fff) / 32767.0, fy = Double(v.y) / 32767.0
            var p = SIMD3<Double>(
                Double(t.place.x) + fx * Double(t.place.z),
                Double(t.place.y) - fy * Double(t.place.w),
                Double(t.heights.x) + Double(v.h) / 65535.0 * Double(t.heights.y)
            )
            let away = simd_length(p)
            let sat = max(0.0, min(1.0, (away - Double(t.morph.x)) * Double(t.morph.y)))
            let m = 1.0 - (1.0 - sat) * Double(t.morph.z)
            p.z += Double(Float(v.step)) * Double(t.heights.z) * m
            if (v.x & LandMesh.hang) != 0 { p.z -= Double(t.heights.w) }
            let bent = max(0.0, away - LandCurve.begin)
            p.z -= bent * bent / (2 * LandCurve.radius)
            let clip: SIMD4<Double>
            if t.cut.x < -1.5 || (t.cut.z <= 0 && t.cut.w <= 0) {
                clip = SIMD4(1, 1, 1, 1)
            } else {
                clip = SIMD4(fx - Double(t.cut.x), Double(t.cut.z) - fx, fy - Double(t.cut.y), Double(t.cut.w) - fy)
            }
            return ShaderVert(p: p, clip: clip)
        }

        // Clips a triangle against all 4 `clip_distance >= 0` planes (exact hardware clipping).
        func clipTriangle(_ a: ShaderVert, _ b: ShaderVert, _ c: ShaderVert) -> [(
            SIMD3<Double>,
            SIMD3<Double>,
            SIMD3<Double>
        )] {
            var poly = [a, b, c]
            for plane in 0 ..< 4 {
                guard poly.count >= 3 else { return [] }
                var next: [ShaderVert] = []
                next.reserveCapacity(poly.count + 1)
                for i in 0 ..< poly.count {
                    let cur = poly[i], nxt = poly[(i + 1) % poly.count]
                    let dc = cur.clip[plane], dn = nxt.clip[plane]
                    let curIn = dc >= -1e-9, nxtIn = dn >= -1e-9
                    if curIn { next.append(cur) }
                    if curIn != nxtIn {
                        let t = dc / (dc - dn)
                        next.append(ShaderVert(
                            p: cur.p + (nxt.p - cur.p) * t,
                            clip: cur.clip + (nxt.clip - cur.clip) * t
                        ))
                    }
                }
                poly = next
            }
            guard poly.count >= 3 else { return [] }
            var tris: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = []
            for i in 1 ..< (poly.count - 1) { tris.append((poly[0].p, poly[i].p, poly[i + 1].p)) }
            return tris
        }

        // Double-sided Möller-Trumbore ray-triangle hit (`LandPart` draws with `cullMode == .none`).
        func rayHits(
            _ origin: SIMD3<Double>,
            _ dir: SIMD3<Double>,
            _ tris: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)],
            maxT: Double = .infinity
        ) -> Bool {
            for (v0, v1, v2) in tris {
                let e1 = v1 - v0, e2 = v2 - v0
                let h = simd_cross(dir, e2)
                let det = simd_dot(e1, h)
                if abs(det) < 1e-12 { continue }
                let inv = 1.0 / det
                let s = origin - v0
                let u = inv * simd_dot(s, h)
                if u < -1e-6 || u > 1 + 1e-6 { continue }
                let q = simd_cross(s, e1)
                let v = inv * simd_dot(dir, q)
                if v < -1e-6 || u + v > 1 + 1e-6 { continue }
                let t = inv * simd_dot(e2, q)
                if t > 1e-6 && t <= maxT { return true }
            }
            return false
        }

        func collectTriangles(_ tree: LandTree, _ byPlace: [Int: TileData], includeInnerCuts: Bool) -> [(
            SIMD3<Double>,
            SIMD3<Double>,
            SIMD3<Double>
        )] {
            var tris: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = []
            for run in tree.runs {
                guard let td = byPlace[run.place] else { continue }
                let place = tree.places[run.uniform]
                td.indices.withUnsafeBytes { raw in
                    for i in stride(from: run.first, to: run.first + run.count - 2, by: 3) {
                        let i0: Int, i1: Int, i2: Int
                        if td.short {
                            i0 = Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                            i1 = Int(raw.loadUnaligned(fromByteOffset: (i + 1) * 2, as: UInt16.self))
                            i2 = Int(raw.loadUnaligned(fromByteOffset: (i + 2) * 2, as: UInt16.self))
                        } else {
                            i0 = Int(raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
                            i1 = Int(raw.loadUnaligned(fromByteOffset: (i + 1) * 4, as: UInt32.self))
                            i2 = Int(raw.loadUnaligned(fromByteOffset: (i + 2) * 4, as: UInt32.self))
                        }
                        tris.append(contentsOf: clipTriangle(
                            evalVertex(td.vertices[i0], place),
                            evalVertex(td.vertices[i1], place),
                            evalVertex(td.vertices[i2], place)
                        ))
                    }
                }
            }
            if includeInnerCuts {
                for cut in tree.innerCuts {
                    guard let td = byPlace[cut.place] else { continue }
                    let place = tree.places[cut.uniform]
                    let skirtVerts: [LandVertex] = td.vertices.withUnsafeBufferPointer { vBuf in
                        td.indices.withUnsafeBytes { iBuf in
                            LandMesh.innerSkirt(vertices: vBuf, indices: iBuf, short: td.short, indexCount: td.corners,
                                                parts: td.slot.parts, isVertical: cut.isVertical, cut: cut.cut,
                                                span0: cut.span0, span1: cut.span1)
                        }
                    }
                    for i in stride(from: 0, to: skirtVerts.count - 2, by: 3) {
                        tris.append(contentsOf: clipTriangle(
                            evalVertex(skirtVerts[i], place),
                            evalVertex(skirtVerts[i + 1], place),
                            evalVertex(skirtVerts[i + 2], place)
                        ))
                    }
                }
            }
            return tris
        }

        // Exact `world:46.58101,7.94815,16.9,64,75` scene tiles:
        // `z17 (17, 136860, 99455)` = NW quadrant (`q0`) of `z16 (16, 68430, 49727)` = NW sixteenth of `z15 (15, 34215, 24863)`.
        // Its east edge sits along longitude 7.9499817° (middle `u = 0.5` of z16, quarter `u = 0.25` of z15).
        let z15 = TileKey(15, 34215, 24863)
        let z16 = LandGrid.child(z15, 0) // (16, 68430, 49727)
        let z17 = LandGrid.child(z16, 0) // (17, 136860, 99455)
        let z16Rect = LandGrid.rect(z16)
        let z17Rect = LandGrid.rect(z17)

        // Helper: populate z6..deepest ancestors using a consistent world-space height function `worldHeight(lon, lat)`
        // so `deepest.steps.most` stays small (~0 m, matching real mountain tiles where coarser levels follow the same slope).
        func loadAncestors(downTo deepest: TileKey,
                           worldHeight: @escaping (Double, Double) -> Double) throws -> ([TileKey: LandSlot], [
            Int: TileData
        ]) {
            func tileSurface(_ k: TileKey) -> (Double, Double) -> Double {
                let n = Double(1 << Int(k.level))
                let w = Double(k.x) / n * 180 - 180, s = Double(k.y) / n * 180 - 90, deg = 180 / n
                return { u, v in max(1200, min(1950, worldHeight(w + u * deg, s + v * deg))) }
            }
            var slots: [TileKey: LandSlot] = [:], byPlace: [Int: TileData] = [:]
            var nextPlace = 0
            func insert(_ td: TileData) {
                slots[td.slot.key] = td.slot; byPlace[td.slot.place] = td
            }
            let roots = LandGrid.bounds(LandTree.first)
            for y in roots.y { for x in roots.x {
                let k = TileKey(LandTree.first, x, y)
                nextPlace += 1
                insert(try makeTile(k, place: nextPlace, serial: UInt64(nextPlace), grid: 2, low: 1200,
                                    high: 2000) { _, _ in 1340 })
            } }
            var chain: [TileKey] = []
            var cur = deepest
            while cur.level > LandTree.first { chain.append(cur); cur = LandGrid.parent(cur) }
            for k in chain.reversed() where slots[k] == nil {
                nextPlace += 1
                let above = slots[LandGrid.parent(k)]?.sheet
                let grid = k == deepest ? 8 : (k.level >= 14 ? 4 : 2)
                let surf: (Double, Double) -> Double = k.level >= 14 ? tileSurface(k) : { _, _ in 1340 }
                insert(try makeTile(
                    k,
                    place: nextPlace,
                    serial: UInt64(nextPlace),
                    grid: grid,
                    low: 1200,
                    high: 2000,
                    above: above,
                    surf
                ))
            }
            return (slots, byPlace)
        }

        // Steep mountain wall rising uphill toward BOTH east (`+lon`) and south (`-lat`), ~35° slope like Männlichen
        // above Wengen (`46.58101, 7.94815`), strictly inside `[1220, 1950]`.
        let wallRefLon = 7.948608, wallRefLat = 46.582031
        let wallHeight: (Double, Double) -> Double = { lon, lat in
            let eastM = (lon - wallRefLon) * 76_400.0
            let southM = (wallRefLat - lat) * 111_120.0
            return 1260.0 + 0.65 * max(0, eastM) + 0.55 * max(0, southM)
        }
        func childSurface(_ k: TileKey, drop: Double) -> (Double, Double) -> Double {
            let n = Double(1 << Int(k.level))
            let w = Double(k.x) / n * 180 - 180, s = Double(k.y) / n * 180 - 90, deg = 180 / n
            return { u, v in max(1200, min(1950, wallHeight(w + u * deg, s + v * deg) - drop)) }
        }

        // MARK: Case 1 — Quarter cuts (`u = 0.5` and `v = waist` inside z16) with z17 loaded and 14 m drop
        do {
            var (slots, byPlace) = try loadAncestors(downTo: z16, worldHeight: wallHeight)
            let z16Slot = try #require(slots[z16])
            let z16Sheet = try #require(z16Slot.sheet)
            #expect(
                z16Slot.steps.most < 2.0,
                "parent matches z15 slope so only child.steps.edge captures the 14 m drop (steps.most=\(z16Slot.steps.most))"
            )
            let nextPlace = byPlace.count + 1
            let z17Data = try makeTile(
                z17,
                place: nextPlace,
                serial: UInt64(nextPlace),
                grid: 8,
                low: 1200,
                high: 2000,
                above: z16Sheet,
                childSurface(z17, drop: 14.0)
            )
            slots[z17] = z17Data.slot; byPlace[z17Data.slot.place] = z17Data
            #expect(z17Data.slot.steps.edge >= 13.5, "child edge step against parent must record the 14 m ravine")

            // Exact `world:46.58101,7.94815,16.9,64,75` camera looking uphill ENE across `lon 7.9499817°` (`u = 0.5` of z16).
            let at = CLLocationCoordinate2D(latitude: 46.58101, longitude: 7.94815)
            let cam = MapCamera(middle: at, zoom: 16.9, pitch: 64, bearing: 75, size: CGSize(width: 402, height: 874))
            let frame = WorldFrame(cam, anchor: LocalFrame(at), shift: 1330, rise: 1, time: 100)
            var tree = LandTree()
            tree.choose(frame, error: 0.5, slots: slots, empty: [], allowPredict: false)
            #expect(
                tree.innerCuts.contains { $0.key == z16 && $0.isVertical },
                "z16 clipped at u=0.5 must emit a vertical inner cut"
            )
            #expect(
                tree.innerCuts.contains { $0.key == z16 && !$0.isVertical },
                "z16 clipped at v=waist must emit a horizontal inner cut"
            )

            let withoutInner = collectTriangles(tree, byPlace, includeInnerCuts: false)
            let withInner = collectTriangles(tree, byPlace, includeInnerCuts: true)
            let eye = frame.eye, anchor = frame.anchor
            let cutEastX = (z17Rect.east - anchor.x) / anchor.metre - eye.x
            let cutSouthY = (anchor.y - z17Rect.south) / anchor.metre - eye.y

            // Shoot rays across BOTH the vertical cut (`u = 0.5`) and horizontal cut (`v = waist`) from eyes above `z17`.
            // Verify BOTH that baseline leaks rays straight through to infinite sky (`maxT: .infinity`) AND past the seam (`distToCut + 0.5 m`),
            // while inner-cut skirts seal 100% of rays right at the seam.
            var testedV = 0, leakAtSeamWithoutV = 0, skyLeakWithoutV = 0, blockedAtSeamWithV = 0
            for frac in [0.15, 0.35, 0.55, 0.75, 0.9] {
                let yWorld = z17Rect.north + frac * z17Rect.height
                let yRel = (anchor.y - yWorld) / anchor.metre - eye.y
                let hParent = Double(try #require(z16Sheet.spot(mercator: z17Rect.east, yWorld)).height)
                let hChild = Double(try #require(z17Data.slot.sheet?.spot(mercator: z17Rect.east - 1e-10, yWorld))
                    .height)
                for (dx, dy, eyeDz) in [(-40.0, -5.0, 2.0), (-25.0, 8.0, 6.0), (-60.0, 0.0, 14.0)] {
                    let origin = SIMD3<Double>(cutEastX + dx, yRel + dy, frame.up(hChild + eyeDz) - eye.z)
                    for hFrac in [0.1, 0.35, 0.65, 0.9] {
                        let target = SIMD3<Double>(
                            cutEastX,
                            yRel,
                            frame.up(hChild + (hParent - hChild) * hFrac) - eye.z
                        )
                        let distToCut = simd_length(target - origin)
                        let dir = (target - origin) / distToCut
                        testedV += 1
                        if !rayHits(origin, dir, withoutInner, maxT: distToCut + 0.5) { leakAtSeamWithoutV += 1 }
                        if !rayHits(origin, dir, withoutInner) { skyLeakWithoutV += 1 }
                        if rayHits(origin, dir, withInner, maxT: distToCut + 0.5) { blockedAtSeamWithV += 1 }
                    }
                }
            }
            #expect(
                leakAtSeamWithoutV == testedV,
                "baseline without inner skirts must leak every ray past the u=0.5 cut (leaked=\(leakAtSeamWithoutV)/\(testedV))"
            )
            #expect(
                skyLeakWithoutV > 0,
                "baseline without inner skirts must leak rays straight into sky under the uphill wall (skyLeaks=\(skyLeakWithoutV)/\(testedV))"
            )
            #expect(
                blockedAtSeamWithV == testedV,
                "inner-cut skirt along u=0.5 must seal 100% of rays at the seam (blocked=\(blockedAtSeamWithV)/\(testedV))"
            )

            var testedH = 0, leakAtSeamWithoutH = 0, skyLeakWithoutH = 0, blockedAtSeamWithH = 0
            for frac in [0.15, 0.4, 0.65, 0.88] {
                let xWorld = z17Rect.west + frac * z17Rect.width
                let xRel = (xWorld - anchor.x) / anchor.metre - eye.x
                let hParent = Double(try #require(z16Sheet.spot(mercator: xWorld, z17Rect.south)).height)
                let hChild = Double(try #require(z17Data.slot.sheet?.spot(mercator: xWorld, z17Rect.south - 1e-10))
                    .height)
                for (dx, dy, eyeDz) in [(0.0, 35.0, 2.0), (-12.0, 25.0, 10.0)] {
                    let origin = SIMD3<Double>(xRel + dx, cutSouthY + dy, frame.up(hChild + eyeDz) - eye.z)
                    for hFrac in [0.1, 0.5, 0.9] {
                        let target = SIMD3<Double>(
                            xRel,
                            cutSouthY,
                            frame.up(hChild + (hParent - hChild) * hFrac) - eye.z
                        )
                        let distToCut = simd_length(target - origin)
                        let dir = (target - origin) / distToCut
                        testedH += 1
                        if !rayHits(origin, dir, withoutInner, maxT: distToCut + 0.5) { leakAtSeamWithoutH += 1 }
                        if !rayHits(origin, dir, withoutInner) { skyLeakWithoutH += 1 }
                        if rayHits(origin, dir, withInner, maxT: distToCut + 0.5) { blockedAtSeamWithH += 1 }
                    }
                }
            }
            #expect(
                leakAtSeamWithoutH == testedH,
                "baseline without inner skirts must leak every ray past the v=waist cut (leaked=\(leakAtSeamWithoutH)/\(testedH))"
            )
            #expect(
                skyLeakWithoutH > 0,
                "baseline without inner skirts must leak rays straight into sky under the south wall (skyLeaks=\(skyLeakWithoutH)/\(testedH))"
            )
            #expect(
                blockedAtSeamWithH == testedH,
                "inner-cut skirt along v=waist must seal 100% of rays at the seam (blocked=\(blockedAtSeamWithH)/\(testedH))"
            )
        }

        // MARK: Case 2 — Sixteenth cuts (`u = 0.25` and `v = 0.25` inside z15 with z16 skipped and z17 mounted on z15)
        do {
            var (slots, byPlace) = try loadAncestors(downTo: z15, worldHeight: wallHeight)
            let z15Slot = try #require(slots[z15])
            let z15Sheet = try #require(z15Slot.sheet)
            let nextPlace = byPlace.count + 1
            let z17Data = try makeTile(
                z17,
                place: nextPlace,
                serial: UInt64(nextPlace),
                grid: 8,
                low: 1200,
                high: 2000,
                above: z15Sheet,
                childSurface(z17, drop: 18.0)
            )
            slots[z17] = z17Data.slot; byPlace[z17Data.slot.place] = z17Data
            #expect(slots[z16] == nil, "z16 must be absent to exercise sixteenth inner cuts on z15")

            let at = CLLocationCoordinate2D(latitude: 46.58101, longitude: 7.94815)
            let cam = MapCamera(middle: at, zoom: 16.9, pitch: 64, bearing: 75, size: CGSize(width: 402, height: 874))
            let frame = WorldFrame(cam, anchor: LocalFrame(at), shift: 1330, rise: 1, time: 100)
            var tree = LandTree()
            tree.choose(frame, error: 0.5, slots: slots, empty: [], allowPredict: false)
            #expect(
                tree.innerCuts.contains { $0.key == z15 && $0.isVertical && $0.cut <= 8200 },
                "z15 must emit sixteenth vertical cut at u=0.25"
            )
            #expect(
                tree.innerCuts.contains { $0.key == z15 && !$0.isVertical && $0.cut <= 8200 },
                "z15 must emit sixteenth horizontal cut at v=0.25"
            )

            let withoutInner = collectTriangles(tree, byPlace, includeInnerCuts: false)
            let withInner = collectTriangles(tree, byPlace, includeInnerCuts: true)
            let eye = frame.eye, anchor = frame.anchor
            let cutEastX = (z17Rect.east - anchor.x) / anchor.metre - eye.x
            let cutSouthY = (anchor.y - z17Rect.south) / anchor.metre - eye.y

            var tested = 0, leakWithout = 0, blockedWith = 0
            for frac in [0.15, 0.5, 0.85] {
                let yWorld = z17Rect.north + frac * z17Rect.height
                let yRel = (anchor.y - yWorld) / anchor.metre - eye.y
                let hParent = Double(try #require(z15Sheet.spot(mercator: z17Rect.east, yWorld)).height)
                let hChild = Double(try #require(z17Data.slot.sheet?.spot(mercator: z17Rect.east - 1e-10, yWorld))
                    .height)
                let origin = SIMD3<Double>(cutEastX - 35.0, yRel, frame.up(hChild + 3.0) - eye.z)
                for hFrac in [0.1, 0.5, 0.9] {
                    let target = SIMD3<Double>(cutEastX, yRel, frame.up(hChild + (hParent - hChild) * hFrac) - eye.z)
                    let distToCut = simd_length(target - origin)
                    let dir = (target - origin) / distToCut
                    tested += 1
                    if !rayHits(origin, dir, withoutInner, maxT: distToCut + 0.5) { leakWithout += 1 }
                    if rayHits(origin, dir, withInner, maxT: distToCut + 0.5) { blockedWith += 1 }
                }
            }
            for frac in [0.15, 0.5, 0.85] {
                let xWorld = z17Rect.west + frac * z17Rect.width
                let xRel = (xWorld - anchor.x) / anchor.metre - eye.x
                let hParent = Double(try #require(z15Sheet.spot(mercator: xWorld, z17Rect.south)).height)
                let hChild = Double(try #require(z17Data.slot.sheet?.spot(mercator: xWorld, z17Rect.south - 1e-10))
                    .height)
                let origin = SIMD3<Double>(xRel, cutSouthY + 35.0, frame.up(hChild + 3.0) - eye.z)
                for hFrac in [0.1, 0.5, 0.9] {
                    let target = SIMD3<Double>(xRel, cutSouthY, frame.up(hChild + (hParent - hChild) * hFrac) - eye.z)
                    let distToCut = simd_length(target - origin)
                    let dir = (target - origin) / distToCut
                    tested += 1
                    if !rayHits(origin, dir, withoutInner, maxT: distToCut + 0.5) { leakWithout += 1 }
                    if rayHits(origin, dir, withInner, maxT: distToCut + 0.5) { blockedWith += 1 }
                }
            }
            #expect(
                leakWithout == tested,
                "sixteenth cut baseline without inner skirts must leak every ray past the cut (leaked=\(leakWithout)/\(tested))"
            )
            #expect(
                blockedWith == tested,
                "sixteenth inner-cut skirts must seal 100% of rays at the seam (blocked=\(blockedWith)/\(tested))"
            )
        }

        // MARK: Case 3 — Non-zero morph `step` during fade-in & zero skirt poke-above parent surface
        do {
            let parentSurface: (Double, Double) -> Double = { u, v in 1300 + 80 * u + 40 * v }
            var (slots, byPlace) = try loadAncestors(downTo: z16, worldHeight: { _, _ in 1340 })
            // Rebuild z16 with `born = 99.9` (`frame.time = 100` -> `shown = 0.4` -> active morph `m > 0`) against flat 1340 m z15!
            let z15Sheet = try #require(slots[z15]?.sheet)
            let z16Place = try #require(slots[z16]?.place)
            let morphedZ16 = try makeTile(
                z16,
                place: z16Place,
                serial: UInt64(z16Place),
                grid: 8,
                low: 1200,
                high: 1500,
                born: 99.9,
                above: z15Sheet,
                parentSurface
            )
            slots[z16] = morphedZ16.slot; byPlace[z16Place] = morphedZ16
            let z16Sheet = try #require(morphedZ16.slot.sheet)
            let z17Place = byPlace.count + 1
            let z17Data = try makeTile(
                z17,
                place: z17Place,
                serial: UInt64(z17Place),
                grid: 8,
                low: 1200,
                high: 1500,
                born: 0,
                above: z16Sheet
            ) { u, v in
                parentSurface(u * 0.5, 0.5 + v * 0.5) - 12.0
            }
            slots[z17] = z17Data.slot; byPlace[z17Place] = z17Data

            let at = CLLocationCoordinate2D(latitude: 46.58101, longitude: 7.94815)
            let cam = MapCamera(middle: at, zoom: 16.9, pitch: 64, bearing: 75, size: CGSize(width: 402, height: 874))
            let frame = WorldFrame(cam, anchor: LocalFrame(at), shift: 1330, rise: 1, time: 100)
            var tree = LandTree()
            tree.choose(frame, error: 0.5, slots: slots, empty: [], allowPredict: false)
            let cut = try #require(tree.innerCuts.first { $0.key == z16 && $0.isVertical })
            let skirtVerts: [LandVertex] = morphedZ16.vertices.withUnsafeBufferPointer { vBuf in
                morphedZ16.indices.withUnsafeBytes { iBuf in
                    LandMesh.innerSkirt(
                        vertices: vBuf,
                        indices: iBuf,
                        short: morphedZ16.short,
                        indexCount: morphedZ16.corners,
                        parts: morphedZ16.slot.parts,
                        isVertical: cut.isVertical,
                        cut: cut.cut,
                        span0: cut.span0,
                        span1: cut.span1
                    )
                }
            }
            #expect(!skirtVerts.isEmpty)
            let hTolerance = Double(z16Sheet.range) / 65535.0 + 0.02
            for v in skirtVerts where (v.x & LandMesh.hang) == 0 {
                let ux = Double(v.x) / 32767.0, vy = Double(v.y) / 32767.0
                let vHeight = Double(z16Sheet.low) + Double(v.h) / 65535.0 * Double(z16Sheet.range)
                let surf = try #require(z16Sheet.spot(ux, vy))
                #expect(
                    abs(vHeight - Double(surf.height)) <= hTolerance,
                    "skirt top must lie on parent surface (got \(vHeight) vs \(surf.height))"
                )
                // Verify interpolated `step` matches parent morph step at the cut too.
                let z15Surf = try #require(z15Sheet.spot(
                    mercator: z16Rect.west + ux * z16Rect.width,
                    z16Rect.north + vy * z16Rect.height
                ))
                let expectedStep = Double(z15Surf.height) - Double(surf.height)
                #expect(
                    abs(Double(Float(v.step)) - expectedStep) < 0.3,
                    "skirt top step must match parent morph (got \(v.step) vs \(expectedStep))"
                )
            }
        }

        // MARK: Case 4 — All 16 combinations of loaded children emit inner cuts along every uncovered/loaded sibling boundary
        do {
            let target = z16
            let midLat = atan(sinh(.pi * (1 - (z16Rect.north + z16Rect.south)))) * 180 / .pi
            let midLon = (z16Rect.west + z16Rect.east) * 180 - 180
            let center = CLLocationCoordinate2D(latitude: midLat, longitude: midLon)
            let cam = MapCamera(middle: center, zoom: 16.0, pitch: 0, bearing: 0, size: CGSize(width: 900, height: 900))
            let frame = WorldFrame(cam, anchor: LocalFrame(center), shift: 1340, rise: 1, time: 100)
            let (baseSlots, baseByPlace) = try loadAncestors(downTo: target, worldHeight: { _, _ in 1340 })
            let targetSlot = try #require(baseSlots[target])
            let waistQ = Int((targetSlot.waist * Double(LandMesh.full)).rounded())
            for mask in 1 ..< 15 {
                var slots = baseSlots
                var nextPlace = baseByPlace.count + 1
                for q in 0 ..< 4 where (mask & (1 << q)) != 0 {
                    let c = LandGrid.child(target, q)
                    nextPlace += 1
                    slots[c] = try makeTile(
                        c,
                        place: nextPlace,
                        serial: UInt64(nextPlace),
                        grid: 4,
                        low: 1200,
                        high: 1500
                    ) { _, _ in 1330 }.slot
                }
                var tree = LandTree()
                tree.choose(frame, error: 0.5, slots: slots, empty: [], allowPredict: false)
                let cuts = tree.innerCuts.filter { $0.key == target }
                // For every uncovered quadrant `q` adjacent to a loaded sibling `sib`, verify an inner cut seals that shared half-edge.
                for q in 0 ..< 4 where (mask & (1 << q)) == 0 {
                    let hSib = q ^ 1 // east/west neighbour across `u = 0.5`
                    if (mask & (1 << hSib)) != 0 {
                        let vMid = (q >> 1) == 0 ? waistQ / 2 : (waistQ + 32767) / 2
                        let hasV = cuts.contains { c in
                            c.isVertical && abs(Int(c.cut) - 16384) <= 2 && Int(c.span0) <= vMid && Int(c.span1) >= vMid
                        }
                        #expect(hasV, "mask=\(mask) q\(q)/q\(hSib): missing vertical inner cut along u=0.5")
                    }
                    let vSib = q ^ 2 // north/south neighbour across `v = waist`
                    if (mask & (1 << vSib)) != 0 {
                        let uMid = (q & 1) == 0 ? 8192 : 24575
                        let hasH = cuts.contains { c in
                            !c
                                .isVertical && abs(Int(c.cut) - waistQ) <= 2 && Int(c.span0) <= uMid && Int(c.span1) >=
                                uMid
                        }
                        #expect(hasH, "mask=\(mask) q\(q)/q\(vSib): missing horizontal inner cut along v=waist")
                    }
                }
            }
        }

        // MARK: Case 5 — Budget & build speed on a realistic 64×64 mountain tile (~8,192 surface triangles)
        do {
            let td = try makeTile(z16, place: 1, serial: 1, grid: 64, low: 1200, high: 2000) { u, v in
                1500 + 250 * u + 150 * sin(u * 6) * cos(v * 5)
            }
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let vVerts: [LandVertex] = td.vertices.withUnsafeBufferPointer { vBuf in
                td.indices.withUnsafeBytes { iBuf in
                    LandMesh.innerSkirt(vertices: vBuf, indices: iBuf, short: td.short, indexCount: td.corners,
                                        parts: td.slot.parts, isVertical: true, cut: 16383, span0: 0, span1: 32767)
                }
            }
            let hVerts: [LandVertex] = td.vertices.withUnsafeBufferPointer { vBuf in
                td.indices.withUnsafeBytes { iBuf in
                    LandMesh.innerSkirt(vertices: vBuf, indices: iBuf, short: td.short, indexCount: td.corners,
                                        parts: td.slot.parts, isVertical: false, cut: 16383, span0: 0, span1: 32767)
                }
            }
            let tookMs = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
            let vTris = vVerts.count / 3, hTris = hVerts.count / 3
            print(
                "innerSkirt 64x64 mountain tile: vTris=\(vTris) hTris=\(hTris) both=\(String(format: "%.3f", tookMs)) ms"
            )
            #expect(vTris >= 64 && vTris <= 400, "vertical inner skirt triangles should be compact (got \(vTris))")
            #expect(hTris >= 64 && hTris <= 400, "horizontal inner skirt triangles should be compact (got \(hTris))")
            #expect(tookMs < 20.0, "building two full-span inner skirts must be fast even in debug (took \(tookMs) ms)")
        }
    }

    /// A tile in its file that goes over to another level than the one above it now is made anew: that is told by its head, before all of its points and triangles are looked through.
    @Test func aTileJoinedToAnotherIsNotLookedThrough() throws {
        let k = TileKey(13, 8530, 6232), sheet = try Self.sheet(k) { x, y in 300 + 40 * x + 20 * y }
        var all = [LandVertex](
            repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
            count: sheet.points
        )
        let whole = try all.withUnsafeMutableBufferPointer { try LandStore.bake(
            sheet,
            $0.baseAddress!,
            sheet.write(to: $0.baseAddress!, above: nil),
            aboveLevel: 11
        ) }
        // (its corners name points that it does not have)
        var w = TileBlob.Writer()
        for i in 0 ..<
            8 { w.add(i == 3 ? [UInt8](repeating: 255, count: whole.size(3)) : whole.array(i, as: UInt8.self)) }
        let damaged = try w.blob()
        func name(_ b: LandStore
            .Baked)
            -> String
        {
            switch b { case .whole: "whole"; case .joinedToAnother: "joined to another"; case .damaged: "damaged" }
        }
        #expect(name(LandStore.look(k, whole, above: 11)) == "whole" && name(LandStore.look(k, damaged, above: 11)) ==
            "damaged")
        #expect(name(LandStore.look(k, whole, above: 12)) == "joined to another")
        #expect(name(LandStore.look(k, damaged, above: 12)) == "joined to another", "it was looked through for nothing")
    }

    /// What was made for tiles that are there stays, however much of it there is: made anew all at once it would take a frame. What belongs to tiles that are gone goes, and that is not looked for in each frame.
    @Test func whatIsMadeForTilesStaysAsLongAsThey() {
        struct Strip: Hashable { var serial: UInt64, cut: Int }
        var kept = KeptWithTiles<Strip, Int>(), looks = 0
        func tidy(_ there: ClosedRange<UInt64>) {
            kept.tidy(\.serial) { looks += 1; return Set(there) }
        }
        for i in 0 ..< 300 { kept[Strip(serial: UInt64(i / 3), cut: i % 3)] = i }
        for _ in 0 ..< 50 { tidy(0 ... 99) }
        #expect(
            kept.count == 300 && kept[Strip(serial: 99, cut: 2)] == 299,
            "\(kept.count) of 300 are left, and all their tiles are there"
        )
        #expect(looks == 1, "looked through \(looks) times in 50 frames")
        for i in 300 ..< 700 { kept[Strip(serial: UInt64(i / 3), cut: i % 3)] = i }
        tidy(200 ... 233)
        #expect(
            kept
                .count == 100 && kept[Strip(serial: 199, cut: 0)] == nil && kept[Strip(serial: 200, cut: 0)] == 600 &&
                looks == 2,
            "\(kept.count) are left of 34 tiles"
        )
    }

    /// A kept tile whose grid touches no triangle is damaged: no place could be found on it. And a tile whose neighbour above says nothing is written all the same, to the last point: that is the graphics chip's memory.
    @Test func aTileThatFindsNothingLeavesNoPointUnwritten() throws {
        let k = TileKey(13, 8530, 6232), fine = LandGrid.child(k, 1),
            above = try Self.sheet(k) { x, y in 300 + 40 * x + 20 * y },
            sheet = try Self.sheet(fine) { x, y in 320 + 20 * x + 10 * y }
        let none = LandVertex(x: 1, y: 2, h: 3, lean: SIMD2(4, 5), step: 77, leanAbove: SIMD2(6, 7))
        func written(_ s: LandSheet, above: LandSheet?) -> (all: [LandVertex], steps: LandSheet.Steps) {
            var all = [LandVertex](repeating: none, count: s.points)
            let steps = all.withUnsafeMutableBufferPointer { s.write(to: $0.baseAddress!, above: above) }
            return (all, steps)
        }
        let own = written(above, above: nil), blob = try own.all.withUnsafeBufferPointer { try LandStore.bake(
            above,
            $0.baseAddress!,
            own.steps,
            aboveLevel: 12
        ) }
        #expect(LandStore.unbake(k, blob) != nil)
        var w = TileBlob.Writer()
        for i in 0 ..< 8 { w.add(i == 4 ? [UInt8](repeating: 0, count: blob.size(4)) : i == 5 ? [] : blob.array(
            i,
            as: UInt8.self
        )) }
        let empty = try w.blob()
        #expect(LandStore.unbake(k, empty) == nil)
        let deaf = LandSheet(
            baked: k,
            blob: empty,
            low: above.low,
            range: above.range,
            parts: above.parts,
            points: above.points,
            corners: above.corners,
            short: above.short,
            squares: above.squares,
            lidSquares: 0,
            lidPoint: above.points
        )
        #expect(deaf.spot(0.5, 0.5) == nil)
        let points = try #require(LandMesh(sheet.blob)).points
        for v in [written(sheet, above: deaf).all, written(sheet, above: nil).all] {
            #expect(v.count == points.count && zip(v, points)
                .allSatisfy {
                    ($0.x, $0.y, $0.h) == ($1.x, $1.y, $1.h) && $0.lean == $1.lean && $0.step == 0 && $0.leanAbove == $1
                        .lean
                })
        }
    }

    /// A tile that finds nothing on the one above it, since that cannot be read, stands by itself. It is not taken for one that lies on it: when that comes anew they are joined. And one that lies on another tile stays there meanwhile.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aTileThatFoundNothingIsJoinedLater() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            first = LandGrid.key(
                LandTree.first,
                CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
            )
        let fine = LandGrid.key(14, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)),
            parent = LandGrid.parent(fine), store = LandStore()
        func put(_ k: TileKey, _ height: Double) async throws {
            store.put(
                k,
                try LandMesh(QuantizedMesh(Self.tile(4, low: 500, high: 600) { _, _ in height }), k).blob(),
                gpu,
                now: { 1 }
            ) {}
            for _ in 0 ..< 400
                where store.slots[k]?.sheet == nil || store.isBusy { try await Task.sleep(for: .milliseconds(5)) }
            try #require(store.slots[k]?.sheet != nil && !store.isBusy)
        }
        /// The tile as if its grid could not be read: no place is found on it.
        func deafen(_ k: TileKey) throws {
            let s = try #require(store.slots[k]?.sheet)
            var w = TileBlob.Writer()
            for i in 0 ..< 4 { w.add(s.blob.array(i, as: UInt8.self)) }
            w.add([UInt32](repeating: 0, count: s.squares * s.squares + 1))
            w.add([UInt32]())
            let deaf = LandSheet(
                baked: k,
                blob: try w.blob(),
                low: s.low,
                range: s.range,
                parts: s.parts,
                points: s.points,
                corners: s.corners,
                short: s.short,
                squares: s.squares,
                lidSquares: 0,
                lidPoint: s.points
            )
            try #require(deaf.spot(0.5, 0.5) == nil)
            store.slots[k]?.sheet = deaf
        }
        try await put(first, 510)
        try await put(parent, 540)
        try deafen(parent)
        try await put(fine, 560)
        #expect(
            store.slots[fine]?.steps.most == 0 && store.slots[fine]?.aboveLevel == Int(fine.level),
            "it is taken for one on level \(store.slots[fine]?.aboveLevel ?? -1)"
        )
        // The one above comes anew, whole.
        store.slots[parent] = nil
        try await put(parent, 540)
        #expect(
            store.slots[fine]?.aboveLevel == Int(parent.level) && abs((store.slots[fine]?.steps.most ?? 0) - 20) < 0.1,
            "not joined: level \(store.slots[fine]?.aboveLevel ?? -1), \(store.slots[fine]?.steps.most ?? -1) m"
        )
    }

    /// While a tile is baked anew onto the one above it, that one may be baked anew itself, or the map may go: whatever stays is joined all the same.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aTileIsJoinedWhateverHappensMeanwhile() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            bern = CLLocationCoordinate2D(
                latitude: 46.9489,
                longitude: 7.4391
            )
        for goes in [false, true] {
            // The finest, the one above it, and the one above that, in the order they come in; the overview's tiles stay when the map goes.
            let fine = LandGrid.key(goes ? 9 : 14, bern), parent = LandGrid.parent(fine), over = LandGrid.parent(
                parent
            ),
                store = LandStore()
            func put(_ k: TileKey) async throws {
                store.put(
                    k,
                    try LandMesh(QuantizedMesh(Self.tile(4, low: 500, high: 600) { _, _ in 540 }), k).blob(),
                    gpu,
                    now: { 1 }
                ) {}
                for _ in 0 ..< 400 where store.slots[k]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
                try #require(store.slots[k]?.sheet != nil)
            }
            var isHeld = true, waits = false
            store.beforeJoin = { k in
                guard k == fine else { return }
                waits = true
                while isHeld { try? await Task.sleep(for: .milliseconds(2)) }
            }
            try await put(LandGrid.key(LandTree.first, bern))
            try await put(fine)
            #expect(store.slots[fine]?.aboveLevel == LandTree.first)
            try await put(parent)
            for _ in 0 ..< 400 where !waits { try await Task.sleep(for: .milliseconds(5)) }
            #expect(waits && store.slots[parent]?.aboveLevel == LandTree.first)
            if goes { store.clear(gpu) } else {
                let was = store.slots[parent]?.serial
                try await put(over)
                for _ in 0 ..< 400
                    where store.slots[parent]?
                    .aboveLevel != Int(over.level) { try await Task.sleep(for: .milliseconds(5)) }
                #expect(store.slots[parent]?.aboveLevel == Int(over.level) && store.slots[parent]?.serial != was)
            }
            isHeld = false
            for _ in 0 ..< 400 where store.isBusy { try await Task.sleep(for: .milliseconds(5)) }
            #expect(
                !store.isBusy && store.slots[fine]?.aboveLevel == Int(parent.level),
                "\(goes ? "the map went" : "the parent was joined itself"): it is on level \(store.slots[fine]?.aboveLevel ?? -1)"
            )
        }
    }

    /// A strip under a line in a tile is as much of a wall as the land it hangs from, on this level and on the coarser one.
    @Test func aStripIsAsMuchOfAWallAsItsLand() {
        func corner(_ x: UInt16, _ y: UInt16, _ wall: Int) -> LandVertex {
            LandVertex(
                x: x,
                y: y,
                h: 30_000,
                lean: LandMesh.Point.lean(SIMD2(0.3, -0.2), wall: wall),
                step: 2,
                leanAbove: LandMesh.Point.lean(SIMD2(-0.1, 0.4), wall: 3 - wall)
            )
        }
        let all = [corner(0, 0, 3), corner(32767, 0, 0), corner(0, 32767, 3), corner(32767, 32767, 0)],
            corners: [UInt16] = [
                0,
                2,
                1,
                1,
                2,
                3
            ]
        var parts = [LandMesh.Part](repeating: LandMesh.Part(first: 6), count: 17)
        parts[0] = LandMesh.Part(first: 0, count: 6, west: 0, north: 0, east: 32767, south: 32767, low: 0, high: 1)
        func strip(_ isVertical: Bool, _ cut: UInt16) -> [LandVertex] {
            all.withUnsafeBufferPointer { v in corners.withUnsafeBytes { LandMesh.innerSkirt(
                vertices: v,
                indices: $0,
                short: true,
                indexCount: 6,
                parts: parts,
                isVertical: isVertical,
                cut: cut,
                span0: 0,
                span1: 32767
            ) } }
        }
        let across = strip(false, 16_000), along = strip(true, 8192)
        #expect(across.count >= 6 && along.count >= 6)
        for v in across + along {
            let x = Float(v.x & 0x7fff) / 32767, part = 3 * (1 - x)
            #expect(
                abs(Float(v.wall) - part) <= 0.51 && abs(Float(LandMesh.Point.wall(v.leanAbove)) - (3 - part)) <= 0.51,
                "at \(x): \(v.wall), \(LandMesh.Point.wall(v.leanAbove))"
            )
            #expect(simd_distance(SIMD2<Float>(v.lean) / 127, SIMD2(0.3, -0.2)) < 0.025 && simd_distance(
                SIMD2<Float>(v.leanAbove) / 127,
                SIMD2(-0.1, 0.4)
            ) < 0.025)
        }
        #expect(across.contains { $0.wall == 3 } && across.contains { $0.wall == 0 } && along
            .allSatisfy { $0.wall == 2 })
    }

    /// Along a border of two settled neighbour tiles, the light-mode snow shade must differ by no more than within a tile,
    /// for every adjacent level pair `(L, L-1)` allowed by `LandTree` (`7/6` through `18/17`) — both under direct loading
    /// (`visitVirtual`) and after out-of-order / zoom-out parent arrival (`LandStore.rebakeDirectChildren`) — while strictly
    /// foreground tiles inside `0.68 * reach` still skip covered intermediate ancestors.
    @Test @MainActor func settledNeighborBordersHaveSeamlessShadingAcrossAllAllowedLevelPairs() async throws {
        struct BuiltTile {
            var slot: LandSlot
            var vertices: [LandVertex]
            var grid: Int
        }
        func buildTile(_ key: TileKey, place: Int, serial: UInt64, grid: Int, low: Float, high: Float,
                       born: Double = 0, above: LandSheet?, _ surface: (Double, Double) -> Double) throws -> BuiltTile
        {
            let blob = try LandMesh(QuantizedMesh(Self.tile(grid, low: low, high: high, surface)), key).blob()
            let sheet = try #require(LandSheet(key, blob))
            var verts = [LandVertex](
                repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
                count: sheet.points
            )
            let steps = verts.withUnsafeMutableBufferPointer { buf in sheet.write(to: buf.baseAddress!, above: above) }
            let slot = LandSlot(
                sheet,
                steps: steps,
                place: place,
                born: born,
                serial: serial,
                aboveLevel: above.map { Int($0.key.level) }
            )
            return BuiltTile(slot: slot, vertices: verts, grid: grid)
        }

        // Exact `LandShader.landVertex` + `LandShader.landShaded` light-mode snow luminance evaluator.
        let sun = simd_normalize(SIMD3<Double>(-0.55, 0.45, 0.70))
        func snowLuminance(lean: SIMD2<Double>, away: Double) -> Double {
            let l2 = min(0.9999, simd_dot(lean, lean))
            var up = SIMD3<Double>(lean.x, lean.y, sqrt(max(0.0, 1.0 - l2)))
            let smoothFar = max(0.0, min(1.0, (away - 12000.0) / 78000.0))
            let farT = smoothFar * smoothFar * (3.0 - 2.0 * smoothFar)
            up = simd_normalize(SIMD3<Double>(up.x * (1.0 + 1.6 * farT), up.y * (1.0 + 1.6 * farT), up.z))
            let steep = 1.0 - up.z
            let light = simd_dot(up, sun) - sun.z
            let shade = max(0.0, min(1.0, max(0.0, -light) * 0.95 + steep * 0.42))
            let glow = max(0.0, min(1.0, light * 1.6 - steep * 0.5))
            let steepT = max(0.0, min(1.0, steep / 0.012))
            let groundScale = 1.0 - (0.022 + 0.028 * steepT * steepT * (3.0 - 2.0 * steepT))
            let ground = SIMD3<Double>(0.95, 0.96, 0.98) * groundScale
            let houseT = max(0.0, min(1.0, (away - 600.0) / 3400.0))
            let house = 1.0 - houseT * houseT * (3.0 - 2.0 * houseT)
            let coldFar = SIMD3<Double>(0.6, 0.61, 0.62), coldNear = SIMD3<Double>(0.75, 0.755, 0.76)
            let cold = coldFar + (coldNear - coldFar) * house
            let c = ground + (ground * cold - ground) * min(1.0, shade)
            let rgb = c + (SIMD3<Double>(1, 1, 1) - c) * min(0.85, glow * 0.8)
            return 0.3 * rgb.x + 0.59 * rgb.y + 0.11 * rgb.z
        }

        // Evaluates shaded luminance on `tile` at tile-local normalized coords `(fx, fy)` (`0...1`) via nearest grid vertex interpolation.
        func sampleLuminance(_ tile: BuiltTile, _ place: LandPlace, fx: Double, fy: Double) -> Double {
            let g = tile.grid
            let ix = min(g, max(0, Int((fx * Double(g)).rounded())))
            let iy = min(g, max(0, Int((fy * Double(g)).rounded())))
            let v = tile.vertices[iy * (g + 1) + ix]
            let vx = Double(v.x & 0x7fff) / 32767.0, vy = Double(v.y) / 32767.0
            let p = SIMD3<Double>(
                Double(place.place.x) + vx * Double(place.place.z),
                Double(place.place.y) - vy * Double(place.place.w),
                Double(place.heights.x) + Double(v.h) / 65535.0 * Double(place.heights.y)
            )
            let away = simd_length(p)
            let sat = max(0.0, min(1.0, (away - Double(place.morph.x)) * Double(place.morph.y)))
            let m = 1.0 - (1.0 - sat) * Double(place.morph.z)
            let lean0 = SIMD2<Double>(Double(v.lean.x), Double(v.lean.y))
            let leanA = SIMD2<Double>(Double(v.leanAbove.x), Double(v.leanAbove.y))
            let lean = (lean0 + (leanA - lean0) * m) / 127.0 * Double(place.heights.z)
            return snowLuminance(lean: lean, away: away)
        }

        // MARK: Part 1 — Every adjacent level pair (7/6 .. 18/17) under direct loading (`allowPredict: true`)
        let center = CLLocationCoordinate2D(latitude: 46.58101, longitude: 7.94815)
        let size = CGSize(width: 402, height: 874)
        let error = 0.5
        let grid = 12
        var verifiedPairs = 0

        for fineLevel in (LandTree.first + 1) ... LandTree.last {
            // Pick a zoom so `LandTree.reach(fineLevel)` crosses the middle of the 64°-tilted screen, guaranteeing a settled `(fineLevel, fineLevel - 1)` border.
            let probeCam = MapCamera(middle: center, zoom: 12, pitch: 64, bearing: 75, size: size)
            let probeFrame = WorldFrame(probeCam, anchor: LocalFrame(center), shift: 2100, rise: 1, time: 100)
            let targetDist = LandTree.reach(fineLevel, error: error, focal: probeFrame.focal) * 1.02
            let eyeDist12 = simd_length(probeFrame.eye - SIMD3(probeFrame.anchor.metres(center), 0))
            let zoom = max(5.0, min(19.0, 12.0 + log2(eyeDist12 / targetDist)))
            let cam = MapCamera(middle: center, zoom: zoom, pitch: 64, bearing: 75, size: size)
            let frame = WorldFrame(cam, anchor: LocalFrame(center), shift: 2100, rise: 1, time: 100)

            // Smooth alpine snow slope for levels < fineLevel; noisy striped LiDAR ridges ONLY on `fineLevel` (just like real z18 vs z17!).
            let fineRectSample = LandGrid.rect(LandGrid.key(fineLevel, center))
            let tileWidthM = fineRectSample.width / frame.anchor.metre
            let stripeAmp = max(0.3, min(140.0, tileWidthM * 0.045))
            func tileSurface(_ k: TileKey) -> (Double, Double) -> Double {
                let n = Double(1 << Int(k.level))
                let w = Double(k.x) / n * 180 - 180, s = Double(k.y) / n * 180 - 90, deg = 180 / n
                let isNoisyFine = Int(k.level) == fineLevel
                return { u, v in
                    let lon = w + u * deg, lat = s + v * deg
                    let base = 2100.0 + (lon - center.longitude) * 180.0 + (lat - center.latitude) * 140.0
                    let ripple = isNoisyFine ? stripeAmp * sin(u * .pi * 6.0 + v * .pi * 2.0) : 0.0
                    return max(150.0, min(4650.0, base + ripple))
                }
            }

            var slots: [TileKey: LandSlot] = [:], built: [Int: BuiltTile] = [:], nextPlace = 0
            func nearestAnc(_ k: TileKey) -> LandSlot? {
                var p = k
                while p.level > LandTree.first {
                    p = LandGrid.parent(p)
                    if let s = slots[p] { return s }
                }
                return nil
            }
            let roots = LandGrid.bounds(LandTree.first)
            for y in roots.y { for x in roots.x {
                let k = TileKey(LandTree.first, x, y)
                nextPlace += 1
                let b = try buildTile(
                    k,
                    place: nextPlace,
                    serial: UInt64(nextPlace),
                    grid: 4,
                    low: 150,
                    high: 4700,
                    above: nil,
                    tileSurface(k)
                )
                slots[k] = b.slot; built[nextPlace] = b
            } }

            var tree = LandTree()
            for _ in 0 ..< 24 {
                tree.choose(frame, error: error, slots: slots, empty: [], allowPredict: true)
                if tree.wishes.isEmpty { break }
                for w in tree.wishes where slots[w.key] == nil {
                    nextPlace += 1
                    let g = Int(w.key.level) >= fineLevel - 1 ? grid : 4
                    let anc = nearestAnc(w.key)
                    let b = try buildTile(
                        w.key,
                        place: nextPlace,
                        serial: UInt64(nextPlace),
                        grid: g,
                        low: 150,
                        high: 4700,
                        above: anc?.sheet,
                        tileSurface(w.key)
                    )
                    slots[w.key] = b.slot; built[nextPlace] = b
                }
            }
            tree.choose(frame, error: error, slots: slots, empty: [], allowPredict: true)
            #expect(
                tree.wishes.isEmpty,
                "level pair \(fineLevel)/\(fineLevel - 1) must settle completely (remaining wishes=\(tree.wishes.count))"
            )

            // Map every drawn tile to its `LandPlace` and test every shared border between a settled `fineLevel` tile and a settled `fineLevel - 1` neighbor.
            var drawnPlaces: [TileKey: (tile: BuiltTile, place: LandPlace)] = [:]
            for run in tree.runs {
                guard let td = built[run.place] else { continue }
                drawnPlaces[td.slot.key] = (td, tree.places[run.uniform])
            }
            let drawnFine = drawnPlaces.values.filter { Int($0.tile.slot.key.level) == fineLevel }
            let drawnCoarse = drawnPlaces.values.filter { Int($0.tile.slot.key.level) == fineLevel - 1 }
            var pairCount = 0
            for fine in drawnFine {
                let fk = fine.tile.slot.key, fRect = fine.tile.slot.rect
                for coarse in drawnCoarse {
                    let ck = coarse.tile.slot.key, cRect = coarse.tile.slot.rect
                    let tol = min(fRect.width, fRect.height) * 1e-4
                    // Check shared vertical (east/west) or horizontal (north/south) border.
                    let shareEast = abs(fRect.east - cRect.west) < tol && fRect.north < cRect.south - tol && fRect
                        .south > cRect.north + tol
                    let shareWest = abs(fRect.west - cRect.east) < tol && fRect.north < cRect.south - tol && fRect
                        .south > cRect.north + tol
                    let shareNorth = abs(fRect.north - cRect.south) < tol && fRect.west < cRect.east - tol && fRect
                        .east > cRect.west + tol
                    let shareSouth = abs(fRect.south - cRect.north) < tol && fRect.west < cRect.east - tol && fRect
                        .east > cRect.west + tol
                    guard shareEast || shareWest || shareNorth || shareSouth else { continue }

                    pairCount += 1
                    let parentKey = LandGrid.parent(fk)
                    #expect(
                        slots[parentKey] != nil,
                        "level \(fineLevel)/\(fineLevel - 1): settled fine tile \(fk) bordering \(ck) must have direct parent \(parentKey) loaded"
                    )
                    #expect(
                        fine.tile.slot.aboveLevel == fineLevel - 1,
                        "level \(fineLevel)/\(fineLevel - 1): fine tile \(fk) must be baked against \(fineLevel - 1), got \(fine.tile.slot.aboveLevel)"
                    )
                    #expect(
                        fine.place.morph.x < 1e8,
                        "level \(fineLevel)/\(fineLevel - 1): fine tile \(fk) must have distance morph enabled along border with \(ck)"
                    )

                    var maxBorderDiff = 0.0, maxInteriorStep = 0.0
                    var prevFineLum: Double?
                    for i in 1 ..< grid {
                        let t = Double(i) / Double(grid)
                        let (ffx, ffy, cfx, cfy): (Double, Double, Double, Double)
                        if shareEast || shareWest {
                            let yWorld = fRect.north + t * fRect.height
                            (ffx, ffy) = (shareEast ? 1.0 : 0.0, t)
                            (cfx, cfy) = (shareEast ? 0.0 : 1.0, (yWorld - cRect.north) / cRect.height)
                        } else {
                            let xWorld = fRect.west + t * fRect.width
                            (ffx, ffy) = (t, shareSouth ? 1.0 : 0.0)
                            (cfx, cfy) = ((xWorld - cRect.west) / cRect.width, shareSouth ? 0.0 : 1.0)
                        }
                        let lumFine = sampleLuminance(fine.tile, fine.place, fx: ffx, fy: ffy)
                        let lumCoarse = sampleLuminance(coarse.tile, coarse.place, fx: cfx, fy: cfy)
                        maxBorderDiff = max(maxBorderDiff, abs(lumFine - lumCoarse))
                        if let prev = prevFineLum { maxInteriorStep = max(maxInteriorStep, abs(lumFine - prev)) }
                        prevFineLum = lumFine
                    }
                    // Also measure max interior luminance variation across the smooth tile itself.
                    var maxTileVariation = maxInteriorStep
                    for iy in 0 ..< coarse.tile.grid {
                        let a = sampleLuminance(
                            coarse.tile,
                            coarse.place,
                            fx: 0.5,
                            fy: Double(iy) / Double(coarse.tile.grid)
                        )
                        let b = sampleLuminance(
                            coarse.tile,
                            coarse.place,
                            fx: 0.5,
                            fy: Double(iy + 1) / Double(coarse.tile.grid)
                        )
                        maxTileVariation = max(maxTileVariation, abs(b - a))
                    }
                    #expect(maxBorderDiff <= max(0.025, maxTileVariation * 1.5),
                            "level \(fineLevel)/\(fineLevel - 1) border \(fk) vs \(ck): shade jump \(String(format: "%.4f", maxBorderDiff)) exceeds smooth tile step \(String(format: "%.4f", maxTileVariation))")
                }
            }
            #expect(
                pairCount > 0,
                "level pair \(fineLevel)/\(fineLevel - 1) must produce at least one settled neighbour border"
            )
            verifiedPairs += pairCount
        }
        #expect(verifiedPairs >= 12)

        // MARK: Part 2 — Out-of-order / zoom-out parent arrival triggers `LandStore.rebakeDirectChildren` seamlessly
        if let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) {
            let cam = MapCamera(middle: center, zoom: 16.9, pitch: 64, bearing: 75, size: size)
            let frame = WorldFrame(cam, anchor: LocalFrame(center), shift: 2133, rise: 1, time: 100)
            let z18 = LandGrid.key(18, center)
            let z17 = LandGrid.parent(z18)
            let z16 = LandGrid.parent(z17)
            let z6 = LandGrid.parent(z16, up: 10)
            let store = LandStore()

            func makeBlob(_ k: TileKey, stripe: Bool) throws -> TileBlob {
                let n = Double(1 << Int(k.level))
                let w = Double(k.x) / n * 180 - 180, s = Double(k.y) / n * 180 - 90, deg = 180 / n
                return try LandMesh(QuantizedMesh(Self.tile(8, low: 1800, high: 2500) { u, v in
                    let lon = w + u * deg, lat = s + v * deg
                    let base = 2133.0 + (lon - center.longitude) * 200.0 + (lat - center.latitude) * 160.0
                    return max(1800.0, min(2500.0, base + (stripe ? 3.5 * sin(u * .pi * 6.0) : 0.0)))
                }), k).blob()
            }
            func mount(_ k: TileKey, stripe: Bool) async throws {
                store.put(k, try makeBlob(k, stripe: stripe), gpu, now: { 10.0 }, done: {})
                // (on a busy Mac this may take seconds, and the next one would go over to the wrong tile)
                for _ in 0 ..< 5000 where store.isBusy { try await Task.sleep(for: .milliseconds(2)) }
                try #require(store.slots[k] != nil, "level \(k.level) has not come")
            }
            // Mount z6 -> z16 -> z18 (skipping z17, simulating zoomed-in foreground arrival before zooming out).
            try await mount(z6, stripe: false)
            try await mount(z16, stripe: false)
            try await mount(z18, stripe: true)
            let z18Before = try #require(store.slots[z18])
            #expect(z18Before.aboveLevel == 16, "z18 mounted without z17 starts with aboveLevel == 16")
            let bornBefore = z18Before.born

            // At `chairlift`, z18 is inside its distance-morph band (`far > 0.68 * reach(18)`): `visitLoaded` must wish z17.
            var tree = LandTree()
            tree.choose(frame, error: error, slots: store.slots, empty: [], allowPredict: true)
            #expect(tree.wishes.contains { $0.key == z17 }, "drawn z18 in its morph band without z17 must wish z17")

            // Mounting z17 must automatically re-bake z18 in place (preserving `born`, updating `aboveLevel` to 17).
            try await mount(z17, stripe: false)
            let z18After = try #require(store.slots[z18])
            #expect(z18After.aboveLevel == 17, "mounting z17 must re-bake already-loaded child z18 against level 17")
            #expect(
                z18After.born == bornBefore,
                "re-baking child z18 must preserve born timestamp so there is no fade flash"
            )

            // Strictly foreground tile well inside `0.68 * reach` must still skip its unloaded direct parent under direct loading.
            let nearCam = MapCamera(middle: center, zoom: 18.2, pitch: 25, bearing: 0, size: size)
            let nearFrame = WorldFrame(nearCam, anchor: LocalFrame(center), shift: 2133, rise: 1, time: 100)
            var nearStore = [TileKey: LandSlot]()
            let z6Root = try buildTile(z6, place: 1, serial: 1, grid: 4, low: 1800, high: 2500, above: nil) { _, _ in
                2133
            }
            let z16Anc = try buildTile(
                z16,
                place: 2,
                serial: 2,
                grid: 4,
                low: 1800,
                high: 2500,
                above: z6Root.slot.sheet
            ) { _, _ in 2133 }
            nearStore[z6] = z6Root.slot
            nearStore[z16] = z16Anc.slot
            var nearTree = LandTree()
            nearTree.choose(nearFrame, error: error, slots: nearStore, empty: [], allowPredict: true)
            #expect(
                nearTree.wishes.contains { $0.key == z18 },
                "foreground z18 well inside 0.68 * reach must still be wished directly from z16"
            )
            #expect(!nearTree.wishes.contains { $0.key == z17 }, "foreground z18 must not pull unneeded z17 parent")
        }
    }
}
