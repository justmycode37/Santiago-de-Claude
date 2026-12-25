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

    struct Spot { var x: Double, y: Double, ground: Double, rope: Double, kind = CablewayFile.SpotKind.tube, sag = 0.0 }
    struct Made { var kind = CablewayFile.Kind.gondola, gauge: Float = 5, ropes: UInt8 = 1, spots: [Spot] }

    /// Lines in metres round `middle` and above the sea, as `make-cableways.py` writes them.
    static func file(_ lines: [Made]) throws -> CablewayFile {
        func number(_ v: Int) -> [UInt8] { var v = v, out: [UInt8] = []; repeat { out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7 } while v > 0; return out }
        func word(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(v).littleEndian) { Array($0) } }
        func signed(_ v: [Int]) -> [UInt8] { v.flatMap { number($0 << 1 ^ $0 >> 63) } }
        func steps(_ v: [Int]) -> [UInt8] { signed(zip(v, [0] + v).map { $0 - $1 }) }
        let spots = lines.flatMap(\.spots), places = spots.map { frame.place(SIMD2($0.x, $0.y)) }
        let columns: [[UInt8]] = [lines.flatMap { number($0.spots.count) }, lines.map { $0.kind.rawValue | 128 }, lines.indices.flatMap { word($0 + 1) }, lines.flatMap { _ in number(0) }, lines.flatMap { _ in number(0) },
                                  lines.flatMap { number(Int(($0.gauge * 100).rounded())) }, lines.map(\.ropes), lines.flatMap { _ in number(20) }, lines.flatMap { _ in number(8) }, Array(lines.indices.map { "Line \($0)" }.joined(separator: "\n").utf8),
                                  spots.map(\.kind.rawValue), steps(places.map { Int(($0.longitude * 5e5).rounded()) }), steps(places.map { Int(($0.latitude * 5e5).rounded()) }), steps(spots.map { Int(($0.ground * 10).rounded()) }),
                                  signed(spots.map { Int((($0.rope - $0.ground) * 10).rounded()) }), spots.flatMap { number(Int(($0.sag * 10).rounded())) }]
        let raw = Data(word(lines.count) + word(spots.count) + columns.flatMap { word($0.count) + $0 })
        return try #require(CablewayFile(Data("SNCW".utf8) + Data(word(Int(CablewayFile.version)) + word(raw.count)) + ((raw as NSData).compressed(using: .zlib) as Data)))
    }
    /// Up to the east over two masts, the second one where the line turns a little to the left.
    static let slope = Made(spots: [Spot(x: 0, y: 0, ground: 500, rope: 505, kind: .station, sag: 2), Spot(x: 200, y: 0, ground: 520, rope: 535, sag: 8), Spot(x: 500, y: 0, ground: 600, rope: 620, sag: 1), Spot(x: 700, y: 60, ground: 640, rope: 645, kind: .station)])
    /// A large one with two ropes for each direction over a tower.
    static let tram = Made(kind: .tram, gauge: 8, ropes: 2, spots: [Spot(x: 0, y: 300, ground: 500, rope: 508, kind: .station, sag: 10), Spot(x: 400, y: 300, ground: 560, rope: 610, kind: .lattice, sag: 30), Spot(x: 1200, y: 300, ground: 900, rope: 908, kind: .station)])

    static func rope(_ m: Made) throws -> CablewayRope { try #require(CablewayIndex(try file([m])).ropes[0]) }

    @Test func theRopeGoesOverItsSupportsAndHangsBetweenThem() throws {
        let r = try Self.rope(Self.slope)
        #expect(abs(r.length - (500 + (200.0 * 200 + 60 * 60).squareRoot())) < 0.5)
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
            let a = r.at(s, across: r.half), b = r.at(s, across: -r.half), t = r.toward(s), apart = simd_dot(a.xy - b.xy, SIMD2(t.y, -t.x))
            #expect(abs(apart - 5) < 0.1, "\(s): \(apart)")
        }
        let there = r.project(Self.frame.place(SIMD2(350, 40)))
        #expect(abs(there.along - 350) < 0.5 && abs(there.away - 40) < 0.5)
    }

    @Test func whatHasNoLengthIsLeftOut() throws {
        let at = Spot(x: 0, y: 0, ground: 500, rope: 505, kind: .station)
        let index = CablewayIndex(try Self.file([Made(spots: [at, at]), Self.slope]))
        #expect(index.ropes[0] == nil && index.ropes[1] != nil)
        #expect(index.near(Self.middle, 1000) == [1] && index.near(Self.frame.place(SIMD2(0, 3000)), 1000) == [])
        #expect(CablewayMesh(index, [0], round: Self.frame).beams.isEmpty)
    }

    private static func ends(_ b: CablewayMesh.Beam) -> (a: SIMD3<Double>, b: SIMD3<Double>) { (SIMD3(Double(b.ax), Double(b.ay), Double(b.az)), SIMD3(Double(b.bx), Double(b.by), Double(b.bz))) }

    @Test func aMastStandsPlumbInTheGroundUnderItsRopes() throws {
        let m = CablewayMesh(CablewayIndex(try Self.file([Self.slope])), [0], round: Self.frame)
        #expect(m.masts.count == 4)
        let mast = m.masts[2], shaft = Self.ends(m.beams[Int(mast.rounds.lowerBound)]), foot = Self.ends(m.beams[Int(mast.boxes.lowerBound)])
        #expect(abs(shaft.a.x - shaft.b.x) < 0.01 && abs(shaft.a.y - shaft.b.y) < 0.01 && abs(shaft.a.x - 500) < 0.3)
        #expect(foot.a.z + m.base < 600 - 3 && foot.b.z + m.base > 600 && shaft.a.z + m.base < 600)
        // (its head is right under the rope)
        #expect(shaft.b.z + m.base < 620 && shaft.b.z + m.base > 618.5)
        // (the crossarm halves the angle of the line, and reaches both ropes)
        let arms = m.beams[Int(mast.boxes.lowerBound)..<Int(mast.boxes.upperBound)].map(Self.ends).filter { abs($0.a.z - $0.b.z) < 0.1 && simd_distance($0.a.xy, $0.b.xy) > 2 && simd_distance($0.a.xy, shaft.a.xy) < 0.1 }
        #expect(arms.count == 2)
        let turn = atan2(60.0, 200) / 2, across = SIMD2(sin(turn), -cos(turn))
        for a in arms { #expect(abs(abs(simd_dot(simd_normalize(a.b.xy - a.a.xy), across)) - 1) < 0.002) }
        // (taller ones are stouter)
        #expect(m.beams[Int(mast.rounds.lowerBound)].wideA > m.beams[Int(m.masts[1].rounds.lowerBound)].wideA)
    }

    @Test func fromFarAwayAMastIsAFewBeams() throws {
        let m = CablewayMesh(CablewayIndex(try Self.file([Self.slope, Self.tram])), [0, 1], round: Self.frame)
        for t in m.masts where t.near <= 1 { #expect(t.plain.count <= 2 && t.boxes.count + t.rounds.count <= 14) }
        let tower = m.masts.first { $0.near > 1 }
        #expect(tower.map { $0.plain.count <= 60 && $0.boxes.count <= 160 } == true, "\(tower?.plain.count ?? 0) \(tower?.boxes.count ?? 0)")
        for t in m.masts { #expect(Int(max(t.boxes.upperBound, t.rounds.upperBound, t.plain.upperBound)) <= m.beams.count) }
    }

    @Test func theRopesAreWhereTheyAreSaidToBe() throws {
        let index = CablewayIndex(try Self.file([Self.slope, Self.tram])), m = CablewayMesh(index, [0, 1], round: Self.frame)
        // (one more corner than there are chunks of them, and each chunk holds its pieces)
        #expect(m.corners.count == m.chunks.count * CablewayMesh.chunk + 1)
        for (i, c) in m.chunks.enumerated() {
            for k in 0..<CablewayMesh.chunk where m.corners[i * CablewayMesh.chunk + k].look & CablewayMesh.Corner.goesOn != 0 {
                for p in m.corners[(i * CablewayMesh.chunk + k)...(i * CablewayMesh.chunk + k + 1)] { #expect(simd_distance(SIMD3(p.x, p.y, p.z), SIMD3(c.x, c.y, c.z)) < c.reach + 0.01) }
            }
        }
        // (a piece never leads from one rope to another)
        let far = m.corners.indices.dropLast().filter { m.corners[$0].look & CablewayMesh.Corner.goesOn != 0 }.map { i in simd_distance(SIMD3(m.corners[i].x, m.corners[i].y, m.corners[i].z), SIMD3(m.corners[i + 1].x, m.corners[i + 1].y, m.corners[i + 1].z)) }.max() ?? 0
        #expect(far < 260, "\(far)")
        let r = try #require(index.ropes[0]), on = m.corners.contains { c in simd_distance(SIMD3(Double(c.x), Double(c.y), Double(c.z) + m.base), r.at(200, across: r.half)) < 0.05 }
        #expect(on)
    }

    /// Four draws, however many lines there are, no error of the graphics chip, and what was made is given back.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func theyAreDrawn() async throws {
        let ropes = CablewayRopes(file: { try? Self.file([Self.slope, Self.tram]) }), part = CablewayPart(ropes)
        let made = await WorldPicture(size: CGSize(width: 800, height: 500), scale: 2, feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { $0.add(GridPart(Self.middle, height: 500)); $0.add(part) }
        let p = try #require(made)
        for (name, x, zoom, pitch, turn, isDark) in [("near", 200.0, 17.6, 60.0, 30.0, false), ("tower", 400, 16.6, 60, 20, false), ("far", 500, 14.5, 60, 0, true)] {
            let at = Self.frame.place(SIMD2(x, name == "tower" ? 300 : 0)), camera = p.camera(at.latitude, at.longitude, zoom, pitch, turn)
            p.renderer.context.look = isDark ? .dark : .light
            let isThere = await p.rest(camera, within: 60, isStill: true) { part.numbers.draws > 0 }
            #expect(isThere && part.numbers.draws <= 4, "\(name): \(part.numbers)")
            let error = await p.draw(camera).error
            #expect(error == nil)
            if let to = ProcessInfo.processInfo.environment["PICTURES"] { p.write("\(to)/cableway-\(name).png") }
        }
        #expect(part.builds == 1)
        // (over the flat map there is nothing of them)
        await p.draw(p.camera(Self.middle.latitude, Self.middle.longitude, 16, 0))
        #expect(part.numbers.draws == 0)
        let used = p.renderer.gpu.arena.used
        p.renderer.context.isSeen = false
        part.shrink()
        for _ in 0..<6 { await p.draw(p.camera(Self.middle.latitude, Self.middle.longitude, 16, 0)) }
        #expect(p.renderer.gpu.arena.used < used)
    }

    /// The densest ski areas, looked at from near, from halfway and from afar to all four sides: at most 40,000 triangles, and next to nothing of the main thread.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil), arguments: [("Zermatt", 46.0, 7.735, 1900.0), ("Verbier", 46.09, 7.25, 1900), ("Laax", 46.84, 9.21, 1500)])
    func theDensestSkiAreasStayLight(_ name: String, _ lat: Double, _ lon: Double, _ height: Double) async throws {
        let at = CLLocationCoordinate2D(latitude: lat, longitude: lon), part = CablewayPart(CablewayRopes(file: { CablewayFile.whole }))
        let made = await WorldPicture(size: CGSize(width: 400, height: 860), scale: 1, feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { $0.add(GridPart(at, height: height)); $0.add(part) }
        let p = try #require(made)
        var most = (triangles: 0, draws: 0, masts: 0), times: [Double] = []
        for zoom in [16.5, 14.5, 13] {
            for turn in [0.0, 90, 180, 270] {
                let isThere = await p.rest(p.camera(lat, lon, zoom, 60, turn), within: 60, isStill: true) { part.numbers.masts > 0 }
                #expect(isThere, "\(zoom) \(turn)")
                let n = part.numbers, frame = try #require(p.renderer.frame)
                most = (max(most.triangles, n.triangles), max(most.draws, n.draws), n.masts)
                for _ in 0..<30 {
                    let began = ContinuousClock.now
                    _ = part.prepare(frame, p.renderer.context)
                    let d = began.duration(to: .now)
                    times.append(Double(d.components.attoseconds) / 1e15)
                }
            }
        }
        times.sort()
        print("CABLEWAYS \(name): at most \(most.triangles) triangles and \(most.draws) draws of \(most.masts) masts, main thread " + String(format: "%.3f ms, 95 of 100 %.3f", times[times.count / 2], times[times.count * 95 / 100]) + ", \(part.numbers.bytes / 1024) KB")
        #expect(most.triangles <= 40_000 && most.draws <= 4)
    }

    /// As many as there are in the densest ski areas: what is made of them, and how long that takes.
    @Test(arguments: [("Zermatt", 46.0, 7.735), ("Verbier", 46.09, 7.25), ("Laax", 46.84, 9.21)]) func aWholeSkiAreaIsSmall(_ name: String, _ lat: Double, _ lon: Double) throws {
        let index = CablewayIndex(try #require(CablewayFile.whole)), at = CLLocationCoordinate2D(latitude: lat, longitude: lon), lines = index.near(at, 9400)
        let clock = ContinuousClock(), began = clock.now, m = CablewayMesh(index, lines, round: LocalFrame(at)), took = began.duration(to: clock.now)
        let bytes = m.beams.count * 32 + m.corners.count * 16
        print("CABLEWAYS \(name): \(lines.count) lines, \(m.masts.count) masts, \(m.beams.count) beams, \(m.chunks.count) chunks, \(bytes / 1024) KB, \(took)")
        #expect(lines.count > 20 && bytes < 1 << 20)
    }
}
