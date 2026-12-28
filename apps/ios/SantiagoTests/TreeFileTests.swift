// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// swisstopo's trees: read from its files, put where they stand.
@MainActor struct TreeFileTests {
    /// The earth's own axes, from a place (WGS 84).
    static func earth(_ lat: Double, _ lon: Double, _ h: Double) -> SIMD3<Double> {
        let a = 6_378_137.0, f = 1 / 298.257223563, e2 = f * (2 - f), (p, l) = (lat * .pi / 180, lon * .pi / 180),
            n = a / (1 - e2 * sin(p) * sin(p)).squareRoot()
        return SIMD3((n + h) * cos(p) * cos(l), (n + h) * cos(p) * sin(l), (n * (1 - e2) + h) * sin(p))
    }

    static func file(_ trees: [(lat: Double, lon: Double, ground: Double, tall: Float)],
                     position: String = "0") -> Data
    {
        func pad(_ s: String) -> Data {
            var d = Data(s.utf8); while d.count % 8 != 0 { d.append(32) }; return d
        }
        let n = trees.count,
            table =
            pad(
                #"{"INSTANCES_LENGTH":\#(n),"POSITION":{"byteOffset":\#(position)},"SCALE":{"byteOffset":\#(n * 12)}}"#
            ),
            names = pad(#"{"Height":[\#(trees.map { "\($0.ground)" }.joined(separator: ","))]}"#)
        var body = Data(), d = Data("i3dm".utf8)
        for t in trees {
            let e = earth(t.lat, t.lon, t.ground + 50); for v in [Float(e.x), Float(e.y), Float(e.z)] {
                withUnsafeBytes(of: v) { body.append(contentsOf: $0) }
            }
        }
        for t in trees { withUnsafeBytes(of: t.tall) { body.append(contentsOf: $0) } }
        for v in [1, 32 + table.count + body.count + names.count, table.count, body.count, names.count, 0, 0] {
            withUnsafeBytes(of: UInt32(v)) { d.append(contentsOf: $0) }
        }
        return d + table + body + names
    }
    static func both(_ parts: [Data]) -> Data {
        var d = Data("cmpt".utf8)
        for v in [1, 16 + parts.reduce(0) { $0 + $1.count }, parts.count] {
            withUnsafeBytes(of: UInt32(v)) { d.append(contentsOf: $0) }
        }
        return parts.reduce(d, +)
    }

    @Test func aPlaceComesBackFromTheEarthsAxes() {
        let p = TreeFile.place(Self.earth(46.5, 8.1, 3000))
        #expect(abs(p.latitude - 46.5) < 1e-9 && abs(p.longitude - 8.1) < 1e-9 && abs(p.height - 3000) < 0.001)
    }

    /// (as asked of the server on 23 December 2026)
    @Test func theTileOfAPlace() {
        #expect(TreeGrid.key(CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442)) == TileKey(10, 336, 580))
        #expect(TreeGrid.key(CLLocationCoordinate2D(latitude: 46.963, longitude: 7.41)) == TileKey(10, 328, 589))
    }

    @Test func treesStandWhereTheyAre() throws {
        let k = TileKey(10, 336, 580), r = TreeGrid.rect(k), want = [
            (46.9466, 7.4442, 540.0, Float(22.5)),
            (46.9470, 7.4450, 543, 6),
            (46.9462, 7.4440, 520.5, 31)
        ]
        let one = try TreeFile(Self.file([want[0]].map { (lat: $0.0, lon: $0.1, ground: $0.2, tall: $0.3) }), k)
        #expect(one.trees.count == 1)
        let f = try TreeFile(
            Self.both([
                Self.file([want[0], want[1]].map { (lat: $0.0, lon: $0.1, ground: $0.2, tall: $0.3) }),
                Self.file([want[2]].map { (lat: $0.0, lon: $0.1, ground: $0.2, tall: $0.3) })
            ]),
            k
        )
        #expect(f.trees.count == 3)
        for w in want {
            let t = try #require(f.trees.min { abs(Float($0.tall) / 4 - w.3) < abs(Float($1.tall) / 4 - w.3) })
            let metre = LocalFrame(CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442)).metre
            let x = r.west + Double(t.x) / 65535 * r.width, y = r.north + Double(t.y) / 65535 * r.height
            #expect(abs(x - LocalFrame.x(w.1)) / metre < 1 && abs(y - LocalFrame.y(w.0)) / metre < 1)
            #expect(abs(Double(f.low + Float(t.ground) / 65535 * f.range) - w.2) < 0.1)
        }
        // Those seen from furthest come first.
        #expect(zip(f.trees, f.trees.dropFirst()).allSatisfy { $0.seed >= $1.seed })
        #expect(try f.blob()?.size(1) == 24)
    }

    @Test func brokenTreesDoNotCrash() {
        let k = TileKey(10, 336, 580), good = Self.both([Self.file([
            (46.9466, 7.4442, 540, 20),
            (46.9470, 7.4450, 543, 6)
        ])])
        for n in stride(from: 0, to: good.count, by: 3) { #expect(throws: (any Error).self) { try TreeFile(
            good.prefix(n),
            k
        ) } }
        for i in 0 ..< good.count { var d = good; d[i] ^= 0x55; _ = try? TreeFile(d, k) }
    }

    /// A place in the file near the end of all numbers: added to, it would be over it.
    @Test func aPlaceBeyondAllNumbersIsRefused() {
        for p in ["9223372036854775800", "-12", "13"] { #expect(throws: TreeFile.Failure.self) { try TreeFile(
            Self.file([(46.9466, 7.4442, 540, 20)], position: p),
            TileKey(10, 336, 580)
        ) } }
    }

    /// The shaders of the land and the trees are text: they have to become programs. (They compare the layout of what they are given with Swift's themselves.)
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theShadersCompile() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init))
        for s in [LandShader.source, TreeShader.source] { _ = try await gpu.library(GroundShader.source + s) }
    }

    // MARK: The clay figures

    @Test(arguments: 0 ..< 3) func theFormsAreWholeAndSmooth(_ fineness: Int) {
        let (sides, at, trunk) = [TreeShape.near, TreeShape.middle, TreeShape.coarse][fineness], rings = at.count
        let m = TreeShape.mesh(sides: sides, at: at, trunk: trunk), crown = 2 * sides * rings
        #expect(m.triangles.count == (crown + 2 * trunk) * 3 && m.points.count == m.each * TreeShape.forms && m
            .triangles.allSatisfy { Int($0) < m.each })
        var edges: [SIMD2<UInt16>: Int] = [:]
        for t in stride(from: 0, to: crown * 3, by: 3) { for i in 0 ..< 3 { edges[
            SIMD2(m.triangles[t + i], m.triangles[t + (i + 1) % 3]),
            default: 0
        ] += 1 } }
        #expect(edges.allSatisfy { $0.value == 1 && edges[SIMD2($0.key.y, $0.key.x)] == 1 })
        for f in 0 ..< TreeShape.forms {
            let p = m.points[f * m.each ..< (f + 1) * m.each].map { $0 }, body = p.prefix(sides * rings + 2)
            #expect(
                body
                    .allSatisfy {
                        abs(simd_length($0.up) - 1) < 1e-3 && simd_length(SIMD2($0.at.x, $0.at.y)) < Float(
                            TreeShape.bulge
                        ) &&
                            $0.at.z > -0.15 && $0.at.z < 1.08
                    },
                "\(f)"
            )
            // (reaching as high and as wide as the tree is)
            #expect(
                body.map(\.at.z).max()! > 0.9 && body.map { simd_length(SIMD2($0.at.x, $0.at.y)) }.max()! > 0.75,
                "\(f)"
            )
            // Each triangle looks where its points' ways up do: outwards.
            for t in stride(from: 0, to: crown * 3, by: 3) {
                let c = (0 ..< 3).map { p[Int(m.triangles[t + $0])] }, q = c.map { SIMD3($0.at.x, $0.at.y, $0.at.z) },
                    n = simd_cross(
                        q[1] - q[0],
                        q[2] - q[0]
                    ), up = c.reduce(SIMD4<Float>.zero) { $0 + $1.up }
                #expect(simd_dot(n, SIMD3(up.x, up.y, up.z)) > 0, "\(f) \(t / 3)")
            }
        }
    }

    static let square = TreeGrid.rect(TileKey(10, 336, 580))
    /// A map tile's worth of one house, a block of 20 m, `at` metres from the north-west corner of `square`, and of one way of a class, 200 m to the east from `road`.
    static func house(_ at: SIMD2<Double>, road: SIMD2<Double> = SIMD2(0, 200),
                      _ kind: String = "minor") throws -> (TreeHouses, metre: Double)
    {
        let latitude: Double = atan(sinh(.pi * (1 - 2 * square.north))) * 180 / .pi
        let metre: Double = LocalFrame(CLLocationCoordinate2D(latitude: latitude, longitude: 0)).metre,
            n = Double(1 << 14)
        let k = TileKey(14, Int(square.west * n), Int(square.north * n))
        func unit(_ from: Double, _ metres: Double, _ tile: Double) -> Int {
            let place: Double = (from + metres * metre) * n
            return Int(((place - tile) * 4096).rounded())
        }
        func number(_ v: Int) -> [UInt8] {
            var v = UInt64(bitPattern: Int64(v)),
                out: [UInt8] = []; while v >
                127 { out.append(UInt8(v & 127 | 128)); v >>= 7 }; out
                .append(UInt8(v)); return out
        }
        func field(_ i: Int,
                   _ b: [UInt8]) -> [UInt8]
        {
            var out = number(i << 3 | 2); out += number(b.count); out += b; return out
        }
        // Go to the first corner, then lines to the others.
        func way(_ corners: [SIMD2<Double>]) -> [UInt8] {
            var shape: [UInt8] = number(9), last = (x: 0, y: 0)
            for (i, c) in corners.enumerated() {
                if i == 1 { shape += number((corners.count - 1) << 3 | 2) }
                let x = unit(square.west, c.x, Double(k.x)), y = unit(square.north, c.y, Double(k.y))
                for d in [x - last.x, y - last.y] { shape += number(d << 1 ^ d >> 63) }
                last = (x, y)
            }
            return shape
        }
        var shape = way([at, at + SIMD2(20, 0), at + SIMD2(20, 20), at + SIMD2(0, 20)])
        shape += number(15)
        var feature = number(3 << 3)
        feature += number(3)
        feature += field(4, shape)
        var layer = field(1, Array("building".utf8))
        layer += field(2, feature)
        layer += number(5 << 3)
        layer += number(4096)
        var line = field(2, [0, 0])
        line += number(3 << 3)
        line += number(2)
        line += field(4, way([road, road + SIMD2(200, 0)]))
        var roads = field(1, Array("transportation".utf8))
        roads += field(2, line)
        roads += field(3, Array("class".utf8))
        roads += field(4, field(1, Array(kind.utf8)))
        roads += number(5 << 3)
        roads += number(4096)
        return (TreeHouses(try VectorTile(Data(field(3, layer) + field(3, roads))), k), metre)
    }

    /// No crown grows into a house: those beside one move away or become smaller, those on it are gone, and all others stay as they are.
    @Test func treesKeepOutOfHouses() throws {
        let (houses, metre) = try Self.house(SIMD2(100, 80)),
            size = SIMD2(Self.square.width, Self.square.height) / metre
        func tree(_ x: Double, _ y: Double) -> TreeFile.Tree {
            TreeFile.Tree(
                x: UInt16(x / size.x * 65535),
                y: UInt16(y / size.y * 65535),
                ground: 0,
                tall: 60,
                seed: 200
            )
        }
        func place(_ t: [TreeFile.Tree]) -> [TreeStand] {
            TreeStand.place(
                t,
                low: 540,
                range: 1,
                rect: Self.square,
                span: (460, 620),
                sheets: [],
                houses: [houses]
            )
        }
        for (x, y) in [(98.0, 90.0), (99.5, 81), (110, 101), (121, 101), (101, 90), (95, 95)] {
            let s = place([tree(x, y)])
            #expect(s.count == 1)
            guard let s = s.first else { continue }
            let p: SIMD2<Double> = SIMD2(Double(s.x), Double(s.y)) / 65535 * size,
                west: SIMD2<Double> = SIMD2(100, 80) - p, east: SIMD2<Double> = p - SIMD2(
                    120,
                    100
                )
            let out = simd_length(simd_max(simd_max(west, east), .zero))
            #expect(
                out >= Double(s.broad) / 16 - 0.5 && simd_length(p - SIMD2(x, y)) < 4.5,
                "\(x) \(y): \(p) \(Double(s.broad) / 16)"
            )
        }
        #expect(place([tree(110, 90)]).isEmpty)
        let free = place([tree(40, 40)])[0]
        #expect(abs(Double(free.x) / 65535 * size.x - 40) < 0.1 && free.tall == 60 && free.broad > 40)
    }

    /// No crown reaches over the middle of a drawn road, however tall the tree; over a path in a wood it may.
    @Test func treesLeaveTheRoadFree() throws {
        for (kind, isFree) in [("minor", false), ("transit", false), ("path", true)] {
            let (houses, metre) = try Self.house(SIMD2(100, 20), road: SIMD2(20, 150), kind), size = SIMD2(
                Self.square.width,
                Self.square.height
            ) / metre
            var trees: [TreeFile.Tree] = []
            for i in 0 ..< 60 { let x = 30 + Double(i) * 3, y = 150 + Double(i % 13) - 6; trees.append(TreeFile.Tree(
                x: UInt16(x / size.x * 65535),
                y: UInt16(y / size.y * 65535),
                ground: 0,
                tall: 100,
                seed: 200
            )) }
            let stands = TreeStand.place(
                trees,
                low: 540,
                range: 1,
                rect: Self.square,
                span: (460, 620),
                sheets: [],
                houses: [houses]
            )
            #expect(stands.count == 60)
            // (half a metre for the tile's own grid)
            let over = stands
                .count { abs(Double($0.y) / 65535 * size.y - 150) + 0.5 < Double($0.broad) / 16 * TreeShape.bulge }
            #expect(isFree ? over > 20 : over == 0, "\(kind): \(over)")
        }
    }

    /// The foot is on the land there is, on a slope on its lower side, never above it.
    @Test func treesStandOnTheLand() throws {
        let p = CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - Self.square.north - Self.square.south))) * 180 / .pi,
            longitude: (Self.square.west + Self.square.east) * 180 - 180
        )
        let k = LandGrid.key(13, p), s = try LandTests.sheet(k, 8, high: 900) { x, _ in x }
        var trees: [TreeFile.Tree] = []
        for i in 0 ..< 200 { let y = i * 7919 % 65536, tall = 8 + i % 120; trees.append(TreeFile.Tree(
            x: UInt16(i * 300),
            y: UInt16(y),
            ground: 30000,
            tall: UInt8(tall),
            seed: 9
        )) }
        let stands = TreeStand.place(
            trees,
            low: 100,
            range: 900,
            rect: Self.square,
            span: (-100, 1500),
            sheets: [s],
            houses: []
        )
        #expect(stands.count > 190)
        for t in stands {
            let x = Self.square.west + Double(t.x) / 65535 * Self.square.width,
                y = Self.square.north + Double(t.y) / 65535 * Self.square.height
            guard x > s.rect.west, x < s.rect.east, y > s.rect.north, y < s.rect.south,
                  let land = s.spot(mercator: x, y) else { continue }
            let foot = -100 + Double(t.foot) / 65535 * 1600
            #expect(foot <= Double(land.height) + 0.15 && foot > Double(land.height) - 12)
        }
    }
}
