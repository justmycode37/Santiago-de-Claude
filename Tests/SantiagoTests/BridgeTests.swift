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
        /// Its left side where that is not the same all along.
        var lefts: [Double]? = nil
    }
    struct Build { var isMeasured = true, isAbove = false, depth = 0.0, supports: [BridgeFile.Support] = [] }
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
        var all: [[UInt8]] = []
        var counts: [UInt8] = [], ways: [UInt8] = [], kinds: [UInt8] = [], widths: [UInt8] = [], ids: [UInt8] = [], on: [UInt8] = [], line: [SIMD3<Double>] = []
        for p in pieces {
            let a: UInt8 = p.isCut ? 64 : 0, b: UInt8 = p.isOpenBelow ? 128 : 0, c: UInt8 = p.isFunicular ? 128 : 0
            counts += number(p.line.count); ways.append(p.way | (p.joined << 4) | a | b); kinds.append(p.structure | c); widths += number(Int(p.width * 100)); ids += word(p.id); on += number(p.body); line += p.line
        }
        all += [counts, ways, kinds, widths, ids, on]
        all += columns(line)
        all += [[], []]
        all += columns([])
        all += [[], []]
        func tenths(_ v: Double) -> Int { Int((v * 10).rounded()) }
        all.append(pieces.map { UInt8(tenths($0.margins.x)) }); all.append(pieces.map { UInt8(tenths($0.margins.y)) }); all.append(pieces.map { UInt8(tenths($0.painted)) })
        all.append(number(0))
        for _ in 0..<10 { all.append([]) }
        var bytes: [UInt8] = word(UInt32(pieces.count)); bytes += word(UInt32(0))
        for a in all { bytes += word(UInt32(a.count)); bytes += a }
        let raw = Data(bytes + after)
        return Data("SNBR".utf8) + Data(word(UInt32(version)) + word(UInt32(raw.count))) + (try (raw as NSData).compressed(using: .zlib) as Data)
    }
    static func index(_ pieces: [Piece], _ bodies: [Body] = [], modelled: Set<UInt64> = []) throws -> BridgeIndex { BridgeIndex(try #require(BridgeFile(try file(pieces, bodies))), modelled: modelled) }
    static func mesh(_ i: BridgeIndex, in square: TileKey? = nil, isLong: Bool = true, swaps: Set<UInt32> = [], without: Set<UInt32> = [], ends: [LandmarkIndex.End] = [], isWhole: Bool = true, tunnels: TunnelIndex? = nil, off: Double = 0, rough: ((SIMD2<Double>) -> Double)? = nil, _ land: @escaping (SIMD2<Double>) -> Double?) throws -> BridgeMesh {
        BridgeMesh(i, square ?? BridgeIndex.key(middle, BridgeIndex.level), isLong: isLong, swaps: swaps, without: without, ends: Dictionary(uniqueKeysWithValues: ends.map { ($0.key!, $0) }), isWhole: isWhole, tunnels: tunnels, rough: { x, y in rough?(SIMD2(x - frame.x, frame.y - y) / frame.metre) ?? off }) { x, y in land(SIMD2(x - frame.x, frame.y - y) / frame.metre) }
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

    /// A bank higher than the deck covers its end: the road does not leap up before it, and what drives there is on the bank.
    @Test func aBankCoversAnEnd() throws {
        let i = try Self.index([Self.across]), land = { (p: SIMD2<Double>) in Self.valley(p) + (p.x > 0 ? 1.9 : 0) }
        let top = Self.corners(try Self.mesh(i, land)).filter { $0.v.nz > 120 && $0.v.tone == 3 && $0.p.x > 59 }.map(\.p.z)
        #expect(!top.isEmpty && top.allSatisfy { abs($0 - 541.1) < 0.1 })
        // (and it goes on behind that end, on the bank, until it has faded out)
        let laid = Self.corners(try Self.mesh(i, land)).filter { $0.v.tone == 3 | BridgeMesh.laid && $0.p.x > 60.5 }
        #expect((laid.map(\.p.x).max() ?? 0) > 68.5 && laid.allSatisfy { abs($0.p.z - land(SIMD2($0.p.x, $0.p.y))) < 0.2 }, "\(laid.map(\.p))")
        let p = Self.frame.place(SIMD2(59.9, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0)))
        #expect(abs(i.height(s, at: p) { land(Self.frame.metres($0)) } - land(SIMD2(59.9, 0))) < 0.05)
        // Where it is over the deck by more than a metre right at its end it is a wall: a road on that would begin with a white step.
        let high = Self.layer(try Self.mesh(i) { Self.valley($0) + ($0.x > 0 ? 2.4 : 0) }, .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        #expect((high.max() ?? 0) < 60.1 && (high.min() ?? 0) < -68.5, "\(high.max() ?? 0) m")
    }

    /// What of a mesh is in a layer, by its triangles' corners.
    static func layer(_ m: BridgeMesh, _ l: BridgeMesh.Layer) -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)] { let c = corners(m); return m.part(l).map { c[Int(m.indices[$0])] } }

    /// The road goes on some metres on the land, close to it, and is less and less there: no edge is left where it began.
    @Test func aRoadFadesIntoTheLand() throws {
        let land = { (p: SIMD2<Double>) in Self.valley(p) + (abs(p.x) > 60 ? (abs(p.x) - 60) * 0.1 : 0) }, m = try Self.mesh(try Self.index([Self.across]), land)
        let road = Self.layer(m, .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }
        for e in [-1.0, 1] {
            let there = road.filter { $0.p.x * e > 0 }.map { (s: $0.p.x * e - 60, share: Double($0.v.high) / 100, off: $0.p.z - land(SIMD2($0.p.x, $0.p.y))) }.sorted { $0.s < $1.s }
            // (it begins on the deck's own end, a finger above that: side by side each would be rounded for itself, and the end's wall would show between them as a line across the road)
            let deck = Self.layer(m, .solid).filter { $0.v.tone == 3 && $0.v.nz > 120 && $0.p.x * e > 59 }, end = deck.map { $0.p.x * e }.max()!, high = deck.map(\.p.z).max()!
            #expect(there.first!.s < end - 60 - 0.2 && there.first!.s > -0.4 && there.first!.share == 1 && there.last!.s > 7 && there.last!.share == 0)
            #expect(road.filter { $0.p.x * e > 0 && $0.p.x * e < 60.1 }.allSatisfy { $0.p.z > high - 0.021 && $0.p.z < high + 0.05 })
            #expect(zip(there, there.dropFirst()).allSatisfy { $0.share >= $1.share } && there.allSatisfy { $0.off > 0 })
            // (the land rises here: the end is as high as the land 3 m behind it, and on that the road lies from there on. Before the end it is on the deck)
            #expect(there.allSatisfy { $0.s < -0.1 || $0.off < ($0.s < 2.9 ? 0.4 : 0.15) }, "\(there)")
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
        // Up a slope, steep as it may be, it goes on: that is no mouth.
        let slope = { (p: SIMD2<Double>) in Self.valley(p) + max(0, abs(p.x) - 61) }, up = Self.layer(try Self.mesh(try Self.index([Self.across]), slope), .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        #expect((up.max() ?? 0) > 68.5 && (up.min() ?? 0) < -68.5, "\(up.min() ?? 0)…\(up.max() ?? 0) m")
        // Nor is it one where the land comes up in a step only as high as the deck is.
        let bank = { (p: SIMD2<Double>) in abs(p.x) > 62.4 ? 540 : 536.0 }, on = Self.layer(try Self.mesh(try Self.index([Self.across]), bank), .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        #expect((on.max() ?? 0) > 68.5 && (on.min() ?? 0) < -68.5, "\(on.min() ?? 0)…\(on.max() ?? 0) m")
    }

    /// A mouth may stand askew to its road, and begin beside the last metres of the bridge: from edge to edge the road goes up to it, and nowhere up on it (at the A3 above Weesen a white corner stood in both openings). Nor does it go up beside it.
    /// - Parameters:
    ///   - turn: metres the front is further on with every metre to the side
    ///   - from: metres behind the deck's end where it crosses the middle of the road
    @Test(arguments: [(0.0, 2.2), (0.5, 2.6), (-0.8, 4), (0.7, 0.9), (0.4, 7)]) func aRoadEndsAtAMouthThatStandsAskew(turn: Double, from: Double) throws {
        /// Metres behind the front, at the first or the last end.
        func behind(_ p: SIMD2<Double>) -> Double { abs(p.x) - 60 - from - p.y * turn }
        // (to the right of the opening the hill comes down to the road's height as a slope, on which a road could go up)
        let hill = { (p: SIMD2<Double>) in abs(p.x) < 50 ? 510 : behind(p) > 0 ? 540 + max(0, min(8, 8 - (abs(p.y) - 7))) : 540.0 }
        let road = Self.layer(try Self.mesh(try Self.index([Self.across]), hill), .laid), faces = stride(from: 0, to: road.count, by: 3).filter { road[$0].v.tone == 3 + BridgeMesh.laid }.map { t in (0..<3).map { road[t + $0].p } }
        #expect(!faces.isEmpty && faces.joined().allSatisfy { $0.z < 540.6 }, "\(faces.joined().map(\.z).max() ?? 0) m")
        // (into the opening, which begins a little before the step in the land, it goes by no more than a finger)
        #expect(faces.joined().allSatisfy { behind(SIMD2($0.x, $0.y)) < 0.02 }, "\(faces.joined().map { behind(SIMD2($0.x, $0.y)) }.max() ?? 0) m")
        func isLaid(_ q: SIMD2<Double>) -> Bool {
            faces.contains { f in
                let s = (0..<3).map { k -> Double in let a = f[k], b = f[(k + 1) % 3]; return (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x) }
                return s.allSatisfy { $0 > -1e-4 } || s.allSatisfy { $0 < 1e-4 }
            }
        }
        for e in [-1.0, 1] { for y in stride(from: -3.9, through: 3.9, by: 0.6) {
            // From the deck's end up to half a metre before it, and it is there from edge to edge.
            for s in stride(from: 0.05, through: 9, by: 0.2) where from + y * turn - s > 0.55 { #expect(isLaid(SIMD2(e * (60 + s), y)), "\(e) \(s) \(y)") }
        } }
    }

}
