// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The cableways: the line their ropes hang in, what they stand on, and how both are drawn. (The file and its reader: `CablewayFileTests`.)
struct CablewayTests {
    static let middle = CLLocationCoordinate2D(latitude: 46.8210, longitude: 8.4015), frame = LocalFrame(middle)

    struct Spot { var x: Double, y: Double, ground: Double, rope: Double, kind = CablewayFile.SpotKind.tube, sag = 0.0,
                      lean = 0.0, foot: Double? = nil
    }
    struct Made {
        var kind: CablewayFile.Kind, gauge: Float, ropes: UInt8, spots: [Spot]
        init(kind: CablewayFile.Kind = .gondola, gauge: Float = 5, ropes: UInt8 = 1, spots: [Spot]) {
            (
                self.kind,
                self.gauge,
                self.ropes,
                self.spots
            ) = (kind, gauge, ropes, spots)
        }
    }

    /// Lines in metres round `middle` and above the sea. (How the file is packed is `CablewayFileTests`' matter.)
    static func file(_ lines: [Made]) throws -> CablewayFile {
        func centimetres(_ v: Double) -> Int32 {
            Int32((v * 100).rounded())
        }
        let spots = lines.flatMap(\.spots).map { s in
            let c = frame.place(SIMD2(s.x, s.y))
            return CablewayFile.Spot(
                point: .init(Int32((c.longitude * 4e6).rounded()), Int32((c.latitude * 4e6).rounded()),
                             centimetres(s.ground)),
                rope: centimetres(s.rope),
                kind: s.kind,
                sag: centimetres(s.sag),
                lean: centimetres(s.lean),
                foot: centimetres(s.foot ?? s.ground)
            )
        }
        var from = 0
        return CablewayFile(lines: lines.enumerated().map { i, l in
            defer { from += l.spots.count }
            return CablewayFile.Line(
                kind: l.kind,
                id: UInt32(i + 1),
                name: "Line \(i)",
                stops: (0, 0),
                gauge: l.gauge,
                ropes: l.ropes,
                cabins: 20,
                seats: 8,
                spots: from ..< from + l.spots.count,
                isMeasured: true
            )
        }, spots: spots)
    }
    /// Up to the east over two masts, the second one where the line turns a little to the left.
    static let slope = Made(spots: [
        Spot(x: 0, y: 0, ground: 500, rope: 505, kind: .station, sag: 2),
        Spot(x: 200, y: 0, ground: 520, rope: 535, sag: 8),
        Spot(x: 500, y: 0, ground: 600, rope: 620, sag: 1),
        Spot(x: 700, y: 60, ground: 640, rope: 645, kind: .station)
    ])
    /// A large one with two ropes for each direction over a tower.
    static let tram = Made(
        kind: .tram,
        gauge: 8,
        ropes: 2,
        spots: [
            Spot(x: 0, y: 300, ground: 500, rope: 508, kind: .station, sag: 10),
            Spot(x: 400, y: 300, ground: 560, rope: 610, kind: .lattice, sag: 30),
            Spot(x: 1200, y: 300, ground: 900, rope: 908, kind: .station)
        ]
    )

    static func rope(_ m: Made) throws -> CablewayRope {
        try #require(CablewayIndex(try file([m])).ropes[0])
    }

    @Test func theRopeGoesOverItsSupportsAndHangsBetweenThem() throws {
        let r = try Self.rope(Self.slope)
        let long = 500 + hypot(200.0, 60)
        #expect(abs(r.length - long) < 0.5)
        for s in r.spots { #expect(abs(r.at(s.along).z - s.rope) < 0.01) }
        // (in the middle of a span as far under the straight line as it is said to sag, and nowhere further from the curve than a piece may be)
        #expect(abs(r.at(350).z - (577.5 - 8)) < CablewayRope.fine + 0.05)
        for s in stride(from: 200.0, through: 500, by: 7) {
            let t = (s - 200) / 300, curve = 535 + 85 * t - 32 * t * (1 - t)
            #expect(abs(r.at(s).z - curve) < CablewayRope.fine + 0.05)
        }
        // (beyond a station it goes on level)
        let beyond = r.at(-10)
        #expect(abs(beyond.z - 505) < 0.01 && abs(beyond.x + 10) < 0.2 && abs(beyond.y) < 0.2)
    }

    @Test func eachDirectionHasItsRope() throws {
        let r = try Self.rope(Self.slope), right = r.at(100, across: r.half), left = r.at(100, across: -r.half)
        // (up to the east the right one is the southern one)
        #expect(abs(right.y + 2.5) < 0.2 && abs(left.y - 2.5) < 0.2)
        // (round the bend as well they are as far apart as on the straight)
        for s in [300.0, 499, 501, 600] {
            let a = r.at(s, across: r.half), b = r.at(s, across: -r.half), t = r.toward(s), apart = simd_dot(
                a.xy - b.xy,
                SIMD2(t.y, -t.x)
            )
            #expect(abs(apart - 5) < 0.1, "\(s): \(apart)")
        }
        let there = r.project(Self.frame.place(SIMD2(350, 40)))
        #expect(abs(there.along - 350) < 0.5 && abs(there.away - 40) < 0.5)
    }

    /// How many pieces of its ropes are longer than one of that cableway can be: they lead to a corner of something else.
    private static func strays(_ m: CablewayMesh, _ r: CablewayRope) -> Int {
        let spans = zip(r.spots, r.spots.dropFirst()).map { a, b in (
            long: hypot(b.along - a.along, abs(b.rope - a.rope) + 4 * a.sag),
            pieces: Double(a.pieces)
        ) }, room = 3 * r.half + 5
        let piece = spans.map { $0.long / $0.pieces }.max()! * 1.2 + room,
            span = spans.map { $0.long }.max()! * 1.2 + room
        func count(_ chunks: Range<Int>, _ most: Double) -> Int {
            (chunks.lowerBound * CablewayMesh.chunk ..< chunks.upperBound * CablewayMesh.chunk).count { k in
                let a = m.corners[k], b = m.corners[k + 1]
                return a.look & CablewayMesh.Corner.goesOn != 0 && Double(simd_distance(
                    SIMD3(a.x, a.y, a.z),
                    SIMD3(b.x, b.y, b.z)
                )) > most
            }
        }
        return m.lines.reduce(0) { $0 + count($1.ropes, piece) + count($1.mark, span) }
    }
    /// Seen from there the zero at the end of the list is far from every rope.
    private static let elsewhere = LocalFrame(CLLocationCoordinate2D(latitude: 45.5, longitude: 5.5))

    /// With 8 pieces, or 16, a rope's last corner begins a chunk of its own. The piece before it goes there all the same, and not to where the next rope begins.
    @Test(arguments: [(12.7, 8), (51, 16), (20, 10)]) func aRopeEndsWhereItEnds(_ sag: Double, _ pieces: Int) throws {
        let line = Made(
            kind: .tram,
            gauge: 8,
            ropes: 2,
            spots: [
                Spot(x: 0, y: 300, ground: 500, rope: 508, kind: .station, sag: sag),
                Spot(x: 1200, y: 300, ground: 900, rope: 908, kind: .station)
            ]
        )
        let index = CablewayIndex(try Self.file([line, Self.slope])), r = try #require(index.ropes[0]),
            m = CablewayMesh(
                index,
                [0],
                round: Self.elsewhere
            ), own = try #require(m.lines.first).ropes
        #expect(r.spots[0].pieces == pieces)
        // (three ropes for each direction)
        #expect((own.lowerBound * CablewayMesh.chunk ..< own.upperBound * CablewayMesh.chunk)
            .count { m.corners[$0].look & CablewayMesh.Corner.goesOn != 0 } == 6 * pieces)
        #expect(Self.strays(m, r) == 0 && m.corners.count == m.chunks.count * CablewayMesh.chunk + 1)
    }

    /// The same for all lines of the file.
    @Test func noRopeOfTheFileLeadsToAnother() throws {
        let index = CablewayIndex(try #require(CablewayFile.whole)),
            bad = index.ropes.indices.filter { i in index.ropes[i].map { Self.strays(
                CablewayMesh(index, [i], round: Self.elsewhere),
                $0
            ) > 0 } ?? false }
        #expect(
            bad.isEmpty,
            "\(bad.count) of \(index.ropes.count), as \(bad.prefix(5).map { index.file.lines[$0].name })"
        )
    }

    /// Two supports at one place are one, and what hangs behind it is as round as elsewhere.
    @Test func whatHangsBehindTwoAtOnePlaceIsRound() throws {
        func spots(_ more: [Spot]) -> Made {
            Made(spots: [Spot(
                x: 0,
                y: 0,
                ground: 500,
                rope: 505,
                kind: .station,
                sag: 1
            )] + more + [Spot(x: 900, y: 0, ground: 700, rope: 706, kind: .station)])
        }
        let one = try Self.rope(spots([Spot(x: 200, y: 0, ground: 520, rope: 535, sag: 20)])),
            two = try Self.rope(spots([
                Spot(x: 200, y: 0, ground: 520, rope: 535, sag: 0),
                Spot(x: 200.2, y: 0, ground: 520, rope: 535, sag: 20)
            ]))
        #expect(two.spots.count == 3 && two.spots[1].sag == 20 && two.spots[1].pieces == one.spots[1].pieces && one
            .spots[1].pieces == 10)
    }

    @Test func whatHasNoLengthIsLeftOut() throws {
        let at = Spot(x: 0, y: 0, ground: 500, rope: 505, kind: .station)
        let index = CablewayIndex(try Self.file([Made(spots: [at, at]), Self.slope]))
        #expect(index.ropes[0] == nil && index.ropes[1] != nil)
        #expect(index.near(Self.middle, 1000) == [1] && index.near(Self.frame.place(SIMD2(0, 3000)), 1000) == [])
        #expect(CablewayMesh(index, [0], round: Self.frame).beams.isEmpty)
    }

    private static func ends(_ b: CablewayMesh.Beam) -> (a: SIMD3<Double>, b: SIMD3<Double>) {
        (
            SIMD3(Double(b.ax), Double(b.ay), Double(b.az)),
            SIMD3(Double(b.bx), Double(b.by), Double(b.bz))
        )
    }

    @Test func aMastStandsPlumbInTheGroundUnderItsRopes() throws {
        let m = CablewayMesh(CablewayIndex(try Self.file([Self.slope])), [0], round: Self.frame)
        #expect(m.masts.count == 4)
        let mast = m.masts[2], shaft = Self.ends(m.beams[Int(mast.rounds.lowerBound)]),
            foot = Self.ends(m.beams[Int(mast.boxes.lowerBound)])
        #expect(abs(shaft.a.x - shaft.b.x) < 0.01 && abs(shaft.a.y - shaft.b.y) < 0.01 && abs(shaft.a.x - 500) < 0.3)
        #expect(foot.a.z + m.base < 600 - 7 && foot.b.z + m.base > 600 && shaft.a.z + m.base < 600)
        // (its head is right under the rope)
        #expect(shaft.b.z + m.base < 620 && shaft.b.z + m.base > 618.5)
        // (the crossarm halves the angle of the line, and reaches both ropes)
        let arms = m.beams[Int(mast.boxes.lowerBound) ..< Int(mast.boxes.upperBound)].map(Self.ends).filter { e in
            let long = simd_distance(e.a.xy, e.b.xy), away = simd_distance(e.a.xy, shaft.a.xy)
            return abs(e.a.z - e.b.z) < 0.1 && long > 2 && away < 0.1
        }
        #expect(arms.count == 2)
        let turn = atan2(60.0, 200) / 2, across = SIMD2(sin(turn), -cos(turn))
        for a in arms { #expect(abs(abs(simd_dot(simd_normalize(a.b.xy - a.a.xy), across)) - 1) < 0.002) }
        // (taller ones are stouter)
        #expect(m.beams[Int(mast.rounds.lowerBound)].wideA > m.beams[Int(m.masts[1].rounds.lowerBound)].wideA)
    }

    /// A mast that leans has its foot up the line, on the land there, and its head where the rope is; its crossbars stay level.
    @Test func aMastLeansWithItsRope() throws {
        var line = Self.slope
        (line.spots[2].lean, line.spots[2].foot) = (4, 602)
        let m = CablewayMesh(CablewayIndex(try Self.file([line])), [0], round: Self.frame), mast = m.masts[2],
            shaft = Self.ends(m.beams[Int(mast.rounds.lowerBound)]), turn = atan2(
                60.0,
                200
            ) / 2, up = SIMD2(cos(turn), sin(turn))
        func along(_ p: SIMD3<Double>) -> Double {
            simd_dot(p.xy - SIMD2(500, 0), up)
        }
        let deep = (along(shaft.a) - along(shaft.b)) / (shaft.b.z - shaft.a.z)
        #expect(abs(deep - 4 / 18.0) < 0.01 && abs(along(shaft.b)) < 0.4 && shaft.a.z + m.base < 602 && shaft.a.z + m
            .base > 600)
        for a in m.beams[Int(mast.boxes.lowerBound) ..< Int(mast.boxes.upperBound)].map(Self.ends) where simd_distance(
            a.a.xy,
            a.b.xy
        ) > 3 && abs(along(a.a) - along(a.b)) < 0.2 { #expect(abs(a.a.z - a.b.z) < 0.05) }
    }

    /// Each leg of a tower has its own footing, half a metre above the land that was measured under it and 4 m into that: on real land, one tower on a steep slope, and that all towers of the file have been measured. A mast at a cliff stands on its rim (Wolfenschiessen - Brändlen, whose head is over the edge).
    @Test func everyLegOfATowerStandsOnItsOwnLand() throws {
        let file = try #require(CablewayFile.whole), feet = Self.feet, index = CablewayIndex(file, feet: feet)
        var towers = 0, wrong: [String] = []
        for (i, rope) in index.ropes.enumerated() {
            guard let rope,
                  rope.spots
                      .contains(where: {
                          $0.kind == .lattice || $0.kind == .tube && file.lines[i].kind == .gondola && file.lines[i]
                              .ropes > 1
                      }) else { continue }
            let m = CablewayMesh(index, [i], round: rope.frame)
            for t in m.masts where t.near > 1 {
                let s = try #require(rope.spots
                    .min { simd_distance($0.p, SIMD2(Double(t.x), Double(t.y))) < simd_distance(
                        $1.p,
                        SIMD2(Double(t.x), Double(t.y))
                    ) })
                func bars(_ r: Range<Int32>,
                          _ tone: CablewayMesh.Tone) -> [CablewayMesh.Beam]
                {
                    m.beams[
                        Int(r.lowerBound) ..< Int(r.upperBound)
                    ]
                    .filter { $0.look & 15 == tone.rawValue }
                }
                let blocks = bars(t.boxes, .concrete)
                towers += 1
                guard let under = feet.under(rope.frame.place(s.p)),
                      blocks.count == 4 else { wrong.append("\(file.lines[i].name): no feet"); continue }
                for (n, block) in blocks.enumerated() {
                    let e = Self.ends(block), land = min(s.rope - 1.6, s.foot + under[n]) - m.base
                    // (its steel is inside the concrete, near and far: of the bars that begin there the one that gets thinner)
                    let near = bars(t.boxes, .steel)
                        .filter {
                            simd_distance(Self.ends($0).a, e.a) < 0.01 && $0.wideB < $0.wideA && $0.wideA < block.wideA
                        },
                        far = bars(
                            t.plain,
                            .steel
                        ).filter { simd_distance(Self.ends($0).a, e.a) < 0.01 && $0.wideB < $0.wideA }
                    if abs(e.b.z - land - 0.5) > 0.01 || abs(e.a.z - land + CablewayMesh.footing) > 0.01 || near
                        .count != 1 || far
                        .count !=
                        1
                    {
                        wrong
                            .append(
                                "\(file.lines[i].name) \(n): \(e.b.z - land) \(near.count) \(far.count), rope \(s.rope - s.foot), \(under)"
                            )
                    }
                }
            }
        }
        #expect(towers > 700 && feet.count > 700 && wrong.isEmpty, "\(wrong) of \(towers), \(feet.count)")
        for name in ["steep", "cliff"] {
            let patch = try CablewayLandPart(name), f = LocalFrame(patch.middle), m = CablewayMesh(
                index,
                index.near(patch.middle, 30),
                round: f
            ), t = try #require(m.masts.first { hypot($0.x, $0.y) < 1 })
            var tops: [Double] = [], offs: [Double] = []
            for b in m.beams[Int(t.boxes.lowerBound) ..< Int(t.boxes.upperBound)]
                where b.look & 15 == CablewayMesh.Tone.concrete.rawValue
            {
                let e = Self.ends(b), at = e.a + (e.b - e.a) * ((e.b.z - 0.5 - e.a.z) / (e.b.z - e.a.z)),
                    land = try #require(patch.height(at: f.place(at.xy))) - m.base
                tops.append(at.z)
                offs.append(abs(at.z - land))
            }
            // (between places 2.5 m apart steep land is known to some 2 m)
            let apart = (tops.max() ?? 0) - (tops.min() ?? 0)
            #expect(
                offs.allSatisfy { $0 < 2.6 } && (name == "steep" ? tops.count == 4 && apart > 20 : tops.count == 1),
                "\(name): \(tops) \(offs)"
            )
        }
    }

    /// The same two towers, to be looked at.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil),
        arguments: ["steep", "cliff"],
        [false, true]
    ) func aTowerIsDrawnOnSteepLand(_ name: String, _ isDark: Bool) async throws {
        let patch = try CablewayLandPart(name), part = CablewayPart(CablewayRopes(
            file: { CablewayFile.whole },
            halls: { [] },
            feet: { Self.feet }
        ))
        let made = await WorldPicture(
            size: CGSize(width: 600, height: 600),
            scale: 2,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(patch); $0.add(part) }
        let p = try #require(made)
        p.renderer.context.look = isDark ? .dark : .light
        for turn in [0.0, 90, 180, 270] {
            let camera = p.camera(patch.middle.latitude, patch.middle.longitude, 18.3, 60, turn)
            #expect(await p.rest(camera, within: 60, isStill: true) { part.numbers.draws > 0 })
            #expect(await p.draw(camera).error == nil && part.numbers.draws <= 4)
            if let to = ProcessInfo.processInfo
                .environment["PICTURES"] { p.write("\(to)/tower-\(name)-\(Int(turn))-\(isDark).png") }
        }
    }

    /// The first support of Schwägalp–Säntis is 55 m long, though its rope is 69 m above the land right below it.
    @Test func theMastsOfTheSaentisAreAsLongAsTheyAre() throws {
        let file = try #require(CablewayFile.whole), line = try #require(file.line(
            near: CLLocationCoordinate2D(latitude: 47.25641, longitude: 9.31768),
            CLLocationCoordinate2D(latitude: 47.24929, longitude: 9.34210)
        ))
        let r = try #require(CablewayIndex(file).ropes[line]), first = try #require(r.spots.first { $0.kind.isMast }),
            long = hypot(
                first.rope - first.foot,
                first.lean
            )
        #expect(abs(long - 55) < 6 && first.lean > 5, "\(long) \(first.lean) \(first.rope - first.ground)")
    }

    @Test func fromFarAwayAMastIsAFewBeams() throws {
        let m = CablewayMesh(CablewayIndex(try Self.file([Self.slope, Self.tram])), [0, 1], round: Self.frame)
        for t in m.masts where t.near <= 1 { #expect(t.plain.count <= 2 && t.boxes.count + t.rounds.count <= 14) }
        let tower = m.masts.first { $0.near > 1 }
        #expect(
            tower.map { $0.plain.count <= 60 && $0.boxes.count <= 160 } == true,
            "\(tower?.plain.count ?? 0) \(tower?.boxes.count ?? 0)"
        )
        for t in m
            .masts { #expect(Int(max(t.boxes.upperBound, t.rounds.upperBound, t.plain.upperBound)) <= m.beams.count) }
    }

    /// The crossarm of a round mast is as large as it is until the one bar of the mast from afar takes its place; what gets thinner on the way is small.
    @Test func anArmStaysAsLongAsItsMast() throws {
        let m = CablewayMesh(CablewayIndex(try Self.file([Self.slope])), [0], round: Self.frame), mast = m.masts[2]
        func arms(_ r: Range<Int32>) -> [Double] {
            m.beams[Int(r.lowerBound) ..< Int(r.upperBound)].filter { $0.look & CablewayMesh.Beam.near == 0 }
                .map(Self.ends).filter { abs($0.a.z - $0.b.z) < 0.1 }.map { simd_distance(
                    $0.a,
                    $0.b
                ) }
        }
        let near = arms(mast.boxes), far = arms(mast.plain)
        #expect(near.count == 2 && far.count == 1 && abs(near.reduce(0, +) - far[0]) < 0.05, "\(near) \(far)")
    }

    /// Of all masts of the file: a bar is wide across itself, or it would have no shape at all, and it knows from how far its mast is seen.
    @Test func everyBarOfTheFileHasItsShape() throws {
        let index = CablewayIndex(try #require(CablewayFile.whole), feet: Self.feet), m = CablewayMesh(
            index,
            Array(index.ropes.indices),
            round: Self.frame
        )
        var least = 1.0, wrong = 0, worst = "", out = 0
        for l in m.lines { for t in m.masts[l.masts] {
            // (what is out of the picture is chosen by these)
            let low = SIMD3(t.x - t.wide, t.y - t.wide, t.low), high = SIMD3(t.x + t.wide, t.y + t.wide, t.high),
                room: Float = 0.05
            if any(low .< l.low - room) || any(high .> l.high + room) { out += 1 }
            for b in [t.boxes, t.rounds, t.plain].flatMap({ m.beams[Int($0.lowerBound) ..< Int($0.upperBound)] }) {
                // (from this far away a place is only known to a few centimetres)
                let e = Self.ends(b), d = e.b - e.a, long = simd_length(d), turn = Double(b.turn) * .pi / 256
                let shape = simd_length(simd_cross(d / long, SIMD3(cos(turn), sin(turn), 0)))
                if long > 0.5, shape < least { (least, worst) = (shape, "\(t) \(d) \(b)") }
                if any(b.box.low .< low - room) || any(b.box.high .> high + room) { out += 1 }
                if b.reach != UInt16(t.reach) || (b.look & CablewayMesh.Beam.slim != 0) != l.isSlim { wrong += 1 }
            }
        } }
        #expect(
            m.masts.count > 14_000 && least > 0.8 && wrong == 0 && out == 0,
            "\(m.masts.count) \(least) \(wrong) \(worst) \(out)"
        )
    }

    @Test func theRopesAreWhereTheyAreSaidToBe() throws {
        let index = CablewayIndex(try Self.file([Self.slope, Self.tram])), m = CablewayMesh(
            index,
            [0, 1],
            round: Self.frame
        )
        // (one more corner than there are chunks of them, and each chunk holds its pieces)
        #expect(m.corners.count == m.chunks.count * CablewayMesh.chunk + 1)
        for (i, c) in m.chunks.enumerated() {
            for k in 0 ..< CablewayMesh.chunk
                where m.corners[i * CablewayMesh.chunk + k].look & CablewayMesh.Corner.goesOn != 0
            {
                for p in m
                    .corners[(i * CablewayMesh.chunk + k) ... (i * CablewayMesh.chunk + k + 1)]
                { #expect(simd_distance(
                    SIMD3(p.x, p.y, p.z),
                    SIMD3(c.x, c.y, c.z)
                ) < c.reach + 0.01) }
            }
        }
        // (a piece never leads from one rope to another)
        func at(_ i: Int) -> SIMD3<Double> {
            let c = m.corners[i]; return SIMD3(
                Double(c.x),
                Double(c.y),
                Double(c.z) + m.base
            )
        }
        let pieces = m.corners.indices.dropLast().filter { m.corners[$0].look & CablewayMesh.Corner.goesOn != 0 },
            far = pieces.map { simd_distance(
                at($0),
                at($0 + 1)
            ) }.max() ?? 0
        #expect(far < 260, "\(far)")
        let r = try #require(index.ropes[0]), there = r.at(200, across: r.half),
            on = m.corners.indices.contains { simd_distance(
                at($0),
                there
            ) < 0.05 }
        #expect(on)
    }

    /// From afar a cableway is the one line a map has for it, in the middle between its ropes; a ropeway for goods is none, and a drag lift only where the ski map has it.
    @Test func fromAfarACablewayIsALine() throws {
        var drag = Self.slope
        drag.kind = .drag
        var goods = Self.slope
        goods.kind = .goods
        let index = CablewayIndex(try Self.file([Self.slope, drag, Self.tram, goods])), m = CablewayMesh(
            index,
            [0, 1, 3],
            far: [2],
            round: Self.frame
        )
        #expect(m.lines.count == 4 && !m.lines[0].mark.isEmpty && !m.lines[1].mark.isEmpty && m.lines[2].mark
            .isEmpty && !m.lines[3].mark.isEmpty)
        #expect(m.lines[3].masts.isEmpty && m.lines[3].ropes.isEmpty)
        for (line, k) in [(0, 0), (1, 1), (3, 2)] {
            let r = try #require(index.ropes[k]),
                look = m.lines[line].mark
                .flatMap { i in m.corners[i * CablewayMesh.chunk ..< (i + 1) * CablewayMesh.chunk] }
                .filter { $0.look & CablewayMesh.Corner.goesOn != 0 }
            #expect(!look.isEmpty && look
                .allSatisfy {
                    $0.look & CablewayMesh.Corner.mark != 0 && ($0.look & CablewayMesh.Corner.slim != 0) == (line == 1)
                })
            for c in look {
                let there = r.project(Self.frame.place(SIMD2(Double(c.x), Double(c.y))))
                #expect(there.away < 0.5 && abs(Double(c.z) + m.base - r.at(there.along).z) < 0.5)
            }
        }
        // (what is round the camera and what is only seen from it)
        let there = CablewayPart.mesh(index, Self.frame.place(SIMD2(0, -12_000)))
        #expect(there.masts.isEmpty && there.lines.count == 3)
    }

    /// Which cableway a line of another map is: with its ends elsewhere and its middle some metres off it is still the same, across or beside it is none. From near such a line makes room for the ropes, that of a drag lift from nearer.
    @Test func theLineOfALiftIsKnownByItsRope() throws {
        var drag = Made(
            kind: .drag,
            spots: [
                Spot(x: 0, y: -400, ground: 500, rope: 506, kind: .station),
                Spot(x: 700, y: -400, ground: 640, rope: 646, kind: .station)
            ]
        )
        drag.gauge = 1
        let index = CablewayIndex(try Self.file([Self.slope, drag]))
        func at(_ p: [(Double, Double)]) -> [CLLocationCoordinate2D] {
            p.map { Self.frame.place(SIMD2($0.0, $0.1)) }
        }
        #expect(index.line(along: at([(-20, 30), (250, 10), (690, 65)])) == 0 && index.line(along: at([
            (700, -390),
            (0, -410)
        ])) == 1)
        #expect(index.line(along: at([(350, -300), (350, 300)])) == nil && index
            .line(along: at([(0, 60), (500, 60)])) == nil && index.line(along: at([(
                0,
                0
            )])) == nil)
        let all = stride(from: 10.0, through: 18, by: 0.1).map { (
            lift: CablewayPart.line(at: $0, isSlim: false),
            drag: CablewayPart.line(at: $0, isSlim: true)
        ) }
        #expect(all[0] == (1, 1) && all.last! == (0, 0) && all.allSatisfy { $0.lift <= $0.drag } && zip(
            all,
            all.dropFirst()
        ).allSatisfy { $0.lift >= $1.lift && $0.lift - $1.lift < 0.31 })
        // (both at once for half a step of zoom only)
        #expect(all.count { $0.lift > 0 && $0.lift < 1 } <= 5 && CablewayPart
            .line(at: 14, isSlim: false) == 0 && CablewayPart.line(
                at: 15.4,
                isSlim: true
            ) == 1)
        // (right before the land is flat, where no cableway is drawn, the line is there again; from a little tilt on it makes room)
        #expect(CablewayPart.line(at: 17, isSlim: false, rise: 0) == 1 && CablewayPart.line(
            at: 17,
            isSlim: false,
            rise: WorldFrame.rise(pitch: 5)
        ) == 0)
    }

    /// The near pages of the ground leave out what hangs in the air; from afar it stays in the picture, and always what no rope of the app goes along.
    @Test func paintedCablewaysLeaveTheNearPages() async throws {
        let json = ##"{"layers":[{"id":"l2_public_transport_aerialway","type":"line","source":"base","source-layer":"transportation","filter":["==",["geometry-type"],"LineString"],"paint":{"line-width":9,"line-color":"#ff0000"}}]}"##
        let s = try GroundStyle(Data(json.utf8)), size = GroundPages.full * GroundPages.full * 4, key = TileKey(
            14,
            8500,
            5766
        ), r = GroundPages.rect(key)
        /// A gondola along the line of the tile, or so many metres beside it.
        func ropes(_ beside: Double) throws -> CablewayIndex {
            let at = CLLocationCoordinate2D(
                latitude: atan(sinh(.pi * (1 - 2 * (r.north + r.width * 20 / 4096)))) * 180 / .pi,
                longitude: (r.west + r.width * 12 / 4096) * 360 - 180
            ), m = Self.frame.metres(at)
            return CablewayIndex(try Self.file([Made(spots: [-100.0, 100].map { Spot(
                x: m.x + $0,
                y: m.y + beside,
                ground: 500,
                rope: 510,
                kind: .station
            ) })]))
        }
        func isDrawn(_ value: String, _ page: TileKey, _ ropes: CablewayIndex?) async throws -> Bool {
            let blob = try #require(try VectorSource(name: "base").decode(GroundStyleTests.tile("class", value), key)),
                m = GroundMaker.Memory(to: .allocate(
                    byteCount: size,
                    alignment: 16
                ))
            defer { m.to.deallocate() }
            memset(m.to, 0, size)
            _ = await GroundDrawing([false: s]).map(page, dark: false, ropes: ropes, base: blob, relief: nil, m)
            let px = m.to.bindMemory(to: UInt32.self, capacity: size / 4)
            return (0 ..< size / 4).contains { px[$0] >> 16 & 0xff > 128 && px[$0] & 0xff < 64 }
        }
        let near = TileKey(16, 8500 * 4, 5766 * 4), far = GroundPages.parent(key), there = try ropes(0),
            elsewhere = try ropes(400)
        for kind in ["gondola", "cable_car", "chair_lift"] {
            #expect(try await isDrawn(kind, near, there) == false)
            #expect(try await isDrawn(kind, key, there) == false)
            #expect(try await isDrawn(kind, far, there))
            #expect(try await isDrawn(kind, near, elsewhere))
            #expect(try await isDrawn(kind, near, nil))
        }
        // (a railway of the same layer of the style stays, whatever hangs over it)
        #expect(try await isDrawn("rail", near, there))
        // (both styles of the app have the layer under this name)
        for name in ["ground-light", "ground-dark"] {
            let style =
                try GroundStyle(Data(contentsOf: RepoFiles.root
                        .appending(path: "apps/ios/Santiago/Resources/Data/Map/\(name).json")))
                .world(dark: name == "ground-dark")
            #expect(style.layers.contains { $0.from == "transportation" && $0.name.contains("aerialway") })
        }
    }

    /// A deck no map calls a bridge cuts a cableway's painted line in two: what is left of it is painted as without ropes, or leaves the page with the rest, and nothing is read from another list of points.
    @Test func aPaintedCablewayMayBeCutByADeck() async throws {
        let json = ##"{"layers":[{"id":"l2_public_transport_aerialway","type":"line","source":"base","source-layer":"transportation","filter":["==",["geometry-type"],"LineString"],"paint":{"line-width":9,"line-color":"#ff0000"}}]}"##
        let s = try GroundStyle(Data(json.utf8)), size = GroundPages.full * GroundPages.full * 4, key = TileKey(
            14,
            8500,
            5766
        ), r = GroundPages.rect(key), up = BridgePart.level - 14, page = TileKey(
            BridgePart.level,
            8500 << up,
            5766 << up
        )
        func at(_ x: Double, _ y: Double, _ f: LocalFrame) -> SIMD2<Double> {
            f.metres(CLLocationCoordinate2D(
                latitude: atan(sinh(.pi * (1 - 2 * (r.north + r.width * y / 4096)))) * 180 / .pi,
                longitude: (r.west + r.width * x / 4096) * 360 - 180
            ))
        }
        // (250 tile units are some 100 m)
        let deck = [320.0, 360].map { x in SIMD3(at(x, 100, BridgeTests.frame), 500) },
            decks = try BridgeTests.index([BridgeTests.Piece(
                way: 2,
                width: 12,
                isCut: true,
                line: deck
            )])
        func ropes(_ y: Double) throws -> CablewayIndex {
            CablewayIndex(try Self.file([Made(spots: [60.0, 540].map { x in let p = at(x, y, Self.frame); return Spot(
                x: p.x,
                y: p.y,
                ground: 500,
                rope: 510,
                kind: .station
            ) })]))
        }
        func drawn(_ decks: BridgeIndex?, _ ropes: CablewayIndex?) async throws -> [Bool] {
            let tile = GroundStyleTests.tile("class", "gondola", line: [(100, 100), (200, 0), (200, 0)])
            let blob = try #require(try VectorSource(name: "base").decode(tile, key)),
                m = GroundMaker.Memory(to: .allocate(
                    byteCount: size,
                    alignment: 16
                ))
            defer { m.to.deallocate() }
            memset(m.to, 0, size)
            _ = await GroundDrawing([false: s]).map(
                page,
                dark: false,
                decks: decks,
                ropes: ropes,
                base: blob,
                relief: nil,
                m
            )
            let px = m.to.bindMemory(to: UInt32.self, capacity: size / 4)
            return (0 ..< size / 4).map { px[$0] >> 16 & 0xff > 128 && px[$0] & 0xff < 64 }
        }
        let whole = try await drawn(nil, nil), cut = try await drawn(decks, nil), beside = try await drawn(
            decks,
            ropes(2000)
        ), hung = try await drawn(decks, ropes(100))
        let (all, left) = (whole.count { $0 }, cut.count { $0 })
        #expect(left > all / 2 && left < all * 19 / 20, "\(left) of \(all)")
        #expect(beside == cut && !hung.contains(true), "\(beside.count { $0 }) of \(left)")
    }

    /// Four draws, however many lines there are, no error of the graphics chip, and what was made is given back.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func theyAreDrawn() async throws {
        let ropes = CablewayRopes(file: { try? Self.file([Self.slope, Self.tram]) }), part = CablewayPart(ropes)
        let made = await WorldPicture(
            size: CGSize(width: 800, height: 500),
            scale: 2,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(GridPart(Self.middle, height: 500)); $0.add(part) }
        let p = try #require(made)
        for (name, x, zoom, pitch, turn, isDark) in [
            ("near", 200.0, 17.6, 60.0, 30.0, false),
            ("tower", 400, 16.6, 60, 20, false),
            ("far", 500, 14.5, 60, 0, true)
        ] {
            let at = Self.frame.place(SIMD2(x, name == "tower" ? 300 : 0)), camera = p.camera(
                at.latitude,
                at.longitude,
                zoom,
                pitch,
                turn
            )
            p.renderer.context.look = isDark ? .dark : .light
            let isThere = await p.rest(camera, within: 60, isStill: true) { part.numbers.draws > 0 }
            #expect(isThere && part.numbers.draws <= 4, "\(name): \(part.numbers)")
            let error = await p.draw(camera).error
            #expect(error == nil)
            if let to = ProcessInfo.processInfo.environment["PICTURES"] { p.write("\(to)/cableway-\(name).png") }
        }
        // (from afar the eye is another kilometre away: once more, but not for every picture)
        #expect(part.builds <= 2)
        // (over the flat map there is nothing of them)
        await p.draw(p.camera(Self.middle.latitude, Self.middle.longitude, 16, 0))
        #expect(part.numbers.draws == 0)
        let used = p.renderer.gpu.arena.used
        p.renderer.context.isSeen = false
        part.shrink()
        for _ in 0 ..< 6 { await p.draw(p.camera(Self.middle.latitude, Self.middle.longitude, 16, 0)) }
        #expect(p.renderer.gpu.arena.used < used)
    }

    /// A mast gets paler until nothing is left of it, and only then is it left out: from no distance to the next is there a jump.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil),
        arguments: [CablewayFile.Kind.chair, .drag]
    ) func aMastFadesBeforeItIsLeftOut(_ kind: CablewayFile.Kind) async throws {
        let line = Made(
            kind: kind,
            spots: [
                Spot(x: -900, y: 0, ground: 500, rope: 512, kind: .station),
                Spot(x: 0, y: 0, ground: 500, rope: 512),
                Spot(x: 900, y: 0, ground: 500, rope: 512, kind: .station)
            ]
        )
        let file = try Self.file([line]), mesh = CablewayMesh(CablewayIndex(file), [0], round: Self.frame),
            reach = Double(mesh.masts[1].reach), part = CablewayPart(CablewayRopes(file: { file }))
        let made = await WorldPicture(
            size: CGSize(width: 400, height: 400),
            scale: 3,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(GridPart(Self.frame.place(SIMD2(450, 50)), height: 500)); $0.add(part) }
        let p = try #require(made)
        // (the mast is in the middle of a field of the land, 50 m from its dark lines, and far from its post)
        func camera(_ zoom: Double) -> MapCamera {
            p.camera(Self.middle.latitude, Self.middle.longitude, zoom, 60)
        }
        #expect(await p.rest(camera(15), within: 60, isStill: true) { part.numbers.beams > 0 })
        /// How far the mast's middle is from the eye, as a share of `reach`, and how much it differs from the land on both sides of it.
        func look(_ zoom: Double) async throws -> (away: Double, seen: Double) {
            for _ in 0 ..< 2 { await p.draw(camera(zoom)) }
            let f = try #require(p.renderer.frame)
            func at(_ x: Double, _ up: Double) throws -> CGPoint {
                try #require(f.point(f.metres(
                    Self.frame.place(SIMD2(x, 0)),
                    height: 500 + up
                )))
            }
            let mast = f.metres(Self.middle, height: 506), ups = stride(from: 3.0, through: 9, by: 0.5), beside = 25.0
            func mean(_ x: Double) throws -> SIMD3<Double> {
                let all = p
                    .colours(try ups.map { try at(x, $0) }); return all.reduce(
                        .zero,
                        +
                    ) / Double(all.count)
            }
            return (
                simd_length(SIMD3(mast.x, mast.y, mast.z) - f.eye) / reach,
                simd_distance(try mean(0), (try mean(-beside) + mean(beside)) / 2)
            )
        }
        var all: [(away: Double, seen: Double)] = []
        for zoom in stride(from: 12.5, through: 16.5, by: 0.1) { all.append(try await look(zoom)) }
        let near = all.filter { (0.4 ... 0.65).contains($0.away) }.map(\.seen),
            last = all.filter { (0.95 ... 1).contains($0.away) }.map(\.seen),
            gone = all.filter { $0.away > 1.03 }.map(\.seen)
        #expect(!near.isEmpty && !last.isEmpty && !gone.isEmpty)
        #expect(
            (near.min() ?? 0) > 4 * max(last.max() ?? 1, gone.max() ?? 1),
            "\(all.map { String(format: "%.2f: %.3f", $0.away, $0.seen) })"
        )
    }

    /// Where the ski map has a line for a lift its ropes are there from near only, and those of a closed one are paler; all others stay as they are.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil),
        arguments: [false, true]
    ) func theRopesOfTheSkiMapsLiftsMakeRoom(_ isDark: Bool) async throws {
        let line = Made(
            kind: .chair,
            spots: [
                Spot(x: -900, y: 0, ground: 500, rope: 512, kind: .station),
                Spot(x: -60, y: 0, ground: 460, rope: 512),
                Spot(x: 900, y: 0, ground: 500, rope: 512, kind: .station)
            ]
        )
        let file = try Self.file([line]), ropes = CablewayRopes(file: { file }), part = CablewayPart(ropes)
        let made = await WorldPicture(
            size: CGSize(width: 400, height: 400),
            scale: 3,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(GridPart(Self.frame.place(SIMD2(450, 50)), height: 500)); $0.add(part) }
        let p = try #require(made), index = CablewayIndex(file), rope = try #require(index.ropes[0])
        p.renderer.context.look = isDark ? .dark : .light
        // (the eye looks across the line: the rope is level in the picture, and the land right above and below it has one tone)
        func camera(_ zoom: Double) -> MapCamera {
            p.camera(Self.middle.latitude, Self.middle.longitude, zoom, 60)
        }
        #expect(await p.rest(camera(16), within: 60, isStill: true) { part.numbers.draws > 0 })
        /// How much the rope differs from the land beside it.
        func seen(_ lifts: [Int: Bool]) async throws -> Double {
            ropes.lifts = lifts
            for _ in 0 ..< 2 { await p.draw(camera(16)) }
            let f = try #require(p.renderer.frame)
            let on = try stride(from: 5.0, through: 35, by: 5).map { x in
                let r = rope.at(900 + x, across: rope.half)
                return try #require(f.point(f.metres(rope.frame.place(r.xy), height: r.z)))
            }
            // (pixel by pixel: a rope is hardly wider than one. Of those across it the one that differs most from the land above them)
            let all = p.bytes, row = 400 * 3 * 4
            func colour(_ x: Int, _ y: Int) -> SIMD3<Double> {
                let i = y * row + x * 4; return SIMD3(
                    Double(all[i + 2]),
                    Double(all[i + 1]),
                    Double(all[i])
                ) / 255
            }
            return on.reduce(0.0) { (sum: Double, q: CGPoint) -> Double in
                let x = Int(q.x * 3), y = Int(q.y * 3), land = colour(x, y - 18)
                return sum + ((-6 ... 6).map { simd_distance(colour(x, y + $0), land) }.max() ?? 0)
            } / Double(on.count)
        }
        let none = try await seen([:]), open = try await seen([0: false]), closed = try await seen([0: true]),
            other = try await seen([7: true])
        #expect(none > 0.03 && abs(none - open) < 0.005 && abs(none - other) < 0.005, "\(none) \(open) \(other)")
        #expect(closed > 0.1 * open && closed < 0.5 * open, "\(closed) \(open)")
        // (from afar nothing is drawn of them, and all of them where the map has no line)
        func draws(_ zoom: Double, _ lifts: [Int: Bool]) async -> Int {
            ropes.lifts = lifts
            for _ in 0 ..< 2 { await p.draw(camera(zoom)) }
            return part.numbers.draws
        }
        for lifts in [[0: false], [0: true]] {
            let far = (none: await draws(13.4, [:]), own: await draws(13.4, lifts)), near = (
                none: await draws(14.1, [:]),
                own: await draws(14.1, lifts)
            )
            #expect(far.none > 1 && far.own == 0 && near.own == near.none, "\(far) \(near)")
        }
    }

    private static let feet = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/cableway-feet.txt"))
        .map { CablewayFeet(String(
            decoding: $0,
            as: UTF8.self
        )) } ?? CablewayFeet()
    private static let halls = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/cableway-halls.txt"))
        .map { CablewayHall.read(String(
            decoding: $0,
            as: UTF8.self
        )) } ?? []

    /// Which of the ski map's lifts are closed: of two on one rope an open one is enough, in either order; and a cableway a journey goes on is none of them.
    @Test func anOpenLiftOnARopeIsEnough() {
        #expect(CablewayRopes.lifts(
            [(1, true), (2, true), (2, false), (3, false), (3, true), (4, false), (5, true)],
            along: [5, 9]
        ) == [1: true, 2: false, 3: false, 4: false])
        #expect(CablewayRopes.lifts([], along: []).isEmpty)
    }

    /// From afar a cabin of a lift is on the ski map's line on the land, from near on its rope, and in between it goes from one to the other; without such a line it hangs on its rope at every zoom.
    @MainActor @Test func fromAfarACabinIsOnTheLiftsLine() async throws {
        let file = try Self.file([Self.slope]), ropes = CablewayRopes(
            file: { file },
            halls: { [] },
            feet: { CablewayFeet() }
        )
        await ropes.load()
        let c = Self.frame.place(SIMD2(350, 10)), rope = try #require(ropes.index?.floor(at: c, toward: .zero)).sea
        func at(_ zoom: Double, rise: Double = 1,
                land: Double? = 555) throws -> (sea: Double, hangs: Double)
        {
            try #require(ropes.stand(
                at: c,
                toward: SIMD2(1, 0),
                zoom: zoom,
                rise: rise
            ) { land })
        }
        #expect(rope > 560 && ropes
            .stand(at: Self.frame.place(SIMD2(350, 900)), toward: .zero, zoom: 13, rise: 1) { 555 } == nil)
        #expect(try at(13) == (rope, 1))
        ropes.lifts = [0: true]
        let half = try at(13.75)
        #expect(try at(13) == (555, 0) && at(14) == (rope, 1) && at(17, rise: 0) == (555, 0) && abs(half.hangs - 0.5) <
            0.01 && abs(half.sea - (555 + rope) / 2) < 0.1)
        // (while no land is known it stays where it hangs)
        #expect(try at(13, land: nil) == (rope, 1))
    }

    /// Each hall of the file stands over the end of a rope, its roof is over it, and the ropes go in and out where it is open: nothing of it is in the way of a cabin, neither a wall nor a post nor the roof.
    @Test func theHallsStandOverTheEndsOfTheirRopes() throws {
        let index = CablewayIndex(try #require(CablewayFile.whole)), halls = Self.halls
        #expect(halls.count > 8 && halls.allSatisfy { !$0.bars.isEmpty && $0.high > 5 }, "\(halls.count)")
        for h in halls {
            var ends = 0
            for i in index.near(h.middle, h.wide + 10) {
                guard let r = index.ropes[i], case let kind = index.file.lines[i].kind, [
                    .tram,
                    .gondola,
                    .mixed,
                    .funitel
                ].contains(kind) else { continue }
                // (half of a cabin's width, with a little room beside it, and what hangs under the rope)
                let f = LocalFrame(h.middle), wide = kind == .tram || kind == .funitel ? 2.3 : 1.7, under = 6.0
                for s in [r.spots.first, r.spots.last].compactMap(\.self)
                    where s.kind == .station && simd_length(f.metres(r.frame.place(s.p))) < h.wide
                {
                    ends += 1
                    #expect(h.floor + h.high > s.rope + 1 && h.floor < s.ground, "\(h.name)")
                    var struck: (metres: Double, what: String)?
                    for away in stride(from: 0.0, through: min(80, r.length), by: 0.25) {
                        for side in [-r.half, r.half] {
                            let along = s.along == 0 ? away : r.length - away, at = r.at(along, across: side),
                                p = f.metres(r.frame.place(at.xy)), z = at.z - h.floor, d = r.toward(along),
                                right = SIMD2(
                                    d.y,
                                    -d.x
                                )
                            guard simd_length(p) < h.wide + 5 else { continue }
                            for b in h.bars {
                                // (a post stands from one end to the other; what lies has its thickness, and a wall is as thick as it is high)
                                let way = b.b.xy - b.a.xy, long = simd_length_squared(way), isPost = long < 1e-4,
                                    low = min(
                                        b.a.z,
                                        b.b.z
                                    ) - (isPost ? 0 : b.half.y), high = max(b.a.z, b.b.z) + (isPost ? 0 : b.half.y)
                                guard low < z + 0.3, high > z - under else { continue }
                                func off(_ q: SIMD2<Double>) -> Double {
                                    simd_distance(
                                        q,
                                        b.a.xy + way * (isPost ? 0 : min(1, max(0, simd_dot(q - b.a.xy, way) / long)))
                                    ) - b.half.x
                                }
                                guard off(p) < wide else { continue }
                                if stride(from: -wide, through: wide, by: 0.1)
                                    .contains(where: { off(p + right * $0) < 0 })
                                { struck = struck ?? (
                                    away,
                                    isPost ? "a post" : low > h.high - 1 ? "the roof" : "a wall"
                                ) }
                            }
                        }
                    }
                    #expect(
                        struck == nil,
                        "\(h.name): \(index.file.lines[i].name) goes through \(struck?.what ?? "") \(struck?.metres ?? 0) m from its end"
                    )
                }
            }
            #expect(ends > 0, "\(h.name)")
        }
    }

    /// In the mesh a hall is where it is, as high as it is, and seen from near and far; what is damaged of the file is left out, and nothing beside it.
    @Test(arguments: ["\n", "\r\n"]) func aHallIsBuiltWhereItStands(_ end: String) throws {
        let text = [
            "# x",
            "hall 7.9 46.5 800 20 10 Some Place",
            "-10 -5 4 -10 5 4 0.2 4 1",
            "1 2 3",
            "0 0 nan 0 0 0 1 1 1",
            "3 3 3 3 3 3 1 1 1",
            "0 0 0 1 1 1 0 1 1",
            "-10 0 9 10 0 9 5 0.25 1",
            "hall x 46.5 800 20 10 Bad",
            "0 0 0 1 1 1 1 1 1",
            "hall 7.9 46.5 1e300 20 10 Too High",
            "0 0 0 1 1 1 1 1 1",
            "hall 7.95 46.5 700 20 10 Another",
            "0 0 0 0 0 9 0.2 0.2 0"
        ].joined(separator: end)
        let halls = CablewayHall.read(text), hall = try #require(halls.first)
        #expect(halls.map(\.name) == ["Some Place", "Another"] && halls.map(\.bars.count) == [2, 1] && CablewayHall
            .read("1 2 3").isEmpty)
        let eye = LocalFrame(hall.middle).place(SIMD2(300, -400)), m = CablewayPart.mesh(
            CablewayIndex(try Self.file([]), halls: [hall]),
            eye
        ), mast = try #require(m.masts.first)
        #expect(m.masts.count == 1 && m.lines.count == 1 && mast.boxes == mast.plain && mast.boxes.count == 2 && mast
            .rounds.isEmpty)
        let wall = Self.ends(m.beams[0]), roof = Self.ends(m.beams[1])
        #expect(simd_distance(wall.a, SIMD3(-310, 395, 804 - m.base)) < 0.1 && simd_distance(
            wall.b,
            SIMD3(-310, 405, 804 - m.base)
        ) < 0.1 && simd_distance(roof.b, SIMD3(-290, 400, 809 - m.base)) < 0.1)
        // (the wall goes north and is thin to the east; the roof goes east and is wide to the north)
        #expect((m.beams[0].turn == 0 || m.beams[0].turn == 255) && m.beams[1].turn == 128 && m.beams[1].wideA == 250)
        #expect(CablewayPart.mesh(
            CablewayIndex(try Self.file([]), halls: halls),
            LocalFrame(hall.middle).place(SIMD2(20_000, 0))
        ).masts.isEmpty)
        // (the same of the legs' land)
        let feet = CablewayFeet([
            "# x",
            "7.000002 46.000002 -12 30 4 -50",
            "7.1 46.1 1 2 3",
            "7.2 46.2 1 2 3 nan",
            "7.3 46.3 1 2 3 99999"
        ].joined(separator: end))
        #expect(feet.count == 1 && feet
            .under(CLLocationCoordinate2D(latitude: 46.0000021, longitude: 7.0000019)) == SIMD4(
                -1.2,
                3,
                0.4,
                -5
            ) && feet.under(CLLocationCoordinate2D(latitude: 46.1, longitude: 7.1)) == nil)
    }

    /// The new valley station of Stechelberg from both sides, to be looked at.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil), arguments: [
        false,
        true
    ]) func aHallIsDrawn(_ isDark: Bool) async throws {
        let hall = try #require(Self.halls.first { $0.name.contains("Stechelberg") }),
            part = CablewayPart(CablewayRopes(
                file: { CablewayFile.whole },
                halls: { Self.halls }
            ))
        let made = await WorldPicture(
            size: CGSize(width: 800, height: 500),
            scale: 2,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(GridPart(hall.middle, height: 861)); $0.add(part) }
        let p = try #require(made)
        p.renderer.context.look = isDark ? .dark : .light
        for turn in [120.0, 300] {
            let camera = p.camera(hall.middle.latitude, hall.middle.longitude, 18, 60, turn)
            #expect(await p.rest(camera, within: 60, isStill: true) { part.numbers.draws > 0 })
            #expect(await p.draw(camera).error == nil && part.numbers.draws <= 4)
            // (its roof is there: another tone than the land)
            let f = try #require(p.renderer.frame), roof = try #require(f.point(f.metres(
                hall.middle,
                height: hall.floor + hall.high
            ))), land = try #require(f.point(f.metres(LocalFrame(hall.middle).place(SIMD2(-25, 70)), height: 861)))
            let tones = p.colours([roof, land])
            #expect(simd_distance(tones[0], tones[1]) > 0.02, "\(tones)")
            if let to = ProcessInfo.processInfo
                .environment["PICTURES"] { p.write("\(to)/hall-\(Int(turn))-\(isDark).png") }
        }
    }

    /// The densest ski areas, looked at from near, from halfway and from afar to all four sides: at most 40,000 triangles, and next to nothing of the main thread.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil),
        arguments: [("Zermatt", 46.0, 7.735, 1900.0), ("Verbier", 46.09, 7.25, 1900), ("Laax", 46.84, 9.21, 1500)]
    )
    func theDensestSkiAreasStayLight(_ name: String, _ lat: Double, _ lon: Double, _ height: Double) async throws {
        let at = CLLocationCoordinate2D(latitude: lat, longitude: lon),
            part = CablewayPart(CablewayRopes(file: { CablewayFile.whole }))
        let made = await WorldPicture(
            size: CGSize(width: 400, height: 860),
            scale: 1,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(GridPart(at, height: height)); $0.add(part) }
        let p = try #require(made)
        var most = (triangles: 0, draws: 0, masts: 0), times: [Double] = []
        for zoom in [16.5, 14.5, 13] {
            for turn in [0.0, 90, 180, 270] {
                let isThere = await p
                    .rest(p.camera(lat, lon, zoom, 60, turn), within: 60, isStill: true) { part.numbers.masts > 0 }
                #expect(isThere, "\(zoom) \(turn)")
                let n = part.numbers, frame = try #require(p.renderer.frame)
                most = (max(most.triangles, n.triangles), max(most.draws, n.draws), n.masts)
                for _ in 0 ..< 30 {
                    let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    _ = part.prepare(frame, p.renderer.context)
                    times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
                }
            }
        }
        times.sort()
        print("CABLEWAYS \(name): at most \(most.triangles) triangles and \(most.draws) draws of \(most.masts) masts, main thread " +
            String(
                format: "%.3f ms, 95 of 100 %.3f",
                times[times.count / 2],
                times[times.count * 95 / 100]
            ) + ", \(part.numbers.bytes / 1024) KB")
        #expect(most.triangles <= 40_000 && most.draws <= 4)
    }

    /// As many as there are in the densest ski areas: what is made of them, and how long that takes.
    @Test(arguments: [
        ("Zermatt", 46.0, 7.735),
        ("Verbier", 46.09, 7.25),
        ("Laax", 46.84, 9.21)
    ]) func aWholeSkiAreaIsSmall(_ name: String, _ lat: Double, _ lon: Double) throws {
        let index = CablewayIndex(try #require(CablewayFile.whole)), at = CLLocationCoordinate2D(
            latitude: lat,
            longitude: lon
        ), lines = index.near(at, 9400)
        let clock = ContinuousClock(), began = clock.now, m = CablewayPart.mesh(index, at),
            took = began.duration(to: clock.now)
        let bytes = m.beams.count * 32 + m.corners.count * 16
        print(
            "CABLEWAYS \(name): \(lines.count) lines, \(m.masts.count) masts, \(m.beams.count) beams, \(m.chunks.count) chunks, \(bytes / 1024) KB, \(took)"
        )
        #expect(lines.count > 20 && bytes < 1 << 20)
    }
}
