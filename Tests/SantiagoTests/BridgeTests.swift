// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The bridges: their file, how high one is on them, and what is built of them.
struct BridgeTests {
    struct Piece {
        var way: UInt8
        var structure: UInt8 = 0, joined: UInt8 = 0, width = 8.0, id: UInt32 = 1, body = 0, isCut = false, isOpenBelow = false, isFunicular = false
        var line: [SIMD3<Double>]
        var margins = SIMD2(0.4, 0.4), painted = 0.0, build: Build? = nil
    }
    struct Body {
        var structure: UInt8 = 0, joined: UInt8 = 0, isFunicular = false
        var line: [SIMD3<Double>]
        var left = 6.0, right = 6.0, build: Build? = nil
    }
    struct Build { var isMeasured = true, isAbove = false, depth = 0.0, supports: [BridgeFile.Support] = [] }
    /// All of Switzerland, read once.
    static let whole = BridgeFile.whole.map { BridgeIndex($0) }
    /// (in the middle of a square: some 850 m to its edges)
    static let middle = CLLocationCoordinate2D(latitude: 46.9427, longitude: 7.4597), frame = LocalFrame(middle)

    /// As `make-bridges.py` writes it. Lines in metres round `middle` and above the sea.
    static func file(_ pieces: [Piece], _ bodies: [Body] = [], version: Int = BridgeFile.version, after: [UInt8] = []) throws -> Data {
        func number(_ v: Int) -> [UInt8] { var v = v, out: [UInt8] = []; repeat { out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7 } while v > 0; return out }
        func word(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
        func steps(_ v: [Int]) -> [UInt8] { var last = 0; return v.flatMap { x in defer { last = x }; let d = x - last; return number(d << 1 ^ d >> 63) } }
        func columns(_ l: [SIMD3<Double>]) -> [[UInt8]] {
            let p = l.map { frame.place(SIMD2($0.x, $0.y)) }
            return [steps(p.map { Int(($0.longitude * 4e6).rounded()) }), steps(p.map { Int(($0.latitude * 4e6).rounded()) }), steps(l.map { Int(($0.z * 100).rounded()) })]
        }
        var all: [[UInt8]] = [pieces.flatMap { number($0.line.count) }, pieces.map { $0.way | $0.joined << 4 | ($0.isCut ? 64 : 0) | ($0.isOpenBelow ? 128 : 0) }, pieces.map { $0.structure | ($0.isFunicular ? 128 : 0) }, pieces.flatMap { number(Int($0.width * 100)) }, pieces.flatMap { word($0.id) }, pieces.flatMap { number($0.body) }]
        all += columns(pieces.flatMap(\.line)) + [bodies.flatMap { number($0.line.count) }, bodies.map { $0.structure | $0.joined << 4 | ($0.isFunicular ? 128 : 0) }] + columns(bodies.flatMap(\.line))
        all += [steps(bodies.flatMap { b in b.line.map { _ in Int(b.left * 100) } }), steps(bodies.flatMap { b in b.line.map { _ in Int(b.right * 100) } })]
        func tenths(_ v: Double) -> Int { Int((v * 10).rounded()) }
        func signed(_ v: Int) -> [UInt8] { number(v << 1 ^ v >> 63) }
        all += [pieces.map { UInt8(tenths($0.margins.x)) }, pieces.map { UInt8(tenths($0.margins.y)) }, pieces.map { UInt8(tenths($0.painted)) }]
        let owned = (bodies.enumerated().map { ($0 * 2, $1.build) } + pieces.enumerated().map { ($0 * 2 + 1, $1.build) }).compactMap { o, b in b.map { (o, $0) } }.sorted { $0.0 < $1.0 }, builds = owned.map(\.1), stand = builds.flatMap(\.supports)
        all += [number(owned.count) + zip(owned.map(\.0), [-1] + owned.map(\.0)).flatMap { number($0 - $1) }, builds.map { ($0.isMeasured ? 1 : 0) | ($0.isAbove ? 2 : 0) }, builds.flatMap { number(tenths($0.depth)) }, builds.flatMap { number($0.supports.count) }]
        all += [stand.map { $0.kind.rawValue | ($0.isRound ? 16 : 0) }, builds.flatMap { b in zip(b.supports, [0] + b.supports.map(\.at)).flatMap { number(tenths(Double($0.at)) - tenths(Double($1))) } }, stand.flatMap { signed(tenths(Double($0.beside))) }]
        all += [stand.flatMap { number(tenths(Double($0.long))) }, stand.flatMap { number(tenths(Double($0.wide))) }, stand.flatMap { signed(Int(($0.turn * 90 / .pi).rounded())) }, stand.flatMap { number(tenths(Double($0.high))) }]
        let raw = Data(word(UInt32(pieces.count)) + word(UInt32(bodies.count)) + all.flatMap { word(UInt32($0.count)) + $0 } + after)
        return Data("SNBR".utf8) + Data(word(UInt32(version)) + word(UInt32(raw.count))) + (try (raw as NSData).compressed(using: .zlib) as Data)
    }
    static func index(_ pieces: [Piece], _ bodies: [Body] = []) throws -> BridgeIndex { BridgeIndex(try #require(BridgeFile(try file(pieces, bodies)))) }
    static func mesh(_ i: BridgeIndex, isLong: Bool = true, swaps: Set<UInt32> = [], without: Set<UInt32> = [], ends: [LandmarkIndex.End] = [], isWhole: Bool = true, _ land: @escaping (SIMD2<Double>) -> Double?) throws -> BridgeMesh {
        BridgeMesh(i, BridgeIndex.key(middle, BridgeIndex.level), isLong: isLong, swaps: swaps, without: without, ends: Dictionary(uniqueKeysWithValues: ends.map { ($0.key!, $0) }), isWhole: isWhole) { x, y in land(SIMD2(x - frame.x, frame.y - y) / frame.metre) }
    }
    /// Every corner in metres round `middle` and above the sea.
    static func corners(_ m: BridgeMesh) -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)] {
        m.vertices.map { v in
            let p = SIMD2(Double(v.x), Double(v.y)) * m.step, q = SIMD2(m.frame.x + p.x * m.frame.metre - frame.x, frame.y - m.frame.y + p.y * m.frame.metre) / frame.metre
            return (SIMD3(q.x, q.y, m.base + Double(v.z) * m.step), v)
        }
    }
    /// A valley 30 m deep and 100 m wide, its sides steep.
    nonisolated static func valley(_ p: SIMD2<Double>) -> Double { abs(p.x) < 50 ? 510 : abs(p.x) > 60 ? 540 : 510 + (abs(p.x) - 50) * 3 }
    static let across = Piece(way: 3, line: [SIMD3(-60, 0, 540.5), SIMD3(0, 0, 541), SIMD3(60, 0, 540.5)])

    /// What of a mesh is in a layer, by its triangles' corners.
    static func layer(_ m: BridgeMesh, _ l: BridgeMesh.Layer) -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)] { let c = corners(m); return m.part(l).map { c[Int(m.indices[$0])] } }

    /// The road goes on some metres on the land, close to it, and is less and less there: no edge is left where it began.
    @Test func aRoadFadesIntoTheLand() throws {
        let land = { (p: SIMD2<Double>) in Self.valley(p) + (abs(p.x) > 60 ? (abs(p.x) - 60) * 0.1 : 0) }, m = try Self.mesh(try Self.index([Self.across]), land)
        let road = Self.layer(m, .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }
        for e in [-1.0, 1] {
            let there = road.filter { $0.p.x * e > 0 }.map { (s: $0.p.x * e - 60, share: Double($0.v.high) / 100, off: $0.p.z - land(SIMD2($0.p.x, $0.p.y))) }.sorted { $0.s < $1.s }
            #expect(abs(there.first!.s) < 0.1 && there.first!.share == 1 && there.last!.s > 7 && there.last!.share == 0)
            #expect(zip(there, there.dropFirst()).allSatisfy { $0.share >= $1.share } && there.allSatisfy { $0.off > 0 })
            // (the land rises here: the end is as high as the land 3 m behind it, and on that the road lies from there on)
            #expect(there.allSatisfy { $0.off < ($0.s < 2.9 ? 0.4 : 0.15) }, "\(there)")
        }
        // As wide as the ground's picture has it, there, and as measured on the bridge.
        var p = Self.across
        (p.way, p.width, p.painted) = (4, 3.7, 5.3)
        let top = Self.corners(try Self.mesh(try Self.index([p]), Self.valley)).filter { $0.v.tone == 4 && $0.v.nz > 120 }
        #expect(top.filter { abs($0.p.x) > 59.9 }.allSatisfy { $0.v.edge == 265 } && top.filter { abs($0.p.x) < 50 }.allSatisfy { $0.v.edge == 185 })
        // Between two decks there is no land to go on on.
        p.joined = 3
        #expect(Self.layer(try Self.mesh(try Self.index([p]), Self.valley), .laid).allSatisfy { $0.v.tone == BridgeMesh.shade + BridgeMesh.laid })
    }

    /// Where a tunnel begins right behind a bridge its road ends at the mouth: it went on up the hill over that, and filled the opening (at the A3 above Weesen).
    @Test func noRoadGoesUpTheHillOverATunnel() throws {
        let hill = { (p: SIMD2<Double>) in Self.valley(p) + (abs(p.x) > 62.4 ? 8 : 0) }, road = Self.layer(try Self.mesh(try Self.index([Self.across]), hill), .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }
        #expect(road.contains { $0.p.x > 61.9 } && road.contains { $0.p.x < -61.9 } && road.allSatisfy { abs($0.p.x) < 62.4 && $0.p.z < 541 }, "\(road.map { abs($0.p.x) }.max() ?? 0) m, \(road.map(\.p.z).max() ?? 0) m")
    }

}
