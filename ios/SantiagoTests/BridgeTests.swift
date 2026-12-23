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
        var structure: UInt8 = 0, joined: UInt8 = 0, width = 8.0, id: UInt32 = 1, body = 0
        var line: [SIMD3<Double>]
    }
    struct Body {
        var structure: UInt8 = 0, joined: UInt8 = 0
        var line: [SIMD3<Double>]
        var left = 6.0, right = 6.0
    }
    static let middle = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.45), frame = LocalFrame(middle)

    /// As `make-bridges.py` writes it. Lines in metres round `middle` and above the sea.
    static func file(_ pieces: [Piece], _ bodies: [Body] = []) throws -> Data {
        func number(_ v: Int) -> [UInt8] { var v = v, out: [UInt8] = []; repeat { out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7 } while v > 0; return out }
        func word(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
        func steps(_ v: [Int]) -> [UInt8] { var last = 0; return v.flatMap { x in defer { last = x }; let d = x - last; return number(d << 1 ^ d >> 63) } }
        func columns(_ l: [SIMD3<Double>]) -> [[UInt8]] {
            let p = l.map { frame.place(SIMD2($0.x, $0.y)) }
            return [steps(p.map { Int(($0.longitude * 4e6).rounded()) }), steps(p.map { Int(($0.latitude * 4e6).rounded()) }), steps(l.map { Int(($0.z * 100).rounded()) })]
        }
        var all: [[UInt8]] = [pieces.flatMap { number($0.line.count) }, pieces.map { $0.way | $0.joined << 4 }, pieces.map(\.structure), pieces.flatMap { number(Int($0.width * 100)) }, pieces.flatMap { word($0.id) }, pieces.flatMap { number($0.body) }]
        all += columns(pieces.flatMap(\.line)) + [bodies.flatMap { number($0.line.count) }, bodies.map { $0.structure | $0.joined << 4 }] + columns(bodies.flatMap(\.line))
        all += [steps(bodies.flatMap { b in b.line.map { _ in Int(b.left * 100) } }), steps(bodies.flatMap { b in b.line.map { _ in Int(b.right * 100) } })]
        let raw = Data(word(UInt32(pieces.count)) + word(UInt32(bodies.count)) + all.flatMap { word(UInt32($0.count)) + $0 })
        return Data("SNBR".utf8) + Data(word(1) + word(UInt32(raw.count))) + (try (raw as NSData).compressed(using: .zlib) as Data)
    }
    static func index(_ pieces: [Piece], _ bodies: [Body] = []) throws -> BridgeIndex { BridgeIndex(try #require(BridgeFile(try file(pieces, bodies)))) }
    static func mesh(_ i: BridgeIndex, isLong: Bool = true, without: Set<UInt32> = [], _ land: @escaping (SIMD2<Double>) -> Double?) throws -> BridgeMesh {
        BridgeMesh(i, try #require(i.cells.keys.first), isLong: isLong, without: without) { x, y in land(SIMD2(x - frame.x, frame.y - y) / frame.metre) }
    }
    /// Every corner in metres round `middle` and above the sea.
    static func corners(_ m: BridgeMesh) -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)] {
        m.vertices.map { v in
            let p = SIMD2(Double(v.x), Double(v.y)) * m.step, q = SIMD2(m.frame.x + p.x * m.frame.metre - frame.x, frame.y - m.frame.y + p.y * m.frame.metre) / frame.metre
            return (SIMD3(q.x, q.y, m.base + Double(v.z) * m.step), v)
        }
    }
    /// A valley 30 m deep and 100 m wide, its sides steep.
    static func valley(_ p: SIMD2<Double>) -> Double { abs(p.x) < 50 ? 510 : abs(p.x) > 60 ? 540 : 510 + (abs(p.x) - 50) * 3 }
    static let across = Piece(way: 3, line: [SIMD3(-60, 0, 540.5), SIMD3(0, 0, 541), SIMD3(60, 0, 540.5)])

    @Test func theFileReadsBack() throws {
        let f = try #require(BridgeFile(try Self.file([Self.across, Piece(way: 1, structure: 2, joined: 2, width: 2.6, id: 0xF1C38591, body: 1, line: [SIMD3(5, 0, 540), SIMD3(5, 90, 541)])], [Body(structure: 2, joined: 2, line: [SIMD3(5, 0, 540), SIMD3(5, 90, 541)], left: 3, right: 4)])))
        #expect(f.pieces.count == 2 && f.pieces[0].way == .road && f.pieces[0].body == nil && f.pieces[0].goesOn == .init())
        #expect(f.pieces[1].way == .narrow && f.pieces[1].structure == .arch && f.pieces[1].body == 0 && f.pieces[1].goesOn == .init(last: true) && f.pieces[1].id == 0xF1C38591 && f.pieces[1].width == 2.6)
        let a = Self.frame.metres(BridgeFile.place(f.points[4]))
        #expect(abs(a.x - 5) < 0.03 && abs(a.y - 90) < 0.03 && f.points[4].z == 54100 && f.sides == [SIMD2(300, 400), SIMD2(300, 400)])
    }

    /// Cut off or with a byte wrong it is refused or read, never a crash.
    @Test func brokenFilesDoNotCrash() throws {
        let good = try Self.file([Self.across, Self.across], [Body(line: Self.across.line)])
        for n in 0..<good.count { #expect(BridgeFile(good.prefix(n)) == nil) }
        for i in 0..<good.count { for x: UInt8 in [0x80, 0x7f, 0x01] { var d = good; d[i] ^= x; if let f = BridgeFile(d) { _ = BridgeIndex(f) } } }
    }

    /// What drives over it is on the deck, what crosses under it on the land; a train finds no rails on a road.
    @Test func oneIsOnTheDeckOneRunsOn() throws {
        let i = try Self.index([Self.across, Piece(way: 0, width: 3, id: 2, line: [SIMD3(0, -80, 520), SIMD3(0, 80, 520)])])
        let p = Self.frame.place(SIMD2(1, 1)), east = SIMD2(1.0, 0), north = SIMD2(0.0, 1)
        #expect(abs(try #require(i.on(.roads, at: p, toward: east)).height - 541) < 0.03)
        #expect(abs(try #require(i.on(.rails, at: p, toward: north)).height - 520) < 0.01)
        #expect(i.on(.roads, at: p, toward: north) == nil && i.on(.rails, at: p, toward: east) == nil)
        #expect(i.on(.roads, at: Self.frame.place(SIMD2(1, 9)), toward: east) == nil && i.on(.roads, at: Self.frame.place(SIMD2(75, 0)), toward: east) == nil)
    }

    /// Without a direction there is a deck only where there is no doubt which. A street's bridge with a tram answers to the tram, the cars and those on foot.
    @Test func withoutADirectionOnlyOneWillDo() throws {
        let p = Self.frame.place(SIMD2(1, 1)), high = Piece(way: 3, id: 3, line: [SIMD3(0, -80, 555), SIMD3(0, 80, 555)]), tram = Piece(way: 7, width: 2.6, id: 4, line: Self.across.line)
        #expect(abs(try #require(try Self.index([Self.across]).on(.roads, at: p, toward: .zero)).height - 541) < 0.03)
        let two = try Self.index([Self.across, high])
        #expect(two.on(.roads, at: p, toward: .zero) == nil)
        #expect(abs(try #require(two.on(.roads, at: p, toward: SIMD2(0, -30))).height - 555) < 0.03)
        let street = try Self.index([Self.across, tram])
        for w in [BridgeFile.Ways.rails, .roads, .paths] { for d in [SIMD2<Double>.zero, SIMD2(-40, 1)] { let s = try #require(street.on(w, at: p, toward: d)); #expect(abs(s.height - 541) < 0.03) } }
    }

    /// Where the land begins the deck is on it, and nothing on it feels a step: the drawn height and the one asked for are the same.
    @Test func bothEndsMeetTheLand() throws {
        let i = try Self.index([Self.across]), land = { (p: SIMD2<Double>) in Self.valley(p) + (p.x > 0 ? 1.4 : 0) }
        func height(_ x: Double) throws -> Double {
            let s = try #require(i.on(.roads, at: Self.frame.place(SIMD2(x, 0)), toward: SIMD2(1, 0)))
            return s.height + i.gap(s) { land(Self.frame.metres($0)) }
        }
        let (west, middle, east) = (try height(-60), try height(0), try height(60))
        #expect(abs(west - 540.06) < 0.05 && abs(east - 541.46) < 0.05 && abs(middle - 541) < 0.05)
        for x in stride(from: -59.5, to: 60, by: 0.5) { let step = try height(x) - height(x - 0.5); #expect(abs(step) < 0.12) }
        let top = Self.corners(try Self.mesh(i, land)).filter { $0.v.nz > 120 && $0.v.tone == 3 }
        #expect(top.count > 12)
        for c in top { let h = try height(max(-60, min(60, c.p.x))); #expect(abs(c.p.z - h) < 0.1, "at \(c.p.x)") }
    }

    /// Where the land falls away beside its end one does not look into the deck: a wall goes down into the land there.
    @Test func endsAreClosed() throws {
        let c = Self.corners(try Self.mesh(try Self.index([Self.across])) { Self.valley($0) - ($0.y > 2 ? 3 : 0) })
        for e in [-1.0, 1] {
            let wall = c.filter { abs($0.p.x - 60 * e) < 0.1 && Double($0.v.nx) * e > 100 && $0.v.tone == BridgeMesh.body }
            let (low, high) = (wall.map(\.p.z).min() ?? 999, wall.map(\.p.z).max() ?? 0)
            #expect(wall.count == 4 && low < 537 && high > 539.9)
        }
    }

    /// It stands on something: down to the land, at most as far apart as such bridges are, and not on what runs below.
    @Test func piersReachTheLand() throws {
        let long = Piece(way: 3, line: [SIMD3(-200, 0, 540), SIMD3(200, 0, 540)]), land = { (p: SIMD2<Double>) in abs(p.x) >= 200 ? 540.0 : 520.0 }
        func feet(_ pieces: [Piece]) throws -> [Double] {
            let c = Self.corners(try Self.mesh(try Self.index(pieces), land)).filter { $0.v.tone == BridgeMesh.body && $0.p.z < 519 }
            #expect(c.allSatisfy { abs($0.p.z - 517.5) < 0.1 && abs($0.p.y) < 4 })
            return Set(c.map { ($0.p.x / 10).rounded() * 10 }).sorted()
        }
        let all = try feet([long])
        #expect(all.count > 8 && zip(all, all.dropFirst()).allSatisfy { $1 - $0 < 46 })
        let at = try #require(all.min { abs($0) < abs($1) })
        let under = try feet([long, Piece(way: 0, width: 3, id: 2, line: [SIMD3(at, -20, 526), SIMD3(at, 20, 526)])])
        #expect(under.count == all.count - 1)
    }

    /// An arch leaves room to look through between its posts, and those are on the land.
    @Test func archesAreOpen() throws {
        var p = Self.across
        (p.structure, p.way, p.width) = (2, 0, 3)
        let c = Self.corners(try Self.mesh(try Self.index([p]), Self.valley)).filter { $0.v.tone == BridgeMesh.body }
        let low = c.filter { $0.p.z < 511 }.map(\.p.x)
        #expect(!low.isEmpty && c.contains { $0.v.nz < -120 && $0.p.z > 530 })
        // (six openings of 20 m: the lowest corners are at their posts)
        for x in low where abs(x) < 50 { #expect(abs(x / 20 - (x / 20).rounded()) * 20 < 3, "\(x)") }
    }

    @Test func eachIsDrawnOnce() throws {
        let short = Piece(way: 5, width: 2, id: 7, line: [SIMD3(0, 100, 512), SIMD3(12, 100, 512)]), i = try Self.index([Self.across, short])
        let long = try Self.mesh(i, Self.valley), other = try Self.mesh(i, isLong: false, Self.valley)
        #expect(!long.isEmpty && !other.isEmpty && Self.corners(long).allSatisfy { $0.p.y < 50 } && Self.corners(other).allSatisfy { $0.p.y > 50 })
        // What a landmark stands for is not drawn, nor its piers.
        let gone = (try Self.mesh(i, without: [1], Self.valley), try Self.mesh(i, isLong: false, without: [7], Self.valley))
        #expect(gone.0.isEmpty && gone.1.isEmpty)
        // Without land there still is a deck.
        let floating = try Self.mesh(i) { _ in nil }
        #expect(!floating.isEmpty)
    }

    /// Two tracks side by side lie on one body, which carries them: it is under both, and theirs has no underside of its own.
    @Test func twoTracksShareABody() throws {
        let a = [SIMD3(-100, 2, 540.0), SIMD3(100, 2, 540)], b = a.map { SIMD3($0.x, -2, 540.3) }
        let m = try Self.mesh(try Self.index([Piece(way: 0, width: 3, body: 1, line: a), Piece(way: 0, width: 3, id: 2, body: 1, line: b)], [Body(line: a, left: 2.3, right: 6.3)])) { abs($0.x) < 90 ? 520 : 540 }
        let c = Self.corners(m), body = c.filter { $0.v.tone == BridgeMesh.body && $0.v.nz > 120 }
        #expect(!body.isEmpty && body.allSatisfy { $0.p.z < 540 } && !c.contains { $0.v.tone == 0 && $0.v.nz < -60 })
    }

    /// The app's own file: all of the country, and known bridges at the height they have.
    @Test func theAppsFileIsThere() throws {
        let f = try #require(BridgeFile(try RepoFiles.data("ios/Santiago/Resources/Data/Map/bridges.bin"))), i = BridgeIndex(f)
        #expect(f.pieces.count > 55_000 && f.bodies.count > 1000)
        for (lat, lon, way, height, off) in [(46.95061, 7.44848, .road, 545.0, 5.0), (46.68095, 9.67598, .narrow, 1052.5, 2.5), (47.38508, 8.51704, .road, 411, 5)] as [(Double, Double, BridgeFile.Way, Double, Double)] {
            var best = Double.infinity, found = 0.0
            i.each(at: CLLocationCoordinate2D(latitude: lat, longitude: lon), room: 2) { s in if f.pieces[s.piece].way == way, s.beside < best { (best, found) = (s.beside, s.height) } }
            #expect(abs(found - height) < off, "\(found) for \(height)")
        }
    }
}
