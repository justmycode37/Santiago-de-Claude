// LOGIC_TEST
import CoreLocation
import Foundation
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

    @Test func anOctahedronUnfolds() throws {
        let data = Self.tile(
            low: 0,
            high: 100,
            u: [0, 1, 0],
            v: [0, 0, 1],
            codes: [0, 0, 0],
            normals: [255, 128, 128, 128, 0, 0]
        )
        let normals = try QuantizedMesh(data).normals
        #expect(simd_distance(normals[0], SIMD3(1, 0, 0)) < 0.02)
        #expect(simd_distance(normals[1], SIMD3(0, 0, 1)) < 0.02)
        #expect(simd_distance(normals[2], SIMD3(0, 0, -1)) < 0.02)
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
                    return q.x >= 0 && q.x < 1 && q.y >= 0 && q.y < 1 && (q.x - t.cut.x) * t.cut
                        .z >= 0 && (q.y - t.cut.y) * t.cut.w >= 0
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
                        return q.x >= 0 && q.x < 1 && q.y >= 0 && q.y < 1 && (q.x - t.cut.x) * t.cut
                            .z >= 0 && (q.y - t.cut.y) * t.cut.w >= 0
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
        // (every tile the view asks for, with so many triangles that they are too many for lighter land and not for the full one)
        let first = TileKey(LandTree.first, 0, 0), blob = try LandMesh(
            QuantizedMesh(Self.tile(64, low: 0, high: 1) { _, _ in 0 }),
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
            full > Budget.light.land && full < LandTree.most && tree.strokes == 1,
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
        #expect(tree.triangles == full && tree.strokes == 1 && !tree.moving)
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
        // Seed bundled z6..z9 overview along Zürich's column so `z11`/`z12` are predicted in parallel.
        let z12 = LandGrid.key(12, zurich)
        var essential: Set<TileKey> = []
        var col = z12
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

        let targetWithout = try #require(withoutEss.wishes.first { $0.key == z12 })
        let targetWith = try #require(withEss.wishes.first { $0.key == z12 })
        #expect(
            targetWithout.rank >= 6000,
            "without essential, predicted z12 must rank behind buildings (got \(targetWithout.rank))"
        )
        #expect(
            targetWith.rank < 6000,
            "with essential, predicted z12 in isClear column must get direct rank (got \(targetWith.rank))"
        )
        let nonEssentialPredicted = withEss.wishes.filter { $0.key.level >= 11 && !essential.contains($0.key) }
        #expect(
            !nonEssentialPredicted.isEmpty && nonEssentialPredicted.allSatisfy { $0.rank >= 6000 },
            "non-essential predicted tiles must keep predicted rank >= 6000"
        )
        #expect(
            Set(withEss.wishes.map(\.key)) == Set(withoutEss.wishes.map(\.key)),
            "essential priority must not change which tiles are wished"
        )
    }
}
