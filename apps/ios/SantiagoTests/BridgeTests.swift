// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import os
import simd
import Testing
@testable import Santiago

/// The bridges: their file, how high one is on them, and what is built of them.
struct BridgeTests {
    struct Piece {
        var way: UInt8
        var structure: UInt8 = 0, joined: UInt8 = 0, width = 8.0, id: UInt32 = 1, body = 0, isCut = false,
            isOpenBelow = false, isFunicular = false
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
    /// All of Switzerland, read once.
    static let whole = BridgeFile.whole.map { BridgeIndex($0) }
    /// (in the middle of a square: some 850 m to its edges)
    static let middle = CLLocationCoordinate2D(latitude: 46.9427, longitude: 7.4597), frame = LocalFrame(middle)

    /// As `make-bridges.py` writes it. Lines in metres round `middle` and above the sea.
    static func file(_ pieces: [Piece], _ bodies: [Body] = [], version: Int = BridgeFile.version,
                     after: [UInt8] = []) throws -> Data
    {
        func number(_ v: Int) -> [UInt8] {
            var v = v,
                out: [UInt8] = []; repeat
            {
                out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7
            } while v >
                0; return out
        }
        func word(_ v: UInt32) -> [UInt8] {
            withUnsafeBytes(of: v.littleEndian) { Array($0) }
        }
        func steps(_ v: [Int]) -> [UInt8] {
            var last = 0; return v.flatMap { x in
                defer { last = x }; let d = x - last; return number(d << 1 ^ d >> 63)
            }
        }
        func columns(_ l: [SIMD3<Double>]) -> [[UInt8]] {
            let p = l.map { frame.place(SIMD2($0.x, $0.y)) }
            return [
                steps(p.map { Int(($0.longitude * 4e6).rounded()) }),
                steps(p.map { Int(($0.latitude * 4e6).rounded()) }),
                steps(l.map { Int(($0.z * 100).rounded()) })
            ]
        }
        var all: [[UInt8]] = [
            pieces.flatMap { number($0.line.count) },
            pieces.map { $0.way | $0.joined << 4 | ($0.isCut ? 64 : 0) | ($0.isOpenBelow ? 128 : 0) },
            pieces.map { $0.structure | ($0.isFunicular ? 128 : 0) },
            pieces.flatMap { number(Int($0.width * 100)) },
            pieces.flatMap { word($0.id) },
            pieces.flatMap { number($0.body) }
        ]
        all += columns(pieces.flatMap(\.line)) + [
            bodies.flatMap { number($0.line.count) },
            bodies.map { $0.structure | $0.joined << 4 | ($0.isFunicular ? 128 : 0) }
        ] + columns(bodies.flatMap(\.line))
        all += [
            steps(bodies.flatMap { b in b.line.indices.map { Int((b.lefts?[$0] ?? b.left) * 100) } }),
            steps(bodies.flatMap { b in b.line.map { _ in Int(b.right * 100) } })
        ]
        func tenths(_ v: Double) -> Int {
            Int((v * 10).rounded())
        }
        func signed(_ v: Int) -> [UInt8] {
            number(v << 1 ^ v >> 63)
        }
        all += [
            pieces.map { UInt8(tenths($0.margins.x)) },
            pieces.map { UInt8(tenths($0.margins.y)) },
            pieces.map { UInt8(tenths($0.painted)) }
        ]
        let owned = (bodies.enumerated().map { ($0 * 2, $1.build) } + pieces.enumerated()
            .map { ($0 * 2 + 1, $1.build) }).compactMap { o, b in b.map { (
            o,
            $0
        ) } }.sorted { $0.0 < $1.0 }, builds = owned.map(\.1), stand = builds.flatMap(\.supports)
        all += [
            number(owned.count) + zip(owned.map(\.0), [-1] + owned.map(\.0)).flatMap { number($0 - $1) },
            builds.map { ($0.isMeasured ? 1 : 0) | ($0.isAbove ? 2 : 0) },
            builds.flatMap { number(tenths($0.depth)) },
            builds.flatMap { number($0.supports.count) }
        ]
        all += [
            stand.map { $0.kind.rawValue | ($0.isRound ? 16 : 0) },
            builds
                .flatMap { b in
                    zip(b.supports, [0] + b.supports.map(\.at))
                        .flatMap { number(tenths(Double($0.at)) - tenths(Double($1))) }
                },
            stand.flatMap { signed(tenths(Double($0.beside))) }
        ]
        all += [
            stand.flatMap { number(tenths(Double($0.long))) },
            stand.flatMap { number(tenths(Double($0.wide))) },
            stand.flatMap { signed(Int(($0.turn * 90 / .pi).rounded())) },
            stand.flatMap { number(tenths(Double($0.high))) }
        ]
        let raw = Data(word(UInt32(pieces.count)) + word(UInt32(bodies.count)) + all
            .flatMap { word(UInt32($0.count)) + $0 } + after)
        return Data("SNBR".utf8) + Data(word(UInt32(version)) + word(UInt32(raw.count))) +
            (try (raw as NSData).compressed(using: .zlib) as Data)
    }
    static func index(_ pieces: [Piece], _ bodies: [Body] = [],
                      modelled: Set<UInt64> = []) throws -> BridgeIndex
    {
        BridgeIndex(
            try #require(BridgeFile(try file(pieces, bodies))),
            modelled: modelled
        )
    }
    static func mesh(
        _ i: BridgeIndex,
        in square: TileKey? = nil,
        isLong: Bool = true,
        swaps: Set<UInt32> = [],
        without: Set<UInt32> = [],
        ends: [LandmarkIndex.End] = [],
        isWhole: Bool = true,
        tunnels: TunnelIndex? = nil,
        off: Double = 0,
        rough: ((SIMD2<Double>) -> Double)? = nil,
        _ land: @escaping (SIMD2<Double>) -> Double?
    ) throws -> BridgeMesh {
        BridgeMesh(
            i,
            square ?? BridgeIndex.key(middle, BridgeIndex.level),
            isLong: isLong,
            swaps: swaps,
            without: without,
            ends: Dictionary(uniqueKeysWithValues: ends.map { ($0.key!, $0) }),
            isWhole: isWhole,
            tunnels: tunnels,
            rough: { x, y in rough?(SIMD2(x - frame.x, frame.y - y) / frame.metre) ?? off }
        ) { x, y in land(SIMD2(x - frame.x, frame.y - y) / frame.metre) }
    }
    /// Every corner in metres round `middle` and above the sea.
    static func corners(_ m: BridgeMesh) -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)] {
        m.vertices.map { v in
            let p = SIMD2(Double(v.x), Double(v.y)) * m.step, q = SIMD2(
                m.frame.x + p.x * m.frame.metre - frame.x,
                frame.y - m.frame.y + p.y * m.frame.metre
            ) / frame.metre
            return (SIMD3(q.x, q.y, m.base + Double(v.z) * m.step), v)
        }
    }
    /// A valley 30 m deep and 100 m wide, its sides steep.
    nonisolated static func valley(_ p: SIMD2<Double>) -> Double {
        abs(p.x) < 50 ? 510 : abs(p.x) > 60 ? 540 : 510 +
            (abs(p.x) - 50) * 3
    }
    static let across = Piece(way: 3, line: [SIMD3(-60, 0, 540.5), SIMD3(0, 0, 541), SIMD3(60, 0, 540.5)])

    @Test func theFileReadsBack() throws {
        let f = try #require(BridgeFile(try Self.file(
            [Self.across, Piece(
                way: 1,
                structure: 2,
                joined: 2,
                width: 2.6,
                id: 0xF1C38591,
                body: 1,
                line: [SIMD3(5, 0, 540), SIMD3(5, 90, 541)]
            )],
            [Body(structure: 2, joined: 2, line: [SIMD3(5, 0, 540), SIMD3(5, 90, 541)], left: 3, right: 4)]
        )))
        #expect(f.pieces.count == 2 && f.pieces[0].way == .road && f.pieces[0].body == nil && f.pieces[0]
            .goesOn == .init())
        #expect(f.pieces[1].way == .narrow && f.pieces[1].structure == .arch && f.pieces[1].body == 0 && f.pieces[1]
            .goesOn == .init(last: true) && f.pieces[1].id == 0xF1C38591 && f.pieces[1].width == 2.6)
        let a = Self.frame.metres(BridgeFile.place(f.points[4]))
        #expect(abs(a.x - 5) < 0.03 && abs(a.y - 90) < 0.03 && f.points[4].z == 54100 && f.sides == [
            SIMD2(300, 400),
            SIMD2(300, 400)
        ])
    }

    /// What holds a bridge comes back as it was written, for a piece on its own and for a body; and how far a slab reaches, and how wide its road is painted on the land.
    @Test func whatHoldsItReadsBack() throws {
        let great = [
            BridgeFile.Support(kind: .foot, at: 10, high: 22.5),
            .init(kind: .pier, isRound: true, at: 60, beside: -3.2, long: 1.5, wide: 1.5),
            .init(kind: .pier, at: 60, beside: 3.2, long: 1.5, wide: 4, turn: -.pi / 6),
            .init(kind: .foot, at: 110, high: 20)
        ]
        var alone = Self.across, on = Self.across
        (alone.margins, alone.painted, alone.build) = (
            SIMD2(1.5, 3.2),
            6.7,
            Build(isAbove: true, depth: 4.5, supports: great)
        )
        on.body = 1
        let f = try #require(BridgeFile(try Self.file(
            [on, alone, on],
            [Body(
                line: Self.across.line,
                build: Build(isMeasured: false, supports: [.init(kind: .pylon, at: 60, high: 40)])
            )]
        )))
        #expect(f.pieces.map(\.build) == [nil, 1, nil] && f.bodies.map(\.build) == [0] && f.pieces[1].margins == SIMD2(
            1.5,
            3.2
        ) && f.pieces[1].painted == 6.7 && f.pieces[0].margins == SIMD2(0.4, 0.4) && f.pieces[0].painted == 0)
        #expect(!f.builds[0].isMeasured && !f.builds[0].isAbove && f.builds[0].depth == 0 && f
            .supports[f.builds[0].supports] == [.init(
                kind: .pylon,
                at: 60,
                high: 40
            )])
        let b = f.builds[1], read = f.supports[b.supports]
        #expect(b.isMeasured && b.isAbove && b.depth == 4.5 && read.count == 4)
        for (a, g) in zip(read, great) {
            #expect(a.kind == g.kind && a.isRound == g
                .isRound && abs(a.at - g.at) < 0.01 && abs(a.beside - g.beside) < 0.01 && abs(a.long - g.long) < 0.01 &&
                abs(a.wide - g.wide) < 0.01 && abs(a.turn - g.turn) < 0.01 && abs(a.high - g.high) < 0.01)
        }
        // (a pier 200 m beside its bridge, a pylon of 400 m, one that stands turned by more than a right angle: no such file)
        for bad in [
            BridgeFile.Support(kind: .pier, at: 10, beside: 200),
            .init(kind: .pylon, at: 10, high: 400),
            .init(kind: .pier, at: 10, turn: 2),
            .init(kind: .pier, at: 11_000)
        ] {
            alone.build = Build(supports: [bad])
            #expect(BridgeFile(try Self.file([alone])) == nil, "\(bad)")
        }
    }

    /// Cut off or with a byte wrong it is refused or read, never a crash.
    @Test func brokenFilesDoNotCrash() throws {
        var held = Self.across
        held.build = Build(supports: [
            .init(kind: .pier, at: 40),
            .init(kind: .pylon, at: 80, beside: 1, long: 2, wide: 3, turn: 0.5, high: 30)
        ])
        let good = try Self.file([Self.across, held], [Body(line: Self.across.line, build: Build())])
        for n in 0 ..< good.count { #expect(BridgeFile(good.prefix(n)) == nil) }
        for i in 0 ..< good
            .count
        {
            for x: UInt8 in [0x80, 0x7f, 0x01] {
                var d = good; d[i] ^= x; if let f = BridgeFile(d) { _ = BridgeIndex(f) }
            }
        }
    }

    /// One that unpacks and says what cannot be is refused: nothing is calculated with it.
    @Test func whatCannotBeIsRefused() throws {
        func isRead(_ change: (inout Piece, inout Body) -> Void) throws -> Bool {
            var p = Self.across, b = Body(line: Self.across.line)
            p.body = 1
            change(&p, &b)
            // (a body has two pieces or more)
            return BridgeFile(try Self.file([p, p], [b])) != nil
        }
        let good = try isRead { _, _ in }, high = try isRead { p, _ in p.line[1].z = 3600 }
        #expect(good && high)
        for x in [-9e5, 9e5] { let read = try isRead { p, _ in p.line[1].x = x }; #expect(!read, "\(x) m to the east") }
        for y in [-9e5, 9e5, 4e7] { let (piece, body) = (
            try isRead { p, _ in p.line[1].y = y },
            try isRead { _, b in b.line[1].y = y }
        ); #expect(!piece && !body, "\(y) m to the north") }
        for z in [-900.0, 6000, 4e7] { let (piece, body) = (
            try isRead { p, _ in p.line[1].z = z },
            try isRead { _, b in b.line[1].z = z }
        ); #expect(!piece && !body, "\(z) m above the sea") }
        for w in [150.0, 2e6] { let (piece, body) = (
            try isRead { p, _ in p.width = w },
            try isRead { _, b in b.left = w * 2 }
        ); #expect(!piece && !body, "\(w) m wide") }
        let negative = try isRead { _, b in b.right = -1 }, other = try isRead { p, _ in p.body = 2 }
        #expect(!negative && !other)
        // (a file of the format before, which does not say what holds a bridge; a bit no body has; and something after the last column)
        let body = Body(joined: 4, line: Self.across.line), ofBefore = try Self.file([Self.across], version: 2),
            unknown = try Self.file(
                [Self.across, Self.across],
                [body]
            ), longer = try Self.file([Self.across], after: [0, 0, 0, 0]), more = try Self.file(
                [Self.across],
                after: [7]
            )
        for (what, d) in [
            ("version 2", ofBefore),
            ("bit 64", unknown),
            ("a column more", longer),
            ("a byte more", more)
        ] { #expect(BridgeFile(d) == nil, "\(what)") }
    }

    /// Pieces are drawn with the body they lie on, and a square knows how far its bridges reach out of it, and how high.
    @Test func aLongOneReachesOutOfItsSquare() throws {
        let i = try Self.index(
            [Piece(way: 3, body: 1, line: [SIMD3(-1500, 0, 3400), SIMD3(-900, 0, 3410)]), Piece(
                way: 3,
                id: 2,
                body: 1,
                line: [SIMD3(-900, 0, 3410), SIMD3(1500, 0, 3450)]
            )],
            [Body(line: [SIMD3(-1500, 0, 3400), SIMD3(0, 0, 3425), SIMD3(1500, 0, 3450)])]
        )
        let c = try #require(i.cells[BridgeIndex.key(Self.middle, BridgeIndex.level)])
        #expect(i.cells.count == 1 && c.pieces == [0, 1] && c.bodies == [0] && c.low == 3400 && c.high == 3450)
        let (west, east) = (
            (c.rect.west - Self.frame.x) / Self.frame.metre,
            (c.rect.east - Self.frame.x) / Self.frame.metre
        )
        #expect(west < -1500 && west > -1520 && east > 1500 && east < 1520)
        #expect(i.squares(of: [1 << 16]).keys.first == BridgeIndex.key(Self.middle, BridgeIndex.level))
    }

    /// What drives over it is on the deck, what crosses under it on the land; a train finds no rails on a road.
    @Test func oneIsOnTheDeckOneRunsOn() throws {
        let i = try Self.index([
            Self.across,
            Piece(way: 0, width: 3, id: 2, line: [SIMD3(0, -80, 520), SIMD3(0, 80, 520)])
        ])
        let p = Self.frame.place(SIMD2(1, 1)), east = SIMD2(1.0, 0), north = SIMD2(0.0, 1)
        #expect(abs(try #require(i.on(.roads, at: p, toward: east)).height - 541) < 0.03)
        #expect(abs(try #require(i.on(.rails, at: p, toward: north)).height - 520) < 0.01)
        #expect(i.on(.roads, at: p, toward: north) == nil && i.on(.rails, at: p, toward: east) == nil)
        #expect(i.on(.roads, at: Self.frame.place(SIMD2(1, 9)), toward: east) == nil && i.on(
            .roads,
            at: Self.frame.place(SIMD2(75, 0)),
            toward: east
        ) == nil)
    }

    /// Without a direction there is a deck only where there is no doubt which. A street's bridge with a tram answers to the tram, the cars and those on foot.
    /// A train's way is drawn some metres beside its viaduct: it is on it all the same, and does not fall into the valley. One that crosses is not.
    @Test func aWayBesideItsBridgeIsOnIt() throws {
        let i = try Self.index([Piece(way: 0, width: 4, line: [SIMD3(-100, 0, 540), SIMD3(100, 0, 540)])]),
            east = SIMD2(
                1.0,
                0
            ), north = SIMD2(0, 1.0)
        for y in [0.0, 3, 7, -9.5] { #expect(
            abs(try #require(i.carries(.rails, at: Self.frame.place(SIMD2(5, y)), toward: east)).height - 540) < 0.01,
            "\(y)"
        ) }
        #expect(i.carries(.rails, at: Self.frame.place(SIMD2(5, 11)), toward: east) == nil)
        #expect(i.carries(.rails, at: Self.frame.place(SIMD2(5, 7)), toward: north) == nil && i.carries(
            .rails,
            at: Self.frame.place(SIMD2(5, 7)),
            toward: .zero
        ) == nil)
    }

    /// Of two decks close by each other a bus is on the one it is inside of, however far from its middle, and not on a narrow one beside it whose middle is nearer.
    @Test func aBusIsOnTheDeckThatHoldsIt() throws {
        let wide = Piece(way: 3, width: 16, id: 1, line: [SIMD3(-100, 0, 540), SIMD3(100, 0, 540)]), narrow = Piece(
            way: 3,
            width: 4,
            id: 2,
            line: [SIMD3(-100, 13, 540), SIMD3(100, 13, 540)]
        )
        for all in [[wide, narrow], [narrow, wide]] {
            let i = try Self.index(all)
            // (7 m to the left of the wide one's middle, 1 m inside its edge; the narrow one's is 6 m away. To the east, so the right is the south)
            let r = try #require(i.road(at: Self.frame.place(SIMD2(5, 7)), toward: SIMD2(1, 0), height: 540))
            #expect(r.contains(0) && r.lowerBound > -2.5 && r.upperBound > 14, "\(r)")
            let other = try #require(i.road(at: Self.frame.place(SIMD2(5, 13)), toward: SIMD2(1, 0), height: 540))
            #expect(other.contains(0) && other.upperBound < 3.5, "\(other)")
        }
    }

    @Test func withoutADirectionOnlyOneWillDo() throws {
        let p = Self.frame.place(SIMD2(1, 1)), high = Piece(
            way: 3,
            id: 3,
            line: [SIMD3(0, -80, 555), SIMD3(0, 80, 555)]
        ), tram = Piece(way: 7, width: 2.6, id: 4, line: Self.across.line)
        #expect(abs(try #require(try Self.index([Self.across]).on(.roads, at: p, toward: .zero)).height - 541) < 0.03)
        let two = try Self.index([Self.across, high])
        #expect(two.on(.roads, at: p, toward: .zero) == nil)
        #expect(abs(try #require(two.on(.roads, at: p, toward: SIMD2(0, -30))).height - 555) < 0.03)
        let street = try Self.index([Self.across, tram])
        for w in [BridgeFile.Ways.rails, .roads, .paths] {
            for d in [SIMD2<Double>.zero, SIMD2(-40, 1)] { let s = try #require(street.on(
                w,
                at: p,
                toward: d
            )); #expect(abs(s.height - 541) < 0.03) }
        }
    }

    /// Where the land begins the deck is on it, and nothing on it feels a step: the drawn height and the one asked for are the same.
    @Test func bothEndsMeetTheLand() throws {
        let i = try Self.index([Self.across]), land = { (p: SIMD2<Double>) in Self.valley(p) + (p.x > 0 ? 1 : 0) }
        func height(_ x: Double) throws -> Double {
            let p = Self.frame.place(SIMD2(x, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0)))
            return i.height(s, at: p) { land(Self.frame.metres($0)) }
        }
        let (west, middle, east) = (try height(-60), try height(0), try height(60))
        #expect(abs(west - 540.06) < 0.05 && abs(east - 541.06) < 0.05 && abs(middle - 541) < 0.05)
        for x in stride(from: -59.5, to: 60, by: 0.5) {
            let step = try height(x) - height(x - 0.5); #expect(abs(step) < 0.12)
        }
        let top = Self.corners(try Self.mesh(i, land)).filter { $0.v.nz > 120 && $0.v.tone == 3 }
        #expect(top.count > 12)
        for c in top { let h = try height(max(-60, min(60, c.p.x))); #expect(abs(c.p.z - h) < 0.1, "at \(c.p.x)") }
    }

    /// Where the survey cuts a bridge a metre or two before the land, that last piece does not come to it alone, as a kink: the one before it takes its part, and what drives there goes as it is drawn. Not where a third one begins there, too: that would be left behind.
    @Test(arguments: [-0.9, 0.5], [true, false]) func aShortLastPieceComesToTheLandWithTheOneBefore(
        gap: Double,
        isForked: Bool
    ) throws {
        var pieces = [
            Self.road([SIMD3(-60, 0, 540.5), SIMD3(60, 0, 540.5)], 2, id: 1),
            Self.road([SIMD3(60, 0, 540.5), SIMD3(62, 0, 540.5)], 1, id: 2)
        ]
        pieces[1].structure = 7
        if isForked { pieces.append(Self.road([SIMD3(60, 0, 540.5), SIMD3(90, 60, 540.5)], 3, id: 3)) }
        let i = try Self.index(pieces),
            land = { (p: SIMD2<Double>) -> Double in abs(p.x) < 50 ? 510 : p.x > 61.5 ? 540.5 + gap : 537 },
            both = try [
                true,
                false
            ].map { Self.tops(try Self.mesh(i, isLong: $0, land)) }
        var last: Double?, steepest = 0.0
        for x in stride(from: 40.0, through: 61.9, by: 0.3) {
            let p = Self.frame.place(SIMD2(x, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0))),
                h = i.height(
                    s,
                    at: p
                ) { land(Self.frame.metres($0)) }, drawn = try #require(both.flatMap { $0(x, 0.01) }.max())
            if !isForked { #expect(abs(drawn - h) < 0.12, "at \(x): drawn \(drawn), driven \(h)") }
            if let last { steepest = max(steepest, abs(drawn - last) / 0.3) }
            last = drawn
        }
        #expect(abs((last ?? 0) - (540.56 + gap)) < 0.08, "it ends at \(last ?? 0)")
        #expect(isForked ? steepest > 0.25 : steepest < 0.17, "\(steepest) m in a metre")
    }

    /// A short bridge that the survey cuts in two comes to the land at both ends over half of the whole, not of each part.
    @Test func aShortBridgeInTwoPartsComesToTheLandOverItsWholeLength() throws {
        var pieces = [
            Self.road([SIMD3(0, 0, 540.5), SIMD3(8, 0, 540.5)], 2, id: 1),
            Self.road([SIMD3(8, 0, 540.5), SIMD3(11, 0, 540.5)], 1, id: 2)
        ]
        pieces[1].structure = 7
        let i = try Self.index(pieces),
            land = { (p: SIMD2<Double>) -> Double in p.x < 1 ? 540.9 : p.x > 10 ? 539.8 : 537 },
            drawn = Self.tops(try Self.mesh(
                i,
                isLong: false,
                land
            ))
        var tops: [Double] = [], steepest = 0.0
        for x in stride(from: 0.4, through: 10.7, by: 0.3) {
            let p = Self.frame.place(SIMD2(x, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0))),
                h = i.height(
                    s,
                    at: p
                ) { land(Self.frame.metres($0)) }, top = try #require(drawn(x, 0.01).max())
            if x > 1 { #expect(abs(top - h) < 0.12, "at \(x): drawn \(top), driven \(h)") }
            if tops.count > 2 { steepest = max(steepest, abs(top - tops[tops.count - 3]) / 0.9) }
            tops.append(top)
        }
        #expect(steepest < 0.24, "\(steepest) m in a metre")
    }

    /// Metres a road along the first axis is driven higher or lower than it is drawn, at the worst, and how much its height changes from one place to the next: in all squares it lies in, with what may be swapped for a landmark's model as it is without that.
    static func driven(
        _ i: BridgeIndex,
        _ modelled: Set<UInt64>,
        from: Double,
        to: Double,
        _ land: @escaping (SIMD2<Double>) -> Double
    ) throws -> (off: Double, step: Double) {
        let swaps = i.squares(of: modelled)
        var drawn: [(Double, Double) -> [Double]] = [], out = (off: 0.0, step: 0.0), last: Double?
        for k in i.cells.keys {
            for isLong in [true, false] {
                let m = try mesh(i, in: k, isLong: isLong, swaps: swaps[k] ?? [], land)
                drawn.append(tops(m))
                for s in m.swaps { drawn.append(tops(m, run: s.plain)) }
            }
        }
        for x in stride(from: from, through: to, by: 0.3) {
            let p = frame.place(SIMD2(x, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0)))
            let h: Double = i.height(s, at: p) { land(frame.metres($0)) }, heights: [Double] = drawn.flatMap { $0(
                x,
                0.01
            ) }
            let top = try #require(heights.max(), "a hole at \(x)")
            (out.off, out.step, last) = (max(out.off, abs(top - h)), max(out.step, abs(top - (last ?? top))), top)
        }
        return out
    }

    /// Beside a landmark's model a short last piece comes to the land alone, for what is drawn and for what drives there alike, whichever of the two the model stands for, and also where they lie in different squares, of which only one knows of it.
    @Test(arguments: [0, 1, 2], [false, true]) func besideALandmarkItIsDrivenAsItIsDrawn(
        which: UInt32,
        isApart: Bool
    ) throws {
        let key = BridgeIndex.key(Self.middle, BridgeIndex.level),
            edge = ((Double(key.x) + 1) / Double(1 << BridgeIndex.level) - Self.frame.x) / Self.frame.metre,
            x = isApart ? edge - 1 : 60, modelled: Set<UInt64> = which == 0 ? [] : [UInt64(which) << 16]
        var pieces = [
            Self.road([SIMD3(x - 120, 0, 540.5), SIMD3(x, 0, 540.5)], 2, id: 1),
            Self.road([SIMD3(x, 0, 540.5), SIMD3(x + 2, 0, 540.5)], 1, id: 2)
        ]
        pieces[1].structure = 7
        let i = try Self.index(pieces, modelled: modelled),
            land = { (p: SIMD2<Double>) -> Double in p.x < x - 10 ? 510 : p.x > x + 1.5 ? 539.6 : 537 }
        #expect(i.cells.count == (isApart ? 2 : 1) && i.chains.isEmpty == (which > 0))
        let r = try Self.driven(i, modelled, from: x - 20, to: x + 1.9, land)
        #expect(r.off < 0.12, "driven \(r.off) m beside what is drawn")
        // (told of it only later, it is the same, and both squares are made again)
        var late = try Self.index(pieces)
        let again = late.unchain(modelled)
        #expect(late.chains
            .isEmpty == (which > 0) && again == (which > 0 ? Dictionary(uniqueKeysWithValues: i.cells.keys.map { (
                $0,
                [which]
            ) }) : [:]))
        // (with the one before it: no step where they meet, and no kink)
        if which == 0 { #expect(r.step < 0.06, "\(r.step) m") }
    }

    /// A deck with a short piece at both of its ends has half of itself for each.
    @Test func aDeckBetweenTwoShortPiecesComesToTheLandAtBothEnds() throws {
        var pieces = [
            Self.road([SIMD3(-15, 0, 540.5), SIMD3(15, 0, 540.5)], 3, id: 1),
            Self.road([SIMD3(15, 0, 540.5), SIMD3(17, 0, 540.5)], 1, id: 2),
            Self.road([SIMD3(-17, 0, 540.5), SIMD3(-15, 0, 540.5)], 2, id: 3)
        ]
        for n in 1 ... 2 { pieces[n].structure = 7 }
        let i = try Self.index(pieces),
            r = try Self.driven(i, [], from: -16.7, to: 16.7) { $0.x < -16.5 ? 540.9 : $0.x > 16.5 ? 539.6 : 537 }
        #expect(
            i.chains.count == 4 && r.off < 0.12 && r.step < 0.06,
            "driven \(r.off) m beside what is drawn, \(r.step) m from one place to the next"
        )
    }

    /// A damaged file may have a deck of no length: it is on the land at the end that is there.
    @Test(arguments: [UInt8(1), 2]) func aDeckOfNoLengthIsOnTheLand(joined: UInt8) throws {
        let i = try Self.index([Self.road([SIMD3(0, 0, 540.5), SIMD3(0, 0, 540.5)], joined, id: 1)])
        var far: [Double] = []
        i.each(at: Self.middle) { far.append($0.toLand) }
        #expect(far == [0])
    }

    /// A bank higher than the deck covers its end: the road does not leap up before it, and what drives there is on the bank.
    @Test func aBankCoversAnEnd() throws {
        let i = try Self.index([Self.across]), land = { (p: SIMD2<Double>) in Self.valley(p) + (p.x > 0 ? 1.9 : 0) }
        let top = Self.corners(try Self.mesh(i, land)).filter { $0.v.nz > 120 && $0.v.tone == 3 && $0.p.x > 59 }
            .map(\.p.z)
        #expect(!top.isEmpty && top.allSatisfy { abs($0 - 541.1) < 0.1 })
        // (and it goes on behind that end, on the bank, until it has faded out)
        let laid = Self.corners(try Self.mesh(i, land)).filter { $0.v.tone == 3 | BridgeMesh.laid && $0.p.x > 60.5 }
        #expect(
            (laid.map(\.p.x).max() ?? 0) > 68.5 && laid.allSatisfy { abs($0.p.z - land(SIMD2($0.p.x, $0.p.y))) < 0.2 },
            "\(laid.map(\.p))"
        )
        let p = Self.frame.place(SIMD2(59.9, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0)))
        #expect(abs(i.height(s, at: p) { land(Self.frame.metres($0)) } - land(SIMD2(59.9, 0))) < 0.05)
        // Where it is over the deck by more than a metre right at its end it is a wall: a road on that would begin with a white step.
        let high = Self.layer(try Self.mesh(i) { Self.valley($0) + ($0.x > 0 ? 2.4 : 0) }, .laid)
            .filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        #expect((high.max() ?? 0) < 60.1 && (high.min() ?? 0) < -68.5, "\(high.max() ?? 0) m")
    }

    /// Where the land falls away beside its end one does not look into the deck: a wall goes down into the land there.
    @Test func endsAreClosed() throws {
        let c = Self.corners(try Self.mesh(try Self.index([Self.across])) { Self.valley($0) - ($0.y > 2 ? 3 : 0) })
        for e in [-1.0, 1] {
            let wall = c
                .filter { abs($0.p.x - 60 * e) < 0.1 && Double($0.v.nx) * e > 100 && $0.v.tone == BridgeMesh.body }
            let (low, high) = (wall.map(\.p.z).min() ?? 999, wall.map(\.p.z).max() ?? 0)
            #expect(wall.count == 4 && low < 537 && high > 539.9)
        }
    }

    /// Where the land falls away only beside the road behind its end, that road goes on as wide as it is, held by a wall at each side as high as itself, and its parapets stand on those: there is no dark wedge under them.
    @Test func theRoadBehindItsEndIsHeld() throws {
        let m = try Self
            .mesh(try Self.index([Self.across])) { Self.valley($0) - (abs($0.x) > 58 && abs($0.y) > 2.5 ? 3 : 0) },
            c = Self.corners(m)
        for e in [-1.0, 1] {
            let road = c.filter { $0.v.tone == 3 | BridgeMesh.laid && $0.p.x * e > 60.5 && $0.p.x * e < 63.5 },
                out = road.map { abs($0.p.y) }.max() ?? 0
            #expect(out > 3 && road.allSatisfy { abs($0.p.z - 540.05) < 0.15 }, "\(road.map(\.p))")
            for y in [-1.0, 1] {
                let wall = c
                    .filter {
                        $0.v.tone == BridgeMesh.body && $0.p.y * y > out - 0.6 && $0.p.x * e > 63.5 && $0.p.x * e < 64.5
                    }
                #expect((wall.map(\.p.z).max() ?? 0) > 539.9 && (wall.map(\.p.z).min() ?? 999) < 537)
                let parapet = Self.layer(m, .near).filter { $0.v.tone == BridgeMesh.fence && $0.p.y * y > 0 }
                    .map { $0.p.x * e }.max() ?? 0
                #expect(parapet > 63 && parapet < 64.3, "\(parapet)")
            }
        }
    }

    /// On a slab with a road and, at its other edge, a path: that one has faded into the land 3 m behind the end, and by then its wall is down as well. The road's stays up for 4 m.
    @Test func aWallEndsWithWhatItHolds() throws {
        let line = [SIMD3(-60.0, 0, 540), SIMD3(60, 0, 540)], path = line.map { $0 + SIMD3(0, 4.5, 0) },
            road = line.map { $0 - SIMD3(
                0,
                2,
                0
            ) }
        let m = try Self.mesh(try Self.index(
            [Piece(way: 3, width: 7, id: 1, body: 1, line: road), Piece(
                way: 5,
                width: 2.5,
                id: 2,
                body: 1,
                line: path
            )],
            [Body(line: line, left: 6, right: 6)]
        )) { Self.valley($0) - (abs($0.x) > 58 && abs($0.y) > 3 ? 1.5 : 0) },
            faces = Self.layer(m, .solid).map { $0.v.tone == BridgeMesh.body ? $0.p : .zero }
        for e in [-1.0, 1] { for y in [-1.0, 1] {
            // (how high it is so far behind the end, not only at its corners)
            func top(_ s: Double) -> Double {
                (0 ..< faces.count / 3).flatMap { t in (0 ..< 3).compactMap { k -> Double? in
                    let a = faces[t * 3 + k], b = faces[t * 3 + (k + 1) % 3], u = (60 + s - a.x * e) / ((b.x - a.x) * e)
                    return a.y * y > 5 && b.y * y > 5 && u >= 0 && u <= 1 ? a.z + (b.z - a.z) * u : nil
                } }.max() ?? 0
            }
            let parapet = Self.layer(m, .near).filter { $0.v.tone == BridgeMesh.fence && $0.p.y * y > 0 }
                .map { $0.p.x * e }.max() ?? 0
            // (a slab is drawn 0.25 m below the survey's height)
            let level = y < 0 ? 4.0 : 2, tops = [0.5, level - 0.1, level + 1, level + 1.7, level + 2.5].map(top)
            // (0.9 m lower a metre on, and its end is looked for every 25 cm: in one slope to 6 m behind the deck it would be 0.3 to 0.6 m lower there)
            #expect(
                tops[0 ... 1].allSatisfy { abs($0 - 539.8) < 0.06 } && tops[2] < 539.15 && tops[3 ... 4]
                    .allSatisfy { $0 < 538.8 },
                "\(e), \(y): \(tops)"
            )
            #expect(y < 0 ? parapet > 63 && parapet < 64.3 : parapet > 61 && parapet < 62.3, "\(parapet)")
        } }
    }

    /// It stands on something: down to the land, at most as far apart as such bridges are, and not on what runs below.
    @Test func piersReachTheLand() throws {
        let long = Piece(way: 3, line: [SIMD3(-200, 0, 540), SIMD3(200, 0, 540)]),
            land = { (p: SIMD2<Double>) in abs(p.x) > 199.5 ? 540.0 : 520.0 }
        func feet(_ pieces: [Piece]) throws -> [Double] {
            let c = Self.corners(try Self.mesh(try Self.index(pieces), land))
                .filter { $0.v.tone == BridgeMesh.body && $0.p.z < 519 && abs($0.p.x) < 195 }
            #expect(c.allSatisfy { abs($0.p.z - 517.5) < 0.1 && abs($0.p.y) < 4 })
            // (the middle of each: its corners are less than 6 m apart)
            let x = Set(c.map(\.p.x)).sorted()
            return x
                .reduce(into: [[Double]]()) { if let last = $0.last?.last,
                                                 $1 - last < 6 { $0[$0.count - 1].append($1) } else { $0.append([$1]) }
                }
                .map { ($0.first! + $0.last!) / 2 }
        }
        let all = try feet([long])
        #expect(all.count > 8 && zip(all, all.dropFirst()).allSatisfy { $1 - $0 < 46 })
        let at = try #require(all.min { abs($0) < abs($1) })
        let under = try feet([long, Piece(way: 0, width: 3, id: 2, line: [SIMD3(at, -20, 526), SIMD3(at, 20, 526)])])
        #expect(under.count == all.count - 1)
    }

    /// A dam between two bridges is closed: both its sides and both its ends go down into the land all along, and it stands on no piers.
    @Test func aDamIsClosed() throws {
        let line = [SIMD3(-35.0, 0, 540), SIMD3(35, 0, 540)], track = { (y: Double, id: UInt32) in Piece(
            way: 0,
            structure: 6,
            joined: 3,
            width: 3,
            id: id,
            body: 1,
            isCut: true,
            line: line.map { $0 + SIMD3(0, y, 0) }
        ) }
        let c = Self.corners(try Self.mesh(try Self.index(
            [track(4, 1), track(-4, 2)],
            [Body(structure: 6, joined: 3, line: line)]
        )) { _ in 534 }).filter { $0.v.tone == BridgeMesh.body && $0.p.z < 533 }
        #expect(!c.isEmpty && c.allSatisfy { abs(abs($0.p.y) - 5.7) < 0.1 })
        for y in [-5.7, 5.7] {
            let x = c.filter { abs($0.p.y - y) < 0.1 }.map(\.p.x).sorted()
            #expect(abs(x.first! + 35) < 0.1 && abs(x.last! - 35) < 0.1 && zip(x, x.dropFirst())
                .allSatisfy { $1 - $0 < 4.5 })
        }
    }

    /// The tracks at Zug, by the station, go on level between their two bridges, where the land's model lacks the dam they lie on.
    @Test func theTracksAtZugStayUp() throws {
        let i = try #require(Self.whole), d = SIMD2(0.956, 0.292)
        for (lon, lat) in [(8.51282, 47.17277), (8.51282, 47.17281), (8.51282, 47.17287)] {
            let s = try #require(
                i.on(.rails, at: CLLocationCoordinate2D(latitude: lat, longitude: lon), toward: d),
                "\(lat)"
            )
            #expect(abs(s.height - 424.3) < 0.6 && i.file.pieces[s.piece].structure == .dam)
        }
        // (a funicular goes on along its viaduct, also at the stop in Orselina)
        #expect(!i.file.pieces.contains { $0.structure == .dam && $0.isFunicular })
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
        let short = Piece(way: 5, width: 2, id: 7, line: [SIMD3(0, 100, 512), SIMD3(12, 100, 512)]),
            i = try Self.index([
                Self.across,
                short
            ])
        let long = try Self.mesh(i, Self.valley), other = try Self.mesh(i, isLong: false, Self.valley)
        #expect(!long.isEmpty && !other.isEmpty && Self.corners(long).allSatisfy { $0.p.y < 50 } && Self.corners(other)
            .allSatisfy { $0.p.y > 50 })
        // What a landmark stands for is not drawn, nor its piers; only its road goes on on the land behind each end.
        let gone = (
            try Self.mesh(i, without: [1], Self.valley),
            try Self.mesh(i, isLong: false, without: [7], Self.valley)
        )
        for (m, tone) in [(gone.0, 3), (gone.1, 5)] as [(BridgeMesh, UInt8)] {
            #expect(m.part(.laid).count == m.indices.count && Self.corners(m)
                .allSatisfy { $0.v.tone == tone + BridgeMesh.laid })
        }
        let road = Self.corners(gone.0).map(\.p.x)
        #expect(road.min()! < -67 && road.max()! > 67 && road.allSatisfy { abs($0) > 59.9 })
        // Without land there still is a deck.
        let floating = try Self.mesh(i) { _ in nil }
        #expect(!floating.isEmpty)
    }

    /// How a road goes over into the land is the same behind the plain bridge and behind the landmark's: it is in the part of the mesh that is always there, and the switch between the two does not touch it.
    /// It is only where the model ends, not between two of the pieces it stands for.
    @Test func theRoadOnTheLandStaysAsItIs() throws {
        let i = try Self.index([
            Self.road([SIMD3(-60, 0, 540), SIMD3(0, 0, 540)], 2, id: 1),
            Self.road([SIMD3(0, 0, 540), SIMD3(60, 0, 540)], 1, id: 2)
        ])
        let m = try Self.mesh(i, swaps: [1, 2], Self.valley), all = Self.corners(m), laid = 3 | BridgeMesh.laid
        func on(_ r: [Range<Int>]) -> [SIMD3<Double>] {
            r[BridgeMesh.Layer.laid.rawValue]
                .map { all[Int(m.indices[$0])] }.filter { $0.v.tone == laid }.map(\.p)
        }
        let road = on(m.runs[0])
        #expect(m.swaps.count == 2 && road.contains { $0.x < -67 } && road.contains { $0.x > 67 })
        #expect(road.allSatisfy { abs($0.x) > 59.9 && $0.z > 539.9 && $0.z < 540.2 })
        #expect(m.runs.dropFirst().allSatisfy { on($0).isEmpty } && m.swaps
            .allSatisfy { m.runs[$0.gone].allSatisfy(\.isEmpty) })
        // The decks end just where it begins, at its height: so the model's does, which lies on the same line.
        func isEnd(_ p: SIMD3<Double>) -> Bool {
            abs(abs(p.x) - 60) < 0.05
        }
        var deck = -Double.infinity
        for s in m
            .swaps
        {
            for k in m.runs[s.plain][0] { let c = all[Int(m.indices[k])]; if c.v.tone == 3, isEnd(c.p) { deck = max(
                deck,
                c.p.z
            ) } }
        }
        let begins = try #require(road.filter(isEnd).map(\.z).max())
        #expect(abs(deck - begins) < 0.03)
        // The same is left where the model is there from the beginning.
        let gone = try Self.mesh(i, without: [1, 2], Self.valley), left = Self.corners(gone)
        #expect(gone.swaps.isEmpty && gone.part(.laid).count == gone.indices.count && gone.indices.count == road
            .count && left.allSatisfy { abs($0.p.x) > 59.9 })
    }

    /// Where a landmark may stand for a bridge, the mesh has both: it as it is without the landmark, and what is left with it. A body goes as a whole, and what else lies on it stands on its own.
    @Test func aBridgeCanBeSwapped() throws {
        let other = Piece(way: 5, width: 3, id: 7, line: [SIMD3(-30, 200, 520), SIMD3(30, 200, 520)])
        let track = Piece(way: 0, width: 3, id: 2, body: 1, line: Self.across.line), path = Piece(
            way: 5,
            width: 1.5,
            id: 3,
            body: 1,
            line: Self.across.line.map { $0 + SIMD3(0, 3, 0) }
        )
        let i = try Self.index([other, track, path], [Body(line: Self.across.line)]), m = try Self.mesh(
            i,
            swaps: [2],
            Self.valley
        )
        #expect(m.swaps.count == 1 && m.swaps[0].ids == [2])
        for without in [[], [2]] as [Set<UInt32>] {
            let plain = try Self.mesh(i, without: without, Self.valley), runs = BridgeMesh.shown(
                m.runs,
                m.swaps,
                without: without
            )
            for l in BridgeMesh.Layer.allCases {
                // (and one a landmark may stand for has no strip on its deck's own end, 60 m from the middle: the landmark's ends in its own way)
                func count(_ m: BridgeMesh, _ all: [Range<Int>]) -> [UInt8: Int] {
                    let c = Self.corners(m)
                    return all
                        .reduce(into: [:]) { n, r in for t in stride(from: r.lowerBound, to: r.upperBound, by: 3) {
                            let v = m.indices[t ..< t + 3].map { c[Int($0)] }
                            if v[0].v.tone != BridgeMesh.laid || v.contains(where: { abs($0.p.x) > 60.05 }) { n[
                                v[0].v.tone,
                                default: 0
                            ] += 3 }
                        } }
                }
                // (a slab that may go has no rim of its own on the land, which would come and go with it)
                func tones(_ m: BridgeMesh,
                           _ all: [Range<Int>]) -> [UInt8: Int]
                {
                    count(m, all)
                        .filter { $0.key != BridgeMesh.body | BridgeMesh.laid }
                }
                #expect(
                    tones(m, runs.map { $0[l.rawValue] }) == tones(plain, [plain.part(l)]),
                    "\(l) without \(without)"
                )
            }
        }
        // One it cannot stand for here costs nothing.
        let same = try Self.mesh(i, swaps: [99], Self.valley)
        #expect(same.swaps.isEmpty && same.runs.count == 1)
    }

    /// A road goes over into the land behind a landmark's bridge as it does behind any other: from the end of the survey's line, on which the model's deck lies, at the height that comes to there, and without the plain deck.
    @Test(arguments: [0x6122A816, 0x577F1CC5,
                      0xE357F73B] as [UInt32]) func aRoadMeetsALandmarksBridge(id: UInt32) throws
    {
        let i = try #require(Self.whole), f = i.file, n = try #require(f.pieces.firstIndex { $0.id == id }),
            p = f.pieces[n], key = try #require(i.cells.first { $0.value.pieces.contains { Int($0) == n } }?.key)
        let a = f.points[p.points.lowerBound], b = f.points[p.points.upperBound - 1],
            frame = LocalFrame(BridgeFile.place(a)), way = frame.metres(BridgeFile.place(b)), (
                from,
                to
            ) = (Double(a.z) / 100, Double(b.z) / 100)
        // The land lies 0.3 m below both ends, and far below in between.
        func land(_ q: SIMD2<Double>) -> Double {
            simd_length(q) < 14 ? from - 0.3 : simd_distance(q, way) < 14 ? to -
                0.3 : min(
                    from,
                    to
                ) - 12
        }
        var road: [(q: SIMD2<Double>, z: Double, there: Int16)] = []
        for isLong in [true, false] {
            let m = BridgeMesh(i, key, isLong: isLong, without: [id]) { x, y in
                land(SIMD2(x - frame.x, frame.y - y) / frame.metre)
            }
            for k in m.part(.laid) {
                let v = m.vertices[Int(m.indices[k])], at = SIMD2(Double(v.x), Double(v.y)) * (m.step * m.frame.metre),
                    q = SIMD2(
                        m.frame.x - frame.x + at.x,
                        frame.y - m.frame.y + at.y
                    ) / frame.metre
                if v.tone == p.way.rawValue | BridgeMesh
                    .laid { road.append((q, m.base + Double(v.z) * m.step, v.high)) }
            }
        }
        #expect(!p.goesOn.first || !p.goesOn.last)
        for (isOn, end) in [(p.goesOn.first, SIMD2<Double>.zero), (p.goesOn.last, way)] where !isOn {
            let here = road.filter { simd_distance($0.q, end) < 13 },
                first = here.filter { simd_distance($0.q, end) < 0.1 }
            #expect(
                !first.isEmpty && first.allSatisfy { abs($0.z - land(end) - 0.06) < 0.05 && $0.there == 100 },
                "\(first)"
            )
            #expect(here.allSatisfy { $0.z > land($0.q) && $0.z < land($0.q) + 0.12 } && here
                .contains { $0.there == 0 && simd_distance(
                    $0.q,
                    end
                ) > 8 })
        }
    }

    /// A landmark's bridge and the plain one are never both there, and never neither: from the very frame on in which the landmark comes or goes the other is drawn, without a new mesh. One nobody told of before is made again in the next frame, without a second's wait.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: [true, false]
    ) func aLandmarkTakesItsPlaceAtOnce(isKnown: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try Self.file([Piece(way: 3, id: 1, line: Self.across.line.map { $0 + SIMD3(0, 1500, 0) })]),
            tile = LandTests.tile(
                4,
                low: 500,
                high: 540
            ) { _, _ in 520 }, id = "ID_00000001-0000-0000-0000-000000000000"
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            return (url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99) <= 9 ? (tile, 200) : (Data(), 403)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed), land = LandPart(pictures: 24 << 20), bridges = BridgePart(
            file: { BridgeFile(data) },
            stands: { isKnown ? [BuildingMesh.key(id)] : [] }
        )
        try await land.build(gpu)
        ctx.ground = land
        try await bridges.build(gpu)
        let at = Self.frame.place(SIMD2(0, 500)), cam = MapCamera(
            middle: at,
            zoom: 14.5,
            pitch: 60,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        )
        var making = 0
        /// The triangles of the bridges in a frame, as it is prepared, and how many meshes are being made then. (Asked for after the graphics chip was done, a mesh as small as this one may be there already.)
        func step(_ time: Double, bridgesToo: Bool = true) async throws -> Int {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: LocalFrame(at), shift: 520, rise: 1, scale: 3, time: time, step: 0.02)
            _ = land.prepare(f, ctx)
            if bridgesToo { _ = bridges.prepare(f, ctx) }
            let triangles = bridges.numbers.triangles
            making = bridges.numbers.making
            cmd.commit(); await cmd.completed()
            return triangles
        }
        for i in 0 ..< 400 {
            _ = try await step(1 + Double(i) * 0.01, bridgesToo: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy,
               land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        func made() async throws {
            for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        _ = try await step(10)
        try await made()
        let there = try await step(10.1), builds = bridges.builds
        #expect(there > 30 && builds == 1, "\(there) triangles")
        ctx.replace([id])
        var gone = try await step(10.12)
        if !isKnown {
            #expect(gone == there && making == 1)
            try await made()
            gone = try await step(10.14)
        }
        // (its ends are 20 m over the land: nothing of it is left)
        #expect(gone == 0 && bridges.builds == (isKnown ? builds : 2))
        ctx.replace([id], false)
        let back = try await step(10.16)
        #expect(back == there)
        ctx.replace([id])
        let again = try await step(10.18)
        #expect(again == gone && making == 0 && bridges.builds == (isKnown ? builds : 2))
        feed.rest()
    }

    /// A landmark the bridges are told of only later changes how a short last piece comes to the land: whoever rides there is told, once.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aLandmarkToldOfLaterIsToldToTheRides() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            folder = FileManager.default.temporaryDirectory.appending(path: "bridge-later-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try Self.file([
            Self.road([SIMD3(-60, 0, 540.5), SIMD3(60, 0, 540.5)], 2, id: 1),
            Self.road([SIMD3(60, 0, 540.5), SIMD3(62, 0, 540.5)], 1, id: 2)
        ]), id = "ID_00000001-0000-0000-0000-000000000000"
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) }), ctx = WorldContext(gpu: gpu, feed: feed),
            land = LandPart(pictures: 24 << 20), bridges = BridgePart(
                file: { BridgeFile(data) },
                stands: { [] }
            )
        try await land.build(gpu)
        ctx.ground = land
        #expect(bridges.version == 0)
        try await bridges.build(gpu)
        let cam = MapCamera(
            middle: Self.middle,
            zoom: 14.5,
            pitch: 60,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        ), f = WorldFrame(cam, anchor: LocalFrame(Self.middle), shift: 520, rise: 1, scale: 3, time: 1, step: 0.02)
        func told() -> [Int] {
            _ = bridges.prepare(f, ctx); return [
                ctx.ridesVersion.z,
                ctx.under(MercatorRect(west: 0.52, north: 0.35, east: 0.521, south: 0.351))?.what.bridges ?? -1
            ]
        }
        #expect(told() == [1, 1])
        ctx.replace([id])
        #expect(told() == [2, 2] && bridges.index?.chains.isEmpty == true)
        ctx.replace([id], false)
        #expect(told() == [2, 2])
        ctx.replace([id])
        #expect(told() == [2, 2])
        feed.rest()
    }

    /// A square is made again for other land or when something else stands for one of its bridges, at most once a second; one there was no room for after two seconds, then ever later.
    @Test func aSquareIsLookedAtAgain() {
        let a = [TileKey(14, 1, 1)], b = [TileKey(15, 2, 2)]
        var u = BridgeUpkeep()
        #expect(u.wait(3, [], now: 10) == 0)
        // Nothing is under it yet: it waits for land, and is not asked for in every frame.
        let onNothing = u.look(3, [], [], now: 10)
        #expect(!onNothing && u.wait(3, [], now: 10) == nil && u.wait(4, [], now: 10) == 0.25 && u.wait(
            3,
            [7],
            now: 11
        ) == 0)
        let stillOnNothing = u.look(3, [], [7], now: 10)
        #expect(!stillOnNothing && u.wait(3, [7], now: 11) == nil)
        let onLand = u.look(4, a, [], now: 10)
        #expect(onLand)
        u.made(4, a, [])
        #expect(u.wait(4, [], now: 11) == nil && u.wait(5, [], now: 10.25) == 0.75 && u.wait(4, [7], now: 12) == 0)
        // Land came elsewhere.
        let onTheSame = u.look(5, a, [], now: 12)
        #expect(!onTheSame && u.wait(5, [], now: 12) == nil)
        let onOther = u.look(6, b, [], now: 20)
        #expect(onOther)
        u.failed(now: 20)
        #expect(u.wait(6, [], now: 20) == 2 && u.wait(6, [], now: 22) == 0 && u.land == a)
        let again = u.look(6, b, [], now: 22)
        #expect(again)
        u.failed(now: 22)
        #expect(u.wait(6, [], now: 22) == 4)
        for _ in 0 ..< 9 { u.failed(now: 30) }
        #expect(u.wait(6, [], now: 30) == 16)
        u.made(6, b, [7])
        #expect(u.wait(6, [7], now: 40) == nil && u.wait(6, [], now: 40) == 0)
    }

    /// What is only seen near by is made as one comes near, and goes again when one is far away: or whoever flew over a town would leave all of that behind. In between it stays as it is, and is not made again at every step.
    @Test func aSquareGetsItsParapetsAsOneComesNear() throws {
        let a = [TileKey(14, 1, 1)], b = [TileKey(15, 2, 2)]
        var u = BridgeUpkeep()
        let far = u.look(1, a, [], isWhole: false, now: 1)
        #expect(far)
        u.made(1, a, [], isWhole: false)
        #expect(u.wait(1, [], isWhole: false, now: 1.1) == nil && u.wait(1, [], isWhole: true, now: 1.1) == 0)
        let near = u.look(1, a, [], isWhole: true, now: 1.1)
        #expect(near)
        u.made(1, a, [], isWhole: true)
        #expect(u.wait(1, [], isWhole: true, now: 2) == nil && u.wait(1, [], isWhole: false, now: 2) == 0)
        let away = u.look(1, a, [], isWhole: false, now: 3)
        #expect(away)
        // (one is back before it was made: then what is there is right)
        let back = u.look(1, a, [], isWhole: true, now: 3.1)
        #expect(!back && u.isWhole)
        // (other land came under it while it was far away)
        let other = u.look(4, b, [], isWhole: false, now: 5)
        #expect(other)
        u.made(4, b, [], isWhole: false)
        #expect(u.wait(4, [], isWhole: true, now: 6) == 0)
        // How far away that is: over a town and back it is made twice, and not once where one goes to and fro between the two.
        var v = BridgeUpkeep(), made: [Bool] = []
        for away in [5000.0, 2900, 2400, 2200, 2500, 2900, 2200, 2990, 3100, 2900, 2400, 3100, 2200] {
            let isWhole = v.wantsAll(away)
            if v.look(1, a, [], isWhole: isWhole, now: 0) { v.made(1, a, [], isWhole: isWhole); made.append(isWhole) }
        }
        #expect(made == [false, true, false, true])
    }

    /// How far away a square is counts from where its decks are: high over the middle of the map they are nearer than the eye is over the land there, and one may be under them.
    @Test func aSquareIsAsFarAwayAsItsDecks() {
        #expect(BridgePart.away(300, 400, 1000, 200, 1000) == 500 && BridgePart
            .away(0, 0, 100, 700, 900) == 600 && BridgePart.away(
                0,
                0,
                2000,
                0,
                50
            ) == 1950 && BridgePart.away(0, 0, 30, 0, 50) == 0)
    }

    /// From afar it is the same bridge, as far and as high, but without what has no size there, and plain.
    @Test func fromAfarABridgeIsPlain() throws {
        let slab = Piece(way: 3, line: [SIMD3(-15, 0, 512), SIMD3(15, 0, 512)]), arch = Piece(
            way: 0,
            structure: 2,
            width: 3,
            line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)]
        ), truss = Piece(way: 0, structure: 3, width: 3, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)])
        for (p, land) in [
            (Self.across, Self.valley),
            (slab, { _ in 510 }),
            (arch, Self.valley),
            (truss, Self.valley)
        ] as [(Piece, (SIMD2<Double>) -> Double)] {
            let i = try Self.index([p]), isLong = p.line.last!.x > 20, all = try Self.mesh(i, isLong: isLong, land),
                bare = try Self.mesh(
                    i,
                    isLong: isLong,
                    isWhole: false,
                    land
                )
            #expect(
                !bare.isEmpty && bare.indices.count == bare.part(.solid).count && !all.part(.near).isEmpty,
                "\(p.structure)"
            )
            #expect(
                bare.part(.solid).count * 10 < all.part(.solid).count * 7,
                "\(p.structure): \(bare.part(.solid).count / 3) of \(all.part(.solid).count / 3) triangles"
            )
            // (its outermost corners: the railing is not there)
            func reach(_ m: BridgeMesh) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
                let c = Self.layer(m, .solid).map(\.p)
                return (
                    c.reduce(SIMD3(repeating: .infinity)) { simd_min($0, $1) },
                    c.reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) }
                )
            }
            let a = reach(all), b = reach(bare)
            #expect(
                simd_reduce_max(simd_abs(a.high - b.high)) < 0.4 && simd_reduce_max(simd_abs(SIMD2(
                    a.low.x - b.low.x,
                    a.low.y - b.low.y
                ))) < 0.4 && b.low.z >= a.low.z - 0.1,
                "\(p.structure): \(a) and \(b)"
            )
        }
    }

    /// A line leaves out the points nobody misses, and keeps its ends, its bends, its heights and where it gets wider.
    @Test func aLineLeavesOutWhatNobodyMisses() {
        var l = BridgeMesh.Line(
            [SIMD3(0, 0, 500), SIMD3(10, 0.02, 500.01), SIMD3(20, 0, 500), SIMD3(30, 0, 500.2), SIMD3(40, 0, 500),
             SIMD3(
                 50,
                 0,
                 500
             ), SIMD3(60, 0, 500), SIMD3(70, 0, 500), SIMD3(80, 6, 500)],
            [4, 4, 4, 4, 4, 4, 5, 6, 6].map { SIMD2(4, $0) }
        )
        let was = l
        l.thin(flat: 0.05, high: 0.03)
        #expect(l.points.map(\.x) == [0, 20, 30, 40, 50, 70, 80] && l.length == was.length && l.sides.last == was.sides
            .last)
        for s in stride(from: 0.0, through: was.length, by: 0.5) {
            #expect(simd_distance(l.at(s).p, was.at(s).p) < 0.06 && simd_distance(
                l.at(s).sides,
                was.at(s).sides
            ) < 0.06)
        }
        // A ring stays round.
        let ring: [SIMD3<Double>] = (0 ... 90).map { k in let a = Double(k) / 90 * Double.pi; return SIMD3(
            cos(a) * 40,
            sin(a) * 40,
            500
        ) }
        var far = BridgeMesh.Line(ring, [SIMD2(4, 4)])
        far.thin(flat: 0.3, high: 0.05)
        #expect(far.points.count > 8 && far.points.count < 20 && far.points
            .allSatisfy { abs(hypot($0.x, $0.y) - 40) < 0.001 })
    }

    /// Whatever a file has, a mesh comes of it: an arch between two feet at one place, supports at its very ends, two pylons in one.
    @Test func noFileBreaksAMesh() throws {
        for (structure, at) in [
            (2, [40, 40]),
            (2, [0, 0]),
            (2, [120, 120]),
            (2, [40, 40, 40, 80]),
            (4, [0, 0]),
            (5, [60, 60]),
            (3, [0, 120]),
            (0, [0, 60, 60, 120])
        ] as [(UInt8, [Float])] {
            for isAbove in [true, false] {
                let kind: BridgeFile.Support.Kind = structure == 2 ? .foot : structure > 3 ? .pylon : .pier
                var p = Self.across
                (p.structure, p.build) = (
                    structure,
                    Build(isAbove: isAbove, supports: at.map { .init(kind: kind, at: $0) })
                )
                for isWhole in [true, false] {
                    let m = try Self.mesh(try Self.index([p]), isWhole: isWhole, Self.valley)
                    #expect(
                        !m.isEmpty && m.low.x > -200 && m.high.x < 200 && m.high.z - m.low.z < 200,
                        "\(structure) \(at)"
                    )
                }
            }
        }
        // (and a corner that is nowhere, or that looks no way at all, is no end of the app)
        let nowhere = BridgeMesh.Corner(p: SIMD3(.nan, 0, 0), n: SIMD3(.nan, 0, 0), tone: 8), far = BridgeMesh.Corner(
            p: SIMD3(1, 2, 3),
            n: SIMD3(0, .infinity, 0),
            tone: 8
        ), long = BridgeMesh.Corner(p: .zero, n: SIMD3(0, 0, -2), tone: 8)
        #expect(!nowhere.isThere && far.isThere && nowhere.nz == 127 && far.nz == 127 && long.nz == -127)
    }

    /// Whatever a file has, nothing on its way to the screen ends the app: the index, what drives there, the land's own roads and the mesh. Bridges no survey has (points at one place, lines that turn back, ends on ends, no width at all), random but always the same ones; and a good file with some of its bits turned.
    @Test func noFileEndsTheApp() throws {
        struct Seeded: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var r = Seeded(state: 25)
        func one<T>(_ of: [T]) -> T {
            of[Int.random(in: 0 ..< of.count, using: &r)]
        }
        // (on a grid, so that many lie on each other; in steps of some centimetres, too)
        func line() -> [SIMD3<Double>] {
            let x = Int.random(in: -8 ... 8, using: &r), y = Int.random(in: -8 ... 8, using: &r), z = Int.random(
                in: -3 ... 3,
                using: &r
            )
            var p = SIMD3(Double(x) * 5, Double(y) * 5, 540 + Double(z) * 0.4)
            return (0 ..< Int.random(in: 2 ... 6, using: &r)).map { _ in
                let at = p, a = Double(Int.random(in: 0 ..< 8, using: &r)) * Double.pi / 4, l = one([
                    0,
                    0.02,
                    0.06,
                    1,
                    5,
                    12,
                    40
                ] as [Double]), up = one([0, 0, 0.3, -2] as [Double])
                p += SIMD3(cos(a) * l, sin(a) * l, up)
                return at
            }
        }
        func build() -> Build? {
            guard one([true, false]) else { return nil }
            let at = (0 ..< Int.random(in: 0 ... 5, using: &r))
                .map { _ in one([0, 0, 1.5, 20, 20.4, 40, 90] as [Float]) }.sorted()
            var out = Build(isAbove: one([true, false]), depth: one([0, 0.1, 4, 30] as [Double]))
            for a in at {
                var s = BridgeFile.Support(
                    kind: one([.pier, .foot, .pylon] as [BridgeFile.Support.Kind]),
                    isRound: one([true, false]),
                    at: a
                )
                s.beside = one([0, -3, 3, 40] as [Float])
                s.long = one([0, 0.1, 2, 60] as [Float])
                s.wide = one([0, 0.1, 3, 60] as [Float])
                s.turn = one([0, 0.7, Float.pi / 2])
                s.high = one([0, 5, 40] as [Float])
                out.supports.append(s)
            }
            return out
        }
        func piece(_ n: Int, onBody: Bool) -> Piece {
            var p = Piece(way: one([0, 1, 2, 3, 3, 3, 4, 5, 6, 7] as [UInt8]), line: line())
            p.structure = UInt8.random(in: 0 ... 7, using: &r)
            p.joined = UInt8.random(in: 0 ... 3, using: &r)
            p.width = one([0, 0.5, 3, 8, 8, 30] as [Double])
            p.id = UInt32(n + 1)
            p.body = onBody ? one([0, 1]) : 0
            p.isCut = one([true, false])
            p.isOpenBelow = one([true, false])
            p.isFunicular = one([true, false, false, false])
            p.margins = SIMD2(one([0, 0.4, 25] as [Double]), one([0, 0.4, 25] as [Double]))
            p.painted = one([0, 5, 25] as [Double])
            p.build = build()
            return p
        }
        func body() -> Body {
            var b = Body(line: line())
            b.structure = UInt8.random(in: 0 ... 7, using: &r)
            b.joined = UInt8.random(in: 0 ... 3, using: &r)
            b.left = one([0, 6, 60] as [Double])
            b.right = one([0, 0.3, 6] as [Double])
            b.build = build()
            return b
        }
        /// Asks of a file all that is asked of the app's. - Returns: how many triangles come of it
        func use(_ i: BridgeIndex) -> Int {
            let f = i.file,
                land = { (p: CLLocationCoordinate2D) -> Double? in p.longitude > Self.middle.longitude ? 539.5 : 530 }
            var lost = 0, triangles = 0
            for (n, p) in f.pieces.enumerated() {
                let places = (Array(f.points[p.points]) + (i.led[n]?.points ?? [])).map { BridgeFile.place($0) }
                for q in places { for d in [SIMD2.zero, SIMD2(1, 0), SIMD2(0.3, -1)] as [SIMD2<Double>] {
                    i
                        .each(at: q, toward: d, room: 4, asDrawn: true) { s in
                            if !i.height(s, at: q, land).isFinite { lost += 1 }
                        }
                    _ = i.road(at: q, toward: d, height: 540)
                    _ = i.carries(.roads, at: q, toward: d)
                } }
                let ways: BridgeFile.Ways = [.roads, .paths], cuts = i.cuts(in: BridgeIndex.key(places[0], 14))
                _ = i.bare(ways, places.count) { places[$0] }
                _ = i.left(ways, by: cuts, places.count) { places[$0] }
                _ = i.open(below: cuts, places.count) { places[$0] }
            }
            #expect(lost == 0)
            // (one that is hundreds of kilometres long is only slow)
            for (k, c) in i.cells
                where c.rect.width * LocalFrame.equatorM < 6000 && (c.rect.south - c.rect.north) * LocalFrame
                .equatorM < 6000
            {
                for (isLong, isWhole) in [(true, true), (true, false), (false, true), (false, false)] {
                    let m = BridgeMesh(i, k, isLong: isLong, swaps: [1], isWhole: isWhole) { x, _ in
                        x > Self.frame.x ? 539.5 : 530
                    }
                    triangles += m.indices.count / 3
                    #expect(m.indices.allSatisfy { Int($0) < m.vertices.count })
                    #expect(m.isEmpty || (m.low.x + m.low.y + m.low.z + m.high.x + m.high.y + m.high.z).isFinite)
                }
            }
            return triangles
        }
        var made = 0
        for _ in 0 ..< 80 {
            let bodies = one([true, false]) ? [body()] : []
            var pieces: [Piece] = []
            for n in 0 ..< Int.random(in: 2 ... 6, using: &r) { pieces.append(piece(n, onBody: !bodies.isEmpty)) }
            let i = try Self.index(pieces, bodies)
            if use(i) > 0 { made += 1 }
        }
        #expect(made > 40)
        // (beside a slip road and its carriageway)
        let away = Self.across.line.map { $0 + SIMD3(0, 100, 0) }, there = Piece(way: 3, line: away)
        var held = Piece(way: 3, structure: 4, id: 2, body: 1, line: away)
        held.build = Build(supports: [
            .init(kind: .pier, at: 40),
            .init(kind: .pylon, at: 80, beside: 1, long: 2, wide: 3, turn: 0.5, high: 30)
        ])
        let slip = Self.road(
            [SIMD3(-150, -45, 541.5), SIMD3(-60, -19, 540.6), SIMD3(-12, -12.5, 540.1), SIMD3(-4, -10, 540.05), SIMD3(
                0,
                0,
                540
            )],
            2,
            5,
            id: 5
        )
        let good = try Self.file(
            [there, held, Self.road([SIMD3(-200, 0, 540), SIMD3(0, 0, 540)], 2, 12, id: 3), Self.road(
                [SIMD3(0, 0, 540), SIMD3(200, 0, 540)],
                1,
                12,
                id: 4
            ), slip],
            [Body(line: away, build: Build())]
        )
        #expect(BridgeFile(good).map { BridgeIndex($0).led.count } == 1)
        let raw = try (good.subdata(in: 12 ..< good.count) as NSData).decompressed(using: .zlib) as Data
        var read = 0
        for _ in 0 ..< 250 {
            var d = raw
            for _ in 0 ..< Int
                .random(in: 1 ... 3, using: &r)
            {
                d[Int.random(in: 0 ..< d.count, using: &r)] ^= UInt8(1) << UInt8.random(
                    in: 0 ... 7,
                    using: &r
                )
            }
            let packed = try (d as NSData).compressed(using: .zlib) as Data
            guard let f = BridgeFile(good.prefix(12) + packed) else { continue }
            read += 1
            _ = use(BridgeIndex(f))
        }
        #expect(read > 40, "\(read) of 250 are read")
    }

    /// Once the land under a square has settled, `BridgeUpkeep` returns 0 immediately instead of waiting out the 1 s streaming debounce, while still debouncing unsettled land and respecting failure backoff.
    @Test func settledLandRemeshesImmediatelyWithoutDroppingDebounce() {
        let a = [TileKey(14, 1, 1)], b = [TileKey(15, 2, 2)]
        var u = BridgeUpkeep()
        let firstLook = u.look(4, a, [], now: 10)
        #expect(firstLook)
        u.made(4, a, [])
        // Still streaming: must keep the 1 s debounce.
        #expect(u.wait(5, [], now: 10.25, isSettled: false) == 0.75)
        // Land settled: must re-mesh immediately without waiting to 11.0.
        #expect(u.wait(6, [], now: 10.25, isSettled: true) == 0)
        // Arena failure backoff must NEVER be bypassed even when land is settled.
        let secondLook = u.look(6, b, [], now: 10.2)
        #expect(secondLook)
        u.failed(now: 10.2)
        #expect(u.wait(6, [], now: 10.2, isSettled: true) == 2)
    }

    /// `BridgePart` builds up to 2 squares concurrently, avoids re-meshing while finer land is still streaming, and re-meshes immediately once the land under those squares settles.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func bridgePartBuildsTwoInParallelAndRemeshesOnceWhenLandSettled() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-c3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        // Two long bridges in distinct z14 squares straight ahead along bearing 0 (well inside the portrait frustum, both beyond `short` and within `far`) -> exactly 2 squares.
        let b1 = Piece(way: 3, id: 1, line: Self.across.line.map { $0 + SIMD3(0, 1500, 0) })
        let b2 = Piece(way: 3, id: 2, line: Self.across.line.map { $0 + SIMD3(0, 3500, 0) })
        #expect(BridgeIndex.key(Self.frame.place(SIMD2(0, 1500)), BridgeIndex.level) != BridgeIndex.key(
            Self.frame.place(SIMD2(0, 3500)),
            BridgeIndex.level
        ))
        let bridgeData = try Self.file([b1, b2])

        let coarseTile = LandTests.tile(4, low: 500, high: 540) { _, _ in 510 }
        let fineTile = LandTests.tile(4, low: 500, high: 540) { _, _ in 530 }
        // Gate modes: 0 = hold all z10..z12 (seed z6..z9 only); 1 = allow z10..z12 except one held key under b2 so land streams without settling; 2 = release all.
        let heldKey = LandGrid.key(12, Self.frame.place(SIMD2(0, 3500)))
        let gate = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            let comps = url.pathComponents
            let level = comps.count >= 3 ? (Int(comps[comps.count - 3]) ?? 99) : 99
            let x = comps.count >= 2 ? (Int(comps[comps.count - 2]) ?? -1) : -1
            let y = comps.last.flatMap { Int($0.replacingOccurrences(of: ".terrain", with: "")) } ?? -1
            if level > 12 { return (Data(), 403) }
            let k = TileKey(level, x, y)
            while true {
                let mode = gate.withLock { $0 }
                if level <= 9 || mode == 2 || (mode == 1 && k != heldKey) { break }
                if Task.isCancelled { return (Data(), 404) }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return (level <= 9 ? coarseTile : fineTile, 200)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)
        ctx.ground = land
        let bridges = BridgePart { BridgeFile(bridgeData) }
        try await bridges.build(gpu)

        let camAt = Self.frame.place(SIMD2(0, 500))
        let cam = MapCamera(middle: camAt, zoom: 14.5, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(camAt)
        func step(_ time: Double, runBridges: Bool = true) async throws -> Int {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: 520, rise: 1, scale: 3, time: time)
            _ = land.prepare(f, ctx)
            if runBridges { _ = bridges.prepare(f, ctx) }
            let makingNow = bridges.numbers.making
            cmd.commit(); await cmd.completed()
            return makingNow
        }

        // 1. Seed coarse z6..z9 land (holding z10..z12 in flight) so both squares have land.
        for i in 0 ..< 200 {
            _ = try await step(1.0 + Double(i) * 0.01, runBridges: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(land.store.slots.keys.contains(where: { $0.level == 9 }))

        // First bridge prepare at t = 10.0: must start BOTH squares concurrently (`making == 2`).
        let makingInitial = try await step(10.0, runBridges: true)
        #expect(makingInitial == 2, "BridgePart must build 2 squares concurrently (got making=\(makingInitial))")
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(bridges.numbers.making == 0 && bridges.builds == 2 && bridges.numbers.squares == 2)

        // 2. Release all z12 tiles EXCEPT `heldKey` under the second square: land streams in under the bridges while remaining unsettled, so bridges keep their 1 s debounce.
        gate.withLock { $0 = 1 }
        var t = 10.1
        for _ in 0 ..< 200 {
            _ = try await step(t, runBridges: true)
            t = min(10.35, t + 0.005)
            if land.store.slots.keys.contains(where: { $0.level == 12 }), !land.store.isBusy { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(land.store.slots.keys.contains(where: { $0.level == 12 }) && land.store.slots[heldKey] == nil)
        #expect(
            bridges.numbers.making == 0 && bridges.builds == 2 && bridges.numbers.squares == 2,
            "must keep 1 s debounce while land under the squares is still streaming (builds=\(bridges.builds))"
        )

        // 3. Release `heldKey` so land settles at t = 10.4 (< 11.0, 0.6 s before old 1 s wait).
        gate.withLock { $0 = 2 }
        for _ in 0 ..< 400 {
            _ = try await step(10.4, runBridges: false)
            if land.store.slots[heldKey] != nil, !land.store.isBusy, land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(land.lastWishes.isEmpty && land.store.slots[heldKey] != nil)
        let makingSettled = try await step(10.4, runBridges: true)
        #expect(
            makingSettled == 2,
            "once land settles, both squares must start re-meshing immediately without waiting 1 s (making=\(makingSettled))"
        )
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            bridges.numbers.making == 0 && bridges.builds == 4 && bridges.numbers.squares == 2,
            "each square should build exactly twice: initial + settled (builds=\(bridges.builds), squares=\(bridges.numbers.squares))"
        )
        feed.rest()
    }

    /// A square already meshing in the background must never be launched a second time concurrently when `land.store.version` bumps while `making < parallel`.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func bridgePartNeverMeshesSameSquareConcurrently() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-m1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let b1 = Piece(way: 3, id: 1, line: Self.across.line.map { $0 + SIMD3(0, 1500, 0) })
        let bridgeData = try Self.file([b1])
        let tileData = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            let level = url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99
            return level <= 9 ? (tileData, 200) : (Data(), 403)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)
        ctx.ground = land
        let bridges = BridgePart { BridgeFile(bridgeData) }
        try await bridges.build(gpu)

        let camAt = Self.frame.place(SIMD2(0, 500))
        let cam = MapCamera(middle: camAt, zoom: 14.5, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(camAt)
        func step(_ time: Double, runBridges: Bool = true) async throws {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: 520, rise: 1, scale: 3, time: time)
            _ = land.prepare(f, ctx)
            if runBridges { _ = bridges.prepare(f, ctx) }
            cmd.commit(); await cmd.completed()
        }

        // Seed settled z6..z9 land over `b1`.
        for i in 0 ..< 400 {
            try await step(1.0 + Double(i) * 0.01, runBridges: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy,
               land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(land.lastWishes.isEmpty && land.store.slots.keys.contains(where: { $0.level == 9 }))

        // Pause the first mesh task in flight (`making == 1`).
        let release = OSAllocatedUnfairLock(initialState: false)
        bridges.beforeMesh = {
            while !release.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        try await step(10.0, runBridges: true)
        #expect(bridges.numbers.making == 1 && bridges.builds == 1)

        // While the square is still meshing, publish an overlapping finer z10 tile directly into `land.store` so `version` bumps and `changed(since:in:)` is true.
        let b1At = Self.frame.place(SIMD2(0, 1500))
        let z10 = LandGrid.key(10, b1At)
        let z10Blob = try LandMesh(QuantizedMesh(tileData), z10).blob()
        let vBefore = land.store.version
        land.store.put(z10, z10Blob, gpu, now: { 10.01 }) {}
        for _ in 0 ..< 400 where land.store.version == vBefore { try await Task.sleep(for: .milliseconds(2)) }
        #expect(land.store.version > vBefore && land.store.slots[z10]?.sheet != nil)

        // Next frame at t = 10.02 while square is STILL in flight: must NOT start a second concurrent mesh for the same square.
        try await step(10.02, runBridges: true)
        #expect(
            bridges.numbers.making == 1 && bridges.builds == 1,
            "must never mesh the same square twice concurrently (making=\(bridges.numbers.making), builds=\(bridges.builds))"
        )

        // Release the in-flight mesh: once it completes, the next frame picks up the newer z10 tile cleanly (`builds == 2`, never 3).
        release.withLock { $0 = true }
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(bridges.builds == 1)
        try await step(10.05, runBridges: true)
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(bridges.builds == 2 && bridges.numbers.making == 0)
        // One more frame with no further changes: must not re-mesh a third time.
        try await step(10.08, runBridges: true)
        #expect(bridges.builds == 2 && bridges.numbers.making == 0)
        feed.rest()
    }

    /// Streaming land updates must not wake unrelated settled squares or starve farther squares behind near settled ones.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func bridgePartDoesNotStarveFarSquaresWhileLandStreams() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-m2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        // Six long bridges in six distinct visible z14 squares across a wide landscape frustum.
        let offsets: [SIMD2<Double>] = [
            SIMD2(-1800, 1800), SIMD2(0, 1800), SIMD2(1800, 1800),
            SIMD2(-1800, 3600), SIMD2(0, 3600), SIMD2(1800, 3600),
        ]
        let pieces = offsets.enumerated().map { idx, off in
            Piece(way: 3, id: UInt32(idx + 1), line: Self.across.line.map { $0 + SIMD3(off.x, off.y, 0) })
        }
        let distinctSquares = Set(offsets.map { BridgeIndex.key(Self.frame.place($0), BridgeIndex.level) })
        #expect(distinctSquares.count == 6)
        let bridgeData = try Self.file(pieces)

        let tileData = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            let level = url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99
            return level <= 9 ? (tileData, 200) : (Data(), 403)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)
        ctx.ground = land
        let bridges = BridgePart { BridgeFile(bridgeData) }
        try await bridges.build(gpu)

        let camAt = Self.frame.place(SIMD2(0, 500))
        let cam = MapCamera(middle: camAt, zoom: 14.0, pitch: 60, bearing: 0, size: CGSize(width: 874, height: 402))
        let anchor = LocalFrame(camAt)
        func step(_ time: Double, runBridges: Bool = true, dt: Double = 0) async throws -> Bool {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: 520, rise: 1, scale: 3, time: time, step: dt)
            _ = land.prepare(f, ctx)
            let moving = runBridges ? bridges.prepare(f, ctx) : false
            cmd.commit(); await cmd.completed()
            return moving
        }

        // Seed settled z6..z9 land.
        for i in 0 ..< 400 {
            _ = try await step(1.0 + Double(i) * 0.01, runBridges: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy,
               land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(land.lastWishes.isEmpty && land.store.slots.keys.contains(where: { $0.level == 9 }))

        // Frame 1: builds the 2 nearest squares.
        _ = try await step(10.0, runBridges: true)
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(bridges.builds == 2)

        // Prepare 8 distant z10 tiles in Graubünden (~150 km away) plus a shared parent chain so `store.version` bumps on every frame.
        let farSpot = CLLocationCoordinate2D(latitude: 46.5, longitude: 9.8)
        var chain: [TileKey] = []
        var k = LandGrid.key(9, farSpot)
        while k.level >= LandTree.first { chain.append(k); k = LandGrid.parent(k) }
        for ck in chain.reversed() where land.store.slots[ck] == nil {
            let b = try LandMesh(QuantizedMesh(tileData), ck).blob()
            let v = land.store.version
            land.store.put(ck, b, gpu, now: { 10.01 }) {}
            for _ in 0 ..< 400 where land.store.version == v { try await Task.sleep(for: .milliseconds(2)) }
        }
        let z9Far = LandGrid.key(9, farSpot)
        let distantTiles = (0 ..< 4).flatMap { q in
            let z10 = LandGrid.child(z9Far, q)
            return [z10] + (0 ..< 4).map { LandGrid.child(z10, $0) }
        }

        // Put a distant land tile before EACH frame so `store.version` increments every frame; all 6 squares must still finish promptly without starvation.
        var distantIdx = 0
        for round in 0 ..< 6 {
            let dk = distantTiles[distantIdx]; distantIdx += 1
            let b = try LandMesh(QuantizedMesh(tileData), dk).blob()
            let v = land.store.version
            land.store.put(dk, b, gpu, now: { 10.05 + Double(round) * 0.02 }) {}
            for _ in 0 ..< 400 where land.store.version == v { try await Task.sleep(for: .milliseconds(2)) }
            _ = try await step(10.05 + Double(round) * 0.02, runBridges: true)
            for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
            if bridges.builds == 6 { break }
        }
        #expect(
            bridges.builds == 6 && bridges.numbers.squares == 6,
            "all 6 bridge squares must build despite every-frame land version bumps (builds=\(bridges.builds), squares=\(bridges.numbers.squares))"
        )

        // Let fade finish (7 steps x 0.05 s > 0.3 s fade), then bump a distant tile again: unrelated distant land must NOT wake settled squares (`moving == false`, `builds` unchanged).
        for i in 0 ..< 8 { _ = try await step(11.0 + Double(i) * 0.05, runBridges: true, dt: 0.05) }
        let dk = distantTiles[distantIdx]
        let b = try LandMesh(QuantizedMesh(tileData), dk).blob()
        let v = land.store.version
        land.store.put(dk, b, gpu, now: { 11.6 }) {}
        for _ in 0 ..< 400 where land.store.version == v { try await Task.sleep(for: .milliseconds(2)) }
        let woke = try await step(11.6, runBridges: true, dt: 0.05)
        #expect(
            !woke && bridges.builds == 6 && bridges.numbers.making == 0,
            "unrelated distant land tile must not wake settled bridge squares (woke=\(woke), builds=\(bridges.builds))"
        )
        feed.rest()
    }

    /// Evicting a tile via `LandStore.shrink`/`drop` must raise the change-ring floor (`version + 1`) without waking immediately, so a later unrelated distant tile cannot mask the eviction via `changed(since:in:) == false`.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func landStoreEvictionRaisesChangeFloorSoDistantTileCannotMaskEviction() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-evict-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let b1 = Piece(way: 3, id: 1, line: Self.across.line.map { $0 + SIMD3(0, 1500, 0) })
        let bridgeData = try Self.file([b1])
        let tileData = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            let level = url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99
            return level <= 9 ? (tileData, 200) : (Data(), 403)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)
        ctx.ground = land
        let bridges = BridgePart { BridgeFile(bridgeData) }
        try await bridges.build(gpu)

        let camAt = Self.frame.place(SIMD2(0, 500))
        let cam = MapCamera(middle: camAt, zoom: 14.5, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(camAt)
        func step(_ time: Double, runLand: Bool = true, runBridges: Bool = true) async throws {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: 520, rise: 1, scale: 3, time: time)
            if runLand { _ = land.prepare(f, ctx) }
            if runBridges { _ = bridges.prepare(f, ctx) }
            cmd.commit(); await cmd.completed()
        }

        // Seed settled z6..z9 land + an explicit z10 tile T under b1.
        for i in 0 ..< 400 {
            try await step(1.0 + Double(i) * 0.01, runBridges: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy,
               land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let b1At = Self.frame.place(SIMD2(0, 1500))
        let tileT = LandGrid.key(10, b1At)
        let blobT = try LandMesh(QuantizedMesh(tileData), tileT).blob()
        let vPre = land.store.version
        land.store.put(tileT, blobT, gpu, now: { 5.0 }) {}
        for _ in 0 ..< 400 where land.store.version == vPre { try await Task.sleep(for: .milliseconds(2)) }
        #expect(land.store.slots[tileT]?.sheet != nil)

        // Mesh square S on tile T at `version == v0`.
        try await step(10.0, runBridges: true)
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        let v0 = land.store.version
        #expect(bridges.builds == 1 && land.store.slots[tileT] != nil)

        // Ensure a distant Graubünden z6 root (~150 km away; z6 roots are never dropped by `shrink(to: 0)`) is present, then re-sync S on tile T.
        let farSpot = CLLocationCoordinate2D(latitude: 46.5, longitude: 9.8)
        let z6Far = LandGrid.key(6, farSpot)
        if land.store.slots[z6Far] == nil {
            let b = try LandMesh(QuantizedMesh(tileData), z6Far).blob()
            let v = land.store.version
            land.store.put(z6Far, b, gpu, now: { 10.05 }) {}
            for _ in 0 ..< 400 where land.store.version == v { try await Task.sleep(for: .milliseconds(2)) }
        }
        try await step(10.1, runLand: false, runBridges: true)
        let vMeshed = land.store.version
        #expect(vMeshed >= v0 && bridges.builds == 1)

        // Advance GPU ring past the 8-frame drop guard without using `tileT`, then evict `tileT` via `shrink(to: 0)`: version must NOT bump.
        for i in 0 ..< 10 { try await step(10.2 + Double(i) * 0.01, runLand: false, runBridges: false) }
        land.store.shrink(to: 0, gpu)
        #expect(land.store.slots[tileT] == nil, "shrink(to: 0) must evict tileT")
        #expect(land.store.version == vMeshed, "eviction must not bump store.version and cause an immediate wake-up")

        // Now a distant unrelated tile D (z7 child of z6Far, > 100 km away) arrives (`version == vMeshed + 1`, `changes == [(vMeshed + 1, rectD)]`).
        let tileD = LandGrid.child(z6Far, 1)
        #expect(!LandGrid.rect(tileD).meets(LandGrid.rect(tileT)))
        let blobD = try LandMesh(QuantizedMesh(tileData), tileD).blob()
        land.store.put(tileD, blobD, gpu, now: { 10.4 }) {}
        for _ in 0 ..< 400 where land.store.version == vMeshed { try await Task.sleep(for: .milliseconds(2)) }
        #expect(land.store.version == vMeshed + 1)

        // `changed(since: vMeshed, in: tileT.rect)` MUST be `true` (history floor >= vMeshed + 1), NOT `false`!
        #expect(
            land.store.changed(since: vMeshed, in: LandGrid.rect(tileT)),
            "eviction must raise changeFloor so a later distant tile cannot mask the eviction"
        )

        // BridgePart must re-mesh square S off the evicted tile T instead of falsely catching up to `vMeshed + 1`.
        try await step(10.5, runLand: false, runBridges: true)
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            bridges.builds == 2 && bridges.numbers.making == 0,
            "square S must re-mesh after tileT was evicted and a distant tile arrived (builds=\(bridges.builds))"
        )

        // After catching up at `vMeshed + 1`, a second distant tile D2 (`vMeshed + 2`) must once again skip S cleanly.
        let tileD2 = LandGrid.child(z6Far, 3)
        #expect(!LandGrid.rect(tileD2).meets(LandGrid.rect(tileT)))
        let blobD2 = try LandMesh(QuantizedMesh(tileData), tileD2).blob()
        land.store.put(tileD2, blobD2, gpu, now: { 10.6 }) {}
        for _ in 0 ..< 400 where land.store.version == vMeshed + 1 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            !land.store.changed(since: vMeshed + 1, in: LandGrid.rect(tileT)),
            "after catching up past changeFloor, later distant tiles must skip S again"
        )
        feed.rest()
    }

    /// A distant eviction followed by a distant landing must still let an unrelated settled square catch up without scanning,
    /// while > 64 equal-version evictions overflowing the ring must raise `changeFloor` so every older square conservatively re-checks.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func landStoreDistantEvictionSkipsUnrelatedSquaresAndOverflowRaisesFloor() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-ring-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let b1 = Piece(way: 3, id: 1, line: Self.across.line.map { $0 + SIMD3(0, 1500, 0) })
        let bridgeData = try Self.file([b1])
        let tileData = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            let level = url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99
            return level <= 9 ? (tileData, 200) : (Data(), 403)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)
        ctx.ground = land
        let bridges = BridgePart { BridgeFile(bridgeData) }
        try await bridges.build(gpu)

        let camAt = Self.frame.place(SIMD2(0, 500))
        let cam = MapCamera(middle: camAt, zoom: 14.5, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(camAt)
        func step(_ time: Double, runLand: Bool = true, runBridges: Bool = true,
                  dt: Double = 0.05) async throws -> Bool
        {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: 520, rise: 1, scale: 3, time: time, step: dt)
            if runLand { _ = land.prepare(f, ctx) }
            let moving = runBridges ? bridges.prepare(f, ctx) : false
            cmd.commit(); await cmd.completed()
            return moving
        }
        func putTile(_ k: TileKey, at time: Double) async throws {
            guard land.store.slots[k] == nil else { return }
            let blob = try LandMesh(QuantizedMesh(tileData), k).blob()
            let v = land.store.version
            land.store.put(k, blob, gpu, now: { time }) {}
            for _ in 0 ..< 400 where land.store.version == v { try await Task.sleep(for: .milliseconds(2)) }
        }

        // Seed settled z6..z9 land over Bern and build square S (plus let fade finish).
        for i in 0 ..< 400 {
            _ = try await step(1.0 + Double(i) * 0.01, runBridges: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy,
               land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await step(10.0, runBridges: true)
        for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
        for i in 0 ..< 8 { _ = try await step(10.05 + Double(i) * 0.05, runLand: true, runBridges: true) }
        #expect(bridges.builds == 1)

        // (a) Distant eviction + distant landing: put a distant z7 tile `farEvict` in Graubünden (~150 km away), let 10 frames pass while Bern stays used via `land.prepare`, evict `farEvict`, then land another distant tile `farLand`.
        let farSpot = CLLocationCoordinate2D(latitude: 46.5, longitude: 9.8)
        let z6Far = LandGrid.key(6, farSpot)
        try await putTile(z6Far, at: 10.5)
        let farEvict = LandGrid.child(z6Far, 1)
        let b1Rect = LandGrid.rect(LandGrid.key(10, Self.frame.place(SIMD2(0, 1500))))
        #expect(!LandGrid.rect(farEvict).meets(b1Rect))
        try await putTile(farEvict, at: 10.6)
        _ = try await step(10.7, runLand: true, runBridges: true)
        let vBeforeEvict = land.store.version

        // Mark Bern slots used over 10 frames while `farEvict` goes stale, then evict `farEvict` alone via `shrink(to: 0)`.
        for i in 0 ..< 10 { _ = try await step(10.8 + Double(i) * 0.01, runLand: true, runBridges: false) }
        land.store.shrink(to: 0, gpu)
        #expect(land.store.slots[farEvict] == nil && land.store.version == vBeforeEvict)

        let farLand = LandGrid.child(z6Far, 3)
        #expect(!LandGrid.rect(farLand).meets(b1Rect))
        try await putTile(farLand, at: 11.0)
        #expect(land.store.version == vBeforeEvict + 1)

        // Distant eviction + distant landing MUST still report `changed == false` for Bern's square S (and `true` over `farEvict`!).
        #expect(
            land.store.changed(since: vBeforeEvict, in: LandGrid.rect(farEvict)),
            "evicted distant tile's own rect must report changed"
        )
        #expect(
            !land.store.changed(since: vBeforeEvict, in: b1Rect),
            "distant eviction + distant landing must NOT mark unrelated Bern square changed"
        )
        let woke = try await step(11.1, runLand: false, runBridges: true)
        #expect(
            !woke && bridges.builds == 1 && bridges.numbers.making == 0,
            "unrelated square must only catch up without waking or scanning"
        )

        // (b) > 64 equal-version evictions at once: seed a 4-level distant subtree (z7 -> 4 z8 -> 16 z9 -> 64 z10 = 85 tiles > 64), evict all 85 at once at one version, then land 1 distant tile.
        let z7Sub = LandGrid.child(z6Far, 0)
        #expect(!LandGrid.rect(z7Sub).meets(b1Rect))
        try await putTile(z7Sub, at: 12.0)
        var z8s: [TileKey] = [], z9s: [TileKey] = [], z10s: [TileKey] = []
        for q8 in 0 ..< 4 {
            let k8 = LandGrid.child(z7Sub, q8); z8s.append(k8); try await putTile(k8, at: 12.0)
            for q9 in 0 ..< 4 {
                let k9 = LandGrid.child(k8, q9); z9s.append(k9); try await putTile(k9, at: 12.0)
                for q10 in 0 ..< 4 {
                    let k10 = LandGrid.child(k9, q10); z10s.append(k10); try await putTile(k10, at: 12.0)
                }
            }
        }
        #expect(z10s.count == 64 && z10s.allSatisfy { land.store.slots[$0] != nil })
        let vPreOverflow = land.store.version
        for i in 0 ..< 10 { _ = try await step(12.2 + Double(i) * 0.01, runLand: true, runBridges: false) }
        land.store.shrink(to: 0, gpu)
        #expect(
            land.store.slots[z7Sub] == nil && land.store.version == vPreOverflow,
            "all 85 distant subtree tiles must evict without bumping version"
        )

        // One distant tile lands (`vPreOverflow + 1`): because > 64 equal-version evictions overflowed the ring, `changeFloor == vPreOverflow + 1`, so EVERY older square (`since <= vPreOverflow`) conservatively sees `changed == true`!
        let farAfter = LandGrid.child(z6Far, 2)
        #expect(!LandGrid.rect(farAfter).meets(b1Rect))
        try await putTile(farAfter, at: 12.5)
        #expect(land.store.version == vPreOverflow + 1)
        #expect(
            land.store.changed(since: vPreOverflow, in: b1Rect),
            "> 64 equal-version evictions overflowing the ring must raise changeFloor so older squares re-check"
        )

        // A subsequent distant landing (`vPreOverflow + 2`) skips squares caught up at `vPreOverflow + 1`.
        let farAfter2 = LandGrid.child(farAfter, 0)
        try await putTile(farAfter2, at: 12.6)
        #expect(
            !land.store.changed(since: vPreOverflow + 1, in: b1Rect),
            "squares at or past changeFloor must skip later distant tiles again"
        )
        feed.rest()
    }

    /// `LandPart.isSettled` waits for warm off-main `pendingSheets` on `land-gpu` cache hits, and treats failed (HTTP 500) or host-paused (`TileFeed.Busy`) land wishes as settled so bridges are never stuck waiting forever.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func landPartIsSettledWaitsForWarmPendingSheetsAndAllowsFailedOrPausedTiles() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let root = FileManager.default.temporaryDirectory.appending(path: "bridge-settled-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let tileData = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }
        let z6 = LandGrid.key(6, Self.middle)
        let z7 = LandGrid.key(7, Self.middle)
        let z6Blob = try LandMesh(QuantizedMesh(tileData), z6).blob()
        let z7Blob = try LandMesh(QuantizedMesh(tileData), z7).blob()
        let rect = LandGrid.rect(z7)

        // 1. Warm `land-gpu` path: seed baked GPU-layout files on disk using a cold store.
        let warmFolder = root.appending(path: "warm")
        let coldStore = LandStore()
        coldStore.configureCache(folder: warmFolder, version: 1)
        coldStore.put(z6, z6Blob, gpu, now: { 1 }) {}
        for _ in 0 ..< 400 where coldStore.slots[z6]?.sheet == nil { try await Task.sleep(for: .milliseconds(2)) }
        coldStore.put(z7, z7Blob, gpu, now: { 2 }) {}
        for _ in 0 ..< 400 where coldStore.slots[z7]?.sheet == nil { try await Task.sleep(for: .milliseconds(2)) }
        var bakedReady = false
        for _ in 0 ..< 400 {
            let subs = (
                try? FileManager.default.contentsOfDirectory(at: warmFolder, includingPropertiesForKeys: nil)
            ) ??
                []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }),
               FileManager.default.fileExists(atPath: dir.appending(path: "\(z7.level)-\(z7.x)-\(z7.y)").path)
            {
                bakedReady = true; break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(bakedReady, "warm land-gpu fixture must exist on disk")

        // Open a fresh `LandPart` against that warm folder and hold `z7`'s off-main `LandSheet` open in `pendingSheets`.
        let warmFeed = TileFeed(folder: warmFolder, fetch: { _ in (Data(), 403) })
        let warmCtx = WorldContext(gpu: gpu, feed: warmFeed)
        let warmLand = LandPart(pictures: 24 << 20)
        try await warmLand.build(gpu)
        warmLand.store.configureCache(folder: warmFolder, version: 1)
        warmLand.store.put(z6, z6Blob, gpu, now: { 1 }) {}
        for _ in 0 ..< 400 where warmLand.store.slots[z6]?.sheet == nil { try await Task.sleep(for: .milliseconds(2)) }

        let sheetRelease = OSAllocatedUnfairLock(initialState: false)
        warmLand.store.beforeWarmSheetAttach = {
            while !sheetRelease.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        warmLand.store.put(z7, z7Blob, gpu, now: { 2 }) {}
        for _ in 0 ..< 400 where warmLand.store.slots[z7] == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(warmLand.store.slots[z7]?.sheet == nil, "warm slot must publish before its off-main sheet attaches")
        #expect(
            !warmLand.isSettled(in: rect, feed: warmFeed),
            "isSettled must be false while a warm LandSheet is still pending"
        )

        sheetRelease.withLock { $0 = true }
        for _ in 0 ..< 400 where warmLand.store.slots[z7]?.sheet == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            warmLand.isSettled(in: rect, feed: warmFeed),
            "isSettled must become true once warm pendingSheet attaches"
        )
        warmFeed.rest()

        // 2. Failed (HTTP 500) and host-paused (HTTP 429 / TileFeed.Busy) network z10 wishes must count as settled.
        for pauseHost in [false, true] {
            let sub = root.appending(path: pauseHost ? "paused" : "failed")
            let allowFinish = OSAllocatedUnfairLock(initialState: false)
            let netFeed = TileFeed(folder: sub, fetch: { url in
                guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
                let level = url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99
                if level <= 9 { return (tileData, 200) }
                while !allowFinish.withLock({ $0 }) {
                    if Task.isCancelled { return (Data(), 404) }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                if pauseHost { throw TileFeed.Busy(seconds: 60) }
                return (Data(), 500)
            })
            let netCtx = WorldContext(gpu: gpu, feed: netFeed)
            let netLand = LandPart(pictures: 24 << 20)
            try await netLand.build(gpu)
            let cam = MapCamera(
                middle: Self.middle,
                zoom: 14.5,
                pitch: 60,
                bearing: 0,
                size: CGSize(width: 402, height: 874)
            )
            let anchor = LocalFrame(Self.middle)
            let z10Rect = LandGrid.rect(LandGrid.key(10, Self.middle))

            func stepNet(_ time: Double) async throws {
                netFeed.deliver()
                let cmd = try #require(queue.makeCommandBuffer())
                gpu.ring.begin(cmd)
                _ = netLand.prepare(WorldFrame(cam, anchor: anchor, shift: 520, rise: 1, scale: 3, time: time), netCtx)
                cmd.commit(); await cmd.completed()
            }

            // Seed z6..z9 while z10+ waits in flight: `isSettled` over z10 must be false.
            for i in 0 ..< 400 {
                try await stepNet(1.0 + Double(i) * 0.01)
                if netLand.store.slots.keys.contains(where: { $0.level == 9 }), !netLand.store.isBusy,
                   netLand.lastWishes
                       .contains(where: { $0.key.level >= 10 && LandGrid.rect($0.key).meets(z10Rect) }) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(
                !netLand.isSettled(in: z10Rect, feed: netFeed),
                "isSettled must be false while overlapping z10+ wishes are still in flight"
            )

            // Let z10+ fail (500) or pause host (429 Busy): every overlapping wish is now failed/paused -> `isSettled` must become true.
            allowFinish.withLock { $0 = true }
            for i in 0 ..< 400 {
                try await stepNet(10.0 + Double(i) * 0.01)
                if netLand.isSettled(in: z10Rect, feed: netFeed) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(
                netLand.isSettled(in: z10Rect, feed: netFeed),
                "isSettled must be true once overlapping wishes are \(pauseHost ? "host-paused" : "failed")"
            )
            netFeed.rest()
        }
    }

    /// A landmark or a station that stands for something else than a bridge does not concern the bridges.
    @Test func onlyBridgesCount() throws {
        let i = try Self.index([
            Self.across,
            Piece(way: 1, id: 0xF1C38591, line: [SIMD3(5, 0, 540), SIMD3(5, 3000, 541)])
        ]), here = BridgeIndex.key(Self.middle, BridgeIndex.level)
        let far = BridgeIndex.key(Self.frame.place(SIMD2(5, 3000)), BridgeIndex.level)
        let bridge = BuildingMesh.key("ID_{F1C38591-A986-4BEB-AAC0-AB945ADC9215}"),
            house = BuildingMesh.key("ID_{0A0B0C0D-A986-4BEB-AAC0-AB945ADC9215}")
        #expect(bridge != 0 && house != 0 && far != here)
        #expect(i.squares(of: [house]).isEmpty && i.squares(of: []).isEmpty)
        #expect(i.squares(of: [house, bridge, 1 << 16 | 5]) == [far: [0xF1C38591], here: [1]])
    }

    /// What no deck carries of a line of the flat map: all of it, none of it, or the part behind the bridge that is there.
    @Test func whatNoDeckCarries() throws {
        let i = try Self.index([Self.across])
        func bare(_ ways: BridgeFile.Ways,
                  _ line: [SIMD2<Double>]) -> [Range<Int>]
        {
            i.bare(ways, line.count) { Self.frame.place(line[$0]) }
        }
        #expect(bare(.roads, [SIMD2(-60, 2), SIMD2(0, 3), SIMD2(60, 2)]) == [])
        #expect(bare(.roads, [SIMD2(-60, 300), SIMD2(0, 300), SIMD2(60, 300)]) == [0 ..< 3])
        #expect(bare(.rails, [SIMD2(-60, 0), SIMD2(60, 0)]) == [0 ..< 2])
        #expect(bare(.roads, [SIMD2(0, -60), SIMD2(0, 60)]) == [0 ..< 2], "it only crosses")
        #expect(
            bare(.roads, [SIMD2(-200, 0), SIMD2(-61, 0), SIMD2(0, 0), SIMD2(64, 0), SIMD2(68, 0)]) == [0 ..< 2],
            "and a rest of four metres is none"
        )
        #expect(
            bare(.roads, [SIMD2(0, 300), SIMD2(0, 300), SIMD2(3, 300)]) == [1 ..< 3],
            "one of three metres is one all the same"
        )
    }

    /// Where no map has a bridge (Feldstrasse in Zug) the rails over the underpass are the deck's: the ground's picture has them only before and behind it, and the road below is no tunnel any more.
    @Test func whatAnUnknownBridgeLeavesOnTheLand() throws {
        let deck = Piece(way: 0, width: 3, isCut: true, line: [SIMD3(-10, 0, 424.5), SIMD3(10, 0, 424.5)]),
            i = try Self.index([deck]), square = BridgeIndex.key(
                Self.middle,
                14
            ), cuts = i.cuts(in: square)
        #expect(cuts == [0] && i.cuts(in: TileKey(14, Int(square.x) + 1, Int(square.y))) == [])
        func left(_ ways: BridgeFile.Ways, _ line: [SIMD2<Double>]) -> [ClosedRange<Double>]? {
            i.left(
                ways,
                by: cuts,
                line.count
            ) { Self.frame.place(line[$0]) }
        }
        let rails = try #require(left(.rails, [SIMD2(-100, 0.5), SIMD2(0, 0.5), SIMD2(100, 0.5)]))
        #expect(rails.count == 2 && rails[0].lowerBound == 0 && rails[1].upperBound == 2, "\(rails)")
        // They go on for 2.5 m below the deck's edge (it begins 10 m from the middle): a gap was seen between the two.
        #expect(abs(rails[0].upperBound - 0.925) < 0.012 && abs(rails[1].lowerBound - 1.075) < 0.012, "\(rails)")
        let many = try #require(left(.rails, stride(from: -100.0, through: 100, by: 1).map { SIMD2($0, 0) }))
        #expect(
            many.count == 2 && abs(many[0].upperBound - 92.5) < 1.2 && abs(many[1].lowerBound - 107.5) < 1.2,
            "\(many)"
        )
        #expect(left(.rails, [SIMD2(-8, 0), SIMD2(8, 0)]) == [], "all of it is on the deck")
        #expect(left(.rails, [SIMD2(-100, 6), SIMD2(100, 6)]) == nil, "the track beside it is not")
        #expect(left(.roads, [SIMD2(-100, 0), SIMD2(100, 0)]) == nil && left(.rails, [SIMD2(0, -50), SIMD2(0, 50)]) ==
            nil)
        // A bridge the maps know of is left out by its own name (`bare`).
        #expect(try Self.index([Piece(way: 0, line: deck.line)]).cuts(in: square) == [])
    }

    /// A place outside of the world, or none at all, is on no bridge, and a line that goes there is on none: a tile of the map may name such points.
    @Test(arguments: [600, -600, 1e300, .infinity, -.infinity,
                      .nan] as [Double]) func aPlaceOutsideOfTheWorldIsOnNoBridge(_ far: Double) throws
    {
        let i = try Self.index([Piece(
            way: 0,
            width: 3,
            isCut: true,
            isOpenBelow: true,
            line: [SIMD3(-10, 0, 424.5), SIMD3(10, 0, 424.5)]
        )]), here = Self.middle, cuts = i.cuts(in: BridgeIndex.key(here, 14))
        func pieces(_ p: CLLocationCoordinate2D) -> Int {
            var n = 0; i.each(at: p) { _ in n += 1 }; return n
        }
        #expect(cuts == [0] && pieces(here) == 1)
        for p in [
            CLLocationCoordinate2D(latitude: here.latitude, longitude: far),
            CLLocationCoordinate2D(latitude: far, longitude: here.longitude)
        ] {
            #expect(pieces(p) == 0)
            #expect(i.left(.rails, by: cuts, 2) { $0 == 0 ? here : p } == nil && i
                .open(below: cuts, 2) { $0 == 0 ? here : p } == [])
            // (no deck carries it: all of it is bare, but one whose length is no number)
            #expect(i.bare(.rails, 2) { $0 == 0 ? here : p } == (far.isNaN ? [] : [0 ..< 2]))
        }
    }

    /// The end of a deck that hangs a little over the land comes down to it, but a funicular's: its cars stay on the track, and would float 2 m over a deck that dives.
    @Test func aFunicularsDeckStaysUp() throws {
        for isFunicular in [false, true] {
            let i = try Self.index([Piece(
                way: 1,
                width: 2.6,
                isFunicular: isFunicular,
                line: [SIMD3(-40, 0, 540), SIMD3(40, 0, 540)]
            )])
            #expect(i.file.pieces[0].isFunicular == isFunicular && i.file.pieces[0].structure == .plain)
            let top = Self.corners(try Self.mesh(i) { _ in 538 }).filter { abs($0.p.x) > 39.9 && $0.v.nz > 120 }
                .map(\.p.z).max() ?? 0
            #expect(abs(top - (isFunicular ? 540 : 538)) < 0.3, "\(top)")
            let p = Self.frame.place(SIMD2(39.9, 0)), s = try #require(i.on(.rails, at: p, toward: SIMD2(1, 0)))
            #expect(abs(i.height(s, at: p) { _ in 538 } - (isFunicular ? 540 : 538)) < 0.3)
        }
    }

    /// What lies on one body with a funicular's track stays up with it, as at Mont-Pèlerin's: the body does, and the path would come down through it.
    @Test func whatLiesBesideAFunicularStaysUpToo() throws {
        for isFunicular in [false, true] {
            let track = Piece(
                way: 1,
                width: 2.6,
                body: 1,
                isFunicular: isFunicular,
                line: [SIMD3(-40, 0, 540), SIMD3(40, 0, 540)]
            ), path = Piece(way: 5, width: 1.2, id: 2, body: 1, line: [SIMD3(-40, 3, 540), SIMD3(40, 3, 540)])
            let i = try Self.index([track, path], [Body(isFunicular: isFunicular, line: track.line)])
            #expect(i.file.bodies[0].isFunicular == isFunicular && !i.file.pieces[1].isFunicular && i.file
                .stays(1) == isFunicular)
            let top = Self.corners(try Self.mesh(i) { _ in 538 })
                .filter { abs($0.p.x) > 39.9 && abs($0.p.y - 3) < 0.9 && $0.v.nz > 120 }.map(\.p.z).max() ?? 0
            #expect(abs(top - (isFunicular ? 540 : 538)) < 0.3, "\(top)")
            let p = Self.frame.place(SIMD2(39.9, 3)), s = try #require(i.on(.paths, at: p, toward: SIMD2(1, 0)))
            #expect(abs(i.height(s, at: p) { _ in 538 } - (isFunicular ? 540 : 538)) < 0.3)
        }
    }

    /// Below such a deck an underpass is a road on the land; but only there, and only one that is no real tunnel: the motorway's at Seelisberg, 249 m below a road over a brook, was drawn across the land for 2 km.
    @Test func onlyWhatPassesBelowIsOpen() throws {
        func index(_ isOpenBelow: Bool) throws -> BridgeIndex {
            try Self.index([0, 8].map { Piece(
                way: 0,
                width: 3,
                isCut: true,
                isOpenBelow: isOpenBelow,
                line: [SIMD3(-10, $0, 424.5), SIMD3(10, $0, 424.5)]
            ) })
        }
        func open(_ i: BridgeIndex, _ line: [SIMD2<Double>]) -> [ClosedRange<Double>] {
            i.open(
                below: i.cuts(in: BridgeIndex.key(Self.middle, 14)),
                line.count
            ) { Self.frame.place(line[$0]) }
        }
        let i = try index(true)
        #expect(open(i, [SIMD2(0, -10), SIMD2(0, 18)]) == [0 ... 1], "from one portal to the other")
        #expect(open(i, [SIMD2(30, -50), SIMD2(30, 50)]) == [], "it is beside them")
        // 2 km of it: from 4 m before the one to 4 m behind the other, and what is between the two.
        let long = open(i, [SIMD2(0, -1000), SIMD2(0, 1000)])
        #expect(
            long
                .count == 1 && abs(long[0].lowerBound * 2000 - 996) < 1.5 && abs(long[0].upperBound * 2000 - 1012) <
                1.5,
            "\(long)"
        )
        #expect(
            open(try index(false), [SIMD2(0, -1000), SIMD2(0, 1000)]) == [],
            "one far below the land stays a tunnel"
        )
    }

    /// Feldstrasse in Zug: a train goes straight over the road, 6.9 m above it, on each of the tracks, and one on the road stays below.
    @Test func feldstrasseHasItsBridge() throws {
        let i = try #require(Self.whole)
        // (the middle of the crossing; the tracks run to the north and a little to the east)
        let place = CLLocationCoordinate2D(latitude: 47.17995, longitude: 8.51651)
        // (the paths beside them have decks of their own)
        let decks = i.cuts(in: BridgeIndex.key(place, 16))
            .filter { k in
                i.file.pieces[k].way == .rail && i.file.points[i.file.pieces[k].points]
                    .contains { let p = BridgeFile.place($0); return hypot(
                        (p.latitude - place.latitude) * 111_320,
                        (p.longitude - place.longitude) * 75_700
                    ) < 30 }
            }
        #expect(decks.count >= 4, "\(decks.count) tracks")
        for k in decks {
            let r = i.file.pieces[k].points, a = i.file.points[r.lowerBound], b = i.file.points[r.upperBound - 1],
                p = BridgeFile.place(BridgeFile.Point(
                    (a.x + b.x) / 2,
                    (a.y + b.y) / 2,
                    0
                )), along = SIMD2(Double(b.x - a.x) * 0.68, Double(b.y - a.y))
            let s = try #require(i.on(.rails, at: p, toward: along))
            #expect(abs(i.height(s, at: p) { _ in 417.6 } - 424.5) < 0.4)
            #expect(i.carries(.roads, at: p, toward: SIMD2(along.y, -along.x)) == nil)
        }
    }

    /// Decks that go on into each other meet, high over the land: a road's by Wattwil (5 m were missing) and one by La Chaux-de-Fonds (4.6 m). And two that end at one switch both go on to the land: in Zug the one held the other back, and its rails dived 2.5 m in the last metres.
    @Test func noDeckStopsBeforeTheNext() throws {
        let i = try #require(Self.whole)
        for (one, next) in [(0x340C8293, 0x2E038DC7), (0x2E038DC7, 0x7A955730), (0x9BF335EB, 0x7DE1CD48)] as [(
            UInt32,
            UInt32
        )] {
            // (one may also lie on the other for a metre or two: from its end to the other's line)
            func apart(_ one: UInt32, _ other: UInt32) -> Double {
                i.file.pieces.filter { $0.id == one }.flatMap { [$0.points.lowerBound, $0.points.upperBound - 1] }
                    .flatMap { end in
                        let frame = LocalFrame(BridgeFile.place(i.file.points[end]))
                        return i.file.pieces.filter { $0.id == other }.flatMap { p in p.points.dropFirst().map { k in
                            let a = frame.metres(BridgeFile.place(i.file.points[k - 1])),
                                u = frame.metres(BridgeFile.place(i.file.points[k])) - a
                            return simd_length(a + u * min(
                                1,
                                max(0, -simd_dot(a, u) / max(1e-9, simd_length_squared(u)))
                            ))
                        } }
                    }.min() ?? .infinity
            }
            #expect(min(apart(one, next), apart(next, one)) < 0.3, "\(one)")
        }
        // (the land is 2.5 m below the switch and comes up to the rails 2 m behind it)
        let p = CLLocationCoordinate2D(latitude: 47.172802, longitude: 8.510896), s = try #require(i.on(
            .rails,
            at: p,
            toward: SIMD2(1, -0.1)
        ))
        #expect(abs(i.height(s, at: p) { $0.longitude < 8.510875 ? 423 : 420.5 } - 423) < 0.3)
    }

    // MARK: Ends

    /// What of a mesh is in a layer, by its triangles' corners.
    static func layer(_ m: BridgeMesh,
                      _ l: BridgeMesh.Layer) -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)]
    {
        let c = corners(m); return m.part(
            l
        )
        .map { c[Int(m.indices[$0])] }
    }

    /// The road goes on some metres on the land, close to it, and is less and less there: no edge is left where it began.
    @Test func aRoadFadesIntoTheLand() throws {
        let land = { (p: SIMD2<Double>) in Self.valley(p) + (abs(p.x) > 60 ? (abs(p.x) - 60) * 0.1 : 0) },
            m = try Self.mesh(
                try Self.index([Self.across]),
                land
            )
        let road = Self.layer(m, .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }
        for e in [-1.0, 1] {
            let there = road.filter { $0.p.x * e > 0 }.map { (
                s: $0.p.x * e - 60,
                share: Double($0.v.high) / 100,
                off: $0.p.z - land(SIMD2($0.p.x, $0.p.y))
            ) }.sorted { $0.s < $1.s }
            // (it begins on the deck's own end, a finger above that: side by side each would be rounded for itself, and the end's wall would show between them as a line across the road)
            let deck = Self.layer(m, .solid).filter { $0.v.tone == 3 && $0.v.nz > 120 && $0.p.x * e > 59 },
                end = deck.map { $0.p.x * e }.max()!, high = deck.map(\.p.z).max()!
            #expect(there.first!.s < end - 60 - 0.2 && there.first!.s > -0.4 && there.first!.share == 1 && there.last!
                .s > 7 && there.last!.share == 0)
            #expect(road.filter { $0.p.x * e > 0 && $0.p.x * e < 60.1 }
                .allSatisfy { $0.p.z > high - 0.021 && $0.p.z < high + 0.05 })
            #expect(zip(there, there.dropFirst()).allSatisfy { $0.share >= $1.share } && there
                .allSatisfy { $0.off > 0 })
            // (the land rises here: the end is as high as the land 3 m behind it, and on that the road lies from there on. Before the end it is on the deck)
            #expect(there.allSatisfy { $0.s < -0.1 || $0.off < ($0.s < 2.9 ? 0.4 : 0.15) }, "\(there)")
        }
        // As wide as the ground's picture has it, there, and as measured on the bridge.
        var p = Self.across
        (p.way, p.width, p.painted) = (4, 3.7, 5.3)
        let top = Self.corners(try Self.mesh(try Self.index([p]), Self.valley))
            .filter { $0.v.tone == 4 && $0.v.nz > 120 }
        #expect(top.filter { abs($0.p.x) > 59.9 }.allSatisfy { $0.v.edge == 265 } && top.filter { abs($0.p.x) < 50 }
            .allSatisfy { $0.v.edge == 185 })
        // Between two decks there is no land to go on on.
        p.joined = 3
        #expect(Self.layer(try Self.mesh(try Self.index([p]), Self.valley), .laid)
            .allSatisfy { $0.v.tone == BridgeMesh.shade + BridgeMesh.laid })
    }

    /// Where a tunnel begins right behind a bridge its road ends at the mouth: it went on up the hill over that, and filled the opening (at the A3 above Weesen).
    @Test func noRoadGoesUpTheHillOverATunnel() throws {
        let hill = { (p: SIMD2<Double>) in Self.valley(p) + (abs(p.x) > 62.4 ? 8 : 0) }, road = Self.layer(
            try Self.mesh(try Self.index([Self.across]), hill),
            .laid
        ).filter { $0.v.tone == 3 + BridgeMesh.laid }
        #expect(
            road.contains { $0.p.x > 61.9 } && road.contains { $0.p.x < -61.9 } && road
                .allSatisfy { abs($0.p.x) < 62.4 && $0.p.z < 541 },
            "\(road.map { abs($0.p.x) }.max() ?? 0) m, \(road.map(\.p.z).max() ?? 0) m"
        )
        // Up a slope, steep as it may be, it goes on: that is no mouth.
        let slope = { (p: SIMD2<Double>) in Self.valley(p) + max(0, abs(p.x) - 61) }, up = Self.layer(
            try Self.mesh(try Self.index([Self.across]), slope),
            .laid
        ).filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        #expect((up.max() ?? 0) > 68.5 && (up.min() ?? 0) < -68.5, "\(up.min() ?? 0)…\(up.max() ?? 0) m")
        // Nor is it one where the land comes up in a step only as high as the deck is.
        let bank = { (p: SIMD2<Double>) in abs(p.x) > 62.4 ? 540 : 536.0 }, on = Self.layer(
            try Self.mesh(try Self.index([Self.across]), bank),
            .laid
        ).filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        #expect((on.max() ?? 0) > 68.5 && (on.min() ?? 0) < -68.5, "\(on.min() ?? 0)…\(on.max() ?? 0) m")
    }

    /// A mouth may stand askew to its road, and begin beside the last metres of the bridge: from edge to edge the road goes up to it, and nowhere up on it (at the A3 above Weesen a white corner stood in both openings). Nor does it go up beside it.
    /// - Parameters:
    ///   - turn: metres the front is further on with every metre to the side
    ///   - from: metres behind the deck's end where it crosses the middle of the road
    @Test(arguments: [
        (0.0, 2.2),
        (0.5, 2.6),
        (-0.8, 4),
        (0.7, 0.9),
        (0.4, 7)
    ]) func aRoadEndsAtAMouthThatStandsAskew(turn: Double, from: Double) throws {
        /// Metres behind the front, at the first or the last end.
        func behind(_ p: SIMD2<Double>) -> Double {
            abs(p.x) - 60 - from - p.y * turn
        }
        // (to the right of the opening the hill comes down to the road's height as a slope, on which a road could go up)
        let hill = { (p: SIMD2<Double>) in abs(p.x) < 50 ? 510 : behind(p) > 0 ? 540 + max(
            0,
            min(8, 8 - (abs(p.y) - 7))
        ) : 540.0 }
        let road = Self.layer(try Self.mesh(try Self.index([Self.across]), hill), .laid), faces = stride(
            from: 0,
            to: road.count,
            by: 3
        ).filter { road[$0].v.tone == 3 + BridgeMesh.laid }.map { t in (0 ..< 3).map { road[t + $0].p } }
        #expect(!faces.isEmpty && faces.joined().allSatisfy { $0.z < 540.6 }, "\(faces.joined().map(\.z).max() ?? 0) m")
        // (into the opening, which begins a little before the step in the land, it goes by no more than a finger)
        #expect(
            faces.joined().allSatisfy { behind(SIMD2($0.x, $0.y)) < 0.02 },
            "\(faces.joined().map { behind(SIMD2($0.x, $0.y)) }.max() ?? 0) m"
        )
        func isLaid(_ q: SIMD2<Double>) -> Bool {
            faces.contains { f in
                let s = (0 ..< 3)
                    .map { k -> Double in
                        let a = f[k], b = f[(k + 1) % 3]; return (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x)
                    }
                return s.allSatisfy { $0 > -1e-4 } || s.allSatisfy { $0 < 1e-4 }
            }
        }
        for e in [-1.0, 1] { for y in stride(from: -3.9, through: 3.9, by: 0.6) {
            // From the deck's end up to half a metre before it, and it is there from edge to edge.
            for s in stride(from: 0.05, through: 9, by: 0.2) where from + y * turn - s > 0.55 { #expect(
                isLaid(SIMD2(e * (60 + s), y)),
                "\(e) \(s) \(y)"
            ) }
        } }
    }

    /// A landmark's deck is as wide as the real one, with its pavements, and the street behind it as wide as on a map: the one goes over into the other, from edge to edge, without a step, on the land.
    @Test(arguments: [0, 0.02]) func aModelsDeckNarrowsIntoItsStreet(bend: Double) throws {
        var p = Self.across
        (p.width, p.painted) = (8, 6.7)
        // (22 m wide with kerbs of 15 cm, 40 cm under the survey's line where it comes to the land, and a metre longer than that at its last end)
        let model = (0 ..< 2).map { LandmarkIndex.End(
            piece: "00000001",
            end: $0,
            deck: SIMD2(12, 10),
            way: SIMD2(7, 7.6),
            rise: [-0.25, -0.4, -0.4, -0.4, -0.25],
            on: $0 == 1 ? 1 : nil,
            bend: bend
        ) }
        let land = { (p: SIMD2<Double>) in Self.valley(p) + (abs(p.x) > 62 ? (abs(p.x) - 62) * 0.05 + p.y * 0.02 : 0) },
            i = try Self.index([p]), road = Self.layer(
                try Self.mesh(i, without: [1], ends: model, land),
                .laid
            ), long = 16.0
        #expect(road.allSatisfy { $0.v.tone == 3 + BridgeMesh.laid })
        for (e, on) in [(-1.0, 0.0), (1, 1)] {
            // Along the way behind the end, and to its right.
            let all = road.filter { $0.p.x * e > 0 }.map { c -> (
                s: Double,
                x: Double,
                off: Double,
                z: Double,
                share: Double,
                paint: Double
            ) in
                let q = SIMD2(c.p.x * e - 60 - on, -c.p.y * e), a = bend * 1.0, round = a == 0 ? 0 : 1 / a, r = SIMD2(
                    q.x,
                    q.y + round
                )
                return (
                    a == 0 ? q.x : atan2(r.x, r.y) * round,
                    a == 0 ? q.y : simd_length(r) - round,
                    c.p.z - land(SIMD2(c.p.x, c.p.y)),
                    c.p.z,
                    Double(c.v.high) / 100,
                    Double(c.v.edge) / 100
                )
            }
            func across(_ s: Double)
                -> [(s: Double, x: Double, off: Double, z: Double, share: Double, paint: Double)]
            {
                all
                    .filter { abs($0.s - s) < 0.1 }
            }
            let first = across(0), last = across(long)
            #expect(
                abs(first.map(\.x).min()! + 12) < 0.05 && abs(first.map(\.x).max()! - 10) < 0.05 && all
                    .allSatisfy { $0.share > 0.9 || $0.s > long * 0.2 },
                "as wide as the deck"
            )
            #expect(
                first
                    .allSatisfy { c in
                        [540.1, 540.25]
                            .contains { abs(c.z - $0) < 0.02 } && (abs(c.x) > 6.9 || c.z < 540.15) &&
                            (c.x > -7.1 && c.x < 7.7 || c.z > 540.2)
                    },
                "as high as the deck"
            )
            #expect(
                !last.isEmpty && last.allSatisfy { abs($0.x) < 3.5 && abs($0.paint - 3.35) < 0.02 && $0.share < 0.2 },
                "as wide as the street: \(last)"
            )
            #expect(
                abs(all.map(\.s).max()! - long - 2.5) < 0.1 && all.allSatisfy { $0.s < long + 0.1 || $0.share == 0 },
                "nothing is left of it where it ends"
            )
            #expect(all.allSatisfy { $0.off > 0 && ($0.s < 2.9 || $0.off < 0.07) }, "on the land")
            // (its edges run together all the way, and straight: with every metre by as much as with any other)
            var rows: [(s: Double, wide: Double)] = []
            for (_, row) in Dictionary(grouping: all, by: { ($0.s * 5).rounded() }).sorted(by: { $0.key < $1.key }) {
                let x: [Double] = row.map { $0.x }
                rows.append((row[0].s, x.max()! - x.min()!))
            }
            let steady: Double = (22 - 6.9) / long
            for (a, b) in zip(rows, rows.dropFirst()) where a.s > -0.1 && b.s < long + 0.1 {
                let narrower: Double = (a.wide - b.wide) / (b.s - a.s)
                #expect(abs(narrower - steady) < 0.05, "from \(a.s) to \(b.s) m: \(rows)")
            }
        }
        // Where the land covers the deck's last metres it begins there, a hand's breadth over the land; a slope beside the way it does not climb.
        let high = { (p: SIMD2<Double>) in abs(p.x) > 55 ? 540.35 + max(0, abs(p.y) - 9) * 2 : 510 }, over = Self.layer(
            try Self.mesh(i, without: [1], ends: model, high),
            .laid
        ).filter { $0.p.x < 0 }
        #expect(abs(over.map(\.p.x).max()! + 55) < 1.05 && over.filter { $0.p.x < -55.1 && abs($0.p.y) < 9 }
            .allSatisfy { abs($0.p.z - 540.4) < 0.02 })
        #expect(over.contains { abs($0.p.y) > 9.8 && high(SIMD2($0.p.x, $0.p.y)) > 541 })
        for c in over {
            // (metres behind the end along the way, which may bend: beside it that is more than to the west)
            let q = SIMD2(-60 - c.p.x, c.p.y), s: Double = bend == 0 ? q.x : atan2(q.x, q.y + 1 / bend) / bend
            #expect(c.p.z < 541 + max(0, s) * 0.15, "\(c.p)")
        }
        // A tunnel right behind the bridge has none over its mouth.
        let rock = Self.layer(
            try Self.mesh(i, without: [1], ends: model) { abs($0.x) > 62 ? 560 : Self.valley($0) },
            .laid
        )
        #expect(rock.allSatisfy { $0.p.z < 541 })
        // Where the survey has another piece go on the land may be right behind it all the same; if it is not, that one is a bridge.
        p.joined = 3
        let next = try Self.index([p]), there = Self.layer(try Self.mesh(next, without: [1], ends: model, land), .laid)
        #expect(abs(there.map(\.p.x).max()! - road.map(\.p.x).max()!) < 0.05 &&
            abs(there.map(\.p.x).min()! - road.map(\.p.x).min()!) < 0.05)
        #expect(try Self.mesh(next, without: [1], ends: model) { _ in 510 }.part(.laid).isEmpty && Self.mesh(
            next,
            without: [1],
            land
        ).part(.laid).isEmpty)
        // Before a tunnel's mouth it lies on the land for as far as that covers the tracks, and goes no further than the mouth.
        let mouth = Self.layer(
            try Self.mesh(next, without: [1], ends: model) { p in abs(p.x) > 61.5 ? 560 : abs(p.x) > 40 ? 540.5 : 510 },
            .laid
        ).filter { $0.p.x < 0 }
        #expect(abs(mouth.map(\.p.x).max()! + 40) < 1.05 && mouth.map(\.p.x).min()! > -61.6 && mouth
            .filter { $0.p.x < -40.1 && $0.p.x > -61.4 }.allSatisfy { abs($0.p.z - 540.55) < 0.02 })
    }

    /// Beside a street that goes on on a bank the land falls away, within the deck's width still. The strip covers what is flat there and ends with it: nothing of the land comes up through it, and it does not hang over the slope.
    /// - Parameter fall: how far, from how many metres beside the way's middle on, and within how many: the pavement goes down with the first one, and ends at the two others
    @Test(arguments: [(0.18, 8.5, 1), (0.33, 9.2, 1), (3, 9.2, 2.3)]) func theLandStaysUnderAWidePavement(fall: (
        Double,
        Double,
        Double
    )) throws {
        let model = (0 ..< 2).map { LandmarkIndex.End(
            piece: "00000001",
            end: $0,
            deck: SIMD2(12, 10),
            way: SIMD2(7, 7.6),
            rise: [-0.25, -0.4, -0.4, -0.4, -0.25]
        ) }
        var p = Self.across
        (p.width, p.painted) = (8, 6.7)
        let land = { (p: SIMD2<Double>) in Self.valley(p) - (abs(p.x) > 60 ? fall.0 * min(
            1,
            max(0, (abs(p.y) - fall.1) / fall.2)
        ) : 0) }, all = Self.layer(try Self.mesh(try Self.index([p]), without: [1], ends: model, land), .laid)
        var most = -1.0, hangs = 0.0, seen = 0
        for i in stride(from: 0, to: all.count, by: 3) {
            let t = all[i ..< i + 3].map { $0 }
            for u in stride(from: 0.05, to: 1, by: 0.1) { for v in stride(from: 0.05, to: 1 - u, by: 0.1) {
                let w = [1 - u - v, u, v], q = zip(t, w).reduce(SIMD3<Double>.zero) { $0 + $1.0.p * $1.1 }, share = zip(
                    t,
                    w
                ).reduce(0) { $0 + Double($1.0.v.high) / 100 * $1.1 }
                // (from its second row on: up to there it comes down from the deck)
                guard abs(q.x) > 61.4, share > 0.1 else { continue }
                let off = q.z - land(SIMD2(q.x, q.y))
                (most, hangs, seen) = (max(most, -off), max(hangs, off), seen + 1)
            } }
        }
        #expect(seen > 1000 && most < 0.035, "\(most) m of land come through")
        #expect(hangs < 0.3, "it hangs \(hangs) m over the land")
    }

    /// Behind a landmark's bridge a path may go up a bank: it goes on there, on the land, until it has faded. Where that is as steep as a wall, or lies over the deck's end already, a tunnel begins or a house stands there, and nothing lies on that.
    /// On coarse land a wall is no steeper than a bank (10 m of it, here 8 m high): nothing goes up either.
    @Test(arguments: [
        (0.8, 0.0, 0.4, 78.0 ... 79),
        (0.8, 0, 1.6, 63.9 ... 65.5),
        (2.5, 0, 0.4, 60 ... 62),
        (0, 5, 0.4, 58.9 ... 60.1),
        (0, 5, 1.6, 58.9 ... 60.1)
    ])
    func aLandmarksWayGoesUpABank(slope: Double, step: Double, off: Double, ends: ClosedRange<Double>) throws {
        // (the deck's last 2 m lie in the land, so there is a strip wherever it ends)
        func land(_ p: SIMD2<Double>) -> Double {
            let x = abs(p.x)
            if x > 57.5, x <= 60 { return 540.2 }
            let hill = min(8, max(0, x - 62) * slope)
            return Self.valley(p) + hill + (x > 60 ? step : 0)
        }
        for e in [-1.0, 1] {
            let side = try Self.behindALandmark(off: off, land).filter { $0.x * e > 0 },
                last = try #require(side.map { $0.x * e }.max())
            #expect(ends.contains(last), "it ends at \(last)")
            if step == 0 { #expect(
                side.filter { $0.x * e > 63.1 }.allSatisfy { abs($0.z - land(SIMD2($0.x, $0.y)) - 0.05) < 0.03 },
                "on the land"
            ) }
        }
    }

    /// The front of a tunnel behind both ends of `across`, or before them (`at`: metres along the way, beside it and above the land), with the way in going on or coming back.
    private static func front(_ e: Double, _ at: SIMD3<Double>, isIn: Bool = true) -> TunnelTests.Front {
        let p = frame.place(SIMD2((60 + at.x) * e, at.y)), go = isIn ? e : -e
        return TunnelTests.Front(
            lat: p.latitude,
            lon: p.longitude,
            sea: 540 + at.z,
            turn: go > 0 ? 270 : 90,
            wings: [],
            holes: [TunnelTests.Hole(
                kind: 3,
                wide: 8.4,
                high: 5,
                tracks: [],
                before: SIMD3(-8 * go, 0, 0),
                line: [SIMD3(0, 0, 0), SIMD3(20 * go, 0, 0.2)]
            )]
        )
    }
    /// The corners of the way behind the ends of a landmark's bridge, 24 m wide.
    private static func behindALandmark(
        _ fronts: [TunnelTests.Front] = [],
        off: Double,
        _ land: @escaping (SIMD2<Double>) -> Double?
    ) throws -> [SIMD3<Double>] {
        let model = (0 ..< 2).map { LandmarkIndex.End(
            piece: "00000001",
            end: $0,
            deck: SIMD2(12, 10),
            way: SIMD2(7, 7.6),
            rise: [-0.4, -0.4, -0.4, -0.4, -0.4]
        ) }
        let tunnels = fronts.isEmpty ? nil : TunnelIndex(try #require(TunnelFile(try TunnelTests.file(fronts))))
        return layer(try mesh(try index([across]), without: [1], ends: model, tunnels: tunnels, off: off, land), .laid)
            .map(\.p)
    }

    /// A tunnel's mouth is where its file has it, not where the land looks like one: the way ends right at its front, on fine land and on land on which the wall round it is as gentle as a bank, and none lies over the hill.
    /// One beside the way, on another storey, or that the way has come out of again takes nothing in.
    @Test func aTunnelsMouthEndsALandmarksWayOnAnyLand() throws {
        // (its wall, 8 m high, on land that spreads it over 10 m; and flat land, that has not heard of it)
        let coarse = { (p: SIMD2<Double>) -> Double in Self.valley(p) + min(8, max(0, abs(p.x) - 63) * 0.8) },
            flat = { (p: SIMD2<Double>) -> Double in Self.valley(p) }
        func last(_ at: [(SIMD3<Double>, Bool)], off: Double,
                  _ land: @escaping (SIMD2<Double>) -> Double?) throws -> [Double]
        {
            let all = try Self.behindALandmark(
                at.flatMap { a in [-1.0, 1].map { Self.front($0, a.0, isIn: a.1) } },
                off: off,
                land
            )
            return [-1.0, 1].map { e in all.filter { $0.x * e > 0 }.map { $0.x * e }.max() ?? 0 }
        }
        for off in [0.4, 1.6, 3.3] { for land in [coarse, flat] {
            #expect(
                try last([(SIMD3(4, 1, 0), true)], off: off, land).allSatisfy { abs($0 - 64) < 0.1 },
                "at its front, 4 m behind the end"
            )
            #expect(
                try last([(SIMD3(-14, 0, 0), true)], off: off, land).allSatisfy { $0 < 60.1 },
                "in the tunnel before its end already"
            )
        } }
        let others: [[(SIMD3<Double>, Bool)]] = [
            [(SIMD3(4, 8, 0), true)],
            [(SIMD3(4, 0, -6), true)],
            [(SIMD3(4, 0, 0), false)],
            [(SIMD3(-20, 0, 0), true), (SIMD3(-8, 0, 0), false)]
        ]
        for other in others {
            #expect(
                try last(other, off: 0.4, flat).allSatisfy { (78 ... 79).contains($0) },
                "\(other) is no mouth of this way"
            )
        }
    }

    /// Up a bank a landmark's way goes on; but on coarser land a wall looks like one: it ends before a tile of that, also while only what is right behind it lies there.
    @Test func aWayEndsBeforeCoarserLandThatGoesUp() throws {
        let model = (0 ..< 2).map { LandmarkIndex.End(
            piece: "00000001",
            end: $0,
            deck: SIMD2(12, 10),
            way: SIMD2(7, 7.6),
            rise: [-0.4, -0.4, -0.4, -0.4, -0.4]
        ) }
        let bank = { (p: SIMD2<Double>) -> Double in Self.valley(p) + max(0, abs(p.x) - 63) }
        func far(_ rough: @escaping (SIMD2<Double>) -> Double) throws -> [Double] {
            let laid = Self.layer(
                try Self.mesh(try Self.index([Self.across]), without: [1], ends: model, rough: rough, bank),
                .laid
            ).map(\.p.x)
            return [-(laid.min() ?? 0), laid.max() ?? 0]
        }
        #expect(try far { _ in 0.4 }.allSatisfy { $0 > 72 }, "up the bank it goes on")
        #expect(
            try far { abs($0.x) > 67.9 ? 1.6 : 0.4 }.allSatisfy { (64 ... 66.5).contains($0) },
            "coarse from 67.9 m on: 1.4 m behind the last of it"
        )
    }

    /// Rails that cross a road at the end of a landmark's bridge do not lie in it: they go over into the land as rails do, however far that road takes.
    @Test func railsAcrossARoadEndForThemselves() throws {
        let i = try Self.index([
            Self.across,
            Piece(way: 7, width: 2.4, id: 2, line: [SIMD3(58, -100, 540.5), SIMD3(58, 0, 540.5)])
        ])
        let model = [
            LandmarkIndex.End(piece: "00000001", end: 1, deck: SIMD2(12, 12), way: SIMD2(5, 5)),
            LandmarkIndex.End(piece: "00000002", end: 1, deck: SIMD2(1.2, 1.2), way: SIMD2(1.2, 1.2))
        ]
        let rails = Self.layer(
            try Self.mesh(i, without: [1, 2], ends: model) { p in p.y > 0 || p.x > 60 ? 540.4 : 510 },
            .laid
        ).filter { $0.v.tone == 7 + BridgeMesh.laid }
        #expect(abs(try #require(rails.map(\.p.y).max()) - 10.5) < 0.1)
    }

    /// The land comes over the edge of a landmark's road sooner than over the rails in its middle. The road's strip begins there and lies on the model's rails, too: theirs does by then, or there would be a gap in them.
    /// At its other end that strip lies over the rails the ground's picture has: they go on as far, and fade with it. A wide road's is longer than a track's own would be.
    @Test(arguments: [7.0, 12]) func railsGoOnWhereTheRoadsStripBegins(half: Double) throws {
        let i = try Self.index([Self.across, Piece(way: 7, width: 2.4, id: 2, line: Self.across.line)]), deck = 540.5
        let model = (0 ..< 2).flatMap { [
            LandmarkIndex.End(piece: "00000001", end: $0, deck: SIMD2(half, half), way: SIMD2(5, 5)),
            LandmarkIndex.End(piece: "00000002", end: $0, deck: SIMD2(1.2, 1.2), way: SIMD2(1.2, 1.2), on: 0.4)
        ] }
        // (on one side from 5 m before the end on, in the middle only from the end on)
        let all = Self.layer(
            try Self
                .mesh(i, without: [1, 2], ends: model) { p in
                    abs(p.x) > 60 ? 540.4 : abs(p.x) > 54.9 && p.y > 4 ? 540.7 : 540.2
                },
            .laid
        )
        for e in [-1.0, 1] {
            func first(_ way: UInt8) -> Double {
                all.filter { $0.v.tone == way + BridgeMesh.laid && $0.p.x * e > 0 }
                    .map { $0.p.x * e }.min()!
            }
            #expect(first(3) < 55.6 && first(3) > 54, "the road's strip begins at \(first(3))")
            #expect(first(7) < first(3) + 0.01, "the rails' only at \(first(7))")
            let rails = all.filter { $0.v.tone == 7 + BridgeMesh.laid && $0.p.x * e > 50 && $0.p.x * e < 59.9 }
            #expect(!rails.isEmpty && rails.allSatisfy { abs($0.p.z - deck) < 0.08 }, "on the deck, not under it")
            func last(_ way: UInt8) -> Double {
                all.filter { $0.v.tone == way + BridgeMesh.laid }.map { $0.p.x * e }
                    .max()!
            }
            // (no strip is shorter than 8 m, and the rails' deck ends 40 cm later)
            let road: Double = last(3), further: Double = last(7) - road, isWide = half > 10
            #expect(
                road > (isWide ? 78 : 70) && further > -0.05 && further < (isWide ? 0.05 : 0.45),
                "the road's strip ends at \(road), the rails \(further) m further"
            )
            #expect(
                all
                    .filter {
                        $0.v.tone == 7 + BridgeMesh.laid && abs($0.p.y) < 1 && $0.p.x * e > 60 && $0.p
                            .x * e < 60 + (road - 62.5) * 0.8
                    }.allSatisfy { $0.v.high > 95 },
                "not less of them before that (the rim of their bed fades sooner)"
            )
        }
    }

    /// However far the land is off, what is drawn and what drives there have one height, and neither has a kink.
    @Test(arguments: [-2.4, -1, -0.3, 0.2, 0.55]) func theWayDownIsSoft(gap: Double) throws {
        let i = try Self.index([Self.across]), land = { (p: SIMD2<Double>) in Self.valley(p) + 0.5 + gap },
            top = Self.tops(try Self.mesh(
                i,
                land
            ))
        var last: Double?
        for x in stride(from: -59.9, through: 59.9, by: 0.7) {
            let p = Self.frame.place(SIMD2(x, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0))),
                h = i.height(
                    s,
                    at: p
                ) { land(Self.frame.metres($0)) }, drawn = try #require(top(x, 0.01).max())
            #expect(abs(drawn - h) < 0.12, "at \(x)")
            if let last { #expect(abs(h - last) < 0.7 * 0.17, "a kink at \(x)") }
            last = h
        }
    }

    /// The land is drawn more roughly than an abutment is: where it has fallen away at the deck's end already but is there again 3 m behind, the deck stays up, for what drives there too, and its road goes straight on to the land.
    @Test func noDipBeforeAnAbutment() throws {
        let i = try Self.index([Self.across]),
            land = { (p: SIMD2<Double>) in min(540.5, 540.5 - (62.6 - abs(p.x)) * 0.7) }, m = try Self.mesh(
                i,
                land
            ), top = Self.tops(m)
        for x in [-59.9, -58, -50, 50, 58, 59.9] {
            let p = Self.frame.place(SIMD2(x, 0)), s = try #require(i.on(.roads, at: p, toward: SIMD2(1, 0))),
                h = i.height(
                    s,
                    at: p
                ) { land(Self.frame.metres($0)) }
            let drawn = try #require(top(x, 0.01).max())
            #expect(h > 540.4 && abs(drawn - h) < 0.12, "\(h) at \(x)")
        }
        let road = Self.layer(m, .laid).filter { $0.v.tone == 3 + BridgeMesh.laid }
        #expect(!road.isEmpty && road.allSatisfy { $0.p.z > 540.4 && $0.p.z < 540.65 })
    }

    /// Its end rests on a wall that looks into the valley, down to the land.
    @Test func anEndHasItsAbutment() throws {
        // (it falls away 1 in 2 from the ends on)
        let land = { (p: SIMD2<Double>) in max(510, 540 - max(0, 60 - abs(p.x)) / 2) }, c = Self.corners(try Self.mesh(
            try Self.index([Self.across]),
            land
        )).filter { $0.v.tone == BridgeMesh.body }
        for e in [-1.0, 1] {
            let wall = c.filter { $0.p.x * e > 45 && $0.p.x * e < 59 && Double($0.v.nx) * e < -120 }
            #expect(wall.count == 4 && wall.map(\.p.z).max()! > 539 && wall.map(\.p.z).min()! < 537, "\(wall.map(\.p))")
        }
    }

    /// A deck that ends in the air lies on a bank: its foot is on the land all round, no steeper than ground lies.
    @Test func whatHangsHasABank() throws {
        let c = Self.corners(try Self.mesh(try Self.index([Self.across])) { _ in 534 })
            .filter { $0.v.tone == BridgeMesh.earth }
        for e in [-1.0, 1] {
            let bank = c.filter { $0.p.x * e > 59 }
            #expect(!bank.isEmpty && bank.contains { $0.p.x * e > 68 && $0.p.z < 534.1 } && bank
                .allSatisfy { $0.p.z > 533 && $0.v.nz > 90 })
        }
    }

    /// A ramp is a road on a bank: closed to the land on both sides, on no piers, and where a deck runs beside it upright.
    @Test func aRampIsABank() throws {
        let ramp = Piece(way: 3, structure: 7, joined: 1, width: 6, line: [SIMD3(-40, 0, 540), SIMD3(40, 0, 530)]),
            beside = Piece(
                way: 0,
                joined: 3,
                width: 3,
                id: 2,
                line: [SIMD3(-60, 11, 532), SIMD3(-20, 11, 532)]
            )
        let m = try Self.mesh(try Self.index([ramp])) { _ in 530 },
            bank = Self.corners(m).filter { $0.v.tone == BridgeMesh.earth }
        #expect(!bank.isEmpty && !Self.corners(m).contains { $0.v.tone == BridgeMesh.body && $0.p.z < 529 })
        // (10 m high at its beginning: 15 m out)
        #expect(bank.contains { $0.p.x < -39 && abs(abs($0.p.y) - 18.9) < 1 && $0.p.z < 530.1 } && bank
            .filter { $0.p.x > 39 }.allSatisfy { abs($0.p.y) < 5 })
        #expect(Self.tops(m)(0, 0).count == 1)
        let two = Self.corners(try Self.mesh(try Self.index([ramp, beside])) { _ in 530 })
            .filter { $0.p.x < -25 && $0.p.y > 3 && $0.p.y < 9 && $0.p.z < 529 }
        #expect(!two.isEmpty && two.allSatisfy { $0.v.nz == 0 })
    }

    // MARK: Parapets

    /// There is one along both edges, over the valley only, and none where another deck opens into this one or lies beside it.
    @Test func parapetsKeepOneFromFalling() throws {
        func rail(_ p: [Piece]) throws -> [(p: SIMD3<Double>, v: BridgeMesh.Vertex)] {
            Self.layer(
                try Self.mesh(try Self.index(p), Self.valley),
                .near
            ).filter { $0.v.tone == BridgeMesh.fence }
        }
        let one = try rail([Self.across])
        for y in [-4.4, 4.4] {
            let side = one.filter { abs($0.p.y - y) < 0.35 }.map(\.p)
            #expect(side.map(\.x).min()! < -55 && side.map(\.x).max()! > 55 && abs(side.map(\.z).max()! - 541.95) < 0.1)
        }
        #expect(one.allSatisfy { abs($0.p.x) < 60 && $0.v.edge < 100 })
        // (a road comes from the south, 6 m wide, and is as wide again where it opens)
        let ramp = Self.road([SIMD3(0, -60, 541), SIMD3(0, 0, 541)], 2, 6, id: 2), both = try rail([Self.across, ramp])
        #expect(!both.contains { abs($0.p.x) < 3 && $0.p.y > -8 && $0.p.y < 0 } && both
            .contains { abs($0.p.x) < 3 && $0.p.y > 4 } == one.contains { abs($0.p.x) < 3 && $0.p.y > 4 })
        #expect(both.contains { abs(abs($0.p.x) - 3.4) < 0.4 && $0.p.y < -20 })
        // Two carriageways with nothing between them have none there.
        let next = Self.road([SIMD3(-60, 8.6, 540.7), SIMD3(60, 8.6, 540.7)], 0, id: 3), two = try rail([
            Self.across,
            next
        ])
        #expect(!two.contains { $0.p.y > 3 && $0.p.y < 6 } && two.contains { $0.p.y > 12 } && two
            .contains { $0.p.y < -4 })
        // A railway has a railing one sees through.
        let m = try Self.mesh(try Self.index([Piece(way: 0, width: 3, line: Self.across.line)]), Self.valley)
        #expect(!m.part(.veil).isEmpty && !Self.layer(m, .near).contains { $0.v.tone == BridgeMesh.fence })
    }

    /// What the survey has in two pieces has one parapet or railing along each side, as high at the joint as everywhere: of a road, also in a slight bend and where the next one is wider, of a track, of a path, and of slabs with two tracks or lanes.
    @Test(arguments: [
        (3, 0.0, 8.0, false),
        (3, 3, 8, false),
        (3, 0, 10, false),
        (0, 0, 3, false),
        (5, 0, 3, false),
        (0, 0, 3, true),
        (3, 0, 3.5, true)
    ] as [(UInt8, Double, Double, Bool)]) func aParapetGoesOnOverAJoint(
        way: UInt8,
        bend: Double,
        wide: Double,
        onSlabs: Bool
    ) throws {
        let west = SIMD3(-60.0, 0, 541), joint = SIMD3(0.0, 0, 541), east = SIMD3(60, bend, 541),
            own = way == 3 ? onSlabs ? 3.5 : 8 : 3.0
        var pieces: [Piece] = [], bodies: [Body] = []
        for y in onSlabs ? [-2.5, 2.5] : [0] { for (n, line) in [[west, joint], [joint, east]].enumerated() {
            pieces.append(Piece(
                way: way,
                joined: n == 0 ? 2 : 1,
                width: n == 0 ? own : wide,
                id: UInt32(pieces.count + 1),
                body: onSlabs ? n + 1 : 0,
                line: line.map { $0 + SIMD3(0, y, 0) }
            ))
        } }
        if onSlabs { bodies = [
            Body(joined: 2, line: [west, joint], left: 5, right: 5),
            Body(joined: 1, line: [joint, east], left: 5, right: 5)
        ] }
        let m = try Self.mesh(try Self.index(pieces, bodies), Self.valley),
            all = [BridgeMesh.Layer.near, .veil].flatMap { Self.layer(
                m,
                $0
            ) }.filter { [BridgeMesh.fence, BridgeMesh.railing].contains($0.v.tone) }.map(\.p)
        for side in [-1.0, 1] { for x in stride(from: -40.0, through: 40, by: 0.5) {
            // (at the height of a hand: an edge of one of its faces goes by there)
            let isHeld = stride(from: 0, to: all.count, by: 3).contains { t in (0 ..< 3).contains { k in
                let a = all[t + k], b = all[t + (k + 1) % 3]
                return min(a.z, b.z) > 541.6 && a.y * side > 0.5 && b.y * side > 0.5 && min(a.x, b.x) < x + 0.2 && max(
                    a.x,
                    b.x
                ) > x - 0.2
            } }
            #expect(isHeld, "nothing to hold on to at \(x) on side \(side)")
        } }
    }

    /// A slab's parapet leaves the way free for a road that leaves it over its edge, and goes on right beside that. One that only runs along inside, however near the edge, takes nothing of it.
    @Test func aSlabsParapetLetsItsRoadsOut() throws {
        let line = [SIMD3(-60.0, 0, 541), SIMD3(60, 0, 541)], out = [SIMD3(0.0, 0, 541), SIMD3(4, 30, 541)]
        let m = try Self.mesh(
            try Self.index([
                Piece(way: 3, width: 9.8, id: 1, body: 1, line: line),
                Piece(way: 3, width: 6, id: 2, body: 1, line: out)
            ], [Body(line: line, left: 5, right: 5)]),
            Self.valley
        )
        let all = Self.layer(m, .near).filter { $0.v.tone == BridgeMesh.fence }.map(\.p)
        func isHeld(_ x: Double, _ side: Double) -> Bool {
            stride(from: 0, to: all.count, by: 3).contains { t in (0 ..< 3).contains { k in
                let a = all[t + k], b = all[t + (k + 1) % 3]
                return a.y * side > 4 && b.y * side > 4 && min(a.x, b.x) < x && max(a.x, b.x) > x
            } }
        }
        // (it crosses the edge at 0.7 m, 6.6 m wide)
        for x in stride(from: -40.0, through: 40, by: 0.5) {
            #expect(isHeld(x, -1), "none on the other side at \(x)")
            if abs(x - 0.7) < 3 { #expect(!isHeld(x, 1), "a wall across the road at \(x)") }
            else if abs(x - 0.7) > 3.8 { #expect(
                isHeld(x, 1),
                "none beside the road at \(x)"
            ) }
        }
    }

    // MARK: What holds it

    private static func held(
        _ s: [BridgeFile.Support],
        _ structure: UInt8 = 1,
        depth: Double = 0,
        isAbove: Bool = false,
        half: Double = 100
    ) throws -> BridgeMesh {
        let p = Piece(
            way: 3,
            structure: structure,
            width: 10,
            line: [SIMD3(-half, 0, 540), SIMD3(half, 0, 540)],
            build: Build(isAbove: isAbove, depth: depth, supports: s)
        )
        return try mesh(try index([p])) { abs($0.x) > half - 0.5 ? 540 : 515 }
    }

    /// Where the file has its piers it stands on those and on no others, as thick, as wide and turned as they are.
    @Test func itStandsWhereTheSurveyHasIt() throws {
        let c = Self.corners(try Self.held([
            .init(kind: .pier, at: 60, beside: -1, long: 1, wide: 4),
            .init(kind: .pier, at: 140, long: 2, wide: 6, turn: .pi / 2)
        ])).filter { $0.v.tone == BridgeMesh.body && $0.p.z < 514 && abs($0.p.x) < 90 }
        let a = c.filter { $0.p.x < 0 }.map(\.p), b = c.filter { $0.p.x > 0 }.map(\.p)
        #expect(a.allSatisfy { abs(abs($0.x + 40) - 0.5) < 0.1 && abs(abs($0.y - 1) - 2) < 0.1 } && !a.isEmpty)
        // (across it a quarter turn makes it long)
        #expect(b.allSatisfy { abs(abs($0.x - 40) - 3) < 0.1 && abs(abs($0.y) - 1) < 0.1 } && !b.isEmpty)
    }

    /// A deck over wide spans is a plate on a beam, deeper over its piers than between them, and nothing of the beam reaches over its top.
    @Test func wideSpansHaveABeam() throws {
        let c = Self.corners(try Self.held([.init(kind: .pier, at: 100, long: 2, wide: 5)]))
            .filter { $0.v.tone == 3 && $0.v.nz < -100 }
        func deep(_ x: Double) -> Double {
            540 - (c.filter { abs($0.p.x - x) < 6 }.map(\.p.z).min() ?? 540)
        }
        #expect(deep(0) > 4 && deep(50) < 3.3 && deep(50) > 1.2 && deep(-50) < 3.3)
    }

    /// One great arch between its feet, slim, under the deck, with walls on it; or over the deck.
    @Test func aGreatArchCarriesItsDeck() throws {
        let feet = [BridgeFile.Support(kind: .foot, at: 30, high: 22), .init(kind: .foot, at: 170, high: 22)]
        let under = Self.corners(try Self.held(feet, 2)).filter { $0.v.tone == BridgeMesh.body && abs($0.p.x) < 69 }
        // (open: between the arch and the land there is nothing in the middle, and beside the walls one looks through)
        #expect(under.contains { $0.p.z < 522 } && !under.contains { abs($0.p.x) < 30 && $0.p.z < 530 } && !under
            .contains { $0.p.z > 540 })
        let over = Self.corners(try Self.held(feet, 2, isAbove: true))
            .filter { $0.v.tone == BridgeMesh.body && $0.p.z > 541 }
        #expect(!over.isEmpty && over.allSatisfy { abs($0.p.x) < 70 && abs($0.p.y) > 5 })
    }

    /// A pier that is as long as the way to the next one, or that reaches the end, leaves no opening beside it: the wall is closed there, and none is turned inside out, up through the deck. (Its ends come up to the land there, 6 cm.)
    @Test func aLongPierLeavesNoOpening() throws {
        for piers in [
            [(40, 2), (60, 60)],
            [(12, 60)],
            [(90, 3), (110, 60)],
            [(180, 90)],
            [(100, 100)],
            [(50, 2), (55, 8.8), (100, 2)]
        ] as [[(Float, Float)]] {
            let c = Self.corners(try Self.held(piers.map { .init(kind: .pier, at: $0.0, long: $0.1, wide: 10) }, 2))
                .filter { $0.v.tone == BridgeMesh.body }.map(\.p)
            #expect(!c.isEmpty && c.allSatisfy { $0.z < 540.09 }, "\(piers): up to \(c.map(\.z).max() ?? 0)")
        }
    }

    /// Pylons go on over the deck, beside the road, and hold ropes; a truss is as high as it was measured.
    @Test func ropesHangFromPylons() throws {
        for structure in [4, 5] as [UInt8] {
            let c = Self.corners(try Self.held(
                [.init(kind: .pylon, at: 60, long: 2, wide: 14, high: 30), .init(
                    kind: .pylon,
                    at: 140,
                    long: 2,
                    wide: 14,
                    high: 30
                )],
                structure
            ))
            #expect(abs(c.filter { $0.v.tone == BridgeMesh.body }.map(\.p.z).max()! - 570) < 0.2 && !c
                .contains { $0.v.tone == BridgeMesh.body && $0.p.z > 541 && $0.p.z < 560 && abs($0.p.y) < 5 })
            let ropes = c.filter { $0.v.tone == BridgeMesh.rope && $0.v.edge == 0 }
            #expect(ropes.count > 60 && ropes.allSatisfy { $0.p.z > 539.9 && $0.p.z < 570 && abs($0.p.y) > 5 })
        }
        // Two legs side by side are one mast: the ropes come to those and not beside them, and none hangs from the one to the other.
        for structure in [4, 5] as [UInt8] {
            let sides: [(Float, Float)] = [(60, -3), (60, 3), (140, -3), (140, 3)],
                legs = sides.map { BridgeFile.Support(
                    kind: .pylon,
                    at: $0.0,
                    beside: $0.1,
                    long: 2,
                    wide: 2,
                    high: 30
                ) }, c = Self.corners(try Self.held(legs, structure))
            let ropes = c.filter { $0.v.tone == BridgeMesh.rope && $0.v.edge == 0 }.map(\.p),
                tops = ropes.filter { $0.z > 565 }
            #expect(
                tops.count > 8 && tops.allSatisfy { abs(abs($0.y) - 3) < 1 } && !ropes
                    .contains { abs(abs($0.x) - 40) < 1 && $0.z < 550 },
                "\(structure)"
            )
        }
        // (a mast where the land is as high as the deck stands there, too: ropes hang from it)
        let masts = Build(supports: [
            .init(kind: .pylon, at: 2, long: 1, wide: 1, high: 12),
            .init(kind: .pylon, at: 118, long: 1, wide: 1, high: 12)
        ]), foot = Piece(way: 5, structure: 4, width: 2, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)], build: masts)
        let mast = Self.corners(try Self.mesh(try Self.index([foot])) { abs($0.x) > 50 ? 539.8 : 515 })
            .filter { $0.v.tone == BridgeMesh.body }.map(\.p)
        #expect([-58.0, 58].allSatisfy { x in mast.contains { abs($0.x - x) < 1.5 && $0.z > 551 } })
        let under = Self.corners(try Self.held([], 3, depth: 6, half: 40))
            .filter { $0.v.tone == BridgeMesh.body && abs($0.p.x) < 36 }, over = Self.corners(try Self.held(
                [],
                3,
                depth: 6,
                isAbove: true,
                half: 40
            )).filter { $0.v.tone == BridgeMesh.body }
        #expect(abs(under.map(\.p.z).min()! - 532.7) < 1 && under
            .allSatisfy { $0.p.z < 540 } && abs(over.map(\.p.z).max()! - 545.8) < 0.5)
    }

    /// Under a low deck the land is darker, softly to the sides, and under a high one it is not.
    @Test func thereIsShadeUnderIt() throws {
        func shade(_ land: Double) throws -> [Double] {
            Self.layer(
                try Self.mesh(try Self.index([Self.across])) { abs($0.x) > 59 ? 540 : land },
                .laid
            ).filter { $0.v.tone == BridgeMesh.shade + BridgeMesh.laid }.map { Double($0.v.high) / 100 }
        }
        let (low, high) = (try shade(535), try shade(505))
        #expect(low.max()! > 0.15 && low.min()! == 0 && high.isEmpty)
    }

    // MARK: From the deck to the land

    /// What one sees from above so many metres round `middle`: the tone of the highest that looks up, or of what is laid over that and over the land (the last one, as they are drawn; it counts as being a little nearer than it is).
    static func seen(_ m: BridgeMesh) -> (Double, Double) -> UInt8? {
        let c = corners(m)
        func faces(_ l: BridgeMesh.Layer) -> [[(p: SIMD3<Double>, v: BridgeMesh.Vertex)]] {
            let r = m
                .part(l); return stride(
                    from: r.lowerBound,
                    to: r.upperBound,
                    by: 3
                ).map { t in (0 ..< 3).map { c[Int(m.indices[t + $0])] } }.filter { $0.allSatisfy { $0.v.nz > 60 } }
        }
        let solid = faces(.solid), laid = faces(.laid).filter { $0[0].v.tone & 15 != BridgeMesh.shade }
        return { x, y in
            func on(_ t: [(p: SIMD3<Double>, v: BridgeMesh.Vertex)]) -> (z: Double, share: Double)? {
                let a = t[0].p, u = t[1].p - a, w = t[2].p - a, d = u.x * w.y - u.y * w.x
                guard abs(d) > 1e-6 else { return nil }
                let i = ((x - a.x) * w.y - (y - a.y) * w.x) / d, j = (u.x * (y - a.y) - u.y * (x - a.x)) / d
                return i >= 0 && j >= 0 && i + j <= 1 ? (
                    a.z + u.z * i + w.z * j,
                    (Double(t[0].v.high) * (1 - i - j) + Double(t[1].v.high) * i + Double(t[2].v.high) * j) / 100
                ) : nil
            }
            var top = -Double.infinity, tone: UInt8?
            for t in solid { if let z = on(t)?.z, z > top { (top, tone) = (z, t[0].v.tone) } }
            for t in laid { if let o = on(t), o.share > 0.5, o.z > top - 0.3 { tone = t[0].v.tone & 15 } }
            return tone
        }
    }
    /// The Merkurstrasse's bridge in Sursee, with its pavement on one slab (and rails in it, 5 cm higher than the road, as nearly all are in the data), and the land at its ends as swisstopo has it: a few centimetres above the road there already, so 20 cm above the slab.
    private static func merkurstrasse(joined: UInt8 = 0, tram: Bool = false) throws -> BridgeMesh {
        // (centimetres above 500 m: 3 m to its left, in its middle, 3, 5 and 7 m to its right; from 9 m before its first end to 10 m behind it, and from 27 to 41 m)
        let land: [[Double]] = [
            [
                1240,
                1235,
                1230,
                1223,
                1219,
                1215,
                1208,
                1200,
                1200,
                1197,
                1194,
                1193,
                1191,
                1189,
                1182,
                1180,
                1170,
                1021,
                751,
                502,
                521,
                530,
                721,
                996,
                1117,
                1122,
                1115,
                1109,
                1096,
                1096,
                1093,
                1095,
                1094,
                1090,
                1089
            ],
            [
                1243,
                1236,
                1229,
                1224,
                1221,
                1217,
                1209,
                1206,
                1201,
                1195,
                1191,
                1189,
                1186,
                1183,
                1180,
                1179,
                1141,
                1000,
                841,
                600,
                523,
                573,
                698,
                906,
                1029,
                1073,
                1111,
                1116,
                1110,
                1109,
                1107,
                1105,
                1103,
                1102,
                1098
            ],
            [
                1248,
                1241,
                1235,
                1232,
                1227,
                1224,
                1219,
                1214,
                1210,
                1205,
                1197,
                1201,
                1203,
                1201,
                1164,
                1169,
                1013,
                812,
                600,
                517,
                525,
                528,
                594,
                900,
                955,
                995,
                1036,
                1079,
                1105,
                1100,
                1098,
                1094,
                1088,
                1084,
                1081
            ],
            [
                1244,
                1241,
                1231,
                1229,
                1227,
                1224,
                1220,
                1215,
                1212,
                1214,
                1215,
                1214,
                1215,
                1209,
                1215,
                1076,
                822,
                652,
                595,
                537,
                527,
                529,
                563,
                708,
                853,
                937,
                992,
                1003,
                1010,
                1029,
                1074,
                1079,
                1075,
                1073,
                1067
            ],
            [
                1222,
                1231,
                1223,
                1225,
                1219,
                1217,
                1214,
                1216,
                1227,
                1228,
                1225,
                1184,
                1056,
                979,
                914,
                823,
                767,
                698,
                618,
                539,
                526,
                523,
                558,
                661,
                716,
                911,
                916,
                920,
                932,
                959,
                990,
                1017,
                1055,
                1055,
                1048
            ]
        ]
        let across = [-3.0, 0, 3, 5, 7]
        func height(_ p: SIMD2<Double>) -> Double {
            let s = p.x + 16.17, k = s < 18 ? min(18.99, max(0, s + 9)) : min(33.99, max(20, s - 7)), o = min(
                6.99,
                max(-3, -p.y)
            ), c = across.lastIndex { $0 <= o }!, t = (o - across[c]) / (across[c + 1] - across[c]), i = Int(k),
            u = k - Double(i)
            func at(_ c: Int) -> Double {
                land[c][i] * (1 - u) + land[c][i + 1] * u
            }
            return 500 + (at(c) * (1 - t) + at(c + 1) * t) / 100
        }
        let line = [SIMD3(-16.17, 0, 511.97), SIMD3(16.17, 0, 511.26)], path = [
            SIMD3(-13.09, -5.27, 512.08),
            SIMD3(17.03, -4.6, 511.41)
        ]
        let pieces = [
            Piece(way: 3, joined: joined, width: 5, id: 1, body: 1, line: line),
            Piece(way: 5, width: 2.5, id: 2, body: 1, line: path, margins: SIMD2(0.2, 0.2))
        ] + (tram ? [Piece(way: 7, width: 2, id: 3, body: 1, line: line.map { $0 + SIMD3(0, 0, 0.05) })] : [])
        return try mesh(try index(pieces, [Body(line: line, left: 2.95, right: 6.07)]), isLong: false, height)
    }
    /// The slab is lower than the road on it, so the land covers it sooner, and it is drawn over that sooner: the road must be, too, or bare concrete lies on it (it did for the first 6 m of this one). Also where another deck goes on there; and rails on their road.
    @Test func aRoadIsSeenAllAlongItsSlab() throws {
        for joined in [0, 1, 2, 3] as [UInt8] {
            let top = Self.seen(try Self.merkurstrasse(joined: joined))
            for x in stride(from: -16.1, through: 16.1, by: 0.4) { for y in [-2.2, 0.01, 2.2] { #expect(
                top(x, y) == 3,
                "\(joined): \(String(describing: top(x, y))) at \(x), \(y)"
            ) } }
            if joined ==
                0 { for x in [-18.5, 18.5] { #expect(top(x, 0.01) == 3, "the road goes on on the land at \(x)") } }
        }
        let rails = Self.seen(try Self.merkurstrasse(tram: true))
        for x in stride(from: -16.1, through: 16.1, by: 0.4) { #expect(
            rails(x, 0.01) == 7,
            "\(String(describing: rails(x, 0.01))) at \(x)"
        ) }
    }
    /// The lines along a road's edges end where its bridge does, or they would run into the crossroads behind it: the ground has its own. Where a wall holds the road they go on with that.
    @Test func aRoadsLinesEndWithItsBridge() throws {
        for isHeld in [false, true] {
            let road = Self.layer(
                try Self
                    .mesh(try Self.index([Self.across])) {
                        Self.valley($0) + (isHeld && abs($0.x) > 58 && abs($0.y) > 3 ? -1.5 : 0.5)
                    },
                .laid
            ).filter { $0.v.tone == 3 | BridgeMesh.laid && abs($0.p.y) > 3 }
            let there = road.map { (s: abs($0.p.x) - 60, line: 1 - Double($0.v.nx) / 127) }, last = isHeld ? 4.0 : 0
            #expect(
                there.contains { $0.s > last + 1 } && there
                    .allSatisfy {
                        $0.s < last - 0.9 || $0.s < 0.1 ? $0.line == 1 : $0.s > last + 1.4 ? $0.line < 0.01 : true
                    },
                "\(isHeld): \(there)"
            )
        }
    }
    /// What a slab lays on the land beyond its own short wall lies on that, and does not hang over it as high as the deck.
    @Test func aSlabsRimComesDownBehindItsWall() throws {
        let line = [SIMD3(-60.0, 0, 540), SIMD3(60, 0, 540)], path = line.map { $0 + SIMD3(0, 4.5, 0) },
            road = line.map { $0 - SIMD3(
                0,
                2,
                0
            ) }
        let land = { (p: SIMD2<Double>) in Self.valley(p) - (abs(p.x) > 58 && abs(p.y) > 3 ? 1.5 : 0) }
        let m = try Self.mesh(
            try Self.index([
                Piece(way: 3, width: 7, id: 1, body: 1, line: road),
                Piece(way: 5, width: 2.5, id: 2, body: 1, line: path)
            ], [Body(line: line, left: 6, right: 6)]),
            land
        )
        let rim = Self.layer(m, .laid)
            .filter { [5, BridgeMesh.body].contains($0.v.tone & 15) && $0.p.y > 5 && abs($0.p.x) > 62.9 }
        #expect(
            !rim.isEmpty && rim.allSatisfy { $0.p.z - land(SIMD2($0.p.x, $0.p.y)) < 0.2 },
            "\(rim.map { ($0.p, $0.v.tone) })"
        )
    }

    // MARK: Joints

    /// The heights of all that is drawn looking up over a place, metres round `middle`.
    static func tops(_ m: BridgeMesh, _ layer: BridgeMesh.Layer = .solid, withSlabs: Bool = false,
                     run: Int = 0) -> (Double, Double) -> [Double]
    {
        let most = BridgeMesh.body + (withSlabs ? 1 : 0), c = corners(m),
            part = run < m.runs.count ? m.runs[run][layer.rawValue] : 0 ..< 0, all = stride(
                from: part.lowerBound,
                to: part.upperBound,
                by: 3
            ).map { i in (0 ..< 3).map { c[Int(m.indices[i + $0])] } }
            .filter { $0.allSatisfy { $0.v.nz > 60 && $0.v.tone & 15 < most } }.map { $0.map(\.p) }
        return { x, y in
            all.compactMap { t in
                let a = t[0], u = t[1] - a, v = t[2] - a, d = u.x * v.y - u.y * v.x
                guard abs(d) > 1e-6 else { return nil }
                let s = ((x - a.x) * v.y - (y - a.y) * v.x) / d, r = (u.x * (y - a.y) - u.y * (x - a.x)) / d
                return s >= 0 && r >= 0 && s + r <= 1 ? a.z + u.z * s + v.z * r : nil
            }
        }
    }
    static func road(_ line: [SIMD3<Double>], _ joined: UInt8, _ width: Double = 8, id: UInt32) -> Piece {
        Piece(
            way: 3,
            joined: joined,
            width: width,
            id: id,
            line: line
        )
    }
    static func top(_ pieces: [Piece]) throws -> (Double, Double) -> [Double] {
        tops(try mesh(try index(pieces)) { _ in
            510
        })
    }

    /// A ramp that comes to a road's side opens into it: its sides are led round, and it neither lies across that road nor stands beside it with a step.
    @Test(arguments: [0.0, 5, -4]) func aRampOpensIntoTheRoad(past: Double) throws {
        let through = Self.road([SIMD3(-60, 0, 540), SIMD3(60, 0, 540)], 0, id: 1), ramp = Self.road(
            [SIMD3(0, -60, 541), SIMD3(0, past, 540.2)],
            2,
            6,
            id: 2
        ), top = try Self.top([through, ramp])
        for x in [-4.1, 4.1] { #expect(!top(x, -5).isEmpty, "the corner at \(x)") }
        #expect(top(9, -5).isEmpty)
        for x in stride(from: -3.0, through: 3, by: 0.5) {
            for y in stride(from: -2.9, to: 4, by: 0.5) { #expect(
                top(x, y).count == 1,
                "it lies on the road at \(x), \(y)"
            ) }
            var last = try #require(top(x, -20).max())
            for y in stride(from: -19.8, to: 0, by: 0.2) { let h = try #require(
                top(x, y).max(),
                "a hole at \(x), \(y)"
            ); #expect(abs(h - last) < 0.1, "a step at \(x), \(y)"); last = h }
        }
    }

    /// A ramp that comes to a road with a wide pavement goes over that up to the road, a little above it, and is as wide there as before it; far away, where there is no ramp, the pavement stays.
    @Test(arguments: [0.4, 1.8, 7.4]) func aRampCrossesThePavement(rim: Double) throws {
        var through = Piece(way: 4, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)])
        through.margins = SIMD2(0.4, rim)
        let m = try Self.mesh(try Self.index([
            through,
            Self.road([SIMD3(0, -60, 541), SIMD3(0, 0, 540.2)], 2, 6, id: 2)
        ])) { _ in 510 }, top = Self.tops(m), ramp = Self.corners(m).filter { $0.v.tone == 3 && $0.v.nz > 60 }
        // (up to the road's edge, 4 m from its middle, and no further than over the line along it)
        let far = try #require(ramp.map(\.p.y).max())
        #expect(far > -3.6 && far < -2, "it goes on to \(far)")
        for x in stride(from: -2.5, through: 2.5, by: 0.5) {
            var last = try #require(top(x, -20).max())
            for y in stride(from: -19.8, to: 0, by: 0.2) { let h = try #require(
                top(x, y).max(),
                "a hole at \(x), \(y)"
            ); #expect(abs(h - last) < 0.1, "a step at \(x), \(y)"); last = h }
        }
        // It is above the pavement all over that: at one height the two would flicker.
        for y in stride(from: -3.9 - rim, to: -4, by: 0.25) {
            for x in [-2.0, 0, 2] { let h = top(x, y).sorted(); #expect(
                h.count > 1 && h.last! - h[0] > 0.03,
                "\(h) at \(x), \(y)"
            ) }
        }
        #expect(top(20, -3.8 - rim).count == 1)
    }

    /// Where a road comes over a pavement its sides are led round at the road: at the pavement's edge the parapet goes on up to them. (Where there is hardly a pavement it leaves room for the round.)
    @Test(arguments: [0.4, 1.8, 7.4]) func aParapetGoesOnUpToARamp(rim: Double) throws {
        var through = Piece(way: 4, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)])
        through.margins = SIMD2(0.4, rim)
        let m = try Self.mesh(try Self.index([
            through,
            Self.road([SIMD3(0, -60, 541), SIMD3(0, 0, 540.2)], 2, 6, id: 2)
        ])) { _ in 510 }
        let wall = Self.corners(m)
            .filter { $0.v.tone == BridgeMesh.fence && $0.p.y < -3 && abs($0.p.y + 4 + rim) < 0.5 }.map(\.p.x)
        // (the ramp is 3.45 m wide to both sides)
        for side in [-1.0, 1] {
            let from = try #require(wall.filter { $0 * side > 0 }.map { $0 * side }.min(), "no parapet at \(side)")
            #expect(rim < 1 ? from > 7 : from > 4 && from < 5.5, "it begins \(from) m from the ramp's middle")
        }
    }

    /// A short deck with wide pavements that comes over a pavement to a road is all mouth but for its last metres: it still rests on its abutment, and nobody falls off it before it comes to that pavement.
    @Test func aShortDeckKeepsItsParapets() throws {
        var through = Piece(way: 4, width: 5.8, line: [SIMD3(0, -60, 540), SIMD3(0, 60, 540)]), short = Piece(
            way: 3,
            joined: 2,
            width: 5,
            id: 2,
            line: [SIMD3(-14, 0, 540.4), SIMD3(0, 0, 540.4)]
        )
        (through.margins, short.margins) = (SIMD2(4.4, 0.4), SIMD2(5.6, 6.9))
        // (the long ones are in a mesh of their own)
        let all = Self
            .corners(try Self.mesh(try Self.index([through, short]), isLong: false) { $0.x < -13.5 ? 540.1 : 534 })
        for side in [-1.0, 1] {
            // (that pavement's edge is 7.3 m from the road's middle)
            let wall = all.filter { $0.v.tone == BridgeMesh.fence && $0.p.y * side > 8 && $0.p.x < -7.5 }.map(\.p.x)
            #expect(wall.contains { $0 < -12.9 } && wall.contains { $0 > -9 }, "\(side): \(wall)")
            // (it stands 12 cm inside the deck's edges, which are 8.1 and 9.4 m from its middle)
            #expect(
                all.contains { $0.v.tone == BridgeMesh.body && $0.p.x < -13 && $0.p.y * side > 7.9 && $0.p.z < 533 },
                "no abutment at \(side)"
            )
        }
    }

    /// A road between wide pavements comes to another one's side: the lines along it bend with its sides, each as wide as before. (They were drawn across faces that got wider there, and ended in teeth.)
    @Test(arguments: [(5.6, 6.9), (2, 2), (0.4, 7)]) func aRoadsLinesBendIntoTheNext(
        left: Double,
        right: Double
    ) throws {
        var through = Piece(way: 4, width: 5.8, line: [SIMD3(0, -60, 540), SIMD3(0, 60, 540)]), side = Piece(
            way: 3,
            joined: 2,
            width: 5,
            id: 2,
            line: [SIMD3(-60, 0, 540.4), SIMD3(0, 0, 540.4)]
        )
        (through.margins, side.margins) = (SIMD2(4.4, 0.4), SIMD2(left, right))
        let m = try Self.mesh(try Self.index([through, side])) { _ in 510 }, top = Self.layer(m, .solid)
        var n = 0, far = 0.0
        for t in stride(from: 0, to: top.count, by: 3) {
            let c = top[t ..< t + 3].map { $0 }, b = c.map { Double($0.v.beside) / 100 },
                edge = Double(c[0].v.edge) / 100, low = b.min()!, high = b.max()!
            guard c.allSatisfy({ $0.v.tone == 3 && $0.v.nz > 60 }),
                  low < edge - 0.05 && high > edge + 0.05 || low < -edge - 0.05 && high > 0.05 - edge else { continue }
            let u = c[1].p - c[0].p, w = c[2].p - c[0].p, d = u.x * w.y - u.y * w.x
            guard abs(d) > 0.02 else { continue }
            let g = SIMD2((b[1] - b[0]) * w.y - (b[2] - b[0]) * u.y, (b[2] - b[0]) * u.x - (b[1] - b[0]) * w.x) / d,
                l = simd_length(g)
            n += 1
            far = max(far, c.map(\.p.x).max()!)
            #expect(l > 0.85 && l < 1.25, "a line \(1 / l) times as wide at \(c[0].p)")
        }
        // (up to that one's own line, 2.9 m from its middle)
        #expect(n > 20 && far > -3.5, "\(n), \(far)")
        // That one's line goes on up to the road's own corner, 7 m from its middle, though the pavement's is further away: nothing lies on it there.
        let tops = Self.tops(m)
        if min(left, right) > 5 { for y in stride(from: 8.5, to: 11, by: 0.25) { for side in [-1.0, 1] { #expect(
            tops(-2.9, y * side).count == 1,
            "the line is covered at \(y * side)"
        ) } } }
    }

    /// A tunnel's mouth is where its file has it, also on land so coarse that the wall round it is as gentle as a bank: the road ends right at its front, parallel to that however askew it stands, whichever way it runs and in a bend, and none of it goes up the hill.
    /// - Parameters:
    ///   - way: which way the bridge runs, how askew the front stands (both in radians), and how much the way bends over its last 30 m (per metre)
    ///   - off: metres the land may be off
    @Test(
        arguments: [(0, 0, 0), (0, 0.3, 0), (0, -0.5, 0), (Double.pi / 2, 0, 0), (Double.pi / 2, 0.3, 0),
                    (0.6, -0.3, 0),
                    (
                        0,
                        0,
                        0.0125
                    ), (-1.2, 0.3, -0.0125)] as [(Double, Double, Double)],
        [0.4, 1.6]
    )
    func aRoadEndsAtATunnelsFrontOnAnyLand(way: (run: Double, askew: Double, bend: Double), off: Double) throws {
        /// So many metres from the bridge's middle, and which way it runs there. (Its other half is the same, turned round.)
        func along(_ s: Double) -> (p: SIMD2<Double>, turn: Double) {
            let a = max(0, s - 30) * way.bend, q = a == 0 ? SIMD2(s, 0) : SIMD2(
                30 + sin(a) / way.bend,
                (1 - cos(a)) / way.bend
            )
            return (
                SIMD2(q.x * cos(way.run) - q.y * sin(way.run), q.x * sin(way.run) + q.y * cos(way.run)),
                way.run + a
            )
        }
        let front = along(64), turn = front.turn + way.askew, inward = SIMD2(cos(turn), sin(turn)), beside = SIMD2(
            -inward.y,
            inward.x
        ), middle = SIMD2(cos(way.run), sin(way.run))
        let fronts = [-1.0, 1].map { e -> TunnelTests.Front in
            // (its inward direction, as the file counts it)
            let p = Self.frame.place(front.p * e), go = inward * e,
                deg = (atan2(-go.x, go.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            return TunnelTests.Front(
                lat: p.latitude,
                lon: p.longitude,
                sea: 540,
                turn: deg,
                wings: [],
                holes: [TunnelTests.Hole(
                    kind: 3,
                    wide: 9,
                    high: 5,
                    tracks: [],
                    before: SIMD3(-8 * go.x, -8 * go.y, 0),
                    line: [SIMD3(0, 0, 0), SIMD3(20 * go.x, 20 * go.y, 0.2)]
                )]
            )
        }
        let tunnels = TunnelIndex(try #require(TunnelFile(try TunnelTests.file(fronts))))
        /// Metres past the front at that end, and to its side there.
        func past(_ p: SIMD2<Double>) -> (e: Double, s: Double, x: Double) {
            let e = simd_dot(p, middle) < 0 ? -1.0 : 1,
                v = p * e - front.p; return (
                    e,
                    simd_dot(v, inward),
                    simd_dot(v, beside)
                )
        }
        // (on fine land a wall of 8 m half a metre behind it; on coarse land one that is spread over 6 m, and higher than a house where the front stands)
        func land(_ p: SIMD2<Double>) -> Double {
            let s = past(p)
                .s; return s < -7 ? 510 : 540 + (off < 1 ? (s > 0.5 ? 8 : 0) : min(
                    8,
                    max(0, s + 4) * 1.4
                ))
        }
        let half = stride(from: 0.0, through: 60, by: 3).map { along($0).p },
            line = half.dropFirst().reversed().map { SIMD3(
                -$0.x,
                -$0.y,
                540.5
            ) } + half.map { SIMD3($0.x, $0.y, 540.5) }
        let laid = Self.layer(
            try Self.mesh(try Self.index([Piece(way: 3, line: line)]), tunnels: tunnels, off: off, land),
            .laid
        ).filter { $0.v.tone == 3 + BridgeMesh.laid }.map { (at: past(SIMD2($0.p.x, $0.p.y)), z: $0.p.z) }
        for e in [-1.0, 1] {
            let side = laid.filter { $0.at.e == e }
            #expect(!side.isEmpty && side.allSatisfy { $0.at.s < 0.06 }, "it goes on past the front")
            #expect(
                side.allSatisfy { $0.z < (way.askew == 0 ? 542.2 : 542.8) },
                "it goes up to \(side.map(\.z).max() ?? 0)"
            )
            // (at both its edges, 4.4 m from its middle, and in that)
            for x in [-4.4, 0, 4.4] { #expect(
                side.contains { abs($0.at.x - x / cos(way.askew)) < 0.3 && $0.at.s > -0.15 },
                "it ends before the front at \(x)"
            ) }
        }
    }

    /// A front that stands askew right at a deck's end, a little before it on one side of the road and behind it on the other: there the road goes up to it, on that whole side.
    @Test(arguments: [0.4, 1.6]) func aRoadGoesUpToAFrontAcrossItsDecksEnd(off: Double) throws {
        let askew = 0.4, p = Self.frame.place(SIMD2(60, 0)), go = SIMD2(cos(askew), sin(askew)), deg = (atan2(
            -go.x,
            go.y
        ) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        let hole = TunnelTests.Hole(
            kind: 3,
            wide: 12,
            high: 5,
            tracks: [],
            before: SIMD3(-8 * go.x, -8 * go.y, 0),
            line: [SIMD3(0, 0, 0), SIMD3(20 * go.x, 20 * go.y, 0.2)]
        ), front = TunnelTests.Front(lat: p.latitude, lon: p.longitude, sea: 540, turn: deg, wings: [], holes: [hole])
        let tunnels = TunnelIndex(try #require(TunnelFile(try TunnelTests.file([front])))),
            land = { (p: SIMD2<Double>) -> Double in simd_dot(
                p - SIMD2(60, 0),
                go
            ) > 0.5 ? 548 : p.x > 52 ? 540 : 510 }
        let laid = Self.layer(try Self.mesh(try Self.index([Self.across]), tunnels: tunnels, off: off, land), .laid)
            .filter { $0.v.tone == 3 + BridgeMesh.laid && $0.p.x > 0 }.map(\.p)
        #expect(laid.allSatisfy { simd_dot(SIMD2($0.x, $0.y) - SIMD2(60, 0), go) < 0.06 }, "it goes on past the front")
        // (4.4 m to the south of its middle the front is 1.9 m behind the deck's end; in its middle it is there)
        #expect(
            laid.contains { $0.y < -4.3 && $0.x > 61.7 } && laid
                .contains { abs($0.y) < 0.2 && $0.x > 59.9 && $0.x < 60.1 },
            "\(laid.map(\.x).max() ?? 0)"
        )
    }

    /// Of a front with several tubes, or of two behind each other, a way ends at the one it goes into: a track not at a road's beside it, nor a road at a track's.
    @Test(arguments: [3, 0] as [UInt8]) func aWayEndsAtATubeOfItsKind(way: UInt8) throws {
        func front(_ e: Double, _ x: Double, _ holes: [(kind: UInt8, y: Double)]) -> TunnelTests.Front {
            let p = Self.frame.place(SIMD2(x * e, 0))
            return TunnelTests.Front(
                lat: p.latitude,
                lon: p.longitude,
                sea: 540,
                turn: e > 0 ? 270 : 90,
                wings: [],
                holes: holes.map { h in
                    TunnelTests.Hole(
                        kind: h.kind,
                        wide: 8,
                        high: 5,
                        tracks: h.kind == 0 ? [0] : [],
                        before: SIMD3(-8 * e, h.y, 0),
                        line: [SIMD3(0, h.y, 0), SIMD3(20 * e, h.y, 0.2)]
                    )
                }
            )
        }
        // (one of the other kind 2.5 m beside the way's middle, 3 m sooner; its own right in it, with another one 10 m beside that)
        let fronts = [-1.0, 1].flatMap { e in [front(e, 63, [(3 - way, 2.5)]), front(e, 66, [(way, 10), (way, 0)])] },
            tunnels = TunnelIndex(try #require(TunnelFile(try TunnelTests.file(fronts))))
        let laid = Self.layer(
            try Self
                .mesh(try Self.index([Piece(way: way, line: Self.across.line)]), tunnels: tunnels, off: 0.4,
                      Self.valley),
            .laid
        ).filter { $0.v.tone == way + BridgeMesh.laid }.map(\.p.x)
        #expect(
            abs((laid.max() ?? 0) - 66) < 0.1 && abs((laid.min() ?? 0) + 66) < 0.1,
            "\(laid.min() ?? 0)…\(laid.max() ?? 0) m"
        )
    }

    /// Where the land covers a deck's last metres already the road lies on that, up to a front that stands there before the deck's own end, and no further.
    @Test(arguments: [0.4, 1.6]) func aRoadOnTheLandEndsAtAFrontBeforeTheDecksEnd(off: Double) throws {
        let tunnels = TunnelIndex(try #require(TunnelFile(try TunnelTests.file([-1.0, 1].map { Self.front(
            $0,
            SIMD3(-5, 0, 0)
        ) }))))
        let deck = Piece(way: 3, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)]),
            land = { (p: SIMD2<Double>) -> Double in abs(p.x) > 50 ? 540.9 : 510 }
        func laid(_ tunnels: TunnelIndex?) throws -> [SIMD3<Double>] {
            Self.layer(
                try Self.mesh(try Self.index([deck]), tunnels: tunnels, off: off, land),
                .laid
            ).filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p)
        }
        #expect(try laid(nil).contains { $0.x > 68 }, "without one it goes on")
        for e in [-1.0, 1] {
            let side = try laid(tunnels).filter { $0.x * e > 0 }, x = side.map { $0.x * e }
            #expect(abs((x.max() ?? 0) - 55) < 0.1 && (x.min() ?? 60) < 53, "from \(x.min() ?? 0) to \(x.max() ?? 0) m")
            #expect(side.filter { $0.x * e > 50.5 }.allSatisfy { abs($0.z - 540.95) < 0.05 }, "on the land")
        }
    }

    /// A bank a metre and more over a deck's last metres, though that has come up by its 60 cm: on coarse land, where nobody can tell it from a wall, the road goes on as far as the deck does, not less far than on fine land.
    @Test(arguments: [0.4, 1.6]) func aBankOnCoarseLandCoversTheWholeDeck(off: Double) throws {
        let deck = Piece(way: 3, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)]),
            land = { (p: SIMD2<Double>) -> Double in let s = abs(p.x) - 53; return s < 0 ? 510 : 540 + min(
                2,
                s * 0.5
            ) }
        let x = Self.layer(try Self.mesh(try Self.index([deck]), off: off, land), .laid)
            .filter { $0.v.tone == 3 + BridgeMesh.laid }.map(\.p.x)
        for e in [-1.0, 1] { #expect(
            (x.map { $0 * e }.max() ?? 0) > (off < 1 ? 68 : 59.9),
            "it ends at \(x.map { $0 * e }.max() ?? 0) m"
        ) }
    }

    /// Behind its end a wide pavement fades from its outer edge on, within 3 m, and the road beside it goes on: the ground's picture has no pavement there. One held by a wall over fallen land stays.
    @Test func aPavementEndsSoonerThanItsRoad() throws {
        var p = Piece(way: 3, width: 6, line: [SIMD3(-60, 0, 540), SIMD3(60, 0, 540)])
        p.margins = SIMD2(6, 0.4)
        let laid = Self.layer(try Self.mesh(try Self.index([p]), Self.valley), .laid)
            .filter { $0.v.tone == 3 + BridgeMesh.laid && $0.p.x > 62.9 && $0.p.x < 63.1 }
        // (the pavement is on the north side, to 9 m; the rim on the other to 3.4 m)
        #expect(
            laid.contains { $0.p.y > 8.8 } && laid.filter { $0.p.y > 8.8 }.allSatisfy { $0.v.high == 0 },
            "it is still there at its outer edge"
        )
        #expect(
            laid.filter { $0.p.y < 3.4 }.allSatisfy { $0.v.high > 95 } && laid.contains { $0.p.y < -3.3 },
            "the road ends with it"
        )
    }

    /// Nobody falls off a deck onto another one's slab that lies beside it: no parapet stands between the two, also where the road on that one is further away.
    @Test func noParapetStandsAtAnothersSlab() throws {
        let slab = [SIMD3(0.0, 0, 540), SIMD3(60, 0, 540)], other = Self.road(
            [SIMD3(-60, 9, 540), SIMD3(60, 9, 540)],
            0,
            5,
            id: 2
        )
        let m = try Self.mesh(try Self.index(
            [Piece(way: 3, id: 1, body: 1, line: slab), other],
            [Body(line: slab, left: 8, right: 8)]
        )) { _ in 510 }
        let wall = Self.corners(m).filter { $0.v.tone == BridgeMesh.fence }.map(\.p)
        // (its edges are 6.1 and 11.9 m to the north of the slab's middle, that one's 8 m)
        func isThere(_ x: ClosedRange<Double>,
                     _ y: Double) -> Bool
        {
            wall.contains { x.contains($0.x) && abs($0.y - y) < 0.5 }
        }
        #expect(!isThere(3 ... 57, 6.1) && !isThere(3 ... 57, 8))
        #expect(isThere(-50 ... -1, 6.1) && isThere(-61 ... 61, 11.9) && isThere(0 ... 60, -8))
    }

    /// … But where that slab lies lower than one may fall onto the land, one does.
    @Test(arguments: [(539.7, false), (539.3, true)]) func aParapetStandsOverALowerSlab(
        high: Double,
        stands: Bool
    ) throws {
        let slab = [SIMD3(0.0, 0, high), SIMD3(60, 0, high)], other = Self.road(
            [SIMD3(-60, 9, 540), SIMD3(60, 9, 540)],
            0,
            5,
            id: 2
        )
        let m = try Self.mesh(try Self.index(
            [Piece(way: 3, id: 1, body: 1, line: slab), other],
            [Body(line: slab, left: 8, right: 8)]
        )) { _ in 510 }
        // (the slab's top is a quarter of a metre lower than its line)
        #expect(Self.isFenced(m, 30, 6.1) == stands)
    }
    /// Whether a parapet that runs from west to east stands at a place.
    private static func isFenced(_ m: BridgeMesh, _ x: Double, _ y: Double) -> Bool {
        let near = layer(m, .near)
        return stride(from: 0, to: near.count, by: 3).contains { t in
            let c = near[t ..< t + 3], all = c.map(\.p.x)
            return c.allSatisfy { $0.v.tone == BridgeMesh.fence && abs($0.p.y - y) < 0.5 } && all.min()! < x && all
                .max()! > x
        }
    }

    /// … Nor does it fall where that slab ends at the same edge, or before it begins: beyond both there is nothing. (Above an abutment of the Schlachthofbrücke in Basel 10 m of parapet were gone.)
    @Test func aParapetStandsWhereAnothersSlabEnds() throws {
        let road = Self.road([SIMD3(-60, 0, 540), SIMD3(60, 0, 540)], 0, id: 2)
        func mesh(_ line: [SIMD3<Double>], _ half: Double) throws -> BridgeMesh {
            try Self.mesh(try Self.index(
                [Piece(way: 3, id: 1, body: 1, line: line), road],
                [Body(line: line, left: half, right: half)]
            )) { _ in 510 }
        }
        // (the road's edges are 4.4 m from its middle; that slab lies 5 m to the south, and its northern edge is the road's, or so many metres beyond that)
        for more in [0, 0.5, 3] {
            let beside = try mesh([SIMD3(-60, -5, 540), SIMD3(60, -5, 540)], 9.4 + more)
            #expect(
                Self
                    .isFenced(beside, 0, 4.4) == (more < 1) && (more < 1 || Self.isFenced(beside, 0, 4.4 + more)) &&
                    !Self.isFenced(
                        beside,
                        0,
                        -4.4
                    ),
                "\(more) m"
            )
        }
        // (that of a twin, 60 cm beyond the road's northern edge: one falls between the two)
        #expect(Self.isFenced(try mesh([SIMD3(-60, 14, 540), SIMD3(60, 14, 540)], 9), 0, 4.4))
        // (one that ends 4 m sooner, its own road further to the south: so much is no parapet by itself, but this is the rest of one)
        let sooner = try mesh([SIMD3(-60, -12, 540), SIMD3(56, -12, 540)], 13)
        #expect(Self.isFenced(sooner, 58, -4.4) && !Self.isFenced(sooner, 50, -4.4))
        // (one that gets 11 m wider within two: it reaches the road from there on, not before)
        let jump = [SIMD3(-60.0, -12, 540), SIMD3(0, -12, 540), SIMD3(2, -12, 540), SIMD3(60, -12, 540)]
        let wider = try Self.mesh(try Self.index(
            [Piece(way: 3, id: 1, body: 1, line: jump), road],
            [Body(line: jump, left: 5, right: 5, lefts: [5, 5, 16, 16])]
        )) { _ in 510 }
        #expect(Self.isFenced(wider, -8, -4.4) && Self.isFenced(wider, -3, -4.4) && !Self.isFenced(wider, 8, -4.4))
        // (one that begins on the road and goes off to the south, 9 m wide to both sides)
        let off = try mesh([SIMD3(0, -2, 540), SIMD3(0, -60, 540)], 9)
        #expect(Self.isFenced(off, 0, 4.4) && Self.isFenced(off, -40, -4.4) && !Self.isFenced(off, 0, -4.4) && !Self
            .isFenced(
                off,
                7.5,
                -4.4
            ))
    }

    /// Beside its road a slab's top lies lower than a deck that goes on from it, whose pavement is as wide there: that comes down to it, and ends in no step; also where the slab climbs from there.
    @Test(arguments: [false, true], [0.0, 0.1]) func aPavementComesDownToTheSlab(isTurned: Bool, climb: Double) throws {
        let far = SIMD3(60, 0, 540 + 60 * climb), near = SIMD3(0.0, 0, 540), line = isTurned ? [far, near] : [
            near,
            far
        ],
            joined: UInt8 = isTurned ? 2 : 1
        let m = try Self.mesh(try Self.index(
            [Piece(way: 3, joined: joined, id: 1, body: 1, line: line), Self.road(
                [SIMD3(-60, 0, 540), SIMD3(0, 0, 540)],
                2,
                id: 2
            )],
            [Body(joined: joined, line: line, left: 8, right: 8)]
        )) { _ in 510 }, top = Self.tops(m, withSlabs: true)
        for y in [-7.0, -5, 5, 7] {
            var last = try #require(top(-1, y).max())
            #expect(
                abs(last - 539.95) < 0.04 && abs((top(3, y).max() ?? 0) - 539.75 - 3 * climb) < 0.04,
                "\(last), \(top(3, y))"
            )
            for x in stride(from: -0.9, through: 3, by: 0.1) { let h = try #require(
                top(x, y).max(),
                "a hole at \(x), \(y)"
            ); #expect(abs(h - last) < 0.06, "a step of \(h - last) m at \(x), \(y)"); last = h }
        }
    }

    /// Where the lines along a road's edges are drawn on a deck, metres to the north of the x axis, at each corner of its top: from how far that is beside the middle of the road, and how far the road reaches there.
    private static func lines(_ m: BridgeMesh, _ tone: UInt8, isTurned: Bool = false) -> [(
        x: Double,
        y: Double,
        line: SIMD2<Double>
    )] {
        corners(m).filter { $0.v.tone == tone && $0.v.nz > 60 }.map { c in
            // (its right is the south; of one that runs the other way the north)
            let right = isTurned ? c.p.y : -c.p.y, off = right - Double(c.v.beside) / 100,
                wide = Double(c.v.edge) / 100,
                a = SIMD2(
                    off - wide,
                    off + wide
                )
            return (c.p.x, c.p.y, isTurned ? a : SIMD2(-a.y, -a.x))
        }
    }
    /// A deck with a wide pavement beside its road goes on in one without: the pavement ends within some metres, and the road stays where it is and as wide as it is.
    @Test(arguments: [false, true]) func aRoadGoesOnBesideAPavement(isTurned: Bool) throws {
        let plain = Self.road([SIMD3(-60, 0, 540), SIMD3(0, 0, 540)], 2, 6.6, id: 1)
        var wide = Piece(
            way: 4,
            joined: isTurned ? 2 : 1,
            width: 6.6,
            id: 2,
            line: isTurned ? [SIMD3(60, 0, 540), SIMD3(0, 0, 540)] : [SIMD3(0, 0, 540), SIMD3(60, 0, 540)]
        )
        // (4.6 m on the north side, 2.9 m on the south side)
        wide.margins = isTurned ? SIMD2(2.9, 4.6) : SIMD2(4.6, 2.9)
        let m = try Self.mesh(try Self.index([plain, wide])) { _ in 510 }, one = Self.lines(m, 3), other = Self.lines(
            m,
            4,
            isTurned: isTurned
        )
        for c in one + other { #expect(
            abs(c.line.x + 3.3) < 0.06 && abs(c.line.y - 3.3) < 0.06,
            "the road is from \(c.line.x) to \(c.line.y) at \(c.x)"
        ) }
        // Their edges meet halfway, and are their own further on.
        for all in [one, other] {
            let there = all.filter { abs($0.x) < 0.2 }.map(\.y), left = try #require(there.max()),
                right = try #require(there.min())
            #expect(abs(left - 5.8) < 0.1 && abs(right + 4.95) < 0.1, "\(there)")
        }
        #expect(one.filter { $0.x < -8 }.allSatisfy { abs($0.y) < 3.8 } && other.contains { $0.x > 50 && $0.y > 7.8 })
    }
    /// A road on a slab stays on that where a wider deck goes on: it does not hang over its edge, with the parapet standing in the road. (The wider one comes to the slab's edges, and to the road's.)
    @Test func aRoadStaysOnItsSlab() throws {
        let road = Piece(way: 3, joined: 2, width: 8, id: 1, body: 1, line: [SIMD3(-60, 0, 540), SIMD3(0, 0, 540)])
        var wide = Piece(way: 4, joined: 1, width: 6.6, id: 2, line: [SIMD3(0, 0, 540), SIMD3(60, 0, 540)])
        wide.margins = SIMD2(4.6, 2.9)
        let m = try Self.mesh(try Self.index(
            [road, wide],
            [Body(joined: 2, line: road.line, left: 4.45, right: 4.45)]
        )) { _ in 510 }, on = Self.lines(m, 3), next = Self.lines(m, 4)
        #expect(
            !on.isEmpty && on.allSatisfy { abs($0.y) < 4.35 && abs($0.line.x + 4) < 0.06 && abs($0.line.y - 4) < 0.06 },
            "\(on)"
        )
        let there = next.filter { abs($0.x) < 0.2 }
        #expect(
            !there.isEmpty && there
                .allSatisfy { abs($0.y) < 4.5 && abs($0.line.x + 4) < 0.06 && abs($0.line.y - 4) < 0.06 } && there
                .contains { $0.y > 4.05 },
            "\(there)"
        )
        #expect(next.contains { $0.x > 50 && $0.y > 7.8 && abs($0.line.y - 3.3) < 0.06 })
    }

    /// A road's rim gets as wide as the slab it comes to, but not where a third road comes to their joint: that one would end at the rim, with a pavement between it and the road.
    @Test(arguments: [false, true]) func aRimLeavesRoomForAThirdRoad(isThere: Bool) throws {
        let road = Piece(way: 3, joined: 1, id: 1, body: 1, line: [SIMD3(0, 0, 540), SIMD3(60, 0, 540)]), next = Piece(
            way: 4,
            joined: 2,
            id: 2,
            line: [SIMD3(-60, 0, 540), SIMD3(0, 0, 540)]
        )
        let third = Self.road([SIMD3(-40, -30, 540), SIMD3(0, 0, 540)], 2, 5, id: 3), m = try Self.mesh(try Self.index(
            [road, next] + (isThere ? [third] : []),
            [Body(joined: 1, line: road.line, left: 4.45, right: 11)]
        )) { _ in 510 }
        let there = Self.lines(m, 4).filter { abs($0.x) < 0.2 }.map(\.y), south = try #require(there.min())
        #expect(isThere ? south > -4.6 : abs(south + 11) < 0.1, "\(there)")
        guard isThere else { return }
        let top = Self.tops(m)
        for s in stride(from: 0.0, through: 45, by: 0.5) { #expect(
            !top(-s * 0.8, -s * 0.6).isEmpty,
            "a hole \(s) m before its end"
        ) }
    }
    /// Two roads on one slab, and a third one with a wide pavement comes to both: the one beside goes on to where they meet, instead of turning off to that one's pavement.
    @Test func aSlabsRoadEndsOnItsSlab() throws {
        let road = Piece(way: 3, joined: 1, id: 1, body: 1, line: [SIMD3(0, 0, 540), SIMD3(60, 0, 540)]),
            beside = Piece(
                way: 2,
                joined: 1,
                width: 5,
                id: 3,
                body: 1,
                line: [SIMD3(0, 0, 540), SIMD3(3, -5, 540), SIMD3(10, -8, 540), SIMD3(60, -8, 540)]
            )
        var wide = Piece(way: 4, joined: 2, id: 2, line: [SIMD3(-60, 0, 540), SIMD3(0, 0, 540)])
        wide.margins = SIMD2(0.4, 7.4)
        let m = try Self.mesh(try Self.index(
            [road, wide, beside],
            [Body(joined: 1, line: road.line, left: 4.45, right: 11.4)]
        )) { _ in 510 }, its = Self.corners(m).filter { $0.v.tone == 2 && $0.v.nz > 60 }
        #expect(!its.isEmpty && its.allSatisfy { $0.p.x > -2.7 && ($0.p.y > -5 || $0.p.x > 0) }, "\(its.map(\.p))")
        // (its two corners there are half its width from where the lines meet)
        #expect(its.filter { simd_length(SIMD2($0.p.x, $0.p.y)) < 2.8 }.count > 1)
    }

    /// A short part of a road that is far wider than the rest reaches no further along it than it is long: a ramp that comes to the narrow part beside it goes on to that one's edge.
    @Test(arguments: [-9.0, 9]) func aWidePartEndsWhereItIsCut(x: Double) throws {
        let road = [(-60.0, -2.5, 8.0), (-2.5, 2.5, 20), (2.5, 60, 8)].enumerated().map { n, r in Self.road(
            [SIMD3(r.0, 0, 540), SIMD3(r.1, 0, 540)],
            n == 0 ? 2 : n == 1 ? 3 : 1,
            r.2,
            id: UInt32(n + 1)
        ) }
        let top = try Self.top(road + [Self.road([SIMD3(x, -60, 540.5), SIMD3(x, 0, 540)], 2, 5, id: 4)])
        for y in stride(from: -30.0, through: 0, by: 0.2) { #expect(!top(x, y).isEmpty, "a hole at \(x), \(y)") }
    }

    /// Where the nose between a road along the x axis and a slip road south of it begins and where it ends, and the ways to measure there. All of it from what is drawn, so that it may get longer or shorter.
    struct Nose {
        let top: (Double, Double) -> [Double]
        /// Metres from the road's middle to its edge.
        let own: Double
        /// Where so much is left between the two as when it begins to close, and where nothing is.
        var from = Double.nan, tip = Double.nan
        /// Metres out to where nothing is for the first time.
        func edge(_ x: Double) -> Double {
            stride(from: 1.0, to: 30, by: 0.1).first { top(x, -$0).isEmpty } ?? 30
        }
        /// Metres out to the far edge of what lies furthest out.
        func reach(_ x: Double) -> Double {
            stride(from: 30.0, to: 1, by: -0.1).first { !top(x, -$0).isEmpty } ?? 1
        }
        /// Metres between the two.
        func gap(_ x: Double)
            -> Double
        {
            let far = reach(x); return Double(stride(from: own - 0.3, to: far, by: 0.1).filter { top(
                x,
                -$0
            ).isEmpty }.count) / 10
        }
        init(_ top: @escaping (Double, Double) -> [Double]) throws {
            self.top = top
            own = stride(from: 1.0, to: 30, by: 0.1).first { top(-100, -$0).isEmpty } ?? 30
            let begins = stride(from: -40.0, through: 60, by: 0.25).first { gap($0) <= BridgeJoints.blunt }
            from = try #require(begins)
            let ends = stride(from: from, through: 80, by: 0.25).first { edge($0) > own + 1 }
            tip = try #require(ends)
        }
    }

    /// The hard shoulder of a slip road (5 m here, on its outer side) ends beside the carriageway: with it to the last the lane's middle came to lie past that one's, 5 m from where it was cut off.
    @Test func aHardShoulderEndsBesideTheCarriageway() throws {
        var slip = Self.road(
            [SIMD3(-150, -45, 541.5), SIMD3(-60, -19, 540.6), SIMD3(-12, -12.5, 540.1), SIMD3(-4, -10, 540.05), SIMD3(
                0,
                0,
                540
            )],
            2,
            5,
            id: 3
        )
        slip.margins = SIMD2(0.4, 5)
        let i = try Self.index([
            Self.road([SIMD3(-200, 0, 540), SIMD3(0, 0, 540)], 2, 12, id: 1),
            Self.road([SIMD3(0, 0, 540), SIMD3(200, 0, 540)], 1, 12, id: 2),
            slip
        ]), top = Self.tops(try Self.mesh(i) { _ in 510 })
        let way = try #require(i.led[2]).points.map { p in Self.frame.metres(BridgeFile.place(p)) }
        #expect(way.map(\.x).max()! > 100 && way.allSatisfy { $0.y < -2 }, "\(way)")
        let nose = try Nose(top), end = try #require(way.map(\.x).max())
        var last = Double.infinity
        for x in stride(from: nose.tip + 1, to: end, by: 5) { let e = nose.edge(x); #expect(
            e < last + 0.11,
            "\(e) at \(x)"
        ); last = e }
        // (after its nose it is still wider than a lane without one, 6 m)
        #expect(nose.edge(nose.tip + 1) > nose.own + 6 && nose.edge(end - 1) < nose.own + 0.4)
    }

    /// A slip road that leaves a road and then runs along at its edge in a bend for 200 m is no ramp all the way: nothing of it is missing.
    @Test func whatRunsBesideARoadStaysWhole() throws {
        func at(_ a: Double, _ beside: Double) -> SIMD3<Double> {
            SIMD3(
                sin(a) * (300 - beside),
                cos(a) * (300 - beside) - 300,
                540
            )
        }
        let lane = (0 ... 50).map { k in let s = Double(k) * 5; return at(
            -0.4 + s / 300,
            min(6, s * 0.3) + max(0, s - 220) * 0.3
        ) }
        let top = try Self.top([
            Self.road((0 ... 60).map { at(-0.5 + Double($0) / 60, 0) }, 0, id: 1),
            Self.road(lane, 1, 6, id: 2)
        ])
        for (a, b) in zip(lane, lane.dropFirst()) { for t in [0.1, 0.35, 0.6, 0.85] { let p = a + (b - a) * t; #expect(
            !top(p.x, p.y).isEmpty,
            "a hole at \(p.x), \(p.y)"
        ) } }
    }

    /// A short deck between two roads opens into both of them, though there is no room for two whole rounds.
    @Test func aShortOneOpensAtBothEnds() throws {
        let roads = [-7.0, 7].map { y in Self.road([SIMD3(-60, y, 540), SIMD3(60, y, 540)], 0, id: y < 0 ? 1 : 2) },
            i = try Self.index(roads + [Self.road(
                [SIMD3(0, -7, 540), SIMD3(0, 7, 540)],
                3,
                6,
                id: 3
            )])
        // (short ones are a mesh of their own)
        let both = try [true, false].map { Self.tops(try Self.mesh(i, isLong: $0) { _ in 510 }) }, top = { (
            x: Double,
            y: Double
        ) in both.flatMap { $0(x, y) } }
        for y in [-2.3, 2.3] { for x in [-3.65, 3.65] { #expect(!top(x, y).isEmpty, "the corner at \(x), \(y)") } }
        for y in stride(from: -7.0, through: 7, by: 0.25) { #expect(!top(0.1, y).isEmpty, "a hole at \(y)") }
    }

    /// Both sides of a cut are one line, as long on the one as on the other, also where one of them bends just before it.
    @Test(arguments: [0.0, 1.5, -2.5]) func bothSidesOfACutAreAlike(bend: Double) throws {
        var other = Self.road([SIMD3(0, 0, 540), SIMD3(2.5, bend, 540), SIMD3(50, 30, 540)], 1, 6, id: 2)
        other.way = 4
        let c = Self.corners(try Self.mesh(try Self.index([
            Self.road([SIMD3(-60, 0, 540), SIMD3(0, 0, 540)], 2, id: 1),
            other
        ])) { _ in 510 })
        func near(_ tone: UInt8) -> [SIMD2<Double>] {
            c
                .filter { $0.v.tone == tone && hypot($0.p.x, $0.p.y) < 6.2 && $0.p.z > 539.5 }.map { SIMD2(
                    $0.p.x,
                    $0.p.y
                ) }
        }
        // (the first one has no corners between its cut and 6 m before that)
        let one = near(3).filter { $0.x > -3 }, two = near(4)
        for a in [try #require(one.max { $0.y < $1.y }), try #require(one.min { $0.y < $1.y })] { #expect(
            try #require(two.map { simd_distance($0, a) }.min()) < 0.15,
            "\(a)"
        ) }
    }

    /// Where a road forks and the one way bends off, the other one opens into it with nothing open between the two: in Basel 7 m of it were missing, from that one's edge to its own.
    @Test func aForkIsClosed() throws {
        let from = Self.road([SIMD3(-20, 60, 540), SIMD3(0, 0, 540)], 2, id: 1), bends = Self.road(
            [SIMD3(0, 0, 540), SIMD3(-3, -3, 540), SIMD3(-3.5, -8, 540), SIMD3(-2, -16, 540), SIMD3(3, -31, 540), SIMD3(
                20,
                -80,
                540
            )],
            1,
            6,
            id: 2
        )
        let on = [SIMD2(-0.9, -0.5), SIMD2(11.0, -28), SIMD2(41.0, -100)], top = try Self.top([
            from,
            bends,
            Self.road(on.map { SIMD3($0.x, $0.y, 540) }, 1, id: 3)
        ])
        let a = on[0], d = simd_normalize(on[1] - on[0])
        for x in [-1.5, 0, 1.5] { for s in stride(from: 1.0, through: 29, by: 0.5) { let q = a + d * s + SIMD2(
            d.y,
            -d.x
        ) * x; #expect(!top(q.x, q.y).isEmpty, "a hole at \(s) m, \(x) m to the right") } }
        // (between the two there is nothing any more once they are apart)
        #expect(top(14.3, -50).isEmpty && !top(11, -50).isEmpty && !top(20, -50).isEmpty)
    }

    /// The same for one that ends past the road's other edge, if another deck lies there: as at the Sihlhochstrasse, where it lay over the motorway like a board.
    @Test func aRampThatEndsOnTheNextDeckOpens() throws {
        let road = Self.road([SIMD3(-60, 0, 540), SIMD3(60, 0, 540)], 0, id: 1), next = Self.road(
            [SIMD3(-60, 8.6, 540), SIMD3(4, 8.6, 540)],
            2,
            id: 3
        ), ramp = Self.road([SIMD3(0, -60, 540), SIMD3(0, 7.8, 540)], 2, 6, id: 2)
        let top = try Self.top([road, ramp, next])
        for x in [-4.1, 4.1] { #expect(!top(x, -5).isEmpty, "the corner at \(x)") }
        for y in stride(from: -30.0, through: 7.6, by: 0.25) { #expect(!top(0.1, y).isEmpty, "a hole at \(y)") }
        // (without that one it would hang there: it stays as it is)
        #expect(try Self.top([road, ramp])(4.1, -5).isEmpty)
    }

    /// The line along a road's edge, and its colour up to there, stay 0.45 m from the edge of the deck also where that gets wider on one side only.
    @Test func whatIsPaintedAlongAnEdgeStaysThere() throws {
        let m = try Self.mesh(try Self.index([
            Self.road([SIMD3(-60, 3, 540), SIMD3(0, 3, 540)], 2, 4, id: 1),
            Self.road([SIMD3(0, 0, 540), SIMD3(60, 0, 540)], 1, 12, id: 3)
        ])) { _ in 510 }, c = Self.corners(m)
        var seen = 0
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let v = (0 ..< 3).map { c[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.v.tone == 3 && $0.v.nz > 60 && $0.p.x < 0.1 }) else { continue }
            // (what the picture has between two corners of one cross-section)
            for (a, b) in [(0, 1), (1, 2), (2, 0)]
                where abs(v[a].p.x - v[b].p.x) < 0.02 && abs(v[a].p.y - v[b].p.y) > 1
            {
                seen += 1
                #expect(
                    v[a].v.edge == v[b].v.edge && abs(Int(v[a].v.beside) + Int(v[b].v.beside)) < 3,
                    "at \(v[a].p.x)"
                )
            }
        }
        #expect(seen > 3)
    }

    /// In all of Switzerland no joint takes away what lies under the middle of a deck.
    @Test func noJointLeavesAHole() throws {
        let i = try #require(Self.whole), (asked, holes, lanes) = Self.holes(in: i),
            known = i.led.values.reduce(0) { $0 + ($1.lanes.x > 0 ? 1 : 0) + ($1.lanes.y > 0 ? 1 : 0) }
        // (of the 64 ends of slip roads that turn square onto a carriageway: what is drawn there is what the index says)
        #expect(lanes > 30 && lanes == known, "\(lanes) slip roads run out beside a carriageway, \(known) are known")
        // (a metre and a half is left at the worst, at a few crossings of many roads: at these, by their ids, so that none takes another one's place unseen)
        let bare: Set<UInt32> = [
            0x992c74aa,
            0x9f3378b1,
            0xae254010,
            0x127d33fd,
            0x4d684a2a,
            0x353db4bb,
            0xad2a9e98,
            0x7db25125
        ]
        #expect(
            asked > 100_000 && holes.allSatisfy { bare.contains($0.id) && $0.n <= 3 },
            "\(holes.count) decks: \(holes.sorted { $0.n > $1.n }.prefix(60).map { "\(String($0.id, radix: 16)) \(Double($0.n) / 2) m at \($0.at.latitude), \($0.at.longitude)" })"
        )
    }

    /// Every half metre of the first and last 40 m of each deck of a road that is joined there, and of a slip road all along its lane beside the carriageway, which is what drives there goes: how many places were asked for, and the decks with places that no deck's top covers.
    /// On all cores, and in loops without closures: this is also run without the compiler's optimisation.
    nonisolated private static func holes(in i: BridgeIndex) -> (asked: Int, holes: [(
        id: UInt32,
        n: Int,
        at: CLLocationCoordinate2D
    )], lanes: Int) {
        struct Ask { var at: SIMD2<Double>, z: Double, id: UInt32, place: CLLocationCoordinate2D, isEnd: Bool }
        let f = i.file, unit = 4e7 / 1.5
        // (Mercator's square in some 1.5 m: straight lines stay straight, and what lies in a triangle stays in it)
        func flat(_ p: CLLocationCoordinate2D) -> SIMD2<Double> {
            SIMD2(
                LocalFrame.x(p.longitude),
                LocalFrame.y(p.latitude)
            ) * unit
        }
        func box(_ p: SIMD2<Double>) -> SIMD2<Int32> {
            SIMD2(
                Int32((p.x / 4).rounded(.down)),
                Int32((p.y / 4).rounded(.down))
            )
        }
        /// What `body` makes of each of so many parts, on all cores.
        func shared<T>(_ parts: Int, _ body: (Int) -> T) -> [T] {
            var out = [T?](repeating: nil, count: parts)
            let lock = NSLock()
            DispatchQueue
                .concurrentPerform(iterations: parts) { k in let made = body(k); lock.withLock { out[k] = made } }
            return out.map { $0! }
        }
        let parts = 64, asked = shared(parts) { part -> [Ask] in
            var asked: [Ask] = []
            for n in stride(from: part, to: f.pieces.count, by: parts) where BridgeJoints.has(f.pieces[n].way) {
                let p = f.pieces[n], points = i.led[n]?.points ?? Array(f.points[p.points]),
                    far = i.led[n] == nil ? 40.0 : 160
                for e in 0 ..< 2 where e == 0 ? p.goesOn.first : p.goesOn.last {
                    var run = 0.0, last: (at: CLLocationCoordinate2D, z: Double)?
                    for k in e == 0 ? Array(points.indices) : points.indices.reversed() where run < far {
                        let a = BridgeFile.place(points[k]), z = Double(points[k].z) / 100
                        if let l = last {
                            let long = LiveGeo.distM(l.at, a)
                            for s in stride(from: 0.5, through: max(0.5, min(long, far - run)), by: 0.5)
                                where s < long
                            {
                                let q = CLLocationCoordinate2D(
                                    latitude: l.at.latitude + (a.latitude - l.at.latitude) * s / long,
                                    longitude: l.at.longitude + (a.longitude - l.at.longitude) * s / long
                                )
                                asked.append(Ask(
                                    at: flat(q),
                                    z: l.z + (z - l.z) * s / long,
                                    id: p.id,
                                    place: q,
                                    isEnd: false
                                ))
                            }
                            run += long
                        }
                        // (its last point lies on the very edge of the deck, on one side or the other of it by the mesh's rounding: from there on it is asked about as its first one)
                        if run < far { asked.append(Ask(
                            at: flat(a),
                            z: z,
                            id: p.id,
                            place: a,
                            isEnd: last == nil || k == (e == 0 ? points.count - 1 : 0)
                        )) }
                        last = (a, z)
                    }
                }
            }
            return asked
        }.flatMap { $0 }
        var boxes: [SIMD2<Int32>: [Int]] = [:]
        for n in asked.indices { boxes[box(asked[n].at), default: []].append(n) }
        let squares = Array(i.cells), found = shared(squares.count) { [boxes] k -> (places: [Int], lanes: Int) in
            var found: [Int] = [], lanes = 0
            for isLong in [true, false] {
                let low = Double(squares[k].value.low) - 6,
                    m = BridgeMesh(i, squares[k].key, isLong: isLong) { _, _ in low }
                lanes += m.hooks.count
                func at(_ v: BridgeMesh.Vertex) -> SIMD3<Double> {
                    SIMD3(
                        (m.frame.x + Double(v.x) * m.step * m.frame.metre) * unit,
                        (m.frame.y - Double(v.y) * m.step * m.frame.metre) * unit,
                        m.base + Double(v.z) * m.step
                    )
                }
                for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
                    let v = (
                        m.vertices[Int(m.indices[t])],
                        m.vertices[Int(m.indices[t + 1])],
                        m.vertices[Int(m.indices[t + 2])]
                    )
                    guard v.0.nz > 60, v.1.nz > 60, v.2.nz > 60, v.0.tone < BridgeMesh.body else { continue }
                    let a = at(v.0), b = at(v.1), c = at(v.2), least = simd_min(simd_min(a, b), c), most = simd_max(
                        simd_max(a, b),
                        c
                    ), low = box(SIMD2(least.x, least.y)), high = box(SIMD2(most.x, most.y))
                    let u = b - a, w = c - a, d = u.x * w.y - u.y * w.x
                    guard abs(d) > 1e-9 else { continue }
                    for y in low.y ... high.y { for x in low.x ... high.x { for n in boxes[SIMD2(x, y)] ?? [] {
                        let q = asked[n].at - SIMD2(a.x, a.y), s = (q.x * w.y - q.y * w.x) / d,
                            r = (u.x * q.y - u.y * q.x) / d
                        if s > -0.01, r > -0.01, s + r < 1.01,
                           abs(a.z + u.z * s + w.z * r - asked[n].z) < 1.5 { found.append(n) }
                    } } }
                }
            }
            return (found, lanes)
        }
        var isCovered = [Bool](repeating: false, count: asked.count), holes: [UInt32: (
            n: Int,
            at: CLLocationCoordinate2D
        )] = [:], tip = 0
        for l in found { for n in l.places { isCovered[n] = true } }
        for (a, isCovered) in zip(asked, isCovered) {
            // (a line that ends past the other edge of the road it comes to, by 2 m at the most, stands out no more: that is no hole)
            tip = isCovered ? 0 : a.isEnd ? 1 : tip > 0 ? tip + 1 : 0
            if !isCovered, tip == 0 || tip > 5 { holes[a.id, default: (0, a.place)].n += tip == 6 ? 6 : 1 }
        }
        return (asked.count, holes.map { ($0.key, $0.value.n, $0.value.at) }, found.reduce(0) { $0 + $1.lanes })
    }

    /// A slip road whose line turns square onto the carriageway's middle at its end, as the survey has them, goes on beside that and runs out: the two have a pointed nose between them, one parapet goes along outside, and none across.
    @Test(arguments: [true, false]) func aSlipRoadRunsOut(isLast: Bool) throws {
        let line = [
            SIMD3(-150.0, -45, 541.5),
            SIMD3(-60, -19, 540.6),
            SIMD3(-12, -12.5, 540.1),
            SIMD3(-4, -10, 540.05),
            SIMD3(0, 0, 540)
        ]
        let slip = Self.road(isLast ? line : line.reversed(), isLast ? 2 : 1, 5, id: 3)
        let i = try Self.index([
            Self.road([SIMD3(-200, 0, 540), SIMD3(0, 0, 540)], 2, 12, id: 1),
            Self.road([SIMD3(0, 0, 540), SIMD3(200, 0, 540)], 1, 12, id: 2),
            slip
        ]), m = try Self.mesh(i) { _ in 510 }, top = Self.tops(m)
        #expect(m.hooks.count == 1 && m.hooks.allSatisfy { $0.from > 8 && $0.from < 20 })
        let nose = try Nose(top), own = nose.own, tip = nose.tip, edge = nose.edge,
            end = try #require(i.led[2]).points.map { Self.frame.metres(BridgeFile.place($0)).x }.max()!
        #expect(own > 6 && own < 7.5 && abs(edge(end + 20) - own) < 0.2)
        // (up to the nose there is something between the two)
        #expect(nose.from > -20 && edge(nose.from - 10) < own + 0.2 && nose.gap(nose.from - 10) > BridgeJoints.blunt)
        // … which ends in a point: it gets narrower, never by half a metre at once, and is no longer than it is meant to be.
        var last = Double.infinity
        for x in stride(from: nose.from, to: tip, by: 0.25) { let gap = nose.gap(x); #expect(
            gap < last + 0.11 && gap > last - 0.35 || last > 20,
            "\(gap) m at \(x)"
        ); last = gap }
        #expect(
            tip > nose.from + 3 && tip < nose.from + BridgeJoints.point + 1 && last < 0.3,
            "\(last) m at \(tip), from \(nose.from)"
        )
        last = .infinity
        for x in stride(from: tip + 1, to: end, by: 5) { let e = edge(x); #expect(
            e < last + 0.11 && e > own - 0.2,
            "\(e) at \(x)"
        ); last = e }
        #expect(edge(tip + 1) > own + 5 && edge((tip + end) / 2) > own + 1 && edge(end - 1) < own + 0.4)
        // Both walls beside that end at one place, a hand's breadth or two before they would touch.
        let ends = [(own - 0.5, own + 0.3), (own + 0.5, own + 1.3)]
            .map { low, high in
                Self.layer(m, .near)
                    .filter {
                        $0.v.tone == BridgeMesh.fence && -$0.p.y > low && -$0.p.y < high && $0.p.x > nose
                            .from - 40 && $0.p
                            .x < tip + 5
                    }.map(\.p.x).max() ?? 99
            }
        #expect(abs(ends[0] - ends[1]) < 0.6 && ends[0] < tip && ends[0] > nose.from, "\(ends), \(nose.from), \(tip)")
        // It is no higher than the carriageway by more than what keeps it from flickering.
        for x in stride(from: nose.from, to: end - 5, by: 5) { let z = top(x, 0.2 - edge(x)); #expect(
            z.allSatisfy { abs($0 - 540) < 0.25 },
            "\(z) at \(x)"
        ) }
        let fence = Self.layer(m, .near).filter { $0.v.tone == BridgeMesh.fence }.map(\.p)
        // (there may be one between the two only as far as 0.7 m are between them: `runs`)
        for p in fence where p.x > nose.from - 70 && p.x < end && p.y < 0 { #expect(
            top(p.x, p.y + 0.6).isEmpty || top(p.x, p.y - 0.6).isEmpty,
            "a parapet stands on the road at \(p.x), \(p.y)"
        ) }
        /// Whether one goes along the edge at some place within 6 m of this one, between its corners too.
        func isHeld(_ x: Double, _ e: Double) -> Bool {
            stride(from: 0, to: fence.count, by: 3).contains { t in
                (0 ..< 3).contains { k in
                    let a = fence[t + k], b = fence[t + (k + 1) % 3], low = max(min(a.x, b.x), x - 6), up = min(
                        max(a.x, b.x),
                        x + 6
                    )
                    guard low <= up else { return false }
                    let y = abs(b.x - a.x) < 0.01 ? a.y : a.y + (b.y - a.y) * ((low + up) / 2 - a.x) / (b.x - a.x)
                    return abs(y + e) < 1
                }
            }
        }
        for x in stride(from: tip, to: end - 5, by: 5) { #expect(isHeld(x, edge(x)), "one could fall at \(x)") }
        // What drives there goes as the lane does, and has a deck under it all the way, as high as it is itself.
        let led = try #require(i.led[2]),
            way = led.points.map { p in let m = Self.frame.metres(BridgeFile.place(p)); return SIMD3(
                m.x,
                m.y,
                Double(p.z) / 100
            ) }, east = SIMD2(1.0, 0)
        #expect(i.led.count == 1 && led.onto == [0, 1] && way.map(\.x).max()! > 100)
        for (a, b) in zip(way, way.dropFirst()) {
            for t in stride(from: 0.0, to: 1, by: 0.5 / max(0.5, simd_distance(a, b))) {
                let q = a + (b - a) * t
                guard q.x > -149 else { continue }
                #expect(top(q.x, q.y).contains { abs($0 - q.z) < 0.3 }, "nothing to drive on at \(q)")
                #expect(abs(try #require(i.carries(.roads, at: Self.frame.place(SIMD2(q.x, q.y)), toward: east))
                        .height - q.z) < 0.3)
            }
        }
        // (a bus whose own way lies beside that is moved onto the lane or onto the carriageway, never into the gap before the nose)
        for x in stride(from: nose.from - 50, to: end - 5, by: 1) { for y in [-14.0, -11, -8] {
            let r = try #require(i.road(at: Self.frame.place(SIMD2(x, y)), toward: east, height: 540.2)), inside = min(
                0.3,
                (r.upperBound - r.lowerBound) / 2
            ), aside = min(max(0, r.lowerBound + inside), r.upperBound - inside)
            #expect(!top(x, y - aside).isEmpty, "a bus hangs in the air at \(x), \(y), \(aside) m to the right")
        } }
    }

    /// The slip road that runs out beside a carriageway nearest to a place: by where it is and what it is, for its number may be another one in the next file.
    private static func slipRoad(_ i: BridgeIndex, _ lat: Double, _ lon: Double) -> Int? {
        let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        func off(_ n: Int) -> Double {
            let r = i.file.pieces[n].points, lanes = i.led[n]?.lanes ?? .zero
            return min(
                lanes.x > 0 ? simd_length(at.metres(BridgeFile.place(i.file.points[r.lowerBound]))) : .infinity,
                lanes.y > 0 ? simd_length(at.metres(BridgeFile.place(i.file.points[r.upperBound - 1]))) : .infinity
            )
        }
        return i.led.keys.filter { off($0) < 100 }.min { off($0) < off($1) }
    }

    /// Where slip roads run out on real bridges (two at Vevey, at Villeneuve, in Basel and in Zürich), no parapet stands on what one drives on, and their lanes are on one height with the carriageway.
    @Test(arguments: [
        (46.45291, 6.89696),
        (46.45286, 6.89726),
        (46.20318, 7.01294),
        (47.54588, 7.61116),
        (47.36389, 8.52290)
    ]) func noParapetStandsOnARoad(lat: Double, lon: Double) throws {
        let i = try #require(Self.whole), f = i.file, n = try #require(Self.slipRoad(i, lat, lon)),
            r = f.pieces[n].points
        let ends = [f.points[r.lowerBound], f.points[r.upperBound - 1]].map { BridgeFile.place($0) }, far = 0.0025
        var near: Set<Int> = []
        for p in ends { i.pieces(
            from: .init(latitude: p.latitude - far, longitude: p.longitude - far),
            to: .init(latitude: p.latitude + far, longitude: p.longitude + far)
        ) { near.insert($0) } }
        let squares = i.cells.filter { c in c.value.pieces.contains { near.contains(Int($0)) } }
        var low = Double.infinity
        for c in squares.values { low = min(low, c.low - 6) }
        var made: [BridgeMesh] = []
        for k in squares
            .keys { for isLong in [true, false] { made.append(BridgeMesh(i, k, isLong: isLong) { [low] _, _ in
                low
            }) } }
        let hook = try #require(made.flatMap(\.hooks).first { $0.piece == n }), frame = LocalFrame(ends[hook.end])
        // (metres round the end of the survey's line)
        func at(_ m: BridgeMesh, _ v: BridgeMesh.Vertex) -> SIMD3<Double> {
            let one = m.step * m.frame.metre, x = m.frame.x + Double(v.x) * one, y = m.frame.y - Double(v.y) * one,
                z = m.base + Double(v.z) * m.step
            return SIMD3((x - frame.x) / frame.metre, (frame.y - y) / frame.metre, z)
        }
        // (the decks by squares of 8 m)
        var decks: [SIMD2<Int>: [[SIMD3<Double>]]] = [:], fence: [(p: SIMD3<Double>, out: SIMD2<Double>)] = []
        func square(_ x: Double, _ y: Double) -> SIMD2<Int> {
            SIMD2(
                Int((x / 8).rounded(.down)),
                Int((y / 8).rounded(.down))
            )
        }
        for m in made {
            for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
                let v = (0 ..< 3).map { m.vertices[Int(m.indices[t + $0])] }
                guard v.allSatisfy({ $0.nz > 60 && $0.tone < BridgeMesh.body }) else { continue }
                let p = v.map { at(m, $0) }
                guard p.contains(where: { simd_length(SIMD2($0.x, $0.y)) < 160 }) else { continue }
                let low = square(p.map(\.x).min()!, p.map(\.y).min()!), high = square(
                    p.map(\.x).max()!,
                    p.map(\.y).max()!
                )
                for x in low.x ... high.x { for y in low.y ... high.y { decks[SIMD2(x, y), default: []].append(p) } }
            }
            // (all along the foot of both its faces, not only at its corners: a wall right across a road has none on it. The face at its end is as wide as a hand.)
            for t in stride(from: m.part(.near).lowerBound, to: m.part(.near).upperBound, by: 3) {
                let v = (0 ..< 3).map { m.vertices[Int(m.indices[t + $0])] }, p = v.map { at(m, $0) }
                for (a, b) in [(0, 1), (1, 2), (2, 0)]
                    where [v[a], v[b]]
                    .allSatisfy({ $0.tone == BridgeMesh.fence && $0.edge == 0 && abs(Int($0.nz)) < 10 })
                {
                    let long = simd_distance(SIMD2(p[a].x, p[a].y), SIMD2(p[b].x, p[b].y)), n = max(
                        1,
                        Int(long.rounded(.up))
                    )
                    guard long > 0.4 else { continue }
                    for k in 0 ... n {
                        let t = Double(k) / Double(n), q = p[a] + (p[b] - p[a]) * t, out = SIMD2(
                            Double(v[a].nx),
                            Double(v[a].ny)
                        ) * (1 - t) + SIMD2(Double(v[b].nx), Double(v[b].ny)) * t
                        if simd_length(SIMD2(q.x, q.y)) < 140 { fence.append((q, out / 127)) }
                    }
                }
            }
        }
        func isOnRoad(_ q: SIMD2<Double>, _ z: Double) -> Bool {
            (decks[square(q.x, q.y)] ?? []).contains { t in
                let a = t[0], u = t[1] - a, w = t[2] - a, d = u.x * w.y - u.y * w.x, v = q - SIMD2(a.x, a.y)
                guard abs(d) > 1e-6 else { return false }
                let s = (v.x * w.y - v.y * w.x) / d, r = (u.x * v.y - u.y * v.x) / d
                return s >= 0 && r >= 0 && s + r <= 1 && abs(a.z + u.z * s + w.z * r - z) < 0.5
            }
        }
        #expect(fence.count > 40)
        // (each looks some way: where a mouth has a point twice there is no way to look, and the wall there was unlit)
        #expect(fence.allSatisfy { simd_length($0.out) > 0.9 })
        // (0.6 m to either side is more than it is wide; and where less than that is between two decks there is none)
        var bad: [String] = []
        for f in fence {
            let q = SIMD2(f.p.x, f.p.y)
            if isOnRoad(q + f.out * 0.6, f.p.z),
               isOnRoad(q - f.out * 0.6, f.p.z) { bad.append("\(Int(q.x)), \(Int(q.y))") }
        }
        #expect(bad.isEmpty, "\(bad.count) of \(fence.count): \(bad.prefix(8))")
    }

    /// Two that go on into each other have one cut, also round a corner, and also where the survey's lines lie on each other for some metres.
    @Test func whatGoesOnIsOneDeck() throws {
        let west = Self.road([SIMD3(-60, 0, 540), SIMD3(0, 0, 540)], 2, id: 1)
        for turn in [30.0, 60, 90] {
            let a = turn * .pi / 180, top = try Self.top([
                west,
                Self.road([SIMD3(0, 0, 540), SIMD3(60 * cos(a), 60 * sin(a), 540)], 1, id: 2)
            ])
            #expect(!top(4 * sin(a / 2), -4 * cos(a / 2)).isEmpty, "open outside at \(turn)")
            let h = [top(-0.3, 0), top(0.3 * cos(a), 0.3 * sin(a))].compactMap(\.first)
            #expect(h.count == 2 && abs(h[0] - h[1]) < 0.02, "a step at \(turn)")
        }
        let top = try Self.top([west, Self.road([SIMD3(-4, 0.3, 540), SIMD3(60, 0.3, 540)], 1, id: 2)])
        for x in stride(from: -8.0, to: 4, by: 0.5) { for y in [-3.0, 0.1, 3] { #expect(
            top(x + 0.21, y).count == 1,
            "\(x), \(y)"
        ) } }
    }

    /// Two carriageways that go on in one road share its width, up to its edges and with nothing open between them.
    @Test func carriagewaysShareARoad() throws {
        let top = try Self.top([
            Self.road([SIMD3(-60, 3, 540), SIMD3(0, 3, 540)], 2, 4, id: 1),
            Self.road([SIMD3(-60, -3, 540), SIMD3(0, -3, 540)], 2, 4, id: 2),
            Self.road([SIMD3(0, 0, 540), SIMD3(60, 0, 540)], 1, 12, id: 3)
        ])
        for y in stride(from: -6.2, through: 6.2, by: 0.4) { #expect(
            !top(-0.3, y).isEmpty && !top(0.3, y).isEmpty,
            "\(y)"
        ) }
        #expect(top(-30, 0).isEmpty && top(-30, 6).isEmpty)
        // One on a wider slab gets no narrower: that has another colour, and in the dark it was a light patch beside the road.
        let line = [SIMD3(-60.0, 3, 540), SIMD3(0, 3, 540)], i = try Self.index(
            [Piece(way: 3, joined: 2, width: 8, id: 1, body: 1, line: line), Self.road(
                [SIMD3(0, 0, 540), SIMD3(60, 0, 540)],
                1,
                12,
                id: 3
            )],
            [Body(joined: 2, line: line, left: 5, right: 5)]
        )
        #expect(!Self.tops(try Self.mesh(i) { _ in 510 })(-1, 7.2).isEmpty)
    }

    /// The slip roads of the A9 by Vevey come to it in one bend, along the survey's link, and that is no square deck of its own.
    @Test func aLinkIsTheEndOfItsRamp() throws {
        let i = try #require(Self.whole), f = i.file
        #expect(!f.pieces.contains { [0xB0BCCBEF, 0xD814CB48].contains($0.id) })
        for id in [0xB9ECC9C9, 0xF1B8F06B] as [UInt32] {
            let n = try #require(f.pieces.firstIndex { $0.id == id }),
                line = f.pieces[n].points.map { Self.frame.metres(BridgeFile.place(f.points[$0])) }.map { SIMD2(
                    $0.x,
                    $0.y
                ) }
            let d = zip(line.dropFirst(), line).map { simd_normalize($0 - $1) }
            for (a, b) in zip(d, d.dropFirst()) { #expect(
                simd_dot(a, b) > cos(25 * .pi / 180),
                "a corner in \(String(id, radix: 16))"
            ) }
            // (it ends on the middle of the motorway)
            var on = 0
            for k in [f.pieces[n].points.lowerBound, f.pieces[n].points.upperBound - 1] {
                i
                    .each(at: BridgeFile.place(f.points[k])) { if $0.piece != n, f.pieces[$0.piece].width > 8,
                                                                  $0.beside < 0.5 { on += 1 }
                    }
            }
            #expect(on > 0)
        }
    }

    /// What only crosses is no joint: neither one that goes over a road, though at almost its height, nor an end that lies higher.
    @Test func whatCrossesStaysAsItIs() throws {
        let road = Self.road([SIMD3(-60, 0, 540), SIMD3(60, 0, 540)], 0, id: 1)
        for other in [
            Self.road([SIMD3(0, -60, 540.9), SIMD3(0, 60, 540.9)], 0, id: 2),
            Self.road([SIMD3(0, -60, 542), SIMD3(0, 0, 542)], 2, id: 2)
        ] {
            func set(_ p: [Piece]) throws -> [SIMD3<Double>] {
                Self.corners(try Self.mesh(try Self.index(p)) { _ in
                    510
                }).filter { $0.v.tone == 3 }.map { ($0.p * 10).rounded(.toNearestOrAwayFromZero) }
            }
            // (each on its own, beside one far away that takes the other's place, is as both are together: the second of two lies 5 cm lower)
            let away = Self.road([SIMD3(-60, 400, 540), SIMD3(60, 400, 540)], 0, id: 3)
            func near(_ p: [Piece]) throws -> [SIMD3<Double>] {
                try set(p).filter { $0.y < 3000 }
            }
            let both = try near([road, other]), alone = try near([road, away]) + near([away, other])
            #expect(both.count == alone.count && both.allSatisfy { a in alone.contains { simd_distance($0, a) < 1.8 } })
        }
    }

    /// In the app's file the road below Feldstrasse's tracks is open, and nothing that lies far below the land: the motorway at Seelisberg, a railway near Bellinzona, the tram at Schwamendingen, the railway at Zürich's airport.
    @Test func realTunnelsStayClosed() throws {
        let i = try #require(Self.whole)
        func open(_ lat: Double, _ lon: Double) -> Int {
            // (eight lines of 100 m through the place, whichever way the tunnel runs)
            let f = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon)),
                cuts = i.cuts(in: BridgeIndex.key(
                    CLLocationCoordinate2D(latitude: lat, longitude: lon),
                    14
                ))
            return (0 ..< 8).count { k in
                let d = SIMD2(cos(Double(k) * .pi / 8), sin(Double(k) * .pi / 8)) * 50
                return !i.open(below: cuts, 2) { f.place($0 == 0 ? -d : d) }.isEmpty
            }
        }
        #expect(open(47.17995, 8.51651) > 0)
        for (lat, lon) in [(46.9606, 8.5266), (46.1449, 8.9894), (47.4060, 8.5636), (47.4511, 8.5647)] { #expect(
            open(lat, lon) == 0,
            "\(lat), \(lon)"
        ) }
    }

    /// Two tracks side by side lie on one body, which carries them: it is under both, and theirs has no underside of its own.
    @Test func twoTracksShareABody() throws {
        let a = [SIMD3(-100, 2, 540.0), SIMD3(100, 2, 540)], b = a.map { SIMD3($0.x, -2, 540.3) }
        let m = try Self.mesh(try Self.index(
            [Piece(way: 0, width: 3, body: 1, line: a), Piece(way: 0, width: 3, id: 2, body: 1, line: b)],
            [Body(line: a, left: 2.3, right: 6.3)]
        )) { abs($0.x) < 90 ? 520 : 540 }
        let c = Self.corners(m), body = c.filter { $0.v.tone == BridgeMesh.body && $0.v.nz > 120 }
        #expect(!body.isEmpty && body.allSatisfy { $0.p.z < 540 } && !c.contains { $0.v.tone == 0 && $0.v.nz < -60 })
    }

    /// The two carriageways of the A9 by Vevey are cut 23 m apart, so each slab's other half goes on beside it on the next one: one of them stays as wide as up to there. In the median was a slot of 5 m.
    /// The same with trams and railways that lie like that. Two bridges of their own keep the gap between them.
    @Test func aSlabStaysWideUpToTheNext() throws {
        let f = try #require(Self.whole).file
        /// How many slabs reach over a place.
        func slabs(_ lat: Double, _ lon: Double) -> Int {
            let frame = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            return f.bodies.count { b in
                guard let first = b.points.first,
                      simd_length(frame.metres(BridgeFile.place(f.spines[first]))) < 5000 else { return false }
                return b.points.dropFirst().contains { k in
                    let a = frame.metres(BridgeFile.place(f.spines[k - 1])),
                        u = frame.metres(BridgeFile.place(f.spines[k])) - a, l = simd_length_squared(u)
                    guard l > 1e-6 else { return false }
                    let t = -simd_dot(a, u) / l, left = (u.y * a.x - u.x * a.y) / l.squareRoot(), s = simd_mix(
                        SIMD2<Double>(f.sides[k - 1]),
                        SIMD2<Double>(f.sides[k]),
                        SIMD2(repeating: t)
                    ) / 100
                    return t >= 0 && t <= 1 && left <= s.x && -left <= s.y
                }
            }
        }
        for (lat, lon) in [
            (46.452885, 6.8971029),
            (46.2259046, 6.0830223),
            (47.4093474, 8.5489979),
            (46.8678818, 9.8808858)
        ] { #expect(slabs(lat, lon) > 0, "\(lat), \(lon)") }
        #expect(slabs(47.2028257, 8.6853816) == 0)
    }

    /// What holds the bridges is in the app's file: each support along its own deck, a foot only under an arch and with its other one, a pylon only where the deck hangs from ropes; one that spans from end to end says so by having none. And what leads from a bridge to the land is marked as that: on its own, and no bridge.
    @Test func theAppsFileKnowsWhatHoldsThem() throws {
        let f = try #require(Self.whole).file
        func long(_ points: ArraySlice<SIMD3<Int32>>) -> Double {
            let p = points.map { BridgeFile.place($0) }
            return zip(p, p.dropFirst()).reduce(0) { $0 + hypot(
                ($1.1.longitude - $1.0.longitude) * cos($1.0.latitude * .pi / 180),
                $1.1.latitude - $1.0.latitude
            ) * 111_320 }
        }
        let held = f.pieces.compactMap { p in p.build.map { ($0, f.points[p.points]) } } + f.bodies
            .compactMap { b in b.build.map { (
                $0,
                f.spines[b.points]
            ) } }
        #expect(held.count == f.builds.count && held.count > 10_000 && f.builds.count { $0.isMeasured } > 2000 && f
            .builds.contains { $0.supports.isEmpty })
        let past = held
            .count { build, line in
                let r = long(line) * 1.002 + 1; return f.supports[f.builds[build].supports]
                    .contains { Double($0.at) > r }
            }
        #expect(past == 0)
        #expect([.pier, .foot, .pylon].allSatisfy { k in f.supports.contains { $0.kind == k } })
        let built = f.pieces.compactMap { p in p.build.map { ($0, p.structure) } } + f.bodies
            .compactMap { b in b.build.map { (
                $0,
                b.structure
            ) } }
        let odd = built.count { build, structure in
            let some = f.supports[f.builds[build].supports], feet = some.count { $0.kind == .foot }
            return feet % 2 != 0 || feet > 0 && structure != .arch || some
                .contains { $0.kind == .pylon } && structure != .suspension && structure != .cable
        }
        #expect(odd == 0)
        let ramps = f.pieces.filter { $0.structure == .ramp }
        // (those of parallel tracks lie on one body, also where one of them stands between walls)
        #expect(ramps.count > 1000 && ramps.allSatisfy { p in
            p.isCut && p.build == nil && p.body
                .map { [.ramp, .dam].contains(f.bodies[$0].structure) && f.bodies[$0].build == nil } ?? true
        })
    }

    /// The app's own file: all of the country, and known bridges at the height they have.
    @Test func theAppsFileIsThere() throws {
        let i = try #require(Self.whole), f = i.file
        #expect(f.pieces.count > 55_000 && f.bodies.count > 1000)
        for (lat, lon, way, height, off) in [
            (46.95061, 7.44848, .road, 545.0, 5.0),
            (46.68095, 9.67598, .narrow, 1052.5, 2.5),
            (47.38508, 8.51704, .road, 411, 5),
            (46.94845, 7.45875, .road, 520, 1)
        ] as [(Double, Double, BridgeFile.Way, Double, Double)] {
            var best = Double.infinity, found = 0.0
            i
                .each(at: CLLocationCoordinate2D(latitude: lat, longitude: lon), room: 2) { s in
                    if f.pieces[s.piece].way == way, s.beside < best { (
                        best,
                        found
                    ) = (s.beside, s.height) }
                }
            #expect(abs(found - height) < off, "\(found) for \(height)")
        }
        // Every one is found where it is: at both ends and in between.
        let lost = f.pieces.indices.count { n in
            let r = f.pieces[n].points
            return [r.lowerBound, (r.lowerBound + r.upperBound) / 2, r.upperBound - 1].contains { j in
                var isThere = false
                i.each(at: BridgeFile.place(f.points[j]), room: 0.1) { if $0.piece == n { isThere = true } }
                return !isThere
            }
        }
        #expect(lost == 0)
        // A bridge ends at the land, not at its abutment some metres before: a motorway in Basel goes on over a last piece of 13 m, which swisstopo's 3D tiles lack (its height service has 259.8 m at the end). A staircase that would go on through a house is as the survey has it.
        for (id, lon, lat, height) in [
            (0x0CD610E8, 7.6133662, 47.5589384, 259.8),
            (0x1E416D49, 8.57524325, 47.41466975, 429.97)
        ] as [(UInt32, Double, Double, Double)] {
            let piece = try #require(f.pieces.first { $0.id == id }), metre = 111_320.0
            // (which of the two ends it is, the survey says)
            func off(_ k: Int) -> Double {
                let at = BridgeFile.place(f.points[k]); return hypot(
                    (at.longitude - lon) * metre * cos(lat * .pi / 180),
                    (at.latitude - lat) * metre
                )
            }
            let first = off(piece.points.lowerBound) < off(piece.points.upperBound - 1),
                k = first ? piece.points.lowerBound : piece.points.upperBound - 1, end = f.points[k]
            #expect(!(first ? piece.goesOn.first : piece.goesOn.last) && off(k) < 0.3, "\(id)")
            #expect(Double(end.z) / 100 > height - 0.3 && Double(end.z) / 100 < height + 0.7, "\(end.z)")
        }
        // A funicular is too steep for that: its decks go on along its own track, as at Andermatt's and Les Marécottes' (2.1 m over the land before, to which the app brought the deck down while the car stayed up).
        for id in [0x55A7E568, 0x574BE3B4] as [UInt32] {
            let piece = try #require(f.pieces.first { $0.id == id })
            #expect(piece.goesOn == BridgeFile.Ends(first: true, last: true), "\(id)")
        }
        // Every funicular is known as one, also Sierre–Montana's, which has the gauge of the railway; and a railway is none.
        for id in [0x55A7E568, 0x574BE3B4, 0x0AEC0CF9, 0x9C8D57BE] as [UInt32] { #expect(
            f.pieces.contains { $0.id == id } && f.pieces.allSatisfy { $0.id != id || $0.isFunicular },
            "\(id)"
        ) }
        #expect(f.pieces.allSatisfy { !$0.isFunicular || [.rail, .narrow, .tram].contains($0.way) } && f.bodies
            .contains { $0.isFunicular } && f.pieces.count { $0.isFunicular } < 500)
    }

    /// What the towns with the most bridges cost: all within 1,500 m and the long ones within 6 km, which is as far as they are drawn, their parapets, railings and roads on the land as far as those are.
    /// That is all round, more than any picture has; and at the worst, as one has just flown in from all sides: then what is up to 3 km away has all of it, too. (The world draws 700,000 triangles at most.)
    @Test(arguments: [
        ("Zürich HB", 47.3787, 8.5390),
        ("Bern", 46.9489, 7.4391),
        ("Basel", 47.5474, 7.5896)
    ]) func theTownsStayLight(name: String, lat: Double, lon: Double) throws {
        let i =
            BridgeIndex(try #require(BridgeFile(try RepoFiles
                    .data("apps/ios/Santiago/Resources/Data/Map/bridges.bin")))),
            at = LocalFrame(CLLocationCoordinate2D(
                latitude: lat,
                longitude: lon
            ))
        var n = [Int](repeating: 0, count: BridgeMesh.Layer.allCases.count), far = 0, bytes = 0, more = 0
        for (k, c) in i.cells {
            let dx = max(0, max(c.rect.west - at.x, at.x - c.rect.east)) / at.metre, dy = max(
                0,
                max(c.rect.north - at.y, at.y - c.rect.south)
            ) / at.metre, away = (dx * dx + dy * dy).squareRoot()
            guard away < 6000 else { continue }
            for isLong in [true, false] where away < (isLong ? 6000 : 1500) {
                // (flat land below all of them: so every one has all of its piers, more than on the real land)
                let m = BridgeMesh(i, k, isLong: isLong, isWhole: away < BridgeUpkeep.whole) { _, _ in c.low - 6 }
                bytes += m.vertices.count * MemoryLayout<BridgeMesh.Vertex>.stride + m.indices.count * 4
                for l in BridgeMesh.Layer.allCases
                    where away <
                    (l == .solid ? 6000 : l == .laid ? BridgePart.laid : l == .veil ? BridgePart.veil : BridgePart
                        .near) { n[l.rawValue] += m.part(l).count / 3 }
                if !m.isWhole { far += m.indices.count / 3 }
                if !m.isWhole,
                   away < BridgeUpkeep
                       .plain
                { more += (BridgeMesh(i, k, isLong: isLong) { _, _ in
                    c.low - 6
                }.part(.solid).count - m.part(.solid).count) / 3 }
            }
        }
        print(
            "BRIDGES \(name): \(n) triangles, \(far) of them further away than \(Int(BridgeUpkeep.whole)) m, at the worst \(more) more, \(bytes >> 10) KB"
        )
        #expect(n.reduce(0, +) + more < 170_000, "\(n), \(more) more")
    }
}
