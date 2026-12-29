// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The mouths of tunnels: their file, the land that opens for them, and what is built of them.
struct TunnelTests {
    static let whole: TunnelIndex? = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/tunnels.bin"))
        .flatMap(TunnelFile.init).map(TunnelIndex.init)

    /// A front as `make-tunnels.py` writes it, places in metres round its middle, which way in is the north.
    struct Front {
        var lat = 46.8, lon = 8.2, sea = 700.0, turn = 0.0, top = 8.0, side = 6.0, fill = 2.0, parts: Int?
        /// The top of its wall at both ends, if that is lower.
        var sideUp: Double?
        var wings: [[Double]] = [[-4, 0, -9, -14, 7, 2]]
        var holes = [Hole()]
    }
    struct Hole {
        var kind: UInt8 = 8, wide = 5.4, high = 5.9, deep = 1.0, earth = 0.0, tracks = [0.0], before = SIMD3(
            0.0,
            -8,
            0
        ),
            line = [
                SIMD3(0.0, 0, 0),
                SIMD3(0, 20, 0.2),
                SIMD3(1, 36, 0.4)
            ]
        /// Metres its ceiling is lower over each of these than at the front; none: nowhere.
        var lower: [Double] = []
    }
    /// A gallery along the way to the north, open to the left.
    struct Roof {
        var lat = 46.8, lon = 8.2, sea = 700.0, kind = 3 | 8, high = 5.0, ways: [Double] = []
        /// Left and right edge, floor; then the way beside the left edge and the roof on both sides; and how high over the floor something runs right beside the left and the right edge from there on, if there are such numbers.
        var corners: [[Double]] = [
            [-5, -30, 5, -30, 0, 5, 6, 7],
            [-5, 0, 5, 0, 1, 5, 6, 7],
            [-7, 30, 3, 32, 1.5, 5, 6.5, 7]
        ]
    }
    /// A road's tunnel from mouth to mouth: latitude, longitude, metres above the sea.
    struct Passage { var kind = 3,
                         places = [SIMD3(46.8, 8.2, 700.0), SIMD3(46.805, 8.2, 720), SIMD3(46.81, 8.205, 710)]
    }
    /// A way over a floor: places in metres round (46.8, 8.2).
    struct Over { var kind = 3, places = [SIMD2(0.0, 0), SIMD2(0, 50)] }
    static func file(
        _ fronts: [Front],
        roofs: [Roof] = [],
        passages: [Passage] = [],
        overs: [Over] = [],
        version: Int = TunnelFile.version,
        after: [UInt8] = []
    ) throws -> Data {
        func number(_ v: Int) -> [UInt8] {
            var v = v,
                out: [UInt8] = []; repeat
            {
                out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7
            } while v >
                0; return out
        }
        func word(_ v: Int) -> [UInt8] {
            withUnsafeBytes(of: UInt32(v).littleEndian) { Array($0) }
        }
        func fold(_ v: Int) -> [UInt8] {
            number(v << 1 ^ v >> 63)
        }
        func steps(_ v: [Int]) -> [UInt8] {
            var last = 0; return v.flatMap { x in
                defer { last = x }; return fold(x - last)
            }
        }
        func cm(_ v: Double) -> Int {
            Int((v * 100).rounded())
        }
        let wings = fronts.flatMap(\.wings), holes = fronts.flatMap(\.holes),
            lines = holes.flatMap { h in h.line.indices.map { $0 == 0 ? h.line[0] : h.line[$0] - h.line[$0 - 1] } }
        var all: [[UInt8]] = [
            steps(fronts.map { Int(($0.lon * 4e6).rounded()) }),
            steps(fronts.map { Int(($0.lat * 4e6).rounded()) }),
            steps(fronts.map { cm($0.sea) })
        ]
        all += [fronts.flatMap { number(cm($0.turn)) }, fronts.flatMap { number(cm($0.top)) }]
        for _ in 0 ..< 2 { all += [
            fronts.flatMap { number(cm($0.side)) },
            fronts.flatMap { number(cm($0.sideUp ?? $0.top)) }
        ] }
        all += [
            fronts.flatMap { number(Int($0.fill * 10)) },
            fronts.flatMap { number($0.parts ?? $0.wings.count | $0.holes.count << 2) }
        ]
        all += [
            wings.flatMap { $0[0 ..< 4].flatMap { fold(cm($0)) } },
            wings.flatMap { $0[4 ..< 6].flatMap { fold(cm($0)) } }
        ]
        all += [
            holes.flatMap { number(Int($0.kind)) },
            holes.flatMap { number(cm($0.wide)) },
            holes.flatMap { number(cm($0.high)) },
            holes.flatMap { number(Int($0.deep * 10)) },
            holes.flatMap { number(Int($0.earth * 10)) },
            holes.flatMap { number($0.tracks.count | $0.line.count << 3) }
        ]
        all += [
            holes.flatMap { fold(cm($0.before.x)) + fold(cm($0.before.y)) },
            holes.flatMap { fold(cm($0.before.z)) },
            holes.flatMap { $0.tracks.flatMap { fold(cm($0)) } }
        ]
        all += [
            lines.flatMap { fold(cm($0.x)) + fold(cm($0.y)) },
            lines.flatMap { fold(cm($0.z)) },
            holes.flatMap { h in h.line.indices.flatMap { number(cm($0 < h.lower.count ? h.lower[$0] : 0)) } }
        ]
        all += [
            steps(roofs.map { Int(($0.lon * 4e6).rounded()) }),
            steps(roofs.map { Int(($0.lat * 4e6).rounded()) }),
            steps(roofs.map { cm($0.sea) })
        ]
        all += [
            roofs.flatMap { number($0.kind) },
            roofs.flatMap { number(cm($0.high)) },
            roofs.flatMap { number($0.ways.count | $0.corners.count << 3) },
            roofs.flatMap { $0.ways.flatMap { fold(cm($0)) } }
        ]
        /// Each number of a corner from the same of the one before.
        func moved(_ some: Range<Int>) -> [UInt8] {
            roofs.flatMap { r in r.corners.indices.flatMap { i in
                some.flatMap { k in fold(cm(r.corners[i][k]) - (i == 0 ? 0 : cm(r.corners[i - 1][k]))) }
            } }
        }
        all += [
            moved(0 ..< 4),
            moved(4 ..< 5),
            roofs.flatMap { $0.corners.flatMap { number(cm($0[5])) } },
            roofs.flatMap { $0.corners.flatMap { number(cm($0[6])) + number(cm($0[7])) } }
        ]
        all
            .append(roofs.flatMap { $0.corners.flatMap { c in
                [8, 9].flatMap { number($0 < c.count && c[$0].isFinite ? 1 + Int((20 - c[$0] * 10).rounded()) : 0) }
            } })
        let places = passages.flatMap(\.places), lon = places.map { Int(($0.y * 4e6).rounded()) },
            lat = places.map { Int(($0.x * 4e6).rounded()) }
        func step(_ v: [Int], _ i: Int) -> [UInt8] {
            fold(v[i] - (i > 0 ? v[i - 1] : 0))
        }
        all += [
            passages.flatMap { number($0.kind | $0.places.count << 3) },
            places.indices.flatMap { step(lon, $0) + step(lat, $0) },
            steps(places.map { cm($0.z) })
        ]
        let ends = overs.flatMap(\.places)
            .map { LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)).place($0) },
            x = ends.map { Int(($0.longitude * 4e6).rounded()) }, y = ends.map { Int(($0.latitude * 4e6).rounded()) }
        all += [
            overs.flatMap { number($0.kind | $0.places.count << 3) },
            ends.indices.flatMap { step(x, $0) + step(y, $0) }
        ]
        let tracks = holes.reduce(0) { $0 + $1.tracks.count }, edges = roofs.reduce(0) { $0 + $1.corners.count },
            ways = roofs.reduce(0) { $0 + $1.ways.count }
        let head: [Int] = [
            fronts.count,
            wings.count,
            holes.count,
            tracks,
            lines.count,
            roofs.count,
            edges,
            ways,
            passages.count,
            places.count,
            overs.count,
            ends.count
        ]
        var bytes: [UInt8] = head.flatMap(word)
        for a in all { bytes += word(a.count) + a }
        let raw = Data(bytes + after)
        return Data("SNTN".utf8) + Data(word(version) + word(raw.count)) +
            (try (raw as NSData).compressed(using: .zlib) as Data)
    }

    // MARK: The file

    @Test func theFileReadsBack() throws {
        let f = try #require(TunnelFile(try Self.file([
            Front(),
            Front(
                lat: 46.9,
                turn: 90,
                wings: [],
                holes: [Hole(kind: 3 | 16, wide: 8.4, high: 5, tracks: []), Hole(deep: 9, earth: 4)]
            )
        ])))
        #expect(f.fronts.count == 2 && f.wings.count == 1 && f.holes.count == 3 && f.tracks == [0, 0] && f.points
            .count == 9)
        let a = f.fronts[0], b = f.fronts[1]
        #expect(abs(a.place.latitude - 46.8) < 1e-6 && abs(b.place.latitude - 46.9) < 1e-6 && a.sea == 700 && a
            .top == 8 && a.fill == 2 && a.holes == 0 ..< 1 && b.holes == 1 ..< 3 && b.wings.isEmpty)
        #expect(simd_distance(a.inward, SIMD2(0, 1)) < 1e-9 && simd_distance(b.inward, SIMD2(-1, 0)) < 1e-9)
        #expect(f.wings[0].from == SIMD3(-4, 0, 7) && f.wings[0].to == SIMD3(-9, -14, 2))
        #expect(f.holes[0].way == .rail && f.holes[0].isArch && !f.holes[0].isThrough && f.holes[1].way == .road && f
            .holes[1].isThrough && !f.holes[1].isArch && f.holes[2].deep == 9 && f.holes[2].earth == 4 && f.holes[0]
            .earth == 0)
        #expect(f.points[2] == SIMD3(1, 36, 0.4) && f.holes[0].before == SIMD3(0, -8, 0))
    }

    @Test func aGalleryReadsBack() throws {
        let f = try #require(TunnelFile(try Self.file(
            [Front()],
            roofs: [Roof(), Roof(lat: 46.9, kind: 0 | 16 | 1 << 5 | 2 << 7, ways: [-4])]
        ))), a = f.roofs[0], b = f.roofs[1], c = f.corners[2]
        #expect(f.roofs.count == 2 && f.corners.count == 6 && a.way == .road && a.isOpenLeft && !a.isOpenRight && a
            .first == .open && a.last == .open && a.sea == 700 && a.high == 5 && a.ways == [0] && a.corners == 0 ..< 3)
        #expect(b.way == .rail && !b.isOpenLeft && b.isOpenRight && b.first == .more && b.last == .tunnel && b.ways == [
            0,
            -4
        ] && b.corners == 3 ..< 6 && abs(b.place.latitude - 46.9) < 1e-6)
        #expect(simd_distance(c.left, SIMD2(-7, 30)) < 1e-9 && simd_distance(c.right, SIMD2(3, 32)) < 1e-9 &&
            abs(c.floor - 1.5) < 1e-9 && c.way == 5 && c.leftUp == 6.5 && c.rightUp == 7)
        #expect(f.corners.allSatisfy { $0.besideLeft == nil && $0.besideRight == nil })
        let beside = try #require(TunnelFile(try Self.file(
            [Front()],
            roofs: [Roof(corners: [
                [-5, -30, 5, -30, 0, 5, 6, 7, -1.2, .nan],
                [-5, 0, 5, 0, 1, 5, 6, 7, .nan, 2],
                [-7, 30, 3, 32, 1.5, 5, 6.5, 7]
            ])]
        ))).corners
        #expect(abs((beside[0].besideLeft ?? 9) + 1.2) < 1e-9 && beside[0].besideRight == nil && beside[1]
            .besideLeft == nil && beside[1].besideRight == 2 && beside[2].besideLeft == nil)
        func isRead(_ change: (inout Roof) -> Void) throws
            -> Bool
        {
            var r = Roof(); change(&r); return TunnelFile(try Self.file(
                [Front()],
                roofs: [r]
            )) != nil
        }
        #expect(try isRead { _ in })
        // (one by one: Xcode 27 gives up on all of them in one list)
        var wrong: [(inout Roof) -> Void] = []
        wrong.append { $0.lat = 40 }
        wrong.append { $0.kind = 3 }
        wrong.append { $0.kind = 7 | 8 }
        wrong.append { $0.kind = 3 | 8 | 3 << 5 }
        wrong.append { $0.kind = 3 | 8 | 1 << 9 }
        wrong.append { $0.high = 1 }
        wrong.append { $0.high = 20 }
        wrong.append { $0.ways = [30] }
        wrong.append { $0.corners = [$0.corners[0]] }
        wrong.append { $0.corners[1] = $0.corners[0] }
        wrong.append { $0.corners[1][0] = $0.corners[0][0]; $0.corners[1][1] = $0.corners[0][1] }
        wrong.append { $0.corners[1][2] = $0.corners[0][2]; $0.corners[1][3] = $0.corners[0][3] }
        wrong.append { $0.corners[2] = $0.corners[0] }
        wrong.append { $0.corners[2] = [5, -20, -5, -20, 0, 5, 6, 7] }
        wrong.append { $0.corners = [[0, -30, 0, -20, 0, 5, 6, 7], [0, 0, 0, 10, 1, 5, 6, 7]] }
        wrong.append { $0.corners[2][1] = 900 }
        wrong.append { $0.corners[0][2] = -4 }
        wrong.append { $0.corners[0][5] = 12 }
        wrong.append { $0.corners[0][6] = 0.5 }
        wrong.append { $0.corners[0][7] = 60 }
        wrong.append { $0.corners[1][4] = 200 }
        wrong.append { $0.corners[0] += [-24, 0] }
        for change in wrong { #expect(try !isRead(change)) }
    }

    /// Kept land and painted ground go by this number: the same for the same bytes, whether the file was read or not, another as soon as one of them is.
    @Test func theFileHasANumber() throws {
        let data = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/tunnels.bin"),
            own = TunnelFile.fingerprint(of: data)
        #expect(try #require(Self.whole).file.fingerprint == own && TunnelFile
            .fingerprint(of: data.dropLast()) != own && TunnelFile.fingerprint(of: data.dropFirst()) != own)
        #expect(ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] == nil || TunnelFile.appFingerprint == own)
        func version(_ tunnels: UInt64) -> Int {
            LandStore.cacheVersion(
                day: 1,
                version: "v",
                meshVersion: 1,
                build: "1",
                cuts: [],
                tunnels: tunnels
            )
        }
        #expect(version(own) == version(own) && version(own) != version(0))
    }

    @Test func aPassageReadsBack() throws {
        let f = try #require(TunnelFile(try Self.file(
            [Front()],
            passages: [Passage(), Passage(kind: 2, places: [SIMD3(47, 9, 400), SIMD3(47.01, 9, 401)])]
        )))
        #expect(f.passages.count == 2 && f.passages[0].way == .road && f.passages[0].places == 0 ..< 3 && f.passages[1]
            .way == .motorway && f.passages[1].places == 3 ..< 5)
        #expect(f.places[2] == SIMD3(32_820_000, 187_240_000, 71_000) && f.places[3] == SIMD3(
            36_000_000,
            188_000_000,
            40_000
        ))
        let g = try #require(TunnelFile(try Self.file(
            [Front()],
            passages: [Passage()],
            overs: [Over(), Over(kind: 0, places: [SIMD2(0, 0), SIMD2(30, 40), SIMD2(90, 50)])]
        )))
        #expect(g.overs.count == 2 && g.overs[0].way == .road && g.overs[0].places == 0 ..< 2 && g.overs[1]
            .way == .rail && g.overs[1].places == 2 ..< 5 && g.overPlaces[0] == SIMD2(
                32_800_000,
                187_200_000
            ) && g.overPlaces[4].x > g.overPlaces[3].x)
        for o in [Over(kind: 6), Over(places: [.zero]), Over(places: [.zero, SIMD2(900_000, 0)])] {
            #expect(TunnelFile(try Self.file(
                [Front()],
                overs: [o]
            )) == nil)
        }
        for p in [
            Passage(kind: 0),
            Passage(kind: 5),
            Passage(kind: 6),
            Passage(places: [SIMD3(46.8, 8.2, 700)]),
            Passage(places: [SIMD3(46.8, 8.2, 700), SIMD3(46.8, 12, 700)]),
            Passage(places: [SIMD3(46.8, 8.2, 700), SIMD3(46.81, 8.2, 6000)])
        ] {
            #expect(TunnelFile(try Self.file([Front()], passages: [p])) == nil)
        }
    }

    /// Cut off or with a byte wrong it is refused or read, never a crash; also what unpacks well.
    @Test func brokenFilesDoNotCrash() throws {
        let good = try Self.file(
            [Front(), Front(lat: 46.9)],
            roofs: [Roof(lat: 46.85, ways: [4])],
            passages: [Passage()],
            overs: [Over()]
        )
        for n in 0 ..< good.count { #expect(TunnelFile(good.prefix(n)) == nil) }
        let old = try Self.file([Front()], version: 1), longer = try Self.file([Front()], after: [0])
        #expect(TunnelFile(old) == nil && TunnelFile(longer) == nil)
        // (the land of the places above, a few squares each)
        let tiles = try [46.8, 46.85, 46.9].flatMap { lat in try [15, 17].map { level in
            let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: lat, longitude: 8.2))
            return (
                k,
                LandGrid.rect(k),
                try LandMesh(
                    QuantizedMesh(LandTests.tile(6, low: 600, high: 900, normals: true) { x, y in
                        690 + 100 * x + 60 * y
                    }),
                    k
                ).blob()
            )
        } }
        func look(_ d: Data) {
            guard let f = TunnelFile(d) else { return }
            let i = TunnelIndex(f), middle = CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)
            for k in i.cells.keys { _ = TunnelMesh(i, k); _ = i.changes(in: GroundPages.rect(k), level: 15) }
            for (k, r, blob) in tiles {
                let c = i.changes(in: r, level: Int(k.level)); if !c.cuts.isEmpty || !c.tubes
                    .isEmpty
                { _ = LandCut.apply(
                    c.cuts,
                    tubes: c.tubes,
                    to: blob,
                    k
                ) }
            }
            _ = i.floors.through(
                Self.along([SIMD2(0, -50), SIMD2(0, 1500)]).places,
                [SIMD2<Double>](repeating: SIMD2(0, 1), count: 311),
                step: 5
            )
            _ = i.floors.floor(at: middle, toward: SIMD2(0, 1), on: .path)
        }
        for i in 0 ..< good.count { for x: UInt8 in [0x80, 0x7f, 0x01] { var d = good; d[i] ^= x; look(d) } }
        let raw = try (good.subdata(in: 12 ..< good.count) as NSData).decompressed(using: .zlib) as Data
        for i in 0 ..< raw.count { for x: UInt8 in [0x80, 0x40, 0x7f, 0x01] {
            var d = raw
            d[i] ^= x
            look(good.prefix(12) + (try (d as NSData).compressed(using: .zlib) as Data))
        } }
    }

    /// A direction of nothing is some one: what would be no number neither gets into a vertex nor into the land.
    @Test func whatHasNoDirectionIsNoCrash() throws {
        for v in [SIMD2(0.0, 0), SIMD2(.nan, 1), SIMD2(.infinity, 0)] { #expect(simd_length(TunnelMouth.unit(v)) == 1) }
        let k = LandGrid.key(15, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), r = LandGrid.rect(k),
            blob = try LandMesh(
                QuantizedMesh(LandTests.tile(6, low: 600, high: 900, normals: true) { x, _ in 690 + 100 * x }),
                k
            ).blob()
        let some = [
            SIMD2(r.west - r.width, r.north),
            SIMD2(r.west + r.width / 2, r.north + r.height / 2),
            SIMD2(r.west - r.width, r.south)
        ]
        func tube(_ ring: [SIMD2<Double>], top: Double = 1, slope: SIMD2<Double> = .zero) -> LandTube {
            LandTube(
                ring: ring,
                top: top,
                from: some[0],
                slope: slope
            )
        }
        #expect(LandCut.apply([], tubes: [tube(some)], to: blob, k).data != blob.data, "one that lies over the edge")
        for wrong in [
            tube(some, top: .nan),
            tube(some, slope: SIMD2(.nan, 0)),
            tube(some, top: .infinity, slope: SIMD2(-.infinity, 0))
        ] { #expect(LandCut.apply([], tubes: [wrong], to: blob, k).data == blob.data) }
        for ring in [
            [],
            [some[0]],
            [some[0], SIMD2(.nan, .nan), some[2]],
            [some[0], SIMD2(.infinity, 0), some[2]],
            [some[0], some[0], some[0]]
        ] { #expect(LandCut.apply([], tubes: [tube(ring)], to: blob, k).data == blob.data) }
    }

    @Test func whatCannotBeIsRefused() throws {
        func isRead(_ change: (inout Front) -> Void) throws
            -> Bool
        {
            var f = Front(); change(&f); return TunnelFile(try Self.file([f])) != nil
        }
        #expect(try isRead { _ in })
        for change: (inout Front) -> Void in [
            { $0.lat = 40 },
            { $0.lon = 20 },
            { $0.sea = 9000 },
            { $0.turn = 400 },
            { $0.top = 0.1 },
            { $0.side = 90 },
            { $0.fill = 70 },
            { $0.parts = 1 },
            { $0.parts = 9 },
            { $0.holes[0].kind = 7 },
            { $0.holes[0].kind = 6 | 128 },
            { $0.holes[0].wide = 0.2 },
            { $0.holes[0].high = 40 },
            { $0.holes[0].deep = 300 },
            { $0.holes[0].earth = 50 },
            { $0.holes[0].lower = [0, 4.7] },
            { $0.holes[0].line = [.zero] },
            { $0.holes[0].line = [.zero, .zero] },
            { $0.holes[0].line = [.zero, SIMD3(0, 20, 0), .zero] },
            { $0.holes[0].line[2] = SIMD3(1, 5, 0) },
            { $0.holes[0].before.y = -400 },
            { $0.wings[0][3] = -300 },
            { $0.holes[0].line[1].y = 500 },
            { $0.holes[0].tracks = [80] },
            { $0.wings[0] = [0, 0, 0, 0, 1, 1] }
        ] {
            #expect(try !isRead(change))
        }
    }

    // MARK: All of them

    @Test func theAppsFileIsThere() throws {
        let i = try #require(Self.whole), f = i.file
        #expect(f.fronts.count > 3500 && f.holes.count > f.fronts.count && f.roofs.count > 700)
        // (as swisstopo's map has them)
        for (name, lat, lon, way, sea) in [
            ("Göschenen, railway", 46.6628, 8.5888, .rail, 1106.0),
            ("Göschenen, motorway", 46.6717, 8.5924, .motorway, 1065),
            ("Airolo, railway", 46.5283, 8.6037, .rail, 1142),
            ("Brig", 46.3246, 8.0070, .rail, 682),
            ("Kandersteg", 46.4783, 7.6669, .rail, 1197)
        ] as [(String, Double, Double, TunnelFile.Way, Double)] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            let near = f.fronts.filter { a in f.holes[a.holes].contains { $0.way == way } }.map { (
                away: simd_length(at.metres($0.place)),
                sea: $0.sea
            ) }.min { $0.away < $1.away }!
            #expect(near.away < 40 && abs(near.sea - sea) < 4, "\(name): \(near)")
        }
        // Each hole can be built, and each front is found where it is.
        for (n, a) in f.fronts.enumerated() {
            #expect(f.holes[a.holes].allSatisfy { TunnelMouth(f, a, $0) != nil }, "\(n)")
            let x = LocalFrame.x(a.place.longitude), y = LocalFrame.y(a.place.latitude)
            #expect(i
                .fronts(in: MercatorRect(west: x - 1e-9, north: y - 1e-9, east: x + 1e-9, south: y + 1e-9), room: 1)
                .contains(n))
        }
        #expect(i.cells.values.reduce(0) { $0 + $1.fronts.count } == f.fronts.count && i.cells.values
            .reduce(0) { $0 + $1.roofs.count } == f.roofs.count)
    }

    /// Where the land before a mouth is open for some metres only, before the next way over it, its floor is still the road's: as high as swisstopo's land is there, right before the front.
    @Test func theFloorIsTheRoadsWhereTheLandIsOpenForSomeMetresOnly() throws {
        let f = try #require(Self.whole).file
        // (the first seven lay too high before, the four after them too low)
        for (lat, lon, land) in [
            (46.23261, 7.36963, 486.74),
            (45.92376, 8.98052, 274.2),
            (47.39094, 8.17238, 402.85),
            (47.40263, 8.60158, 427.07),
            (46.17726, 7.80151, 1123.1),
            (47.47019, 8.51023, 426.49),
            (47.57081, 7.58772, 252.69),
            (46.84303, 9.58734, 1078.27),
            (46.97413, 9.60951, 572.88),
            (46.65272, 10.0385, 1610.41),
            (46.70278, 9.74352, 1278.98)
        ] {
            let near = try Self.front(lat, lon)
            #expect(near.away < 2 && abs(near.sea - land) < 0.4, "\(lat), \(lon): \(near), the land \(land)")
        }
        // Two underpasses whose mouths were not found for that, both ends of each.
        for (lat, lon) in [(46.47307, 6.84642), (46.47322, 6.84651), (47.02059, 8.30578), (47.02068, 8.30604)] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            #expect(f.fronts.contains { simd_length(at.metres($0.place)) < 3 }, "\(lat), \(lon)")
        }
    }

    /// The survey has one underpass where a road goes below a bridge and, some metres on, below the next, and the land is open between the two: each has both of its mouths. (None or one of these was there before.)
    @Test func whereTheLandIsOpenBetweenTwoWaysOverARoadEachIsAnUnderpassOfItsOwn() throws {
        let f = try #require(Self.whole).file
        // The two mouths that face each other over the open piece, or the two of a passage that had none.
        for (a, b, apart) in [
            ((47.24982, 8.59530), (47.24986, 8.59530), 4.0),
            ((46.31966, 7.98647), (46.31962, 7.98647), 4),
            ((46.60819, 7.66928), (46.60817, 7.66933), 4),
            ((46.84593, 9.49491), (46.84585, 9.49494), 9),
            ((47.37254, 8.08387), (47.37224, 8.08403), 35)
        ] {
            let some = [a, b].map { p in
                let at = LocalFrame(CLLocationCoordinate2D(latitude: p.0, longitude: p.1))
                return f.fronts
                    .filter { simd_length(at.metres($0.place)) < 2 && f.holes[$0.holes].contains { $0.isUnderpass } }
                    .min { simd_length(at.metres($0.place)) < simd_length(at.metres($1.place)) }
            }
            guard let one = some[0],
                  let other = some[1] else { Issue.record("\(a), \(b): \(some.map { $0 != nil })"); continue }
            let away = simd_length(LocalFrame(one.place).metres(other.place))
            #expect(
                abs(away - apart) < min(3, apart / 2) && simd_dot(one.inward, other.inward) < -0.7,
                "\(a): \(away) m, \(simd_dot(one.inward, other.inward))"
            )
        }
    }

    /// Where the land falls away right before a front without a bridge there, its wall goes down as far as behind one.
    @Test func whereTheLandFallsAwayTheFrontsWallGoesDownToo() throws {
        let f = try #require(Self.whole).file
        for (lat, lon) in [(46.94938, 7.43750), (46.96, 6.8277), (47.19696, 8.61598), (45.99603, 7.35393)] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon)),
                near = f.fronts.first { simd_length(at.metres($0.place)) < 2 }
            #expect(near.map { f.holes[$0.holes].contains { $0.meetsBridge } } == true, "\(lat), \(lon)")
        }
    }

    /// Where a half of a short tunnel's tube ends, whose other half another front draws.
    private struct End {
        var front: Int, hole: Int, place: CLLocationCoordinate2D, sea: Double
        /// Metres from the floor to the ceiling there.
        var high: Double
        var toward: SIMD2<Double>
        /// The other half's in the same list, and metres to that.
        var other: (at: Int, away: SIMD2<Double>)?
    }
    private static func ends(_ f: TunnelFile) -> [End] {
        var ends: [End] = [], near: [SIMD2<Int>: [Int]] = [:]
        // (squares of 22 by 15 m)
        func square(_ p: CLLocationCoordinate2D)
            -> SIMD2<Int>
        {
            SIMD2(Int(p.latitude * 5_000), Int(p.longitude * 5_000))
        }
        for (i, front) in f.fronts.enumerated() { for n in front.holes where f.holes[n].isThrough {
            let h = f.holes[n], last = h.line.upperBound - 1, p = f.points[last], q = f.points[last - 1],
                place = LocalFrame(front.place).place(SIMD2(
                    p.x,
                    p.y
                ))
            near[square(place), default: []].append(ends.count)
            ends.append(End(
                front: i,
                hole: n,
                place: place,
                sea: front.sea + p.z,
                high: h.high - f.lower[last],
                toward: simd_normalize(SIMD2(p.x - q.x, p.y - q.y))
            ))
        } }
        for i in ends.indices {
            let own = LocalFrame(ends[i].place), c = square(ends[i].place)
            var best: (at: Int, away: SIMD2<Double>)?
            for x in -1 ...
                1
            { for y in -1 ... 1 { for o in near[c &+ SIMD2(x, y)] ?? [] where ends[o].front != ends[i].front {
                let d = own.metres(ends[o].place)
                if simd_length(d) < min(3, best.map { simd_length($0.away) } ?? 3) { best = (o, d) }
            } } }
            ends[i].other = best
        }
        return ends
    }

    /// Each of a short tunnel's two fronts draws half of its tube, and where those meet their floors, their ceilings and their middles are one: each half was as high as the land before its own mouth, and one looked out through the slit between them.
    @Test func theHalvesOfAShortTunnelMeet() throws {
        let f = try #require(Self.whole).file, ends = Self.ends(f)
        var alone = 0, floors = 0, ceilings = 0, aside = 0, gaps = 0, shapes = 0
        for e in ends {
            guard let (at, d) = e.other else { alone += 1; continue }
            let o = ends[at]
            if abs(o.sea - e.sea) > 0.1 { floors += 1 }
            if abs(o.sea + o.high - e.sea - e.high) > 0.1 { ceilings += 1 }
            if abs(d.x * e.toward.y - d.y * e.toward.x) > 0.2 { aside += 1 }
            if simd_dot(d, e.toward) > 0.1 { gaps += 1 }
            if f.holes[o.hole].isArch != f.holes[e.hole].isArch { shapes += 1 }
        }
        print(
            "tunnels: \(ends.count) halves of short tubes, \(alone) end alone; \(floors) floors, \(ceilings) ceilings and \(aside) middles are not one with the other's, \(gaps) do not reach it, \(shapes) are of another shape"
        )
        #expect(
            ends.count > 3_800 && alone < 45 && floors < 5 && ceilings < 12 && aside < 40 && gaps < 8 && shapes < 6,
            "\(ends.count): \(alone), \(floors), \(ceilings), \(aside), \(gaps), \(shapes)"
        )
    }

    /// An underpass may go below a motorway or a railway at a very flat angle, up to some 60° from straight. (Those of more than 49° had no mouths.)
    @Test func whatGoesBelowAtAFlatAngleHasItsMouths() throws {
        let f = try #require(Self.whole).file
        // Under the A2 (road and railway), a station's tracks and the A1; and two of a track's.
        for (lat, lon) in [
            (45.88304, 8.9805),
            (45.84668, 8.99313),
            (46.36944, 8.9301),
            (46.36931, 8.93048),
            (46.54823, 6.62855),
            (47.22975, 8.64251),
            (47.05703, 8.39531),
            (46.80107, 7.60372)
        ] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            #expect(f.fronts.contains { simd_length(at.metres($0.place)) < 2 && f.isUnderpass($0) }, "\(lat), \(lon)")
        }
    }

    /// How high an underpass is says the land behind its front, not that over the open way before it, where the survey has its mouth some metres too far out: below the motorway at Basel, 6.4 m under the land, an opening was 2.7 m high.
    @Test func anUnderpassIsAsHighAsTheLandOverItLeavesIt() throws {
        let f = try #require(Self.whole).file
        for (lat, lon, high) in [
            (47.54112, 7.63005, 5.5),
            (46.1635, 6.10027, 4.5),
            (47.20441, 7.7271, 5.8),
            (46.68144, 7.87529, 4.7)
        ] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon)),
                front = try #require(f.fronts
                    .min { simd_length(at.metres($0.place)) < simd_length(at.metres($1.place)) })
            #expect(
                simd_length(at.metres(front.place)) < 2 && f.holes[front.holes].allSatisfy { $0.high > high },
                "\(lat), \(lon): \(f.holes[front.holes].map(\.high))"
            )
        }
        #expect(f.holes.allSatisfy { $0.way != .motorway || $0.high > 4.1 })
    }

    /// Two covers with a joint between them are one: no two fronts stand right in front of each other. (Two places are open there, on the aerial pictures too: a window in the rock, and 4 m between two railway bridges.)
    @Test func noTwoFrontsStandInFrontOfEachOther() throws {
        let f = try #require(Self.whole).file,
            open = [(46.97693, 9.27619), (47.33186, 8.5275)].map { CLLocationCoordinate2D(
                latitude: $0.0,
                longitude: $0.1
            ) }
        var near: [SIMD2<Int>: [Int]] = [:], close: [String] = []
        func square(_ p: CLLocationCoordinate2D)
            -> SIMD2<Int>
        {
            SIMD2(Int(p.latitude * 5_000), Int(p.longitude * 5_000))
        }
        for (i, a) in f.fronts.enumerated() { near[square(a.place), default: []].append(i) }
        for (i, a) in f.fronts.enumerated() {
            let own = LocalFrame(a.place), c = square(a.place)
            for x in -1 ... 1 { for y in -1 ... 1 { for j in near[c &+ SIMD2(x, y)] ?? [] where j > i {
                let b = f.fronts[j], away = own.metres(b.place)
                guard simd_length(away) < 3.5, abs(a.sea - b.sea) < 3, simd_dot(a.inward, b.inward) < -0.7, simd_dot(
                    away,
                    a.inward
                ) < 0, !open.contains(where: { simd_length(own.metres($0)) < 5 }) else { continue }
                close.append("\(a.place.latitude), \(a.place.longitude): \(simd_length(away)) m")
            } } }
        }
        #expect(close.isEmpty, "\(close)")
        // Such joints, where fronts stood before: the way goes through under them.
        for (lat, lon) in [
            (47.50824, 8.93122),
            (47.58132, 7.60365),
            (47.56312, 7.61291),
            (46.02968, 8.92916),
            (45.83504, 9.02353),
            (47.39806, 8.6289),
            (47.56265, 7.61164)
        ] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            #expect(!f.fronts.contains { simd_length(at.metres($0.place)) < 5 }, "\(lat), \(lon)")
        }
    }

    /// A wall beside the way in ends where that does: where it comes out across another way, the bank on that one's far side is no wall of it. At Luzern's Brünigweg one stood across the foot of the stairs.
    @Test func noWallGoesOnBeyondTheWay() throws {
        for (lat, lon, long) in [(47.02059, 8.30578, 0.5), (47.18342, 7.69991, 15), (47.00375, 6.96131, 12)] {
            let f = try #require(Self.whole).file, at = LocalFrame(CLLocationCoordinate2D(
                latitude: lat,
                longitude: lon
            )),
                front = try #require(f.fronts
                    .min { simd_length(at.metres($0.place)) < simd_length(at.metres($1.place)) })
            let walls = f.wings[front.wings].map { simd_distance(SIMD2($0.from.x, $0.from.y), SIMD2($0.to.x, $0.to.y)) }
            #expect(
                simd_length(at.metres(front.place)) < 2 && walls.allSatisfy { $0 < long },
                "\(lat), \(lon): \(walls)"
            )
        }
        // (up a road that climbs out it goes on)
        let f = try #require(Self.whole).file, at = LocalFrame(CLLocationCoordinate2D(
            latitude: 46.47322,
            longitude: 6.84651
        )), front = try #require(f.fronts.min { simd_length(at.metres($0.place)) < simd_length(at.metres($1.place)) })
        #expect(
            f.wings[front.wings].contains { simd_distance(SIMD2($0.from.x, $0.from.y), SIMD2($0.to.x, $0.to.y)) > 8 },
            "46.47322, 6.84651"
        )
    }

    /// Behind a bridge the floor is as high as its deck, which ends at the survey's height of the road, however deep the land lies below it.
    @Test func theFloorBehindABridgeIsAsHighAsTheDeck() throws {
        for (lat, lon, road) in [
            (47.41445, 7.09122, 445.72),
            (46.90355, 8.59146, 484.28),
            (46.22272, 7.00548, 409.79),
            (46.9909, 8.61064, 461.77)
        ] {
            let near = try Self.front(lat, lon)
            #expect(near.away < 2 && abs(near.sea - road) < 0.1, "\(lat), \(lon): \(near), the road \(road)")
        }
        // Mouths side by side whose roads are as high as each other: the two of a motorway, a path that comes out for some metres.
        for (a, b, apart) in [
            ((47.41445, 7.09122), (47.41472, 7.09133), 0.5),
            ((46.90355, 8.59146), (46.90342, 8.59124), 0.37),
            ((46.07269, 7.39499), (46.07276, 7.3951), -0.05)
        ] {
            let one = try Self.front(a.0, a.1), other = try Self.front(b.0, b.1)
            #expect(abs(one.sea - other.sea - apart) < 0.35, "\(a): \(one), \(b): \(other), the survey \(apart)")
        }
    }

    /// The front that is nearest to a place: how far from it, and how high its floor is.
    private static func front(_ lat: Double, _ lon: Double) throws -> (away: Double, sea: Double) {
        let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        let all = try #require(whole).file.fronts
        return try #require(all.map { (away: Double(simd_length(at.metres($0.place))), sea: $0.sea) }
            .min { $0.away < $1.away })
    }

    /// What they cost: all but underpasses within 4.5 km of the densest places, and what is drawn of all of it in a view there, whichever way one looks.
    @Test func theyAreLight() throws {
        let i = try #require(Self.whole)
        var most = (triangles: 0, squares: 0, at: ""), view = most, whole = 0, fronts = 0
        var made: [TileKey: TunnelMesh] = [:]
        for (k, c) in i.cells {
            let m = TunnelMesh(i, k)
            made[k] = m
            if c.roofs.isEmpty { whole += m.indices.count / 3; fronts += c.fronts.count }
        }
        for (lat, lon) in [
            (46.6655, 8.588),
            (47.3925, 8.5405),
            (46.7632, 8.6594),
            (46.989, 6.9126),
            (47.1637, 7.2597),
            (46.0707, 6.9492),
            (46.6805, 8.5926),
            (46.65, 8.59),
            (46.235, 8.03),
            (46.956, 8.616),
            (45.95, 7.2),
            (46.38, 10.03),
            (47.5432, 7.6141),
            (47.38, 8.53),
            (46.9396, 8.6166)
        ] {
            let place = CLLocationCoordinate2D(latitude: lat, longitude: lon), at = LocalFrame(place)
            // (the plane is where the ways are)
            let sea = i.file.fronts.map { (away: simd_length(at.metres($0.place)), sea: $0.sea) }
                .min { $0.away < $1.away }!.sea
            let near = made.filter { LocalFrame.away($0.key, at) < TunnelPart.far.all }
            if case let n = near.values.reduce(0, { $0 + $1.few / 3 }), n > most.triangles { most = (
                n,
                near.count,
                "\(lat), \(lon)"
            ) }
            // From where an eye is that sees most: some hundred metres over it, and looking far.
            for zoom in [14.5, 16] { for bearing in stride(from: 0.0, to: 360, by: 45) {
                let frame = WorldFrame(
                    MapCamera(middle: place, zoom: zoom, pitch: 62, bearing: bearing, size: CGSize(
                        width: 402,
                        height: 874
                    )),
                    anchor: at,
                    shift: sea,
                    rise: 1
                )
                var n = 0, squares = 0
                for m in near.values {
                    let c = SIMD2(m.frame.x - at.x, at.y - m.frame.y) / at.metre, k = m.frame.metre / at.metre
                    let count = TunnelPart.count(
                        m.indices.count,
                        few: m.few,
                        low: SIMD3(c.x + m.low.x * k, c.y + m.low.y * k, frame.up(m.low.z)),
                        high: SIMD3(c.x + m.high.x * k, c.y + m.high.y * k, frame.up(m.high.z)),
                        frame
                    )
                    if count > 0 { n += count / 3; squares += 1 }
                }
                if n > view.triangles { view = (n, squares, "\(lat), \(lon), zoom \(zoom), to \(bearing)") }
            } }
        }
        print(
            "tunnels: \(whole / fronts) triangles a front, \(most) round the densest places without underpasses, \(view) in the fullest view, \(made.values.reduce(0) { $0 + $1.indices.count / 3 }) in all"
        )
        #expect(whole / fronts < 220 && most.triangles < 25_000, "\(most)")
        #expect(view.triangles < 25_000 && view.squares <= 8, "\(view)")
    }

    /// A square is some kilometres wide: its fronts come once the land is as good as it has to be at each of those near the eye, not at the nearest alone. For one far away none of the others waits.
    @Test func noFrontStandsOnLandThatIsStillRough() throws {
        let at = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), eye = SIMD2(
            at.x,
            at.y - 20 * at.metre
        )
        for (away, waits) in [(400.0, true), (900, true), (1100, false)] {
            let far = at.place(SIMD2(0, -away)), index = TunnelIndex(try #require(TunnelFile(try Self.file([
                Front(),
                Front(lat: far.latitude, lon: far.longitude),
                Front(holes: [Hole(kind: 4 | 128)]),
                Front(lat: far.latitude, lon: far.longitude, holes: [Hole(kind: 4 | 128)])
            ])))), c = try #require(index.cells.first?.value)
            func isFar(_ s: TunnelIndex.Cell.Spot) -> Bool {
                abs(s.place.latitude - 46.8) > 1e-5
            }
            /// - Parameter beside: metres the far ones are beside the picture
            func ready(_ rough: Double, beside: Double = -1) -> [TunnelPart.Ready?] {
                let r = TunnelPart
                    .ready(c, eye, sees: { !isFar($0) || $1 > beside }) { abs($0.latitude - 46.8) < 1e-5 ? 0.2 : rough }
                return [r.fronts, r.others]
            }
            #expect(
                index.cells.count == 1 && ready(0.2) == [.everywhere, .everywhere] && ready(20) == [
                    waits ? .partly : .everywhere,
                    away > 500 ? .everywhere : .partly
                ],
                "\(away) m"
            )
            // Land that is not in the picture stays rough: nobody waits for that, be it the nearest or not.
            #expect(
                ready(20, beside: 1) == [.everywhere, .everywhere] && ready(20, beside: 1000) == [
                    .everywhere,
                    .everywhere
                ],
                "\(away) m"
            )
            for beside in [1.0, 1000] {
                let r = TunnelPart
                    .ready(c, eye, sees: { isFar($0) || $1 > beside }) { abs($0.latitude - 46.8) < 1e-5 ? 20 : 0.2 }
                #expect(
                    r.fronts == .everywhere && r.others == .everywhere,
                    "\(away) m, the nearer one \(beside) m beside the picture"
                )
            }
            // Of what is not there at all nothing is said.
            let none = TunnelPart.ready(c, eye, sees: { _, _ in false }) { _ in 0.2 }
            #expect(none.fronts == nil && none.others == nil)
        }
    }

    /// Each square with anything in it comes: its fronts with land of level 14, its galleries and underpasses with land of level 15, for which that opens. Also where there is nothing but a gallery.
    @MainActor @Test func everySquareCanBeShown() throws {
        let index = try #require(Self.whole)
        var alone = 0, others = 0
        for (k, c) in index.cells {
            let r = GroundPages.rect(k), eye = SIMD2(r.west, r.north), m = TunnelMesh(index, k)
            func ready(_ level: Int?) -> [TunnelPart.Ready?] {
                let r = TunnelPart.ready(c, eye) { _ in
                    level.map { LandGrid.nominal($0) * LandTree.share }
                }; return [
                    r.fronts,
                    r.others
                ]
            }
            func some(_ fronts: TunnelPart.Ready, _ others: TunnelPart.Ready) -> [TunnelPart.Ready?] {
                [
                    m.plain > 0 ? fronts : nil,
                    m.indices.count > m.plain ? others : nil
                ]
            }
            #expect(
                !m.isEmpty && ready(14) == some(.everywhere, .nowhere) && ready(15) == some(.everywhere, .everywhere),
                "\(k)"
            )
            #expect(ready(nil) == some(.nowhere, .nowhere) && ready(13) == some(.nowhere, .nowhere))
            // (what is in it lies in the box it is looked for in)
            let wide = r.width / m.frame.metre / 2 + TunnelIndex.beside
            #expect(simd_reduce_max(simd_max(simd_abs(m.low), simd_abs(m.high)) * SIMD3(1, 1, 0)) < wide, "\(k)")
            if c.fronts.isEmpty { alone += 1; others += c.roofs.count }
        }
        print("tunnels: \(index.cells.count) squares, \(alone) of them with galleries only, \(others) pieces")
        #expect(alone > 40 && others > 100)
    }

    // MARK: The land and the front

    /// A tile of land with the slope a front stands in: even before it, and behind it steeply up to so many metres over its top.
    /// - Parameter lower: so many metres the land before the front lies lower than that
    /// - Parameter behind: so many metres behind the front the slope begins, if not where the tube ends
    /// - Returns: what is drawn of the land after its cuts, of the front and of its walls alone, triangles in metres to the right of the front's middle, behind it, and above its floor
    private func built(
        _ index: TunnelIndex,
        _ n: Int,
        level: Int = 17,
        points: Int = 48,
        over: Double = 0.3,
        lower: Double = 0,
        behind: Double? = nil
    ) throws
        -> (sheet: LandSheet, mesh: LandMesh, land: [[SIMD3<Double>]], front: [[SIMD3<Double>]],
            walls: [[SIMD3<Double>]])
    {
        let f = index.file.fronts[n], key = LandGrid.key(level, f.place), r = LandGrid.rect(key),
            own = LocalFrame(f.place)
        func local(_ x: Double,
                   _ y: Double) -> SIMD2<Double>
        {
            let m = SIMD2(x - own.x, own.y - y) / own.metre; return SIMD2(
                simd_dot(m, f.right),
                simd_dot(m, f.inward)
            )
        }
        // (a tube that stands free comes to its slope only at its end; the tile has a point every 4.4 m, 6.2 m across a square: the slope is only as high as it says that far behind its foot)
        let foot = behind ?? index.file.holes[f.holes].map { $0.deep > 1.05 ? $0.deep - 7 : 0.5 }.max()!
        func height(_ w: Double) -> Double {
            f.sea + (w < foot ? -lower : min(60, f.top + over + (w - foot) * 0.6))
        }
        let data = LandTests
            .tile(points, low: Float(f.sea - 20), high: Float(f.sea + 100), normals: true) { x, y in height(local(
                r.west + x * r.width,
                r.south - y * r.height
            ).y) }
        let blob = LandCut.apply(
            index.cuts(in: r, level: level),
            to: try LandMesh(QuantizedMesh(data), key).blob(),
            key
        ), mesh = try #require(LandMesh(blob)), sheet = try #require(LandSheet(key, blob))
        func isNear(_ t: [SIMD3<Double>]) -> Bool {
            t.contains { abs($0.x) < 45 && abs($0.y) < 60 }
        }
        var land: [[SIMD3<Double>]] = [], front: [[SIMD3<Double>]] = [], walls: [[SIMD3<Double>]] = []
        for t in stride(from: 0, to: mesh.drawn, by: 3) {
            let c = (0 ..< 3).map { k in
                let p = mesh.points[Int(mesh.triangles[t + k])], q = local(
                    r.west + Double(p.x) / 32767 * r.width,
                    r.north + Double(p.y) / 32767 * r.height
                )
                return SIMD3(q.x, q.y, Double(mesh.low) + Double(p.h) / 65535 * Double(mesh.range) - f.sea)
            }
            if isNear(c) { land.append(c) }
        }
        let k = try #require(index.cells.first { $0.value.fronts.contains(Int32(n)) }?.key), m = TunnelMesh(index, k)
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let c = (0 ..< 3).map { j in
                let v = m.vertices[Int(m.indices[t + j])], q = local(
                    m.frame.x + Double(v.x) * m.step * m.frame.metre,
                    m.frame.y - Double(v.y) * m.step * m.frame.metre
                )
                return SIMD3(q.x, q.y, m.base + Double(v.z) * m.step - f.sea)
            }
            if isNear(c) {
                front.append(c); if m.vertices[Int(m.indices[t])].tone == TunnelMesh.wall { walls.append(c) }
            }
        }
        return (sheet, mesh, land, front, walls)
    }
    /// The same numbers every time.
    private struct Same: RandomNumberGenerator {
        var state: UInt64; mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+
                1_442_695_040_888_963_407; return state ^ state >> 31
        }
    }
    /// How far along from `a` to `b` the first of some triangles is; nil: there is none in between.
    private func hit(_ a: SIMD3<Double>, _ b: SIMD3<Double>,
                     _ some: [[SIMD3<Double>]]) -> Double?
    {
        first(a, b, some)?.at
    }
    /// And which of them that is.
    private func first(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ some: [[SIMD3<Double>]]) -> (at: Double, which: Int)? {
        let d = b - a
        var best: (at: Double, which: Int)?
        for (i, t) in some.enumerated() {
            let e = t[1] - t[0], g = t[2] - t[0], p = simd_cross(d, g), k = simd_dot(e, p)
            guard abs(k) > 1e-9 else { continue }
            let s = a - t[0], u = simd_dot(s, p) / k, q = simd_cross(s, e), v = simd_dot(d, q) / k,
                at = simd_dot(g, q) / k
            // (on an edge it counts, for both triangles)
            if u >= -1e-6, v >= -1e-6, u + v <= 1 + 1e-6, at >= 0, at <= 1, at < best?.at ?? 2 { best = (at, i) }
        }
        return best
    }
    /// Where a plain one stands, and a few of those that are not: in the slope and askew, before it, two holes in one front, a box, one with hardly a wall beside it, an underpass. The one with the least of a number, among those whose other end is not seen.
    private static func number(_ which: Int, _ file: TunnelFile, _ f: TunnelFile.Front) -> Double {
        let holes = file.holes[f.holes], one = holes[holes.startIndex]
        // (nor at the edge of a tile: there the land of this one ends)
        let r = LandGrid.rect(LandGrid.key(17, f.place)), x = (LocalFrame.x(f.place.longitude) - r.west) / r.width,
            y = (LocalFrame.y(f.place.latitude) - r.north) / r.height
        guard holes.allSatisfy({ !$0.isThrough }),
              which == 0 || min(x, y, 1 - x, 1 - y) > 0.15 else { return .infinity }
        switch which {
        case 9: return 0
        case 0: return simd_length(LocalFrame(CLLocationCoordinate2D(latitude: 46.6628, longitude: 8.5888))
                .metres(f.place))
        case 1: return holes.count == 1 && one.deep < 1.05 ? -abs(TunnelMouth(file, f, one)?.lean ?? 0) : 9
        case 2: return one.deep < 30 ? -one.deep : 9
        // (of two that stand free and come closer to each other the land beside the one may reach a hand's breadth into the other, right where the slope takes them in: 27 m in, beside Aarau's station: `noLandIsSeenWhereTwoTubesMeet`. In a front they do not)
        case 3: return holes.count == 2 && holes.allSatisfy { $0.deep < 1.05 } ? f.fill - Double(f.wings.count) : 99
        case 4: return holes.count == 1 && !one.isArch && one.deep < 1.05 ? f.fill - Double(f.wings.count) : 99
        // (another front stands close beside it, so its wall ends right beside the opening)
        case 5: return holes.count == 1 && one.deep < 1.05 ? TunnelMouth(file, f, one).map { min(
                $0.walls.left,
                $0.walls.right
            ) - $0.half } ?? 99 : 99
        default: return one.isUnderpass && one.deep < 1.05 ? f.fill - Double(f.wings.count) : 99
        }
    }

    /// The step in a mouth is left out once the front is there; until then it is drawn, and it is a wall as any other step is.
    @Test(arguments: 0 ..< 7) func aClosedMouthIsAWall(which: Int) throws {
        let index = try #require(Self.whole), file = index.file, n = file.fronts.indices.min { Self.number(
            which,
            file,
            file.fronts[$0]
        ) < Self.number(which, file, file.fronts[$1]) }!
        let m = try built(index, n, over: 6).mesh, r = LandGrid.rect(LandGrid.key(17, file.fronts[n].place)),
            metre = LocalFrame(file.fronts[n].place).metre
        var steps = 0
        for t in stride(from: m.drawn, to: Int(m.parts[16].first), by: 3) {
            let c = (0 ..< 3).map { m.points[Int(m.triangles[t + $0])] }, p = c.map { SIMD3(
                Double($0.x) / 32767 * r.width / metre,
                Double($0.y) / 32767 * r.height / metre,
                Double($0.h) / 65535 * Double(m.range)
            ) }
            let n = simd_cross(p[1] - p[0], p[2] - p[0]), high = p.map(\.z).max()! - p.map(\.z).min()!
            // (just at a metre and at 60° it may be either)
            guard simd_length(SIMD2(n.x, n.y)) > 2 * abs(n.z), high > 1.2 else { continue }
            steps += 1
            #expect(c.allSatisfy { $0.wall == 2 }, "\(which): \(c.map(\.wall)), \(high) m high")
        }
        // (beside the sixth another way lies in the open, and the land behind it is as low as that: there is no step)
        #expect(steps > 1 || which == 5, "\(which)")
    }

    /// One looks in: nothing of the land is in the opening, neither before it nor behind it, and the way in is no higher than its floor. All round it nothing is open, under a rock neither.
    @Test(arguments: 0 ..< 7, [0.3, 25]) func theLandOpens(which: Int, over: Double) throws {
        let index = try #require(Self.whole), file = index.file, all = file.fronts.map { Self.number(which, file, $0) }
        let n = all.indices.min { all[$0] < all[$1] }!, f = file.fronts[n], b = try built(index, n, over: over),
            name = "\(which), \(over): \(f.place)"
        #expect(isWhole(b.mesh) && b.mesh.drawn < Int(b.mesh.parts[16].first), "\(name)")
        for h in file.holes[f.holes] {
            let m = try #require(TunnelMouth(file, f, h)), z = m.line[0].z
            // (along its floor, which may bend and fall; across it as askew as the front at first)
            var along = 0.0
            for (from, to) in zip(m.line, m.line.dropFirst()) where along < m.step + 1 {
                let step = to - from, long = simd_length(SIMD2(step.x, step.y)), way = SIMD2(step.x, step.y) / long,
                    stop = min(
                        1,
                        (m.step + 1 - along) / long
                    )
                for t in [-0.9, -0.5, 0, 0.5, 0.9] { for up in [0.15, 0.6, 0.85] {
                    let s = t * (h.isArch ? (up > 0.8 ? 0.4 : 0.95) : 1),
                        across = SIMD2(way.y, -way.x) * (s * h.wide / 2), askew = f.right * (s * m.half)
                    func at(_ p: SIMD3<Double>,
                            _ aside: SIMD2<Double>) -> SIMD3<Double>
                    {
                        let q = SIMD2(p.x, p.y) + aside; return SIMD3(
                            simd_dot(q, f.right),
                            simd_dot(q, f.inward),
                            p.z + up * h.high
                        )
                    }
                    let begin = at(along == 0 ? from - step * (0.6 / long) : from, along == 0 ? askew : across),
                        end = at(
                            from + step * stop,
                            m.isFree ? across : askew
                        )
                    #expect(
                        hit(begin, end, b.land) == nil,
                        "\(name): land in the opening at \(t), \(up), \(along) m inside"
                    )
                } }
                along += long
            }
            // (what the file says of the way in: from there on)
            let start = SIMD2(m.line[0].x, m.line[0].y), before = SIMD2(h.before.x, h.before.y),
                own = LocalFrame(f.place)
            for s in stride(from: 0.0, through: 1, by: 0.1) { for t in [-0.9, 0, 0.9] {
                let p = own.place(before + (start - before) * s + f.right * (t * m.half)), spot = b.sheet.spot(
                    mercator: LocalFrame.x(p.longitude),
                    LocalFrame.y(p.latitude)
                )
                // (a road that falls is higher at that end of an askew front that is further out)
                let further = abs(m.rise * simd_dot(f.right * (t * m.half), m.way))
                if let spot { #expect(
                    Double(spot.height) <= f.sea + max(z, h.before.z) + further + 0.1,
                    "\(name): \(s), \(t)"
                ) }
            } }
        }
        // From the way in, wherever one looks into the slope there is something: the land, the wall or the tube.
        var random = Same(state: 7), open = 0, asked = 0
        let whole = b.land + b.front
        for _ in 0 ..< 600 {
            let eye = SIMD3(
                Double.random(in: -12 ... 12, using: &random),
                Double.random(in: -24 ... -10, using: &random),
                Double.random(in: 1.5 ... 14, using: &random)
            )
            let to = SIMD3(
                Double.random(in: -f.left - 2 ... f.rightEnd + 2, using: &random),
                50,
                Double.random(in: -6 ... (over > 1 ? 24 : 6), using: &random)
            )
            asked += 1
            if hit(eye, to, whole) == nil { open += 1 }
        }
        #expect(open == 0, "\(name): \(open) of \(asked) looks go through")
        // And straight from above there is land right behind the wall and beside both its ends, however askew the way goes in: what is left out of it is all under the wall, or under that of the next front.
        var bare: [SIMD2<Double>] = []
        let solid = b.land + b.walls, own = LocalFrame(f.place)
        for v in stride(from: -f.left - 1.5, through: f.rightEnd + 1.5, by: 0.07) { for w in [
            0.1,
            0.3,
            0.45,
            0.6,
            0.75,
            1.0
        ] {
            // (as far as the tile goes: at its edge a look may pass by)
            let p = own.place(f.right * v + f.inward * w),
                x = (LocalFrame.x(p.longitude) - b.sheet.rect.west) / b.sheet.rect.width,
                y = (LocalFrame.y(p.latitude) - b.sheet.rect.north) / b.sheet.rect.height
            guard min(x, y) > 0.001, max(x, y) < 0.999 else { continue }
            if hit(SIMD3(v, w, 90), SIMD3(v, w, -30), solid) == nil { bare.append(SIMD2(v, w)) }
        } }
        #expect(
            asked > 0 && bare.isEmpty,
            "\(name): \(bare.count) bare places, as \(bare.first ?? .zero), the wall from \(-f.left) to \(f.rightEnd)"
        )
    }

    /// Straight from above nothing is open where the land goes on behind a front, nor where the slope takes in a tube that stands free: what is built reaches over the land there. A line of 2 cm that is open is a line of light.
    @Test func nothingIsOpenFromAbove() throws {
        let index = try #require(Self.whole), file = index.file, some = file.fronts.indices.filter { Self.number(
            9,
            file,
            file.fronts[$0]
        ) < 99 }
        let plain = some.filter { i in file.holes[file.fronts[i].holes].allSatisfy { $0.deep < 1.05 } }
        let free = some
            .filter { i in
                let holes = file.holes[file.fronts[i].holes]; return holes.count == 1 && holes
                    .allSatisfy { $0.deep > 3 && $0.deep < 30 }
            }
        var asked = 0, open: [String] = []
        /// - Parameters:
        ///   - at: where the land begins again, metres round the front; `way`: from there inwards
        ///   - half: how far to both sides; `within`: from how far to how far behind it
        func look(
            _ n: Int,
            _ at: SIMD2<Double>,
            _ way: SIMD2<Double>,
            _ half: Double,
            _ within: ClosedRange<Double>
        ) throws {
            let f = file.fronts[n], b = try built(index, n), side = SIMD2<Double>(way.y, -way.x), all = b.land + b.front
            var bare: [Double] = []
            for v in stride(from: -half, through: half, by: 0.19) {
                // (of all the triangles those this line goes over)
                func own(_ w: Double) -> SIMD2<Double> {
                    let p = at + side * v + way * w; return SIMD2<Double>(
                        simd_dot(p, f.right),
                        simd_dot(p, f.inward)
                    )
                }
                let a = own(within.lowerBound), z = own(within.upperBound), low = simd_min(a, z), high = simd_max(a, z)
                let near = all.filter { t in
                    let least = simd_min(simd_min(t[0], t[1]), t[2]), most = simd_max(simd_max(t[0], t[1]), t[2])
                    return least.x <= high.x && most.x >= low.x && least.y <= high.y && most.y >= low.y
                }
                for w in stride(from: within.lowerBound, through: within.upperBound, by: 0.007) {
                    let p = own(w)
                    asked += 1
                    if hit(SIMD3<Double>(p.x, p.y, 90), SIMD3<Double>(p.x, p.y, -30), near) == nil { bare.append(w) }
                }
            }
            if let first = bare.min(),
               let last = bare.max() { open.append("front \(n), \(bare.count) places, \(first) to \(last) m behind") }
        }
        for k in stride(from: 0, to: plain.count, by: plain.count / 10) {
            let f = file.fronts[plain[k]], m = try #require(TunnelMouth(file, f, file.holes[f.holes.lowerBound]))
            try look(plain[k], f.right * m.middle, f.inward, m.half + 0.5, 0.5 ... 0.8)
        }
        let before = open.count
        var tubes = 0
        for k in stride(from: 0, to: free.count, by: free.count / 14) {
            let f = file.fronts[free[k]], m = try #require(TunnelMouth(file, f, file.holes[f.holes.lowerBound]))
            // (where the slope takes it in, if that is in the same tile)
            let end = m.end(at: m.step), at = SIMD2<Double>(end.at.x, end.at.y),
                there = LocalFrame(LocalFrame(f.place).place(at)), key = LandGrid.key(
                    17,
                    f.place
                )
            guard [SIMD2(-15.0, -15), SIMD2(15, 15)].allSatisfy({ LandGrid.key(17, there.place($0)) == key })
            else { continue }
            tubes += 1
            try look(free[k], at, end.way, m.hole.wide / 2 * 1.3 + 0.8, -0.05 ... 0.5)
        }
        print(
            "tunnels: from above \(before) fronts and \(open.count - before) collars of \(asked) places are open: \(open.joined(separator: "; "))"
        )
        #expect(asked > 20_000 && tubes > 8 && open.isEmpty, "\(tubes) tubes, \(open)")
    }

    /// What is left out of the land is a little wider than what is cut. On the finest tiles that may be more than a triangle further: those are cut with it, wherever in the tile it lies, and the mesh stays closed.
    @Test func theLandIsWholeBesideTheMouth() throws {
        func look(_ f: Front, _ level: Int, _ points: Int, _ name: String) throws {
            let b = try built(
                TunnelIndex(try #require(TunnelFile(try Self.file([f])))),
                0,
                level: level,
                points: points
            )
            #expect(isWhole(b.mesh) && b.mesh.drawn < Int(b.mesh.parts[16].first), "level \(level), \(name)")
        }
        for step in 0 ..< 6 { try look(
            Front(lon: 8.2004 + Double(step) * 0.17 / 76_200, side: 10),
            18,
            128,
            "\(step) steps to the east"
        ) }
        // (and where a tube that stands free goes into the slope)
        for (turn, wide) in [(0.0, 5.4), (0, 16), (45, 9.8), (90, 16)] {
            let way = SIMD2(-sin(turn * .pi / 180), cos(turn * .pi / 180)) * 36, hole = Hole(
                wide: wide,
                deep: 9,
                line: [SIMD3(0, 0, 0), SIMD3(way.x, way.y, 0)]
            )
            for level in [17, 18] { try look(
                Front(lon: 8.2004, turn: turn, side: 10, holes: [hole]),
                level,
                100,
                "\(turn)°, \(wide) m"
            ) }
        }
    }

    /// The land before a front may lie lower than its floor: one saw the sky below that, in a thin line along the foot of the opening. From wherever one looks at the foot, there is something.
    @Test(arguments: 0 ..< 7, [0.1, 0.5, 1.2, 1.55]) func nothingIsOpenBelowTheFloor(which: Int, lower: Double) throws {
        let index = try #require(Self.whole), file = index.file, all = file.fronts.map { Self.number(which, file, $0) }
        let n = all.indices.min { all[$0] < all[$1] }!, f = file.fronts[n], b = try built(index, n, lower: lower),
            whole = b.land + b.front
        for h in file.holes[f.holes] {
            let m = try #require(TunnelMouth(file, f, h)), z = m.line[0].z
            // (thousands of looks end at the same few triangles: those another one ended at are asked first, and all of them only for a look that none of those stops)
            var open: [String] = [], asked = 0, known: [[SIMD3<Double>]] = []
            // (the camera looks down by 11° at least; and from the side, too)
            for t in stride(from: -0.98, through: 0.98, by: 0.07) { for down in [0.2, 0.35, 0.6, 1.0] { for below in [
                -0.05,
                0.02,
                0.1,
                0.25,
                0.45,
                0.8,
                1.15,
                1.4,
                1.52
            ] where below < lower + 0.06 { for side in [-1.0, -0.5, 0, 0.5, 1] {
                let foot = SIMD3(m.middle + t * m.half, 0, z - below), way = SIMD3(
                    side,
                    1,
                    -down * (1 + side * side).squareRoot()
                )
                asked += 1
                guard hit(foot - way * 12, foot + way * 12, known) == nil else { continue }
                if let end = first(foot - way * 12, foot + way * 12, whole) { known.append(whole[end.which]) }
                else { open.append("\(t), \(down), \(below), \(side)") }
            } } } }
            #expect(
                open.isEmpty,
                "\(which), \(lower) m lower, \(f.place): \(open.count) of \(asked) looks go through, as \(open.first ?? "")"
            )
        }
        // And the floor goes down there over the whole width of each opening.
        for h in file.holes[f.holes] {
            let m = try #require(TunnelMouth(file, f, h))
            for t in stride(from: -0.95, through: 0.95, by: 0.1) {
                // (behind a bridge there is wall under it from `end` down)
                let p = SIMD3(
                    m.middle + t * m.half,
                    0,
                    m.line[0].z - (h.meetsBridge ? TunnelMesh.end : TunnelMesh.foot) + 0.06
                )
                #expect(
                    hit(p + SIMD3(0, TunnelMesh.end - 0.3, 0), p + SIMD3(0, TunnelMesh.end + 0.8, 0), b.front) != nil,
                    "\(which), \(t)"
                )
                #expect(
                    hit(p - SIMD3(0, 0.3, 0), p + SIMD3(0, TunnelMesh.end - 0.3, 0), b.front) == nil,
                    "\(which), \(t): seen through the land"
                )
            }
        }
    }

    /// Where a bridge ends before a mouth the land lies as deep as the bridge is high: the wall goes down to that, below the opening, too, and nobody sees through under it. (On the same land without a bridge one does.)
    @Test func nothingIsOpenBelowTheWallBehindABridge() throws {
        func look(_ kind: UInt8) throws -> (open: Int, asked: Int) {
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(holes: [Hole(kind: kind)])])))),
                b = try built(
                    index,
                    0,
                    points: 160,
                    lower: 10,
                    behind: 2
                ), whole = b.land + b.front
            var open = 0, asked = 0
            for v in stride(from: -5.5, through: 5.5, by: 0.9) {
                for z in stride(from: -9.5, through: -0.2, by: 0.45) { for side in [
                    -0.5,
                    0,
                    0.5
                ] {
                    let p = SIMD3(v, 0, z), way = SIMD3(side, 1, -0.25)
                    asked += 1
                    if hit(p - way * 12, p + way * 12, whole) == nil { open += 1 }
                } }
            }
            return (open, asked)
        }
        let bridge = try look(8 | 32), none = try look(8)
        #expect(
            bridge.open == 0 && none.open > 50,
            "behind a bridge \(bridge.open) of \(bridge.asked) looks go through, elsewhere \(none.open)"
        )
    }

    /// The walls beside the way do not go down with it: there is a bridge or nothing under the road, and they would hang there as a curtain.
    @Test func behindABridgeOnlyTheFrontsWallGoesDown() throws {
        for wing in [[-4.0, 0, -9, -14, 7, 2], [4, 0, 4.2, -21, 7, 2], [4, 0, 4, -1.5, 7, 6]] {
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                wings: [wing],
                holes: [Hole(kind: 8 | 32)]
            )])))), walls = try built(index, 0, lower: 10).walls.joined()
            let out = walls.filter { $0.y < -0.7 }
            #expect(
                !out.isEmpty && out.allSatisfy { $0.z > -TunnelMesh.foot - 0.05 },
                "\(wing): \(out.map(\.z).min() ?? 0) m"
            )
            #expect(walls.contains { $0.y > -0.7 && $0.z < -TunnelMesh.abutment + 0.1 }, "\(wing)")
        }
    }

    /// A gallery's roof 6.5 m over the way, and right behind it, 5 m to the east, rock that rises three times as fast as it goes back. East and north are metres from the gallery.
    private func rock(_ level: Int) throws -> (key: TileKey, cut: TileBlob, at: (LandMesh.Point) -> SIMD2<Double>) {
        let place = CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2),
            index = TunnelIndex(try #require(TunnelFile(try Self.file(
                [Front(lat: 46.9)],
                roofs: [Roof()]
            )))), own = LocalFrame(place), key = LandGrid.key(level, place), r = LandGrid.rect(key)
        func east(_ x: Double) -> Double {
            (r.west + x * r.width - own.x) / own.metre
        }
        let data = LandTests
            .tile(level == 17 ? 60 : 120, low: 680, high: 1200, normals: true) { x, _ in
                let e = east(x); return e < -6 ? 699 : e < 4 ? 706.5 : min(
                    1199,
                    706.5 + (e - 4) * 3
                )
            }
        let raw = try LandMesh(QuantizedMesh(data), key)
        var points = raw.points
        for i in points.indices { points[i].lean = SIMD2(east(Double(points[i].x & 0x7fff) / 32767) < 3 ? 0 : -120, 0) }
        let land = LandMesh(
            low: raw.low,
            range: raw.range,
            Array(points[..<(points.firstIndex { $0.x & LandMesh.hang != 0 } ?? points.count)]),
            Array(raw.triangles[..<Int(raw.parts[16].first)])
        )
        return (
            key,
            try LandCut.apply(index.cuts(in: r, level: level), to: land.blob(), key),
            { p in SIMD2(
                east(Double(p.x & 0x7fff) / 32767),
                (own.y - r.north - Double(p.y) / 32767 * r.height) / own.metre
            ) }
        )
    }

    /// Behind a gallery the land steps up from the way to the rock, higher than the roof. That step has the rock's light from its foot on: half the way's, and white teeth stood in the dark over the roof. The way itself stays light.
    @Test func theStepBehindARoofIsAsDarkAsTheRock() throws {
        let g = try rock(17), m = try #require(LandMesh(g.cut))
        var (steps, ways, darkest, lightest) = (0, 0, 0.0, 1.0)
        for t in stride(from: 0, to: m.drawn, by: 3) {
            let c = (0 ..< 3).map { m.points[Int(m.triangles[t + $0])] }, p = c.map { SIMD3(
                g.at($0),
                Double(m.low) + Double($0.h) / 65535 * Double(m.range)
            ) }
            let n = simd_cross(p[1] - p[0], p[2] - p[0]), light = c.map { simd_length(SIMD2(
                Double($0.lean.x),
                Double($0.lean.y)
            )) / 127 }
            guard p.allSatisfy({ abs($0.y) < 18 && $0.x < 14 }), simd_length(n) > 1e-6 else { continue }
            if abs(n.z) < 0.5 * simd_length(n), p.allSatisfy({ $0.x > 2 }) { steps += 1; lightest = min(
                lightest,
                light.min()!
            ) }
            if p.allSatisfy({ $0.x > -4 && $0.z < 702 }) { ways += 1; darkest = max(darkest, light.max()!) }
        }
        #expect(steps > 20 && lightest > 0.7, "\(steps) steep pieces, the lightest \(lightest)")
        #expect(ways > 20 && darkest < 0.25, "\(ways) pieces of the way, the darkest \(darkest)")
    }

    /// It stays so as the tile goes over into the coarser one, whose step has its foot on the same line: it was chance whether that or the way before it was found there, and the teeth were back.
    @Test func theStepStaysDarkBetweenTwoLevels() throws {
        let g = try rock(17), over = try rock(16), m = try #require(LandMesh(g.cut)), sheet = try #require(LandSheet(
            g.key,
            g.cut
        )), above = try #require(LandSheet(over.key, over.cut))
        #expect(LandGrid.parent(g.key) == over.key)
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
        defer { out.deallocate() }
        _ = sheet.write(to: out, above: above)
        var (feet, ways, lightest, darkest) = (0, 0, 1.0, 0.0)
        func long(_ v: SIMD2<Int8>) -> Double {
            simd_length(SIMD2(Double(v.x), Double(v.y))) / 127
        }
        for i in Set(m.triangles[..<m.drawn]) {
            let p = m.points[Int(i)], at = g.at(p), high = Double(m.low) + Double(p.h) / 65535 * Double(m.range)
            guard abs(at.y) < 18, at.x > -4, at.x < 14, high < 702 else { continue }
            if p.wall == 2 { feet += 1; lightest = min(lightest, long(out[Int(i)].leanAbove)) }
            else { ways += 1; darkest = max(
                darkest,
                long(out[Int(i)].leanAbove)
            ) }
        }
        #expect(feet > 10 && lightest > 0.7, "\(feet) points at the step's foot, the lightest \(lightest)")
        #expect(ways > 3 && darkest < 0.25, "\(ways) points of the way, the darkest \(darkest)")
    }

    /// A road that climbs into a mouth ends there on the same line as the step behind the front, which is left out: as the tile goes over into the coarser one it stays as light as it is, and no dark seam lies across it. And the step is a wall from its foot on, for as long as the
    /// mouth is still closed.
    @Test(arguments: [0.05, 0.14]) func aRoadThatClimbsIntoAMouthStaysLight(climb: Double) throws {
        let place = CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2), own = LocalFrame(place)
        let hole = Hole(
            before: SIMD3(0, -8, -8 * climb),
            line: [SIMD3(0, 0, 0), SIMD3(0, 20, 20 * climb), SIMD3(0, 36, 36 * climb)]
        ), index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(wings: [], holes: [hole])]))))
        func tile(_ level: Int) throws -> (key: TileKey, cut: TileBlob, at: (UInt16, UInt16) -> SIMD2<Double>) {
            let key = LandGrid.key(level, place), r = LandGrid.rect(key)
            func north(_ y: Double) -> Double {
                let from: Double = own.y - r.north; return (from - y * r.height) / own
                    .metre
            }
            // (the road as it climbs, and from the front on rock)
            let data = LandTests
                .tile(level == 17 ? 60 : 120, low: 680, high: 1200, normals: true) { _, y in
                    let n = north(1 - y); return n < 1 ? 700 + n * climb : min(
                        1199,
                        708 + (n - 1) * 3
                    )
                }
            let raw = try LandMesh(QuantizedMesh(data), key)
            var points = raw.points
            for i in points
                .indices
            { let n = north(Double(points[i].y & 0x7fff) / 32767); points[i].lean = LandMesh.Point.lean(
                SIMD2(0, n < 1 ? -Float(climb) : -0.95),
                wall: 0
            ) }
            let land = LandMesh(
                low: raw.low,
                range: raw.range,
                Array(points[..<(points.firstIndex { $0.x & LandMesh.hang != 0 } ?? points.count)]),
                Array(raw.triangles[..<Int(raw.parts[16].first)])
            )
            return (
                key,
                try LandCut.apply(index.cuts(in: r, level: level), to: land.blob(), key),
                { x, y in SIMD2(
                    (r.west + Double(x & 0x7fff) / 32767 * r.width - own.x) / own.metre,
                    north(Double(y & 0x7fff) / 32767)
                ) }
            )
        }
        let g = try tile(17), over = try tile(16), m = try #require(LandMesh(g.cut)), sheet = try #require(LandSheet(
            g.key,
            g.cut
        )), above = try #require(LandSheet(over.key, over.cut))
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
        defer { out.deallocate() }
        _ = sheet.write(to: out, above: above)
        func high(_ i: UInt32) -> Double {
            Double(m.low) + Double(m.points[Int(i)].h) / 65535 * Double(m.range)
        }
        func long(_ v: SIMD2<Int8>) -> Double {
            simd_length(SIMD2(Double(v.x), Double(v.y))) / 127
        }
        var road = 0, foot = 0, darkest = 0.0
        for i in Set(m.triangles[..<m.drawn]) {
            let p = m.points[Int(i)], at = g.at(p.x, p.y)
            guard abs(at.x) < 2.6, at.y > -7, at.y < 0.5, high(i) < 700.5 else { continue }
            #expect(p.wall == 0, "\(at) is a wall")
            (road, darkest) = (road + 1, max(darkest, long(out[Int(i)].leanAbove)))
            if at.y > 0.2 { foot += 1 }
        }
        #expect(
            road > 6 && foot > 1 && darkest < climb + 0.1,
            "\(road) points of the road, \(foot) at the step's foot, the darkest \(darkest)"
        )
        var steps = 0
        for t in stride(from: m.drawn, to: Int(m.parts[16].first), by: 3) {
            let c = (0 ..< 3).map { m.triangles[t + $0] }, all = c.map(high)
            guard all.max()! - all.min()! > 1.5 else { continue }
            steps += 1
            #expect(c.allSatisfy { m.points[Int($0)].wall == 2 })
        }
        #expect(steps > 1)
    }

    /// Beside Aarau's station two tubes that stand free are in one front and come closer to each other. Where the slope takes them in, 27 m in, the land beside the one reaches half a metre into the other: the lining of its own tube is before it, and nobody sees it.
    /// (The camera tilts by 60° at most, and looks at nothing flatter than 11° over the ground. On the real tile 8 of 128 places of it are seen from 4° up and less, 2 cm wide, and none from 8° on.)
    @Test func noLandIsSeenWhereTwoTubesMeet() throws {
        let index = try #require(Self.whole), file = index.file, at = LocalFrame(CLLocationCoordinate2D(
            latitude: 47.39033,
            longitude: 8.04792
        ))
        let n = file.fronts.indices
            .min { simd_length(at.metres(file.fronts[$0].place)) < simd_length(at.metres(file.fronts[$1].place)) }!,
            f = file.fronts[n], b = try built(
                index,
                n
            )
        #expect(file.holes[f.holes].count == 2 && file.holes[f.holes].allSatisfy { $0.deep > 20 })
        var asked = 0, seen = 0
        for h in file.holes[f.holes] {
            let m = try #require(TunnelMouth(file, f, h)), way = m.way, start = SIMD2(m.line[0].x, m.line[0].y)
            func place(_ inside: Double, _ aside: Double,
                       _ up: Double) -> SIMD3<Double>
            {
                let q = start + way * inside + m.right * aside; return SIMD3(
                    simd_dot(q, f.right),
                    simd_dot(q, f.inward),
                    m.line[0].z + up
                )
            }
            func boxes(_ some: [[SIMD3<Double>]])
                -> [(t: [SIMD3<Double>], low: SIMD3<Double>, high: SIMD3<Double>)]
            {
                some.map { (
                    $0,
                    simd_min(simd_min($0[0], $0[1]), $0[2]),
                    simd_max(simd_max($0[0], $0[1]), $0[2])
                ) }
            }
            let land = boxes(b.land), front = boxes(b.front)
            for up in [8.0, 14, 25] { for turn in [-40.0, -20, 0, 20, 40] {
                let a = up * .pi / 180, c = turn * .pi / 180, eye = place(
                    -60 * cos(a) * cos(c),
                    60 * cos(a) * sin(c),
                    2 + 60 * sin(a)
                )
                for i in 0 ..< 10 { for high in [0.1, 0.4, 0.7, 0.85] {
                    let end = place(m.step + 1, (Double(i) / 4.5 - 1) * 0.95 * h.wide / 2, high * h.high),
                        low = simd_min(
                            eye,
                            end
                        ), top = simd_max(eye, end)
                    func first(_ some: [(t: [SIMD3<Double>], low: SIMD3<Double>, high: SIMD3<Double>)])
                        -> Double?
                    {
                        hit(
                            eye,
                            end,
                            some.filter { all($0.low .<= top) && all($0.high .>= low) }.map { $0.t }
                        )
                    }
                    asked += 1
                    // (whether the first thing one meets is land, and that is in the tube)
                    guard let on = first(land), on < first(front) ?? 2 else { continue }
                    let q = eye + (end - eye) * on, v = f.right * q.x + f.inward * q.y - start
                    if simd_dot(v, way) > 0.8, abs(simd_dot(v, m.right)) < h.wide / 2 - 0.05 { seen += 1 }
                } }
            } }
        }
        #expect(asked == 1200 && seen == 0, "\(seen) of \(asked)")
    }

    /// What hangs from an edge of a tile: from where to where along it, metres from its left end, how high the edge is there, and down to where; nil: as deep as a skirt hangs.
    private func skirt(_ m: LandMesh, _ edge: UInt16, _ wide: Double) -> (along: [(
        from: Double,
        to: Double,
        top: (Double, Double),
        low: (Double, Double)?
    )], other: Double) {
        let first = Int(m.parts[16].first), hang = LandMesh.hang
        func high(_ p: LandMesh.Point) -> Double {
            Double(m.low) + Double(p.h) / 65535 * Double(m.range)
        }
        var out: [(from: Double, to: Double, top: (Double, Double), low: (Double, Double)?)] = [], other = 0.0
        for t in stride(from: first, to: first + Int(m.parts[16].count), by: 6) {
            let (a, b, c, d) = (
                m.points[Int(m.triangles[t])],
                m.points[Int(m.triangles[t + 2])],
                m.points[Int(m.triangles[t + 1])],
                m.points[Int(m.triangles[t + 5])]
            )
            #expect(
                a.x < hang && b.x < hang && c.x & 0x7fff == a.x && d.x & 0x7fff == b.x && a.y == c.y && b.y == d
                    .y && (c.x < hang) == (d.x < hang),
                "it hangs from the edge"
            )
            #expect(c.x < hang ? c.h <= a.h && d.h <= b.h : c.h == a.h && d.h == b.h)
            guard a.y == edge,
                  b.y == edge
            else { other += Double(abs(Int(a.x) - Int(b.x)) + abs(Int(a.y) - Int(b.y))) / 32767; continue }
            out.append((
                Double(a.x) / 32767 * wide,
                Double(b.x) / 32767 * wide,
                (high(a), high(b)),
                c.x < hang ? (high(c), high(d)) : nil
            ))
        }
        return (out, other)
    }

    /// A tile's skirt hangs from its edge, on steep land by a hundred metres and more. Where a tube goes on in the next tile it ends at that one's ceiling, in both of the two; beside it nothing is missing.
    @Test func noSkirtHangsAcrossATube() throws {
        for level in [14, 15, 17] {
            // A front ten metres before the northern edge of its tile, and the slope behind it.
            let key = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006)), next = TileKey(
                level,
                Int(key.x),
                Int(key.y) + 1
            ), edge = Double(Int(key.y) + 1) / Double(1 << level) * 180 - 90
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: edge - 10 / 111_190,
                lon: 8.2006
            )])))), own = LocalFrame(index.file.fronts[0].place)
            for (k, side) in [(key, UInt16(0)), (next, 32767)] {
                let r = LandGrid.rect(k)
                let data = LandTests
                    .tile(48, low: 690, high: 1100, normals: true) { _, y in
                        let w = (own.y - (r.south - y * r.height)) / own.metre; return w < 0.5 ? 700 : min(
                            1090,
                            708 + w * 0.6
                        )
                    }
                let blob = try LandMesh(QuantizedMesh(data), k).blob(), mesh = try #require(LandMesh(LandCut.apply(
                    index.changes(in: r, level: level).cuts,
                    tubes: index.changes(in: r, level: level).tubes,
                    to: blob,
                    k
                )))
                #expect(isWhole(mesh), "level \(level)")
                let full = r.width / own.metre, front = (own.x - r.west) / own.metre, all = skirt(mesh, side, full)
                #expect(
                    all.along
                        .allSatisfy { $0.from < $0.to } && abs(all.along.reduce(0) { $0 + $1.to - $1.from } - full) <
                        0.1 && abs(all.other - 3) < 1e-3,
                    "level \(level): it hangs from all of the edge"
                )
                // (5.4 m wide it is, and a hand's breadth on both sides; 10 m in its ceiling is 6 m above the front's floor)
                let over = all.along.filter { $0.low != nil }
                #expect(
                    abs(over.reduce(0) { $0 + $1.to - $1.from } - 5.6) < 0.25 && over
                        .allSatisfy { $0.from > front - 3 && $0.to < front + 3 },
                    "level \(level): \(over)"
                )
                #expect(
                    over.allSatisfy { $0.low!.0 > 706 && $0.low!.1 > 706 && max($0.low!.0, $0.low!.1) < 706.5 },
                    "level \(level): \(over)"
                )
                #expect(LandCut.apply([], tubes: [], to: blob, k).data == blob.data)
            }
        }
    }

    /// As the land goes over into the coarser tile the skirt goes with it, over a tube as well, however many of the land's points lie over that; its lower end stays at the ceiling.
    @Test func theSkirtOverATubeGoesWithTheLand() throws {
        let k = LandGrid.key(17, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006)),
            edge = Double(Int(k.y) + 1) / Double(1 << 17) * 180 - 90
        let index = TunnelIndex(
            try #require(TunnelFile(try Self.file([Front(lat: edge - 10 / 111_190, lon: 8.2006)])))
        ),
            own = LocalFrame(index.file.fronts[0].place)
        func land(_ k: TileKey, _ up: Double) throws -> TileBlob {
            let r = LandGrid.rect(k),
                data = LandTests
                .tile(120, low: 690, high: 1100, normals: true) { _, y in
                    let w = (own.y - (r.south - y * r.height)) / own.metre; return up + (w < 0.5 ? 700 : min(
                        1080,
                        708 + w * 0.6
                    ))
                }
            return try LandMesh(QuantizedMesh(data), k).blob()
        }
        let c = index.changes(in: LandGrid.rect(k), level: 17), cut = LandCut.apply(
            c.cuts,
            tubes: c.tubes,
            to: try land(k, 0),
            k
        ), m = try #require(LandMesh(cut)), sheet = try #require(LandSheet(k, cut)), above = try #require(LandSheet(
            LandGrid.parent(k),
            land(LandGrid.parent(k), 2)
        ))
        var out = [LandVertex](
            repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
            count: sheet.points
        ), over = 0
        _ = out.withUnsafeMutableBufferPointer { sheet.write(to: $0.baseAddress!, above: above) }
        for t in stride(from: Int(m.parts[16].first), to: Int(m.parts[16].first + m.parts[16].count), by: 6) {
            let (a, c, b, d) = (
                out[Int(m.triangles[t])],
                out[Int(m.triangles[t + 1])],
                out[Int(m.triangles[t + 2])],
                out[Int(m.triangles[t + 5])]
            )
            guard c.x < LandMesh.hang else { continue }
            over += 1
            #expect(
                abs(a.step - 2) < 0.1 && abs(b.step - 2) < 0.1 && c.step == 0 && d.step == 0,
                "\(a.step), \(b.step) over \(c.step), \(d.step)"
            )
        }
        #expect(over > 5, "\(over) pieces")
    }

    /// Where a tile's edge goes in at a mouth it goes up over the step behind the front: the skirt hangs from there on only where the land is higher than the ceiling, and not from the step's foot on, across the opening.
    @Test func noSkirtStandsInAnOpening() throws {
        for level in [15, 17] {
            // A front that looks east, one metre before the northern edge of its tile.
            let key = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006)),
                r = LandGrid.rect(key), edge = Double(Int(key.y) + 1) / Double(1 << level) * 180 - 90
            let hole = Hole(before: SIMD3(8, 0, 0), line: [SIMD3(0, 0, 0), SIMD3(-20, 0, 0.2), SIMD3(-36, 1, 0.4)])
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: edge - 1 / 111_190,
                lon: 8.2006,
                turn: 90,
                wings: [],
                holes: [hole]
            )])))), own = LocalFrame(index.file.fronts[0].place), c = index.changes(in: r, level: level)
            let data = LandTests
                .tile(48, low: 690, high: 1100, normals: true) { x, _ in
                    let w = (own.x - (r.west + x * r.width)) / own.metre; return w < 0.5 ? 700 : min(
                        1090,
                        709 + w * 0.6
                    )
                }
            let mesh = try #require(LandMesh(LandCut.apply(
                c.cuts,
                tubes: c.tubes,
                to: try LandMesh(QuantizedMesh(data), key).blob(),
                key
            ))), all = skirt(mesh, 0, r.width / own.metre).along, over = all.filter { $0.low != nil }
            // (from the front to where one sees no further, and a little more)
            let front = (own.x - r.west) / own.metre, long = over.reduce(0) { $0 + $1.to - $1.from }
            #expect(
                long > 34 && long < 40 && over.contains { $0.top.0 > 708 && $0.low!.0 < 707 },
                "level \(level): \(long) m, \(front - (over.last?.to ?? 0)) m to \(front - (over.first?.from ?? 0)) m behind the front"
            )
            for p in over { for t in [0.1, 0.5, 0.9] {
                let top = p.top.0 + (p.top.1 - p.top.0) * t, low = p.low!.0 + (p.low!.1 - p.low!.0) * t
                #expect(
                    low > 705.9 || top - low < 0.03,
                    "level \(level), \((own.x - r.west) / own.metre - p.from) m behind the front: from \(top) down to \(low)"
                )
            } }
        }
    }

    /// Where two tiles of different levels meet over a tube their edges are not as high: from the higher one something hangs down to the lower, over the tube as well, and is not in the tube.
    @Test func noSlitIsOpenOverATubeBetweenTwoLevels() throws {
        for (level, lower) in [(16, 3.0), (17, 1.5), (17, -1.5)] {
            // The northern edge of a tile, which is one of the next coarser level's as well, and a front 10 m before it.
            var key = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006))
            if key.y & 1 == 0 { key = TileKey(level, Int(key.x), Int(key.y) + 1) }
            let next = LandGrid.parent(TileKey(level, Int(key.x), Int(key.y) + 1)),
                edge = Double(Int(key.y) + 1) / Double(1 << level) * 180 - 90,
                index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                    lat: edge - 10 / 111_190,
                    lon: 8.2006
                )])))), own = LocalFrame(index.file.fronts[0].place)
            /// What hangs from a tile's edge there, metres round the front's middle.
            func hung(_ k: TileKey, _ side: UInt16, _ up: Double) throws -> [(
                from: Double,
                to: Double,
                top: (Double, Double),
                low: (Double, Double)?
            )] {
                let r = LandGrid.rect(k), c = index.changes(in: r, level: Int(k.level)),
                    front = (own.x - r.west) / own.metre
                let data = LandTests
                    .tile(48, low: 690, high: 1100, normals: true) { _, y in
                        let w = (own.y - (r.south - y * r.height)) / own.metre; return w < 0.5 ? 700 : min(
                            1090,
                            710 + up + w * 0.2
                        )
                    }
                let mesh = try #require(LandMesh(LandCut.apply(
                    c.cuts,
                    tubes: c.tubes,
                    to: try LandMesh(QuantizedMesh(data), k).blob(),
                    k
                )))
                return skirt(mesh, side, r.width / own.metre).along.map { (
                    $0.from - front,
                    $0.to - front,
                    $0.top,
                    $0.low
                ) }
            }
            let fine = try hung(key, 0, 0), coarse = try hung(next, 32767, -lower)
            for x in stride(from: -8.0, through: 8, by: 0.3) {
                func at(_ some: [(from: Double, to: Double, top: (Double, Double), low: (Double, Double)?)])
                    -> (top: Double, low: Double)?
                {
                    some.first { $0.from <= x && $0.to >= x }.map { let t = (x - $0.from) / ($0.to - $0.from); return (
                        $0.top.0 + ($0.top.1 - $0.top.0) * t,
                        $0.low.map { $0.0 + ($0.1 - $0.0) * t } ?? -.infinity
                    ) }
                }
                let a = try #require(at(fine), "\(level), \(x)"), b = try #require(at(coarse), "\(level), \(x)"),
                    high = a.top > b.top ? a : b, low = a.top > b.top ? b : a
                #expect(
                    high.top - low.top > 1 && high.low <= low.top,
                    "level \(level), \(x) m beside: open from \(low.top) to \(high.low)"
                )
                // (the tube is 5.4 m wide, and its floor 0.1 m higher here than at the front)
                if abs(x) < 2.7 { #expect(
                    min(a.low, b.low) > 700 + 5.9 + 0.1,
                    "level \(level), \(x) m beside: down to \(min(a.low, b.low))"
                ) }
            }
        }
    }

    /// Land that stays closed over an underpass keeps its skirt there, too.
    @Test func whatStaysClosedKeepsItsSkirt() throws {
        let level = 14, key = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006)),
            edge = Double(Int(key.y) + 1) / Double(1 << level) * 180 - 90, r = LandGrid.rect(key)
        let blob = try LandMesh(
            QuantizedMesh(LandTests.tile(48, low: 690, high: 1100, normals: true) { x, y in 700 + 100 * x + 90 * y }),
            key
        ).blob()
        for (kind, isOpen) in [(UInt8(4), true), (4 | 128, false)] {
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: edge - 10 / 111_190,
                lon: 8.2006,
                holes: [Hole(kind: kind)]
            )])))), c = index.changes(in: r, level: level)
            #expect(c.cuts.isEmpty != isOpen && c.tubes.isEmpty != isOpen && (LandCut.apply(
                c.cuts,
                tubes: c.tubes,
                to: blob,
                key
            ).data != blob.data) == isOpen)
            #expect(!index.changes(in: r, level: 15).tubes.isEmpty)
        }
    }

    /// The land has a gallery's roof as its own, sharp at its edge. It goes: there is a way below it one sees from the open side, and over it a roof as high as before; looked at from above nothing is open.
    @Test func aGalleryIsOpenToOneSide() throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file(
            [Front(lat: 46.9)],
            roofs: [Roof(corners: [[-5, -30, 5, -30, 0, 5, 6, 7], [-5, 30, 5, 30, 0, 5, 6, 7]])]
        )))), r = index.file.roofs[0], own = LocalFrame(r.place)
        for level in [15, 16, 17] {
            let key = LandGrid.key(level, r.place), q = LandGrid.rect(key),
                square = try #require(index.cells.first { !$0.value.roofs.isEmpty }?.key), m = TunnelMesh(
                    index,
                    square
                )
            func local(_ x: Double, _ y: Double) -> SIMD2<Double> {
                SIMD2(x - own.x, own.y - y) / own.metre
            }
            // The valley to the left, the roof, and the slope over it.
            func height(_ p: SIMD2<Double>) -> Double {
                p.x < -5 ? -1 + p
                    .x * 0.4 : abs(p.y) > 30 ? (p.x < 5 ? 0 : p.x - 5) : 6.5 + p.x * 0.1
            }
            let data = LandTests.tile(level == 17 ? 200 : 60, low: 400, high: 900, normals: true) { x, y in min(
                899,
                max(401, 700 + height(local(q.west + x * q.width, q.south - y * q.height)))
            ) }
            let mesh = try #require(LandMesh(LandCut.apply(
                index.cuts(in: q, level: level),
                to: try LandMesh(QuantizedMesh(data), key).blob(),
                key
            )))
            #expect(isWhole(mesh), "level \(level)")
            var land: [[SIMD3<Double>]] = [], built: [[SIMD3<Double>]] = []
            for t in stride(from: 0, to: mesh.drawn, by: 3) {
                let c = (0 ..< 3).map { k in let p = mesh.points[Int(mesh.triangles[t + k])], l = local(
                    q.west + Double(p.x) / 32767 * q.width,
                    q.north + Double(p.y) / 32767 * q.height
                ); return SIMD3(l.x, l.y, Double(mesh.low) + Double(p.h) / 65535 * Double(mesh.range) - 700) }
                if c.contains(where: { abs($0.x) < 60 && abs($0.y) < 90 }) || level < 17 { land.append(c) }
            }
            for t in stride(from: 0, to: m.indices.count, by: 3) {
                built.append((0 ..< 3).map { j in let v = m.vertices[Int(m.indices[t + j])], l = local(
                    m.frame.x + Double(v.x) * m.step * m.frame.metre,
                    m.frame.y - Double(v.y) * m.step * m.frame.metre
                ); return SIMD3(l.x, l.y, m.base + Double(v.z) * m.step - 700) })
            }
            for y in stride(from: -27.0, through: 27, by: 6) { for x in [-4.0, 0, 4] {
                // From above there is the roof, below it nothing of the land but the way.
                let top = hit(SIMD3(x, y, 50), SIMD3(x, y, -20), land + built).map { 50 - 70 * $0 } ?? -99, floor = hit(
                    SIMD3(x, y, 50),
                    SIMD3(x, y, -20),
                    land
                ).map { 50 - 70 * $0 } ?? -99
                // (a coarser tile has the valley up to under the way; that is drawn by itself)
                #expect(
                    abs(top - (6.5 + x * 0.1)) < 0.1 && floor < 0.1 && (level < 17 || floor > -0.1),
                    "level \(level), \(x), \(y): roof \(top), floor \(floor)"
                )
            } }
            // From the valley one looks in, between the pillars, as far as the wall. (Coarser tiles do not have the edge sharp enough to say.)
            guard level == 17 else { continue }
            var seen = 0
            for y in stride(from: -27.0, through: 27, by: 0.7) {
                let a = SIMD3(-25.0, y, 4), b = SIMD3(25.0, y, 3)
                #expect((hit(a, b, land) ?? 1) * 50 - 25 > 4.9, "level \(level), \(y): land in the opening")
                if abs((hit(a, b, built) ?? 0) * 50 - 25 - 5) < 0.2 { seen += 1 }
            }
            #expect(seen > 55, "level \(level): \(seen) of 78")
        }
    }

    /// A gallery along the way to the north, 60 m long, and the land it stands in: the valley to the left, the roof as swisstopo has it, the slope over it.
    private func gallery(_ level: Int) throws
        -> (index: TunnelIndex, key: TileKey, land: LandMesh, cut: TileBlob, height: (SIMD2<Double>) -> Double)
    {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file(
            [Front(lat: 46.9)],
            roofs: [Roof(corners: [
                [-5, -30, 5, -30, 0, 5, 6, 7],
                [-5, 0, 5, 0, 0.3, 5, 6, 7],
                [-7, 30, 3, 32, 0.4, 5, 6, 7]
            ])]
        )))), own = LocalFrame(index.file.roofs[0].place), key = LandGrid.key(level, index.file.roofs[0].place),
        r = LandGrid.rect(key)
        func height(_ p: SIMD2<Double>) -> Double {
            let up = p.x < -5 ? -1 + p.x * 0.4 : 6.5 + p.x * 0.1; return min(
                899,
                max(401, 700 + up)
            )
        }
        let data = LandTests.tile(level == 17 ? 120 : 60, low: 400, high: 900, normals: true) { x, y in
            let east = r.west + x * r.width - own.x, north = own.y - r.south + y * r.height
            return height(SIMD2<Double>(east, north) / own.metre)
        }
        let blob = try LandMesh(QuantizedMesh(data), key).blob(), c = index.changes(in: r, level: level)
        return (index, key, try #require(LandMesh(blob)), LandCut.apply(c.cuts, tubes: c.tubes, to: blob, key), height)
    }

    /// The land opens for a gallery only once that is drawn, as for a front: until then a lid lies over the way, to the centimetre the land as it was. Whoever asks how high the land is gets the way's height, lid or not.
    @Test func aGallerysLandHasALid() throws {
        for level in [15, 16, 17] {
            let g = try gallery(level), m = try #require(LandMesh(g.cut)), sheet = try #require(
                LandSheet(g.key, g.cut)
            ),
                r = LandGrid.rect(g.key), own = LocalFrame(g.index.file.roofs[0].place)
            #expect(isWhole(m) && !m.lids.isEmpty && m.lids.count % 3 == 0 && g.land.lids.isEmpty, "level \(level)")
            func corners(_ m: LandMesh, _ some: Range<Int>) -> [[SIMD3<Double>]] {
                func corner(_ t: Int) -> SIMD3<Double> {
                    let p = m.points[Int(m.triangles[t])], x = r.west + Double(p.x) / 32767 * r.width,
                        y = r.north + Double(p.y) / 32767 * r.height
                    return SIMD3<Double>(
                        (x - own.x) / own.metre,
                        (own.y - y) / own.metre,
                        Double(m.low) + Double(p.h) / 65535 * Double(m.range)
                    )
                }
                return stride(from: some.lowerBound, to: some.upperBound, by: 3).map { [
                    corner($0),
                    corner($0 + 1),
                    corner($0 + 2)
                ] }.filter { t in level < 17 || t.contains { abs($0.x) < 60 && abs($0.y) < 90 } }
            }
            let before = corners(g.land, 0 ..< g.land.drawn), open = corners(m, 0 ..< m.drawn), closed = open + corners(
                m,
                m.lids
            )
            func top(_ some: [[SIMD3<Double>]], _ x: Double, _ y: Double) -> Double {
                hit(
                    SIMD3(x, y, 1000),
                    SIMD3(x, y, 0),
                    some
                ).map { 1000 - 1000 * $0 } ?? -99
            }
            var deepest = 0.0
            for y in stride(from: -37.3, through: 39, by: 3.1) { for x in stride(from: -11.2, through: 10, by: 1.7) {
                let was = top(before, x, y)
                #expect(
                    abs(top(closed, x, y) - was) < 0.03,
                    "level \(level), \(x), \(y): \(top(closed, x, y)) instead of \(was)"
                )
                deepest = max(deepest, was - top(open, x, y))
            } }
            #expect(deepest > 5, "level \(level): open, it is \(deepest) m deep")
            let at = own.place(SIMD2(1, -15)), spot = try #require(sheet.spot(
                mercator: LocalFrame.x(at.longitude),
                LocalFrame.y(at.latitude)
            ))
            #expect(Double(spot.height) < 700.3, "level \(level): \(spot.height)")
            // The land hears whose it is; and coarser land has no opening for it.
            let square = TunnelIndex.square(of: SIMD2(own.x, own.y))
            #expect(g.index.openings(in: g.key) == [TunnelIndex.Opening(square: square, galleries: true)] && g.index
                .openings(in: LandGrid.key(
                    14,
                    g.index.file.roofs[0].place
                )).isEmpty)
            #expect(g.index.openings(in: LandGrid.key(17, own.place(SIMD2(0, 400)))).isEmpty)
        }
    }

    /// As it gives way to the coarser tile the lid moves onto that one's lid, not down to its way; and where the coarser has none, to its land.
    @Test func aLidMovesOntoALid() throws {
        for level in [15, 17] {
            let g = try gallery(level), over = try gallery(level - 1), m = try #require(LandMesh(g.cut)),
                sheet = try #require(LandSheet(
                    g.key,
                    g.cut
                )), above = try #require(LandSheet(over.key, over.cut))
            #expect(LandGrid.parent(g.key) == over.key && LandMesh(over.cut)?.lids.isEmpty == (level == 15))
            let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
            defer { out.deallocate() }
            let steps = sheet.write(to: out, above: above), lids = Set(m.triangles[m.lids]), r = LandGrid.rect(g.key),
                was = try #require(LandSheet(
                    over.key,
                    over.land.blob()
                ))
            var most = 0.0
            for i in lids {
                let p = m.points[Int(i)], own = Double(m.low) + Double(p.h) / 65535 * Double(m.range),
                    to = own + Double(out[Int(i)].step)
                let spot = try #require(was.spot(
                    mercator: r.west + Double(p.x) / 32767 * r.width,
                    r.north + Double(p.y) / 32767 * r.height
                ))
                most = max(most, abs(Double(spot.height) - to))
            }
            #expect(lids.count > 20 && most < 0.1, "level \(level): up to \(most) m off")
            // (nor does the tile hang deeper for it)
            #expect(steps.edge < 6)
        }
    }

    /// Each edge between two triangles belongs to both, drawn or not, and together they cover the tile once.
    private func isWhole(_ m: LandMesh) -> Bool {
        var edges: [SIMD2<UInt32>: Int] = [:], area = 0.0, first: [SIMD3<UInt16>: UInt32] = [:]
        // (by the place, not the number: at the foot of a step there are two points, each with its own light. All triangles turn the same way, so the two at an edge go along it in opposite directions.)
        let same = m.points.indices
            .map { i in
                let p = m.points[i],
                    at = SIMD3(p.x, p.y, p.h); if let n = first[at]
                { return n
                }; first[at] = UInt32(i); return UInt32(i)
            }
        for t in stride(from: 0, to: Int(m.parts[16].first), by: 3) {
            let c = [same[Int(m.triangles[t])], same[Int(m.triangles[t + 1])], same[Int(m.triangles[t + 2])]]
            for k in 0 ..< 3 { let (a, b) = (c[k], c[(k + 1) % 3]); if a != b { edges[
                SIMD2(min(a, b), max(a, b)),
                default: 0
            ] += a < b ? 1 : -1 } }
            let p = c.map { SIMD2(Double(m.points[Int($0)].x), Double(m.points[Int($0)].y)) }
            area += simd_cross(p[1] - p[0], p[2] - p[0]).z / 2
        }
        let atTheEdge = edges.filter { $0.value != 0 }.keys.allSatisfy { e in
            let a = m.points[Int(e.x)], b = m.points[Int(e.y)]
            return a.x == b.x && (a.x == 0 || a.x == 32767) || a.y == b.y && (a.y == 0 || a.y == 32767)
        }
        return atTheEdge && abs(abs(area) / (32767 * 32767) - 1) < 1e-5
    }

    /// The land knows whose fronts its openings are for: of a tile that leaves something out the front's square is among them, also when that is another one than the tile's. A tile far from every front has none, and one of the coarser ones none for an underpass.
    @Test func everyOpeningHasItsFront() throws {
        func opens(_ i: TunnelIndex, _ key: TileKey) throws -> Bool {
            let r = LandGrid.rect(key), change = i.changes(in: r, level: Int(key.level)), blob = try LandMesh(
                QuantizedMesh(LandTests.tile(8, low: 690, high: 710) { _, _ in 700 }),
                key
            ).blob()
            let m = try #require(LandMesh(LandCut.apply(change.cuts, tubes: change.tubes, to: blob, key)))
            return m.drawn < Int(m.parts[16].first) || !m.lids.isEmpty
        }
        // At the edge between two squares, some metres before it and behind it.
        let n = Double(1 << TunnelIndex.level), at = CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2),
            edge = (LocalFrame.x(at.longitude) * n).rounded() / n, metre = LocalFrame(at).metre
        var other = 0, open = 0
        for off in stride(from: -40.0, through: 40, by: 4) {
            let i = TunnelIndex(
                try #require(TunnelFile(try Self.file([Front(lon: (edge + off * metre) * 360 - 180)])))
            ),
                square = try #require(i.cells.keys.first)
            for level in TunnelIndex.from ... 17 { for side in [-1.0, 1] {
                let key = LandGrid.key(
                    level,
                    CLLocationCoordinate2D(latitude: at.latitude, longitude: (edge + side * metre) * 360 - 180)
                ), some = i.openings(in: key)
                #expect(
                    some.allSatisfy { $0 == TunnelIndex.Opening(square: square, tunnels: true) } && some.count < 2,
                    "\(off), \(key)"
                )
                guard try opens(i, key) else { continue }
                open += 1
                #expect(!some.isEmpty, "\(off), \(key)")
                let r = LandGrid.rect(key)
                if TunnelIndex
                    .square(of: SIMD2((r.west + r.east) / 2, (r.north + r.south) / 2)) != square { other += 1 }
            } }
            #expect(i.openings(in: LandGrid.key(17, CLLocationCoordinate2D(latitude: 46.81, longitude: 8.2)))
                .isEmpty && i.openings(in: LandGrid.key(
                    TunnelIndex.from - 1,
                    at
                )).isEmpty)
        }
        #expect(open > 60 && other > 0, "\(open) tiles are open, \(other) of them beside the front's square")
        // And of the app's own fronts, one of each kind.
        let whole = try #require(Self.whole)
        for (n, f) in whole.file.fronts.enumerated() where n % 37 == 0 {
            let small = whole.file.isUnderpass(f), square = TunnelIndex.square(of: SIMD2(
                LocalFrame.x(f.place.longitude),
                LocalFrame.y(f.place.latitude)
            ))
            for level in [TunnelIndex.from, 16] {
                let one = whole.openings(in: LandGrid.key(level, f.place)).first { $0.square == square }
                #expect(
                    small ? one?.underpasses ?? false == (level >= TunnelIndex.fineFrom) : one?.tunnels == true,
                    "front \(n), level \(level)"
                )
            }
        }
    }

    /// Until a tunnel's front is there the land is whole: what a tile leaves out for it is drawn with the rest and the skirt, in one run. Then it is left out.
    @Test func theLandIsClosedUntilTheFrontIsThere() throws {
        let index = try #require(Self.whole), all = index.file.fronts.map { Self.number(0, index.file, $0) },
            n = all.indices.min { all[$0] < all[$1] }!, f = index.file.fronts[n], b = try built(
                index,
                n
            )
        var slots: [TileKey: LandSlot] = [:], tree = LandTree(), key = b.sheet.key
        slots[key] = LandSlot(b.sheet, steps: .init(), place: 99, born: 0)
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { let k = TileKey(LandTree.first, x, y); slots[k] = LandSlot(
            try LandTests.sheet(k, high: 3000) { _, _ in f.sea },
            steps: .init(),
            place: slots.count,
            born: 0
        ) } }
        while Int(key.level) > LandTree.first + 1 { key = LandGrid.parent(key); slots[key] = LandSlot(
            try LandTests.sheet(key, high: 3000) { _, _ in f.sea },
            steps: .init(),
            place: slots.count,
            born: 0
        ) }
        let end = Int(b.mesh.parts[16].first + b.mesh.parts[16].count)
        let skirt = Int(b.mesh.parts[16].first)
        /// What is drawn of the tile, which tiles were asked for, one by one, and which were walked over in all.
        func look(_ isOpen: Bool?,
                  zoom: Double = 16.5) -> (runs: [Range<Int>], asked: [TileKey], visited: [Int], places: Int)
        {
            let camera = MapCamera(
                middle: f.place,
                zoom: zoom,
                pitch: 0,
                bearing: 0,
                size: CGSize(width: 402, height: 874)
            ), frame = WorldFrame(camera, anchor: LocalFrame(f.place), shift: f.sea, rise: 1, time: 100)
            var asked: [TileKey] = []
            if let isOpen { tree.choose(
                frame,
                error: 1,
                slots: slots,
                empty: [],
                isOpen: { asked.append($0); return isOpen }
            ) } else { tree.choose(frame, error: 1, slots: slots, empty: []) }
            return (
                tree.runs.filter { $0.place == 99 }.map { $0.first ..< $0.first + $0.count },
                asked,
                tree.visited,
                tree.places.count
            )
        }
        let closed = look(false), open = look(true), before = look(nil)
        #expect(closed.runs == [0 ..< end], "closed: \(closed.runs) of \(end)")
        #expect(open.runs == [0 ..< b.mesh.drawn, skirt ..< end], "open: \(open.runs), up to \(b.mesh.drawn)")
        // It walks over the same tiles as without the question, each of them once, and asks once, for the one that has an opening.
        #expect(closed.asked == [b.sheet.key] && open.asked == [b.sheet.key])
        #expect(
            before.visited.count > 11 && closed.visited == before.visited && open.visited == before
                .visited && Set(before.visited).count == before.visited.count,
            "\(before.visited.count) tiles"
        )
        #expect(closed.places == before.places && open.places == before.places)
        // Where a finer tile has come for a quarter, the rest is closed, too, in both of the pieces it is drawn in, and what hangs from their edges knows it. It is still asked for once.
        slots[LandGrid.child(b.sheet.key, 0)] = LandSlot(
            try LandTests.sheet(LandGrid.child(b.sheet.key, 0), high: 3000) { _, _ in f.sea },
            steps: .init(),
            place: 100,
            born: 0
        )
        let some = look(false, zoom: 17.2), closedCuts = tree.innerCuts.filter { $0.place == 99 }, none = look(
            true,
            zoom: 17.2
        ), openCuts = tree.innerCuts.filter { $0.place == 99 }
        #expect(
            !closedCuts.isEmpty && closedCuts.count == openCuts.count && closedCuts.allSatisfy(\.isClosed) && !openCuts
                .contains(where: \.isClosed),
            "\(closedCuts.count) and \(openCuts.count) edges"
        )
        #expect(
            some.runs.filter { $0.contains(b.mesh.drawn) }.count == 2 && some.runs
                .allSatisfy { !$0.contains(b.mesh.drawn) || $0.contains(skirt - 1) } && some.asked.count == 1,
            "\(some.runs)"
        )
        #expect(
            none.runs.allSatisfy { !$0.overlaps(b.mesh.drawn ..< skirt) } && some.visited == none.visited && some
                .visited.count == before.visited.count + 1,
            "\(none.runs)"
        )
    }

    /// Fine tiles come before those above them: whatever is left of a tile two levels up is closed as well, and open once the front is there.
    @Test func aTileWithAGapInItIsClosedToo() throws {
        let index = try #require(Self.whole), all = index.file.fronts.map { Self.number(0, index.file, $0) },
            n = all.indices.min { all[$0] < all[$1] }!, f = index.file.fronts[n], b = try built(
                index,
                n,
                level: 16
            ), drawn = b.mesh.drawn, skirt = Int(b.mesh.parts[16].first)
        #expect(drawn < skirt)
        var slots: [TileKey: LandSlot] = [:], tree = LandTree(), key = b.sheet.key
        let fine = LandGrid.key(18, f.place)
        #expect(LandGrid.parent(fine, up: 2) == key)
        slots[key] = LandSlot(b.sheet, steps: .init(), place: 99, born: 0)
        slots[fine] = LandSlot(
            try LandTests.sheet(fine, high: 3000) { _, _ in f.sea },
            steps: .init(),
            place: 100,
            born: 0,
            aboveLevel: 16
        )
        while Int(key.level) > LandTree.first { key = LandGrid.parent(key); slots[key] = LandSlot(
            try LandTests.sheet(key, high: 3000) { _, _ in f.sea },
            steps: .init(),
            place: slots.count,
            born: 0
        ) }
        func look(_ isOpen: Bool) -> (runs: [Range<Int>], cuts: [LandInnerCut], asked: Set<TileKey>) {
            let camera = MapCamera(
                middle: f.place,
                zoom: 17.2,
                pitch: 0,
                bearing: 0,
                size: CGSize(width: 402, height: 874)
            ), frame = WorldFrame(camera, anchor: LocalFrame(f.place), shift: f.sea, rise: 1, time: 100)
            var asked: Set<TileKey> = []
            tree.choose(frame, error: 1, slots: slots, empty: [], isOpen: { asked.insert($0); return isOpen })
            return (
                tree.runs.filter { $0.place == 99 }.map { $0.first ..< $0.first + $0.count },
                tree.innerCuts.filter { $0.place == 99 },
                asked
            )
        }
        let closed = look(false), open = look(true)
        #expect(tree.runs.contains { $0.place == 100 }, "the fine tile is drawn")
        #expect(closed.asked == [b.sheet.key] && open.asked == closed.asked)
        let whole = closed.runs.filter { $0.contains(drawn) && $0.contains(skirt - 1) }
        #expect(
            whole.count > 1 && closed.runs
                .allSatisfy { !$0.overlaps(drawn ..< skirt) || $0.contains(drawn) && $0.contains(skirt - 1) },
            "\(closed.runs), left out are \(drawn)..<\(skirt)"
        )
        #expect(!open.runs.isEmpty && open.runs.allSatisfy { !$0.overlaps(drawn ..< skirt) }, "\(open.runs)")
        #expect(!closed.cuts.isEmpty && closed.cuts.allSatisfy(\.isClosed) && !open.cuts.contains(where: \.isClosed))
    }

    /// The strips under a line in a tile that is drawn in part: from where to where along it, metres from the tile's western edge, and down to where; nil: as deep as a skirt hangs.
    private func strips(
        _ k: TileKey,
        _ cut: TileBlob,
        _ tubes: [LandTube],
        _ y: UInt16,
        _ wide: Double,
        isClosed: Bool
    ) throws -> [(from: Double, to: Double, top: (Double, Double), low: (Double, Double)?)] {
        let sheet = try #require(LandSheet(k, cut)), m = try #require(LandMesh(cut)), r = sheet.rect
        var all = [LandVertex](
            repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
            count: sheet.points
        )
        _ = all.withUnsafeMutableBufferPointer { sheet.write(to: $0.baseAddress!, above: nil) }
        let own = tubes.map { $0.within(SIMD2(r.west, r.north), SIMD2(r.width, r.height)) }
        let out = all.withUnsafeBufferPointer { v in m.triangles.withUnsafeBytes { i in
            LandMesh.innerSkirt(
                vertices: v,
                indices: i,
                short: false,
                indexCount: m.triangles.count,
                parts: m.parts,
                isVertical: false,
                cut: y,
                span0: 0,
                span1: 32767,
                low: m.low,
                range: m.range,
                tubes: own,
                isClosed: isClosed
            )
        } }
        func high(_ v: LandVertex) -> Double {
            Double(m.low) + Double(v.h) / 65535 * Double(m.range)
        }
        return stride(from: 0, to: out.count, by: 6).map { i in
            let (a, c, b, d) = (out[i], out[i + 1], out[i + 2], out[i + 5])
            #expect(a.x < LandMesh.hang && b.x < LandMesh.hang && c.x & 0x7fff == a.x && d.x & 0x7fff == b.x && [
                a,
                b,
                c,
                d
            ].allSatisfy { $0.y == y } && (c.x < LandMesh.hang) == (d.x < LandMesh.hang))
            return (
                Double(a.x) / 32767 * wide,
                Double(b.x) / 32767 * wide,
                (high(a), high(b)),
                c.x < LandMesh.hang ? (high(c), high(d)) : nil
            )
        }
    }

    /// Where a tile is drawn in part only, strips hang from the line it ends at. They stop at a tube's ceiling as the skirt at its edge does, and in an open mouth there are none.
    @Test func noStripHangsAcrossATubeOrInAMouth() throws {
        for level in [15, 17] {
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front()])))),
                own = LocalFrame(index.file.fronts[0].place), k = LandGrid.key(
                    level,
                    index.file.fronts[0].place
                ), r = LandGrid.rect(k), full = r.width / own.metre
            let data = LandTests
                .tile(48, low: 690, high: 1100, normals: true) { _, y in
                    let w = (own.y - (r.south - y * r.height)) / own.metre; return w < 0.5 ? 700 : min(
                        1090,
                        708 + w * 0.6
                    )
                }
            let c = index.changes(in: r, level: level), cut = LandCut.apply(
                c.cuts,
                tubes: c.tubes,
                to: try LandMesh(QuantizedMesh(data), k).blob(),
                k
            ), tubes = index.tubes(in: r, level: level), front = (own.x - r.west) / own.metre
            #expect(tubes.count == c.tubes.count && !tubes.isEmpty)
            /// The line so many metres behind the front.
            func line(_ behind: Double, isClosed: Bool) throws -> [(
                from: Double,
                to: Double,
                top: (Double, Double),
                low: (Double, Double)?
            )] {
                try strips(
                    k,
                    cut,
                    tubes,
                    UInt16(((own.y - behind * own.metre - r.north) / r.height * 32767).rounded()),
                    full,
                    isClosed: isClosed
                )
            }
            func long(_ some: [(from: Double, to: Double, top: (Double, Double), low: (Double, Double)?)])
                -> Double
            {
                some.reduce(0) { $0 + $1.to - $1.from }
            }
            for isClosed in [false, true] {
                let deep = try line(5, isClosed: isClosed), over = deep.filter { $0.low != nil }
                #expect(abs(long(deep) - full) < 0.1, "level \(level): it hangs from all of the line")
                #expect(
                    abs(long(over) - 5.6) < 0.1 && over.allSatisfy { $0.from > front - 3 && $0.to < front + 3 },
                    "level \(level): \(over)"
                )
                #expect(
                    over
                        .allSatisfy {
                            min($0.low!.0, $0.low!.1) > 706 && max($0.low!.0, $0.low!.1) < 706.5 && $0.top.0 > $0.low!.0
                        },
                    "level \(level): \(over)"
                )
            }
            // Half a metre in the land's step is left out, a little wider than the way in; closed it hangs from that, too.
            let open = try line(0.5, isClosed: false), closed = try line(0.5, isClosed: true)
            #expect(
                (5.4 ..< 8).contains(full - long(open)) && !open.contains { $0.from < front && $0.to > front },
                "level \(level): \(full - long(open)) m are left out"
            )
            #expect(abs(long(closed) - full) < 0.1, "level \(level): \(long(closed)) of \(full) m")
        }
    }

    /// The file a tile is kept in as the graphics chip has it knows the lids, too: whoever stands on the tile, or goes over into it, finds the same with it.
    @Test func aBakedTileKeepsItsLids() throws {
        let over = try gallery(16), fine = try gallery(17), own = try #require(LandSheet(over.key, over.cut)),
            sheet = try #require(LandSheet(
                fine.key,
                fine.cut
            ))
        #expect(LandGrid.parent(fine.key) == over.key && own.lidSquares > 0 && own.lidPoint < own.points)
        func written(_ s: LandSheet, above: LandSheet?) -> (all: [LandVertex], steps: LandSheet.Steps) {
            var all = [LandVertex](
                repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
                count: s.points
            )
            let steps = all.withUnsafeMutableBufferPointer { s.write(to: $0.baseAddress!, above: above) }
            return (all, steps)
        }
        let first = written(own, above: nil), blob = try first.all.withUnsafeBufferPointer { try LandStore.bake(
            own,
            $0.baseAddress!,
            first.steps,
            aboveLevel: 15
        ) }
        let baked = try #require(LandStore.unbake(over.key, blob))
        #expect(baked.isBaked && baked.bytes == 0 && baked.points == own.points && baked.corners == own.corners && baked
            .lidPoint == own.lidPoint && baked.lidSquares == own.lidSquares)
        var most: Float = 0
        for y in stride(from: 0.0, through: 1, by: 0.01) { for x in stride(from: 0.0, through: 1, by: 0.01) {
            let (a, b) = (try #require(own.spot(x, y)), try #require(baked.spot(x, y)))
            most = max(most, abs(a.height - b.height), abs(a.wall - b.wall))
        } }
        #expect(most < 0.01, "\(most)")
        // A finer tile, and its lids, go over into it as into the one it was made of; and a tile that was read back is written as it was.
        let (a, b) = (written(sheet, above: own), written(sheet, above: baked))
        #expect(zip(a.all, b.all)
            .allSatisfy { abs(Float($0.step) - Float($1.step)) < 0.01 && $0.leanAbove == $1.leanAbove } &&
            abs(a.steps.edge - b.steps.edge) < 0.01)
        #expect(zip(first.all, written(baked, above: nil).all)
            .allSatisfy { ($0.x, $0.y, $0.h) == ($1.x, $1.y, $1.h) && $0.lean == $1.lean })
        // One that says it has no lids, or whose lids hang, is none.
        for damage in 0 ..< 2 {
            var w = TileBlob.Writer(), head = blob.array(0, as: Float.self), points = blob.array(2, as: LandVertex.self)
            if damage == 0 { head[9] = 0 } else { points[own.lidPoint].x |= LandMesh.hang }
            w.add(head); w.add(blob.array(1, as: LandMesh.Part.self)); w.add(points)
            for i in 3 ..< 8 { w.add(blob.array(i, as: UInt8.self)) }
            #expect(LandStore.unbake(over.key, try w.blob()) == nil, "\(damage)")
        }
    }

    /// A gallery's lid is drawn until the gallery is there, with the rest in one run; then it goes.
    @Test func theLidGoesWhenTheGalleryIsThere() throws {
        let g = try gallery(17), sheet = try #require(LandSheet(g.key, g.cut)), m = try #require(LandMesh(g.cut)),
            at = g.index.file.roofs[0].place
        var slots = [g.key: LandSlot(sheet, steps: .init(), place: 99, born: 0)], tree = LandTree(), key = g.key
        while Int(key.level) > LandTree.first { key = LandGrid.parent(key); slots[key] = LandSlot(
            try LandTests.sheet(key, high: 3000) { _, _ in 700 },
            steps: .init(),
            place: slots.count,
            born: 0
        ) }
        func look(_ isOpen: Bool) -> [Range<Int>] {
            let camera = MapCamera(middle: at, zoom: 16.5, pitch: 0, bearing: 0, size: CGSize(width: 402, height: 874))
            tree.choose(
                WorldFrame(camera, anchor: LocalFrame(at), shift: 700, rise: 1, time: 100),
                error: 1,
                slots: slots,
                empty: [],
                isOpen: { _ in isOpen }
            )
            return tree.runs.filter { $0.place == 99 }.map { $0.first ..< $0.first + $0.count }
        }
        let skirt = Int(m.parts[16].first) ..< m.lids.lowerBound
        #expect(
            look(false) == [0 ..< m.triangles.count] && look(true) ==
                (skirt.lowerBound == m.drawn ? [0 ..< skirt.upperBound] : [
                    0 ..< m.drawn,
                    skirt
                ]),
            "\(look(false)), \(look(true)) of \(m.triangles.count)"
        )
    }

    /// At every level it is cut at the mesh stays closed, and a tile without a mouth is not touched.
    @Test func everyLevelStaysWhole() throws {
        let index = try #require(Self.whole), n = index.fronts(
            in: GroundPages.rect(BridgeIndex.key(CLLocationCoordinate2D(latitude: 46.6628, longitude: 8.5888), 15)),
            room: 0
        )
        #expect(!n.isEmpty)
        for level in TunnelIndex.from ... 18 { for i in n.prefix(3) { let b = try built(
            index,
            i,
            level: level,
            points: 24
        ); #expect(isWhole(b.mesh), "level \(level), front \(i)") } }
        let away = LandGrid.key(17, CLLocationCoordinate2D(latitude: 46.9, longitude: 7.9)), r = LandGrid.rect(away)
        #expect(index.cuts(in: r, level: 17).isEmpty && index.cuts(
            in: MercatorRect(west: 0, north: 0, east: 1, south: 1),
            level: TunnelIndex.from - 1
        ).isEmpty)
        let blob = try LandMesh(QuantizedMesh(LandTests.tile(8, low: 400, high: 500) { x, _ in 420 + x }), away).blob()
        #expect(LandCut.apply(index.cuts(in: r, level: 17), to: blob, away).data == blob.data)
    }

    /// Tiles with mouths take hardly longer from their bytes to their heights than the same without. What is counted is the work, which is the same on every machine: how many triangles come of the cuts, beside those the tile has (some 120 for each). The time is told, and only bounded where it
    /// would be another way of working (measured: 1.06 to 1.18 times on average, 1.4 to 2.4 for the fullest).
    @Test func aTileWithMouthsOpensQuickly() throws {
        let index = try #require(Self.whole),
            data = LandTests.tile(60, low: 400, high: 1500, normals: true) { x, y in 700 + 300 * x + 200 * sin(y * 20) }
        /// The shortest of some times, milliseconds, without and with its cuts; and how many triangles it has.
        func open(_ level: Int, _ place: CLLocationCoordinate2D,
                  _ rounds: Int) throws -> (without: Double, with: Double, cuts: Int, before: Int, after: Int)
        {
            let key = LandGrid.key(level, place), r = LandGrid.rect(key)
            var most = 0
            func time(_ isCut: Bool) throws -> Double {
                let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID),
                    blob = try LandMesh(QuantizedMesh(data), key).blob()
                let c = isCut ? index.changes(in: r, level: level) : ([], [])
                let sheet = try #require(LandSheet(key, LandCut.apply(c.0, tubes: c.1, to: blob, key)))
                most = max(most, sheet.corners / 3)
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
            }
            var without = Double.infinity, with = Double.infinity
            for _ in 0 ..< rounds { without = min(without, try time(false)) }
            let before = most
            for _ in 0 ..< rounds { with = min(with, try time(true)) }
            return (without, with, index.changes(in: r, level: level).cuts.count, before, most)
        }
        // Those of fronts all over the country, and of galleries.
        let places = stride(from: 100, to: index.file.fronts.count, by: 420)
            .map { index.file.fronts[$0].place } + stride(
                from: 50,
                to: index.file.roofs.count,
                by: 180
            ).map { index.file.roofs[$0].place }
        let some = try places.enumerated().map { i, p in try open(14 + i % 4, p, 3) },
            without = some.reduce(0) { $0 + $1.without }, with = some.reduce(0) { $0 + $1.with }
        // (the work is counted on more of them: on twenty it is 90 to 170 triangles for each cut, by which twenty they are)
        let all = try some + stride(from: 5, to: index.file.fronts.count, by: 97).enumerated().map { i, n in try open(
            14 + i % 4,
            index.file.fronts[n].place,
            1
        ) }
        let cuts = all.reduce(0) { $0 + $1.cuts }, more = all.reduce(0) { $0 + $1.after - $1.before },
            before = all.reduce(0) { $0 + $1.before }
        print(
            "tunnels: \(some.count) tiles of 7,200 triangles open in \(without) ms, with their cuts in \(with) ms, \(with / without) times that, at most \(some.map { $0.with / $0.without }.max()!); \(cuts) cuts in \(all.count) are \(more) triangles more, \(more / max(1, cuts)) each"
        )
        #expect(
            some.count > 16 && all.count > 80 && cuts > 300 && more < 145 * cuts && Double(more) < 0.2 * Double(before),
            "\(more) triangles for \(cuts) cuts"
        )
        #expect(with < without * 3, "\(with) ms instead of \(without)")
        // One of the fullest.
        let full = try open(14, CLLocationCoordinate2D(latitude: 46.7632, longitude: 8.6594), 4)
        print(
            "tunnels: one with \(full.cuts) cuts and \(full.after - full.before) triangles more in \(full.with) ms instead of \(full.without), \(full.with / full.without) times that"
        )
        // (and in all, however little each of many cuts needs. The fullest of the country, by a count of all 4,068 of level 16, is the Schöllenen's with 15,356 more; which others are among these depends on how many fronts the file has)
        let fullest = try open(16, CLLocationCoordinate2D(latitude: 46.65207, longitude: 8.58444), 1)
        let most = try #require(all.max { $0.after - $0.before < $1.after - $1.before })
        print(
            "tunnels: at most \(most.after - most.before) triangles more in a tile, of \(most.cuts) cuts; in the fullest \(fullest.after - fullest.before) of \(fullest.cuts)"
        )
        #expect(
            full.after - full.before < 3_200 && most.after - most.before < 11_500 && fullest.after - fullest
                .before < 16_000,
            "\(full.after - full.before), at most \(most.after - most.before) and \(fullest.after - fullest.before) triangles"
        )
        #expect(
            full.cuts > 10 && full.after - full.before < 160 * full.cuts && full.with < full.without * 6,
            "\(full.after - full.before) triangles for \(full.cuts) cuts, \(full.with) ms instead of \(full.without)"
        )
    }

    /// OpenStreetMap's mouth is not where the front stands: what of its tunnel lies before that is a road, and what of its road lies behind it is not in the picture.
    @Test func dashesBeginAtTheFront() throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front()])))),
            frame = LocalFrame(CLLocationCoordinate2D(
                latitude: 46.8,
                longitude: 8.2
            )), square = GroundPages.rect(BridgeIndex.key(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2), 14))
        let ground = TunnelGround(index, in: square)
        #expect(!ground.isEmpty)
        func parts(_ isTunnel: Bool, _ line: [SIMD2<Double>],
                   behind: Bool = false) -> [ClosedRange<Double>]
        {
            ground.parts(
                isTunnel ? behind ? .tunnelBehind : .tunnelBefore : .wayBehind,
                line.count
            ) { frame.place(line[$0]) }
        }
        func near(_ a: [ClosedRange<Double>],
                  _ b: [ClosedRange<Double>]) -> Bool
        {
            a.count == b.count && zip(a, b)
                .allSatisfy { abs($0.lowerBound - $1.lowerBound) < 0.01 && abs($0.upperBound - $1.upperBound) < 0.01 }
        }
        // In from the south, either way round; the mouth is 10 m before the front, or 10 m behind it.
        #expect(near(parts(true, [SIMD2(0, -10), SIMD2(0, 30), SIMD2(0, 300)]), [0 ... 0.25]) && near(
            parts(true, [SIMD2(0, 300), SIMD2(0, 30), SIMD2(0, -10)]),
            [1.75 ... 2]
        ))
        #expect(near(parts(false, [SIMD2(0, -90), SIMD2(0, -10), SIMD2(0, 10)]), [1.5 ... 2]) && near(
            parts(false, [SIMD2(0, 10), SIMD2(0, -10), SIMD2(0, -90)]),
            [0 ... 0.5]
        ))
        // Right behind it there are none.
        #expect(near(parts(true, [SIMD2(0, -10), SIMD2(0, 90), SIMD2(0, 300)], behind: true), [0.1 ... 0.7]) && near(
            parts(true, [SIMD2(0, 50), SIMD2(0, -50)], behind: true),
            [0 ... 0.5]
        ))
        // A tunnel that goes on far before it is no mouth here, and a road over it comes back.
        #expect(parts(true, [SIMD2(0, -200), SIMD2(0, 300)]).isEmpty)
        #expect(near(parts(false, [SIMD2(0, -100), SIMD2(0, 100)]), [0.5 ... 0.68]))
        // What passes beside it, before it or across stays.
        for line in [
            [SIMD2(14, -50), SIMD2(14, 50)],
            [SIMD2(-50, -3), SIMD2(50, -3)],
            [SIMD2(-50, -10), SIMD2(50, 10)],
            [SIMD2(0, -50), SIMD2(0, -1)]
        ] as [[SIMD2<Double>]] { #expect(parts(false, line).isEmpty && parts(true, line).isEmpty) }
        #expect(TunnelGround
            .without([0 ... 3, 5 ... 6], [1 ... 2, 2.5 ... 5.5]) == [0 ... 1, 2 ... 2.5, 5.5 ... 6] && TunnelGround
            .without(
                [0 ... 3],
                []
            ) == [0 ... 3] && TunnelGround.without([0 ... 3], [0 ... 3]).isEmpty)
        #expect(TunnelGround.joined([2 ... 3, 0 ... 1, 0.5 ... 1.5]) == [0 ... 1.5, 2 ... 3])
    }

    /// What is painted of a way ends along the front, whether it is cut there or ends some metres before it: a round end lay on the land behind the wall.
    @Test func aWayEndsFlatAtTheFront() async throws {
        let json = ##"{"layers":[{"id":"road","type":"line","source":"base","source-layer":"transportation","filter":["==",["geometry-type"],"LineString"],"layout":{"line-cap":"round"},"paint":{"line-width":20,"line-color":"#ff0000"}}]}"##
        let style = try GroundStyle(Data(json.utf8)), size = GroundPages.full * GroundPages.full * 4,
            middle = CLLocationCoordinate2D(
                latitude: 46.8,
                longitude: 8.2
            ), frame = LocalFrame(middle)
        let key = BridgeIndex.key(middle, 14), page = BridgeIndex.key(middle, 18), tile = GroundPages.rect(key),
            r = GroundPages.rect(page)
        let decks = try BridgeTests.index([BridgeTests.Piece(
            way: 2,
            width: 12,
            line: [SIMD3(5000.0, 5000, 500), SIMD3(5050, 5000, 500)]
        )])
        let tunnels = TunnelIndex(try #require(TunnelFile(try Self.file([Front()]))))
        /// Whether the way is painted so many metres to the north of the front and to the east of its middle, when it comes from the south up to `end`.
        func isPainted(_ end: Double, _ tunnels: TunnelIndex?, _ places: [SIMD2<Double>]) async throws -> [Bool] {
            func unit(_ m: SIMD2<Double>) -> (Int, Int) {
                let x = (frame.x + m.x * frame.metre - tile.west) / tile.width * 4096,
                    y = (frame.y - m.y * frame.metre - tile.north) / tile.height * 4096
                return (Int(x.rounded()), Int(y.rounded()))
            }
            let a = unit(SIMD2(0, -60)), b = unit(SIMD2(0, end)), line = [
                a,
                (0, (b.1 - a.1) / 2),
                (0, b.1 - a.1 - (b.1 - a.1) / 2)
            ]
            let blob = try #require(try VectorSource(name: "base").decode(
                GroundStyleTests.tile("class", "motorway", line: line),
                key
            )), m = GroundMaker.Memory(to: .allocate(byteCount: size, alignment: 16))
            defer { m.to.deallocate() }
            memset(m.to, 0, size)
            _ = await GroundDrawing([false: style]).map(
                page,
                dark: false,
                decks: decks,
                tunnels: tunnels,
                base: blob,
                relief: nil,
                m
            )
            let px = m.to.bindMemory(to: UInt32.self, capacity: size / 4), side = Double(GroundPages.side)
            return places.map { q in
                let x = (frame.x + q.x * frame.metre - r.west) / r.width * side + Double(GroundPages.margin),
                    y = (frame.y - q.y * frame.metre - r.north) / r.height * side + Double(GroundPages.margin)
                let v = px[Int(y) * GroundPages.full + Int(x)]
                return v >> 16 & 0xff > 128 && v & 0xff < 64
            }
        }
        // (some 8.6 m wide, so its round end reaches 4.3 m further than the way does; the tile knows places to 0.4 m)
        let places = [SIMD2(0.0, -1.2), SIMD2(3, -1.2), SIMD2(0, 1), SIMD2(0, 3.4)]
        #expect(try await isPainted(5, nil, places) == [true, true, true, true])
        #expect(try await isPainted(5, tunnels, places) == [true, true, false, false])
        #expect(try await isPainted(-1.5, nil, places) == [true, true, true, false])
        #expect(try await isPainted(-1.5, tunnels, places) == [true, true, false, false])
        // (what ends there and comes from the other side is another way)
        let wall = try #require(TunnelGround(tunnels, in: tile).walls(on: key, 4096).first),
            at = SIMD2<Int32>(wall.at.rounded(.toNearestOrEven))
        #expect(wall.ends(at, from: at &+ SIMD2(0, 40)) && wall.ends(at &+ SIMD2(0, 10), from: at &+ SIMD2(3, 60)))
        #expect(!wall.ends(at, from: at &- SIMD2(0, 40)) && !wall.ends(at, from: at &+ SIMD2(40, 0)) && !wall.ends(
            at &+ SIMD2(0, 40),
            from: at &+ SIMD2(0, 90)
        ) && !wall.ends(at &+ SIMD2(30, 0), from: at &+ SIMD2(30, 40)))
    }

    /// Who goes through a short tunnel or an underpass stands on its floor, and who crosses over it does not.
    @Test func whoGoesThroughIsBelow() throws {
        // From the south 20 m, and from a mouth 48 m further north 20 m back: 8 m between them the file does not have. Another whose other end nobody knows.
        let far = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)).place(SIMD2(0, 48)), road = Hole(
            kind: 3 | 128,
            wide: 8.4,
            high: 4.5,
            tracks: [],
            line: [SIMD3(0, 0, 0), SIMD3(0, 10, -0.5), SIMD3(0, 20, 0)]
        )
        var back = road
        back.line = [SIMD3(0, 0, 0), SIMD3(0, -20, 0.8)]
        back.before = SIMD3(0, 8, 0)
        let f = try #require(TunnelFile(try Self.file([
            Front(sea: 500, wings: [], holes: [road]),
            Front(lat: far.latitude, lon: far.longitude, sea: 500, turn: 180, wings: [], holes: [back]),
            Front(lat: 46.9, holes: [Hole(kind: 3)])
        ])))
        let floors = TunnelIndex(f).floors, own = LocalFrame(f.fronts[0].place)
        func floor(_ x: Double, _ y: Double, _ toward: SIMD2<Double> = SIMD2(0, 1),
                   _ way: WorldWay = .road) -> Double?
        {
            floors.floor(
                at: own.place(SIMD2(x, y)),
                toward: toward,
                on: way
            )
        }
        for (x, y, sea) in [(0.0, 5.0, 499.75), (3, 15, 499.75), (-3, 24, 500.4), (0, 38, 500.4)] { #expect(
            abs(try #require(floor(x, y, SIMD2(0, y > 20 ? -7 : 7))) - sea) < 0.03,
            "\(y) m in"
        ) }
        #expect(floor(0, 5, SIMD2(0, 1), .path) != nil, "on foot, too")
        #expect(
            floor(0, 5, SIMD2(1, 0)) == nil && floor(0, 5, .zero) == nil && floor(0, 5, SIMD2(0, 1), .rail) == nil &&
                floor(
                    0,
                    5,
                    SIMD2(0, 1),
                    .rope
                ) == nil,
            "across it, or not known where to, or no way for that"
        )
        #expect(floor(0, -1) == nil && floor(9, 5) == nil && floor(0, 50) == nil, "beside it")
        #expect(
            floors.floor(at: LocalFrame(f.fronts[2].place).place(SIMD2(0, 5)), toward: SIMD2(0, 1), on: .road) == nil,
            "a long tunnel: its other end is not known"
        )
        // The 624 goes under Brig's station, below two groups of tracks with some open metres between them.
        let brig = try [46.31955, 46.31964, 46.3198].map { try #require(Self.whole).floors.floor(
            at: CLLocationCoordinate2D(latitude: $0, longitude: 7.98647),
            toward: SIMD2(0, 1),
            on: .road
        ) }
        let before = try #require(brig[0]), behind = try #require(brig[2])
        #expect(abs(before - 672) < 0.6 && abs(behind - 672.1) < 0.6 && brig[1] == nil, "\(brig)")
    }

    /// A place that is nowhere, or no place on the earth, is on no floor, and nothing stops for it.
    @Test func whoIsNowhereIsOnNoFloor() throws {
        let floors = try #require(Self.whole).floors
        for (lat, lon) in [(Double.nan, 8.0), (46.8, .nan), (.infinity, -.infinity), (90, 180), (-90, 1e300)] {
            let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            var some = 0
            floors.each(at: c, toward: SIMD2(0, 1), on: .road) { _, _ in some += 1 }
            #expect(
                some == 0 && floors.floor(at: c, toward: SIMD2(0, 1), on: .road) == nil && floors.through(
                    [c, c],
                    [SIMD2(0, 1), SIMD2(0, 1)],
                    step: 5
                ).isEmpty,
                "\(lat), \(lon)"
            )
        }
        #expect(floors.floor(
            at: CLLocationCoordinate2D(latitude: 46.3198, longitude: 7.98647),
            toward: SIMD2(.nan, 1),
            on: .road
        ) == nil)
    }

    /// What a ride may be on here (`TunnelFloors.each`); where the floors from both mouths meet that is one.
    private static func rides(
        _ floors: TunnelFloors,
        _ c: CLLocationCoordinate2D,
        _ toward: SIMD2<Double>,
        _ way: WorldWay = .road
    ) -> [Double] {
        var out: [Double] = []
        floors.each(at: c, toward: toward, on: way) { sea, _ in if !out.contains(sea) { out.append(sea) } }
        return out
    }

    /// Where a way goes over an underpass at a flat angle, or right beside it, the one that is nearer counts, by place and by direction: who is up there is not on the floor.
    @Test func whoGoesOverItAtAFlatAngleIsAbove() throws {
        let road = Hole(kind: 3 | 128, wide: 8.4, high: 4.5, tracks: [], line: [SIMD3(0, 0, 0), SIMD3(0, 20.05, 0)]),
            far = LocalFrame(CLLocationCoordinate2D(
                latitude: 46.8,
                longitude: 8.2
            )).place(SIMD2(0, 40))
        var back = road
        back.line = [SIMD3(0, 0, 0), SIMD3(0, -20.05, 0)]
        back.before = SIMD3(0, 8, 0)
        let fronts = [
            Front(sea: 500, wings: [], holes: [road]),
            Front(lat: far.latitude, lon: far.longitude, sea: 500, turn: 180, wings: [], holes: [back])
        ], own = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
        // One across at 12°, its middle over that of the floor, and one along it 5 m to the right.
        let turn = 12 * Double.pi / 180, d = SIMD2(sin(turn), cos(turn)), middle = SIMD2(0.0, 20)
        let with = TunnelIndex(try #require(TunnelFile(try Self.file(
            fronts,
            overs: [Over(places: [middle - d * 24, middle + d * 24]), Over(
                kind: 5,
                places: [SIMD2(5, 0), SIMD2(5, 40)]
            )]
        )))).floors, without = TunnelIndex(try #require(TunnelFile(try Self.file(fronts)))).floors
        for s in stride(from: -18.0, through: 18, by: 3) {
            let up = own.place(middle + d * s + SIMD2(d.y, -d.x) * 0.5), low = own.place(middle + SIMD2(0.5, s))
            #expect(
                without.floor(at: up, toward: d, on: .road) == 500 && with
                    .floor(at: up, toward: d, on: .road) == nil && with.floor(
                        at: up,
                        toward: -d,
                        on: .road
                    ) == nil,
                "\(s) m from the crossing, above"
            )
            #expect(
                Self.rides(without, up, d) == [500] && Self.rides(with, up, d).isEmpty && Self.rides(with, up, -d)
                    .isEmpty && Self.rides(
                        with,
                        low,
                        SIMD2(0, 9)
                    ) == [500],
                "\(s) m from the crossing, a ride"
            )
            #expect(with.floor(at: low, toward: SIMD2(0, 9), on: .road) == 500, "\(s) m from the crossing, below")
        }
        // (a path carries nobody but who is on foot)
        let beside = own.place(SIMD2(4.5, 8))
        #expect(with.floor(at: beside, toward: SIMD2(0, 1), on: .path) == nil && with.floor(
            at: beside,
            toward: SIMD2(0, 1),
            on: .road
        ) == 500)
    }

    /// A road goes 300 m under the ground, to the north from (46.8, 8.2), and for all of that a street runs over it, 5.5 m higher and 1.5 m to the right.
    private static func covered(_ isTold: Bool = true) throws -> (floors: TunnelFloors, own: LocalFrame) {
        let own = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), far = own.place(SIMD2(0, 300))
        let there = Hole(kind: 3 | 128, wide: 8.4, high: 4.5, tracks: [], line: [SIMD3(0, 0, 0), SIMD3(0, 150.05, 0)]),
            back = Hole(
                kind: 3 | 128,
                wide: 8.4,
                high: 4.5,
                tracks: [],
                before: SIMD3(0, 8, 0),
                line: [SIMD3(0, 0, 0), SIMD3(0, -150.05, 0)]
            )
        let fronts = [
            Front(sea: 500, wings: [], holes: [there]),
            Front(lat: far.latitude, lon: far.longitude, sea: 500, turn: 180, wings: [], holes: [back])
        ]
        return (
            TunnelIndex(try #require(TunnelFile(try file(
                fronts,
                overs: isTold ? [Over(places: [SIMD2(1.5, -4), SIMD2(1.5, 304)])] : []
            )))).floors,
            own
        )
    }
    /// What `aBusOverATunnelStaysOnItsStreet` rests on, without the ride: above there is no floor, below there is one, and without the street in the file both would be on it.
    @Test func aStreetAlongOverATunnelIsNoFloor() throws {
        let (floors, own) = try Self.covered(), without = try Self.covered(false).floors
        for y in stride(from: 1.0, to: 300, by: 7) { for north in [SIMD2(0.0, 1), SIMD2(0, -1)] {
            #expect(
                Self.rides(floors, own.place(SIMD2(1.5, y)), north).isEmpty && Self.rides(
                    floors,
                    own.place(SIMD2(3, y)),
                    north
                ).isEmpty,
                "\(y) m along, above"
            )
            #expect(
                Self.rides(floors, own.place(SIMD2(0, y)), north) == [500] && Self.rides(
                    floors,
                    own.place(SIMD2(-1, y)),
                    north
                ) == [500],
                "\(y) m along, below"
            )
            #expect(Self.rides(without, own.place(SIMD2(1.5, y)), north) == [500])
        } }
    }
    /// The ride itself, from the land and the floors to its line: the bus on the street stays up there all along, however long that runs over the tunnel, and the one through the tunnel is on its floor.
    @Test func aBusOverATunnelStaysOnItsStreet() throws {
        let (floors, own) = try Self.covered()
        /// Metres above the sea, a place every 5 m, on land at 505.5 m.
        func ride(_ beside: Double) throws -> [(along: Double, sea: Double)] {
            let line = stride(from: -200.0, through: 500, by: 50).map { own.place(SIMD2(beside, $0)) },
                t = try #require(RideTrack(
                    LiveLine(line),
                    .bus,
                    nil
                ))
            let sheets = try Set(line.map { LandGrid.key(15, $0) }).map { try LandTests.sheet($0) { _, _ in 505.5 } }
            let h = try #require(RideProfile.heights(
                t,
                WorldRides.ground(sheets, [], nil, floors: floors),
                in: 0 ..< t.places.count
            )).heights
            return zip(t.places, h).map { (own.metres($0).y, Double($1)) }
        }
        let above = try ride(1.5), below = try ride(0)
        #expect(
            above.count > 130 && above.allSatisfy { abs($0.sea - 505.5) < 0.1 },
            "down to \(above.map(\.sea).min() ?? 0)"
        )
        let inside = below.filter { $0.along > 45 && $0.along < 255 }
        #expect(
            inside.count > 40 && inside.allSatisfy { abs($0.sea - 500) < 0.3 },
            "up to \(inside.map(\.sea).max() ?? 0)"
        )
    }

    /// The same everywhere in the country: on none of the ways that go over a floor one is on it, and on no floor of a short tunnel one is above it. Also where the maps are a metre apart from the survey.
    @Test func nobodyIsOnTheFloorBelow() throws {
        let index = try #require(Self.whole), f = index.file
        func place(_ p: SIMD2<Int32>) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: Double(p.y) / 4e6,
                longitude: Double(p.x) / 4e6
            )
        }
        func kind(_ w: TunnelFile.Way) -> WorldWay {
            w.isRail ? .rail : w == .path ? .path : .road
        }
        #expect(f.overs.count > 200)
        for off in [0.0, 1] {
            var above = 0, wrong = 0, below = 0, missed = 0, others = 0
            for o in f.overs { for i in o.places.dropLast() {
                let a = place(f.overPlaces[i]), own = LocalFrame(a), d = own.metres(place(f.overPlaces[i + 1])),
                    long = simd_length(d)
                for s in stride(from: 0.5, to: long, by: 2) {
                    above += 1
                    let c = own.place(d * (s / long) + SIMD2(d.y, -d.x) / long * (Int(s) & 2 == 0 ? off : -off)),
                        isOn = index.floors.floor(
                            at: c,
                            toward: d,
                            on: kind(o.way)
                        ) != nil
                    if isOn { wrong += 1 }
                    // (a ride is asked the same)
                    if Self.rides(index.floors, c, d, kind(o.way)).isEmpty == isOn { others += 1 }
                }
            } }
            for front in f.fronts { for h in f.holes[front.holes] where h.isThrough && h.isUnderpass {
                let own = LocalFrame(front.place), a = f.points[h.line.lowerBound], b = f.points[h.line.lowerBound + 1],
                    d = SIMD2(
                        b.x - a.x,
                        b.y - a.y
                    ), long = simd_length(d)
                for s in stride(from: 0.5, to: long, by: 2) {
                    below += 1
                    if index.floors.floor(
                        at: own
                            .place(SIMD2(a.x, a.y) + d * (s / long) + SIMD2(d.y, -d.x) / long *
                                (Int(s) & 2 == 0 ? off : -off)),
                        toward: d,
                        on: kind(h.way)
                    ) == nil { missed += 1 }
                }
            } }
            print(
                "tunnels: \(off) m beside, \(wrong) of \(above) places above are on the floor, \(missed) of \(below) below are not"
            )
            #expect(others == 0, "\(off) m beside, \(others) rides")
            #expect(
                above > 1000 && below > 5000 && Double(wrong) < 0.03 * Double(above) && Double(missed) < 0.01 *
                    Double(below),
                "\(off) m beside: \(wrong) of \(above), \(missed) of \(below)"
            )
        }
    }

    /// A way over places in metres round (46.8, 8.2), every 5 m of it, and where it goes there.
    private static func along(_ corners: [SIMD2<Double>])
        -> (places: [CLLocationCoordinate2D], toward: [SIMD2<Double>])
    {
        let at = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
        var out: [SIMD2<Double>] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let n = Int(simd_distance(a, b) / 5); for k in 0 ..< n { out.append(a + (b - a) * Double(k) / Double(n)) }
        }
        out.append(corners[corners.count - 1])
        return (out.map(at.place), out.indices.map { out[min(out.count - 1, $0 + 1)] - out[max(0, $0 - 1)] })
    }

    /// A ride that goes in at one mouth of a long tunnel and comes out of the other is on its floor all the way, whichever way it goes; one on the street over it, over the pass, or that turns round before the mouth is not.
    @Test func whoGoesThroughALongTunnelIsInIt() throws {
        let at = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), line = [
            SIMD3(0.0, 0, 700),
            SIMD3(0, 600, 712),
            SIMD3(400, 1200, 706)
        ]
        let p = Passage(places: line.map { let c = at.place(SIMD2($0.x, $0.y)); return SIMD3(
            c.latitude,
            c.longitude,
            $0.z
        ) }), floors = TunnelIndex(try #require(TunnelFile(try Self.file([Front()], passages: [p])))).floors
        func inside(_ corners: [SIMD2<Double>]) -> [Double?] {
            let w = Self.along(corners), i = floors.through(
                w.places,
                w.toward,
                step: 5
            ); return w.places.map { i[SIMD2($0.latitude, $0.longitude)] }
        }
        // (the maps are some metres apart)
        let there: [SIMD2<Double>] = [SIMD2(3, -200), SIMD2(3, 0), SIMD2(20, 590), SIMD2(402, 1198), SIMD2(600, 1500)],
            sea = inside(there), back = inside(there.reversed())
        for s in [sea, Array(back.reversed())] {
            #expect(s[..<38].allSatisfy { $0 == nil } && s[42 ..< 280].allSatisfy { $0 != nil } && s.suffix(60)
                .allSatisfy { $0 == nil })
            for (k, high) in [(100, 706.0), (160, 712), (230, 709)] { #expect(
                abs(try #require(s[k]) - high) < 0.4,
                "\(k * 5) m on"
            ) }
        }
        let twice = inside(there + there.reversed())
        #expect(twice.filter { $0 != nil }.count == 2 * sea.filter { $0 != nil }.count)
        let others: [[SIMD2<Double>]] = [
            [SIMD2(16, -200), SIMD2(16, 0), SIMD2(16, 600), SIMD2(410, 1190), SIMD2(600, 1500)],
            [SIMD2(0, -200), SIMD2(0, 10), SIMD2(-700, 600), SIMD2(400, 1200), SIMD2(600, 1500)],
            [SIMD2(0, -200), SIMD2(0, 20), SIMD2(0, -200)],
            [SIMD2(0, 300), SIMD2(0, 600), SIMD2(400, 1200), SIMD2(600, 1500)]
        ]
        for none in others {
            #expect(inside(none).allSatisfy { $0 == nil }, "\(none)")
        }
        #expect(floors.through([], [], step: 5).isEmpty && floors.through(
            Self.along([.zero, .zero]).places,
            [.zero],
            step: 5
        ).isEmpty)
    }

    /// The Gotthard road tunnel is one, and a bus in it is 1,000 m and more below the mountain's top.
    @Test func throughTheGotthardOnTheRoad() throws {
        let index = try #require(Self.whole), f = index.file, at = LocalFrame(CLLocationCoordinate2D(
            latitude: 46.6717,
            longitude: 8.5924
        ))
        #expect(f.passages.count > 200, "\(f.passages.count)")
        func place(_ p: SIMD3<Int32>) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: Double(p.y) / 4e6,
                longitude: Double(p.x) / 4e6
            )
        }
        let own = try #require(f.passages.min { a, b in
            func away(_ p: TunnelFile.Passage) -> Double {
                min(
                    simd_length(at.metres(place(f.places[p.places.lowerBound]))),
                    simd_length(at.metres(place(f.places[p.places.upperBound - 1])))
                )
            }
            return away(a) < away(b)
        }), t = try #require(RideTrack(LiveLine(f.places[own.places].map(place)), .bus, nil)),
        sea = index.floors.through(
            t.places,
            t.toward,
            step: WayHeights.step
        )
        #expect(
            abs(t.length - 16_900) < 300 && sea.count > 3300 && sea.values.min()! > 1060 && sea.values.max()! < 1200,
            "\(t.length) m, \(sea.count) places"
        )
    }

    /// Underpasses come last in a square, so that they can be left out from afar.
    @Test func underpassesAreOnlyDrawnFromNear() throws {
        let some = [Front(holes: [Hole(kind: 4 | 128, wide: 5, high: 3.5, tracks: [])]), Front(lat: 46.7995)],
            f = try #require(TunnelFile(try Self.file(some))), i = TunnelIndex(f),
            only = TunnelIndex(try #require(TunnelFile(try Self.file([some[1]]))))
        let k = try #require(i.cells.keys.first), m = TunnelMesh(i, k)
        #expect(i.cells.count == 1 && m.few == TunnelMesh(only, k).indices.count && m.few < m.indices.count && m
            .few % 3 == 0)
        let at = LocalFrame(f.fronts[0].place), frame = WorldFrame(
            MapCamera(middle: f.fronts[0].place, zoom: 16, pitch: 60, bearing: 0, size: CGSize(
                width: 402,
                height: 874
            )),
            anchor: at,
            shift: 700,
            rise: 1
        )
        func count(_ y: Double, wasNear: Bool = false) -> Int {
            TunnelPart.count(
                m.indices.count,
                few: m.few,
                low: SIMD3(-50, y, 0),
                high: SIMD3(50, y + 50, 20),
                frame,
                wasNear: wasNear
            )
        }
        // (the picture ends 1,700 m behind its middle; 1,300 m behind it is 2,300 m from the eye)
        #expect(count(0) == m.indices.count, "near")
        #expect(count(1300) == m.few, "\(count(1300)) of \(m.indices.count), without underpasses \(m.few)")
        // (900 m behind it is 1,900 m from the eye: what is there stays, and what is not does not come yet)
        #expect(
            count(900) == m.few && count(900, wasNear: true) == m.indices.count && count(1300, wasNear: true) == m.few,
            "on the border"
        )
        #expect(count(3500) == 0 && count(-9000) == 0, "out of the picture")
    }

    // MARK: The picture

    /// The triangles of a square, in metres round a place, above the sea; with what they are.
    private func triangles(_ m: TunnelMesh, round place: CLLocationCoordinate2D) -> [(
        p: [SIMD3<Double>],
        v: [TunnelMesh.Vertex]
    )] {
        let own = LocalFrame(place)
        return stride(from: 0, to: m.indices.count, by: 3).map { t in
            let v = (0 ..< 3).map { m.vertices[Int(m.indices[t + $0])] }
            return (
                v.map { SIMD3(
                    (m.frame.x + Double($0.x) * m.step * m.frame.metre - own.x) / own.metre,
                    (own.y - m.frame.y + Double($0.y) * m.step * m.frame.metre) / own.metre,
                    m.base + Double($0.z) * m.step
                ) },
                v
            )
        }
    }

    /// It is dusk from the front on, and before it day. What is in between is neither: a pixel at a triangle's edge may be a little outside of it, and one that came out into the day was a bright line across the way. What goes down where the floor
    /// begins is as light as the way out there, where the land lies lower. It stands a metre behind the front, or a little more: at the front it was drawn over the land before that, as a sill across the rails. And rails lie in ballast from wall to wall.
    @Test func dayEndsAtTheFront() throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([
            Front(),
            Front(lat: 46.801, holes: [Hole(kind: 2, wide: 10, tracks: [])]),
            Front(lat: 46.802, side: 5.4, wings: [], holes: [Hole(kind: 2, wide: 10, tracks: [])])
        ])))), all = index.cells.keys.map { TunnelMesh(index, $0) }
        var day = 0, dusk = 0
        for (p, v) in all.flatMap({ triangles($0, round: index.file.fronts[0].place) })
            where v[0].tone & TunnelMesh.inside != 0
        {
            #expect(v.allSatisfy { $0.high <= -3 } || v.allSatisfy { $0.high >= 3 }, "\(v.map(\.high))")
            let isFloor = v[0].tone != TunnelMesh.lining | TunnelMesh.inside,
                isUpright = p.map(\.z).max()! - p.map(\.z).min()! > 1
            if v[0].high < 0 {
                day += 1
                // (further in where the wall beside it is short: whoever looks past that saw it in the grass)
                let which = Int((p[0].y / 111.3195).rounded()), away = which == 2 ? 1.3 : 1, side = which == 2 ? 5.4 : 6
                #expect(
                    isFloor && isUpright && p
                        .allSatisfy {
                            let y = $0.y - Double(which) * 111.3195; return abs(y - away) < 0.1 && simd_distance(
                                SIMD2(abs($0.x), y),
                                SIMD2(side, 0.7)
                            ) > 0.65
                        },
                    "\(which): \(p)"
                )
            } else { dusk += 1; #expect(!isFloor || !isUpright) }
            if v[0].tone == TunnelFile.Way.rail.rawValue | TunnelMesh
                .inside { #expect(v.allSatisfy { abs(Int($0.beside)) <= Int($0.edge) }) }
        }
        #expect(day == 6 && dusk > 40, "\(day), \(dusk)")
    }

    /// The land over a tube is measured and the tube's height is a usual one: where that land is lower the ceiling comes down below it. So whoever looks in sees it, the land stays as it is, and only what is lower than that is raised.
    @Test func theCeilingComesDownWithTheLand() throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
            side: 7,
            wings: [],
            holes: [Hole(kind: 2, wide: 10, high: 5.6, earth: 36, tracks: [], lower: [0, 1.5, 2.1])]
        )])))), f = index.file.fronts[0], own = LocalFrame(f.place)
        #expect(index.file.lower == [0, 1.5, 2.1])
        let lining = index.cells.keys.flatMap { triangles(TunnelMesh(index, $0), round: f.place) }
            .filter { $0.v[0].tone & 15 == TunnelMesh.lining }.flatMap(\.p)
        for (y, top) in [(0.0, 705.6), (20, 704.3), (36, 703.9)] { #expect(
            abs((lining.filter { abs($0.y - y) < 0.6 }.map(\.z).max() ?? 0) - top) < 0.06,
            "\(y)"
        ) }
        let room = 60 * own.metre, over = index.changes(
            in: MercatorRect(west: own.x - room, north: own.y - room, east: own.x + room, south: own.y + room),
            level: 17
        ).cuts.filter { $0.least != nil && $0.foot == nil }
        /// The land in the middle of the tube, so far in, when it was so high.
        func land(_ y: Double, _ was: Double) -> Double {
            let p = SIMD2(own.x, own.y - y * own.metre)
            return over
                .filter { c in
                    let all = c.inner.map { (own.y - $0.y) / own.metre }; return all.min()! < y && all.max()! > y
                }
                .reduce(was) { $1.height(
                    $0,
                    p
                ) }
        }
        #expect(abs(land(20, 700) - 704.7) < 0.05 && abs(land(10, 700) - 705.35) < 0.05 && abs(land(34, 700) - 704.35) <
            0.05)
        #expect(land(20, 704.9) == 704.9 && land(10, 705.5) == 705.5 && land(34, 704.5) == 704.5)
    }

    /// Trains and buses are drawn all the way through: a ceiling that comes down with the land comes down on none of them, or their roofs would drive through it and through the meadow over it. The tallest there are of each kind come from the fleet itself;
    /// an opening that is lower than that by itself (an underpass whose height is measured) stays as high as it is. Where the other half of a short tube is lower still, only a sill of 25 cm in the middle goes down to that. (On lanes without the one post bus that has two decks: it runs on main roads.)
    @Test func noVehicleDrivesThroughACeiling() throws {
        struct List: Decodable {
            struct Car: Decodable { let id: String, width: Double, height: Double }; let cars: [Car]
        }
        struct Fleet: Decodable {
            struct Formation: Decodable { let cars: [[Int]] }; struct Rule: Decodable { let mode: [String]?,
                                                                                            use: [String]
            }; let formations: [String: Formation], rules: [Rule]
        }
        let cars = try JSONDecoder().decode(
            List.self,
            from: try RepoFiles.data("apps/ios/Santiago/Resources/Vehicles/vehicles.json")
        ).cars, fleet = try JSONDecoder().decode(
            Fleet.self,
            from: try RepoFiles.data("apps/ios/Santiago/Resources/Vehicles/fleet.json")
        )
        /// The cars of all that runs as one of these; what no rule says the kind of is a train.
        func some(_ modes: Set<String>) -> [List.Car] {
            let names = Set(fleet.rules.filter { !modes.isDisjoint(with: $0.mode ?? ["rail"]) }.flatMap(\.use))
            return names.compactMap { fleet.formations[$0] }.flatMap(\.cars).map { cars[$0[0]] }
        }
        let trains = some(["rail", "tram", "metro", "rack"]), buses = some(["bus"]).map(\.height),
            bus = try #require(buses.max()), coach = try #require(buses.filter { $0 < 3.9 }.max()),
            train = try #require(trains.map(\.height).max()),
            narrow = try #require(trains.filter { $0.width <= 2.7 }.map(\.height).max())
        #expect(
            train > 4.5 && train < 4.8 && narrow > 3.8 && narrow < 4.2 && bus > 3.8 && bus < 4.2 && coach > 3.3,
            "\(train), \(narrow), \(bus), \(coach) m"
        )
        let file = try #require(Self.whole).file, tall: [TunnelFile.Way: Double] = [
            .rail: train,
            .narrow: narrow,
            .motorway: bus,
            .road: bus,
            .lane: coach,
            .path: 1.9
        ]
        var under: [TunnelFile.Way: Int] = [:], lowered = 0, sills = 0
        for h in file.holes {
            var line = Array(h.line)
            if h.isThrough, line.count > 2, case let a = file.points[line[line.count - 2]],
               case let b = file.points[line[line.count - 1]], simd_distance(
                   SIMD2(a.x, a.y),
                   SIMD2(b.x, b.y)
               ) < 0.3, file.lower[line[line.count - 1]] > file.lower[line[line.count - 2]] + 0.02
            {
                line.removeLast()
                sills += 1
            }
            let room = h.high - (line.map { file.lower[$0] }.max() ?? 0)
            lowered += room < h.high - 0.1 ? 1 : 0
            if room < min(h.high, try #require(tall[h.way])) - 0.02 { under[h.way, default: 0] += 1 }
        }
        print("tunnels: \(sills) sills between two halves")
        #expect(sills < 400, "\(sills) sills")
        #expect(
            under.isEmpty && lowered > 500,
            "\(under) ceilings are lower than what drives there, of \(lowered) that come down"
        )
    }

    /// Swisstopo's step in the land is not sharp: it begins some two metres before the wall, and stood before that as wedges and teeth. Right up to the walls the land is as it is a little further before them, also where a tile ends between; a slope that comes down along
    /// a wall goes on, no road on a dam is dug up, and further away all stays as it was.
    @Test func theLandComesUpToTheWallsAsItIsBeforeThem() throws {
        let level = 18, walls = [[-3.4, 0, -3.4, -16, 7, 1], [3.4, 0, 3.4, -16, 7, 1]] as [[Double]],
            row = Int(LandGrid.key(
                level,
                CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006)
            ).y), edge = Double(row) / Double(1 << level) * 180 - 90
        for (side, before) in [(0.0, 7.0), (3.0, 7.0), (0, 0.0)] {
            // Once the front stands so that a tile ends 7 m before it, across both walls.
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: edge + before / 111_190,
                lon: 8.2006,
                side: 12,
                wings: walls,
                holes: [Hole(before: SIMD3(0, -8, side / 2))]
            )])))), own = LocalFrame(index.file.fronts[0].place)
            /// East of the front's middle and before it: how high the land is over its floor. The step begins `wide` metres before the walls.
            func was(_ p: SIMD2<Double>) -> Double {
                let wide = 1.8, w = p.y, far = w > 0 ? 1 : max(0, 1 + w / wide), beside = max(
                    0,
                    min(1, (abs(p.x) - (3.4 - wide)) / wide)
                ), isWay = w > -16
                return max(far * 9, isWay ? beside * (9 + min(0, w) * 0.5) : 0) + (abs(p.x) < 3.4 ? side * max(
                    0,
                    min(40, -w)
                ) / 16 : 0)
            }
            var all: [[SIMD3<Double>]] = []
            for (x, y) in [-1, 0, 1].flatMap({ x in [(x, row - 1), (x, row)] }) {
                let key = TileKey(level, Int(LandGrid.key(level, index.file.fronts[0].place).x) + x, y),
                    r = LandGrid.rect(key), c = index.changes(
                        in: r,
                        level: level
                    )
                #expect((x != 0 || c.cuts.contains { $0.foot != nil }) && !index.changes(
                    in: r,
                    level: TunnelIndex.sharpFrom - 1
                ).cuts.contains { $0.foot != nil })
                let data = LandTests.tile(160, low: 690, high: 730, normals: true) { x, y in 700 + was(SIMD2(
                    r.west + x * r.width - own.x,
                    own.y - (r.south - y * r.height)
                ) / own.metre) }
                let mesh = try #require(LandMesh(LandCut.apply(
                    c.cuts,
                    tubes: c.tubes,
                    to: try LandMesh(QuantizedMesh(data), key).blob(),
                    key
                )))
                #expect(isWhole(mesh))
                for t in stride(from: 0, to: mesh.drawn, by: 3) {
                    all.append((0 ..< 3).map { k in let p = mesh.points[Int(mesh.triangles[t + k])]; return SIMD3(
                        (r.west + Double(p.x) / 32767 * r.width - own.x) / own.metre,
                        (own.y - r.north - Double(p.y) / 32767 * r.height) / own.metre,
                        Double(mesh.low) + Double(p.h) / 65535 * Double(mesh.range) - 700
                    ) })
                }
            }
            all = all.filter { $0.contains { abs($0.x) < 12 && $0.y > -25 && $0.y < 6 } }
            func land(_ x: Double,
                      _ y: Double) -> Double
            {
                hit(SIMD3(x, y, 40), SIMD3(x, y, -10), all).map { 40 - 50 * $0 } ?? 99
            }
            for y in stride(from: -14.0, through: -0.1, by: 0.31) { for x in [-3.3, -2.9, -2.2, 2.2, 2.9, 3.3] {
                let middle = was(SIMD2(1.3, min(y, -2)))
                #expect(
                    abs(land(x, y) - middle) < 0.4,
                    "\(side), \(before): \(land(x, y)) at \(x), \(y), and \(middle) in the middle"
                )
            } }
            // What holds the slope beside the way still does; and before and beside the walls nothing has changed.
            for (x, y) in [(5.0, -4.0), (-5, -8), (5, -12), (0, -20), (8, -20)] { #expect(
                abs(land(x, y) - was(SIMD2(x, y))) < 0.15,
                "\(x), \(y)"
            ) }
        }
    }

    /// A tile round a place (level 18, over 700 m), cut, with land that is so high at so many metres east and north of it.
    private func land(
        _ index: TunnelIndex,
        round place: CLLocationCoordinate2D,
        more: [LandCut] = [],
        _ was: @escaping (SIMD2<Double>) -> Double
    ) throws -> (Double, Double) -> Double {
        let spots = try spots(index, round: place, more: more, was)
        return { x, y in spots(x, y).map { Double($0.height) - 700 } ?? .nan }
    }
    private func spots(
        _ index: TunnelIndex,
        round place: CLLocationCoordinate2D,
        more: [LandCut] = [],
        _ was: @escaping (SIMD2<Double>) -> Double
    ) throws -> (Double, Double) -> LandSheet.Spot? {
        let level = 18, own = LocalFrame(place), middle = LandGrid.key(level, place)
        var sheets: [TileKey: LandSheet] = [:]
        for y in -1 ...
            1
        {
            for x in -1 ... 1 { let key = TileKey(level, Int(middle.x) + x, Int(middle.y) + y); sheets[key] = try sheet(
                index,
                key,
                round: place,
                more: more,
                was
            ) }
        }
        return { x, y in
            let at = SIMD2(own.x + x * own.metre, own.y - y * own.metre)
            return sheets.first { LandGrid.rect($0.key).holds(at.x, at.y) }?.value.spot(mercator: at.x, at.y)
        }
    }

    private func sheet(
        _ index: TunnelIndex,
        _ key: TileKey,
        round place: CLLocationCoordinate2D,
        more: [LandCut] = [],
        _ was: (SIMD2<Double>) -> Double
    ) throws -> LandSheet {
        let own = LocalFrame(place), r = LandGrid.rect(key), c = index.changes(in: r, level: Int(key.level))
        let data = LandTests.tile(160, low: 680, high: 730, normals: true) { x, y in 700 + was(SIMD2(
            r.west + x * r.width - own.x,
            own.y - (r.south - y * r.height)
        ) / own.metre) }
        let blob = LandCut.apply(c.cuts + more, tubes: c.tubes, to: try LandMesh(QuantizedMesh(data), key).blob(), key)
        #expect(isWhole(try #require(LandMesh(blob))))
        return try #require(LandSheet(key, blob))
    }

    /// Swisstopo's step begins before the front, and its foot was a part of a wall, where the ground's picture is not drawn (`LandShader`): points of it that lay as low as the way already stayed that, and a torn pale strip without rails lay before the mouths
    /// (Spinas, Langstrasse). Up to the front all is ground, on every level that opens; beside the way, before the front's own wall, too, from where on that is set right.
    @Test(arguments: [0.0, -0.35, 0.2]) func theGroundGoesOnUpToTheMouth(floor: Double) throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006), own = LocalFrame(place)
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
            lat: place.latitude,
            lon: place.longitude,
            side: 9,
            wings: []
        )]))))
        // (its foot lies now further before the front, now less)
        let was = { (p: SIMD2<Double>) -> Double in
            let foot = -1.1 + 0.5 * sin(p.x * 1.7); return p.y < foot ? floor : min(
                12,
                floor + (p.y - foot) * 9
            )
        }
        for level in TunnelIndex.fineFrom ... 18 {
            var (walls, asked) = ([String](), 0), sheets: [TileKey: LandSheet] = [:]
            for y in stride(from: -2.4, through: -0.04, by: 0.118) { for x in stride(
                from: level < TunnelIndex.sharpFrom ? -2.6 : -8.5,
                through: level < TunnelIndex.sharpFrom ? 2.6 : 8.5,
                by: 0.17
            ) {
                let place = own.place(SIMD2(x, y)), key = LandGrid.key(level, place)
                if sheets[key] == nil { sheets[key] = try sheet(
                    index,
                    key,
                    round: CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006),
                    was
                ) }
                let spot = try #require(sheets[key]!.spot(mercator: own.x + x * own.metre, own.y - y * own.metre))
                asked += 1
                // (from 0.8 of all three thirds on flat land is a wall. And the way in has its own light: beside it that is the land's, whose slope is evened out over some metres)
                if spot.wall > 2.2 || abs(x) < 2.6 && Double(simd_length(spot.lean)) > LandCut
                    .light + 0.05
                { walls.append(String(
                    format: "%.1f, %.2f at %.2f, %.2f",
                    spot.wall,
                    simd_length(spot.lean),
                    x,
                    y
                )) }
            } }
            #expect(walls.isEmpty && asked > 600, "level \(level): \(walls.count) of \(asked): \(walls.prefix(6))")
        }
    }

    /// A path along a cliff, or along a bank that is too low for a wall: from its edge on the land has the light it had, and is no more of a wall than it was. With the path's light at the edge pale teeth hung into the rock, and the bank took the ground's picture off the way.
    @Test(arguments: [14, 1.4]) func theCliffBesideAPathKeepsItsLight(high: Double) throws {
        // (a quarter of a tile away from its edges: for those see below)
        let some = 0.25 * 180 / Double(1 << 18), place = CLLocationCoordinate2D(
            latitude: 46.8004 + some,
            longitude: 8.2006 - some
        )
        func index(_ lat: Double) throws -> TunnelIndex {
            TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: lat,
                lon: place.longitude,
                side: 9,
                wings: []
            )]))))
        }
        let was = { (p: SIMD2<Double>) -> Double in let edge = 1.2 + 0.5 * sin(p.y * 2.3); return p.x > edge ? max(
            -high,
            (edge - p.x) * 5
        ) : max(0, min(12, (p.y + 0.5) * 9)) }
        let now = try spots(try index(place.latitude), round: place, was), before = try spots(
            try index(47.2),
            round: place,
            was
        )
        var (pale, asked) = ([String](), 0)
        for y in stride(from: -2.6, through: -0.8, by: 0.09) { for x in stride(from: 0.3, through: 5, by: 0.06) {
            guard let a = now(x, y), let b = before(x, y), abs(a.height - b.height) < 0.03 else { continue }
            asked += 1
            if b.height < 699.5 && b
                .height > 700.5 - Float(high) && simd_length(a.lean) < simd_length(b.lean) - 0.1 || a.wall > b
                .wall + 0.3
            { pale.append(String(
                format: "%.2f for %.2f, %.1f for %.1f at %.2f, %.2f",
                simd_length(a.lean),
                simd_length(b.lean),
                a.wall,
                b.wall,
                x,
                y
            )) }
        } }
        // (what is less than half a metre over the foot of a low bank may count as that)
        #expect(pale.count < asked / 100 && asked > 800, "\(pale.count) of \(asked): \(pale.prefix(6))")
    }

    /// And where two tiles meet in the way, with the cliff in only one of them, both have the same light and picture along the edge between them.
    @Test func twoTilesHaveTheSameLightBeforeAMouth() throws {
        let west = LandGrid.key(18, CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006)), east = TileKey(
            18,
            Int(west.x) + 1,
            Int(west.y)
        ), r = LandGrid.rect(west)
        let place = CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - r.north - r.south))) * 180 / .pi,
            longitude: r.east * 360 - 180
        ), own = LocalFrame(place)
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
            lat: place.latitude,
            lon: place.longitude,
            side: 9,
            wings: []
        )]))))
        let was = { (p: SIMD2<Double>) -> Double in p.x > 0.15 ? max(-14, (0.15 - p.x) * 5) : max(
            0,
            min(12, (p.y + 1.1) * 9)
        ) }
        let a = try sheet(index, west, round: place, was), b = try sheet(index, east, round: place, was)
        var (off, asked) = ([String](), 0)
        // (up to where the step was: from there on the piece at the edge is the cliff itself)
        for y in stride(from: -2.3, through: -1.35, by: 0.025) {
            guard let p = a.spot(mercator: r.east - 0.002 * own.metre, own.y - y * own.metre), let q = b.spot(
                mercator: r.east + 0.002 * own.metre,
                own.y - y * own.metre
            ) else { continue }
            asked += 1
            if abs(p.wall - q.wall) > 0.4 || simd_distance(p.lean, q.lean) > 0.12 { off.append(String(
                format: "%.1f and %.1f, %.2f off at %.2f",
                p.wall,
                q.wall,
                simd_distance(p.lean, q.lean),
                y
            )) }
        }
        #expect(off.isEmpty && asked > 30, "\(off.count) of \(asked): \(off.prefix(6))")
    }

    /// That is for the ways into a tunnel only: beside a gallery's open edge what lies as it did keeps its light, that of the foot of a slope. As ground it was a pale strip below the edge, and in specks where the land lies now a little lower, now higher.
    @Test func theFootBesideAGalleryKeepsItsLight() throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006), all: [[Double]] = [
            [-5, -30, 5, -30, 0, 5, 6, 7],
            [-5, 0, 5, 0, 0, 5, 6, 7],
            [-5, 30, 5, 30, 0, 5, 6, 7]
        ]
        func index(_ lat: Double) throws -> TunnelIndex {
            TunnelIndex(try #require(TunnelFile(try Self.file(
                [Front(lat: 46.9)],
                roofs: [Roof(lat: lat, lon: place.longitude, corners: all)]
            ))))
        }
        let was = { (p: SIMD2<Double>) -> Double in
            let out = -5 - p.x,
                step = 0.65 + 0.5 * sin(p.y * 2.1); return abs(p.y) > 31 ? 0 : out > step + 0.3 ? -0.4 : out > step ?
                6 -
                6.4 * (out - step) / 0.3 : p.x > 5 ? 9 : 6
        }
        let now = try spots(try index(place.latitude), round: place, was), before = try spots(
            try index(47.2),
            round: place,
            was
        )
        var (kept, asked) = (0, 0)
        for y in stride(from: -27.0, through: 27, by: 0.31) { for out in stride(from: 0.3, through: 2.4, by: 0.07) {
            guard let a = now(-5 - out, y), let b = before(-5 - out, y), abs(a.height - b.height) < 0.02,
                  b.wall > 2.5 else { continue }
            asked += 1
            if a.wall > 1.5 { kept += 1 }
        } }
        #expect(asked > 100 && kept > asked * 3 / 4, "\(kept) of \(asked)")
    }

    /// And a wall that rises right beside the way, with its foot a little lower than that, stays one down to its foot: with the way's light there the lowest third of it was pale, and had the ground's picture. The way before it is ground all the same.
    @Test func aWallThatRisesBesideAWayStaysOne() throws {
        // (the tile's points stand in rows 33 cm apart: the last before the wall is 4 cm inside of the way's edge, 3 m beside its middle, so all of the wall that is in the cut is lower than the way, and nothing of it is moved)
        let some = 0.25 * 180 / Double(1 << 18), near = CLLocationCoordinate2D(
            latitude: 46.8004 + some,
            longitude: 8.2006 - some
        ), r = LandGrid.rect(LandGrid.key(18, near))
        let place = CLLocationCoordinate2D(
            latitude: near.latitude,
            longitude: (r.west + r.width * 80 / 160 - 2.96 * LocalFrame(near).metre) * 360 - 180
        )
        func index(_ lat: Double) throws -> TunnelIndex {
            TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: lat,
                lon: place.longitude,
                side: 9,
                wings: []
            )]))))
        }
        let was = { (p: SIMD2<Double>) -> Double in min(9, max(0, p.x - 2.97) * 9) - 0.7 }
        let now = try spots(try index(place.latitude), round: place, was), before = try spots(
            try index(47.2),
            round: place,
            was
        )
        var (pale, asked, ground, way) = ([String](), 0, 0, 0)
        for y in stride(from: -7, through: -3, by: 0.09) {
            for x in stride(from: 3.02, through: 3.24, by: 0.02) {
                guard let a = now(x, y), let b = before(x, y), abs(a.height - b.height) < 0.03,
                      b.wall > 2 else { continue }
                asked += 1
                if a.wall < 1.5 || simd_length(a.lean) < simd_length(b.lean) - 0.1 { pale.append(String(
                    format: "%.2f for %.2f, %.1f for %.1f at %.2f, %.2f",
                    simd_length(a.lean),
                    simd_length(b.lean),
                    a.wall,
                    b.wall,
                    x,
                    y
                )) }
            }
            for x in stride(from: 1.5, through: 2.9, by: 0.1) {
                if let a = now(x, y) { way += 1; if a.wall < 0.5 { ground += 1 } }
            }
        }
        #expect(
            pale.isEmpty && asked > 400 && ground == way && way > 600,
            "\(pale.count) of \(asked), \(ground) of \(way): \(pale.prefix(6))"
        )
    }

    /// The land before a wall that lies as it did gets no other light from a bank further away: that is steep, and what is as light as that shows no picture of the ground (a patch on the way beside Langstrasse's).
    @Test func theGroundByAWallTakesNoBanksLight() throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006)
        func index(_ lat: Double) throws -> TunnelIndex {
            TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: lat,
                lon: place.longitude,
                side: 9,
                wings: []
            )]))))
        }
        let was = { (p: SIMD2<Double>) -> Double in p.y < -2.2 ? max(-6, (p.y + 2.2) * 6) : max(
            0,
            min(12, (p.y + 0.5) * 9)
        ) }
        let now = try spots(try index(place.latitude), round: place, was), before = try spots(
            try index(47.2),
            round: place,
            was
        )
        var (dark, asked) = ([String](), 0)
        for y in stride(from: -2.0, through: -0.1, by: 0.095) {
            for x in stride(from: 3.6, through: 8.4, by: 0.13) { for x in [
                x,
                -x
            ] {
                guard let a = now(x, y), let b = before(x, y), abs(a.height - b.height) < 0.02 else { continue }
                asked += 1
                if simd_length(a.lean) > simd_length(b.lean) + 0.05 { dark.append(String(
                    format: "%.2f for %.2f at %.2f, %.2f",
                    simd_length(a.lean),
                    simd_length(b.lean),
                    x,
                    y
                )) }
            } }
        }
        #expect(dark.isEmpty && asked > 400, "\(dark.count) of \(asked): \(dark.prefix(6))")
    }

    /// The step reaches as far behind a wall beside the way as before it: there was a ditch between the wall and what it holds, and the wall stood by itself (Langstrasse). Now earth lies against its back, up to its top and no higher than it is a little further
    /// behind; but none on a way that goes in right behind it.
    @Test func earthLiesAgainstAWallsBack() throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006),
            east = 1 / (111_320 * cos(46.8 * .pi / 180))
        func front(_ more: [Front] = []) throws
            -> TunnelIndex
        {
            TunnelIndex(try #require(TunnelFile(try Self.file([Front(
                lat: place.latitude,
                lon: place.longitude,
                side: 5,
                wings: [[-3.4, 0, -3.4, -16, 7, 5], [3.4, 0, 3.4, -16, 7, 5]]
            )] + more))))
        }
        /// The terrace is `high` over the way, from 2 m behind the wall on.
        func was(_ high: Double) -> (SIMD2<Double>) -> Double {
            { p in p.y > 0 ? 8 : p.y > -17 ? max(
                0,
                min(1, (abs(p.x) - 3.4 + 0.5) / 2.5)
            ) * high : high }
        }
        let low = try land(try front(), round: place, was(4)), high = try land(try front(), round: place, was(9))
        for y in stride(from: -13.0, through: -2, by: 0.9) { for back in [0.45, 0.8, 1.3, 1.9, 2.4] { for x in [
            -3.4 - back,
            3.4 + back
        ] {
            let top = 7 + 2 * y / 16
            #expect(abs(low(x, y) - 4) < 0.35, "\(low(x, y)) at \(x), \(y)")
            // (up to the wall's top, or as high as it was)
            #expect(
                abs(high(x, y) - max(top - 0.05, was(9)(SIMD2(x, y)))) < 0.45,
                "\(high(x, y)) at \(x), \(y), the wall's top at \(top)"
            )
        } } }
        for (x, y) in [(0.0, -5.0), (3.2, -8), (-3.2, -8), (7, -6)] { #expect(
            abs(low(x, y) - was(4)(SIMD2(abs(x) < 3.4 ? 0 : x, y))) < 0.2,
            "\(low(x, y)) at \(x), \(y)"
        ) }
        // Another way right behind the wall on the right, as low as this one.
        let two = try land(
            try front([Front(lat: place.latitude, lon: place.longitude + 6.8 * east, side: 3.2, wings: [])]),
            round: place,
            was(4)
        )
        for y in stride(from: -7.0, through: -2, by: 0.9) { for x in [4.3, 5, 6.8] { #expect(
            two(x, y) < 0.15 || x < 4.5,
            "\(two(x, y)) at \(x), \(y)"
        ) }; #expect(abs(two(-4.6, y) - 4) < 0.35) }
        // And what is cut out there for something else, as a landmark's ground is, stays as low, also where that ends before the place behind it: round it there is earth.
        let own = LocalFrame(place), corner = [SIMD2(4.8, -6.2), SIMD2(5.6, -6.2), SIMD2(5.6, -8.4), SIMD2(4.8, -8.4)],
            held = try land(
                try front(),
                round: place,
                more: [try #require(LandCut(most: 701, least: nil, own, corner))],
                was(4)
            )
        for (x, y) in [(5.0, -7.3), (5.4, -7), (5.2, -8.2), (4.9, -6.4)] { #expect(
            held(x, y) < 1.1,
            "\(held(x, y)) at \(x), \(y)"
        ) }
        for (x, y) in [(4.2, -7.3), (5.2, -9.5), (5.2, -5), (-5.2, -7.3)] { #expect(
            abs(held(x, y) - 4) < 0.35,
            "\(held(x, y)) at \(x), \(y)"
        ) }
    }

    /// It lies below the top of whatever is drawn there: of a wall that would begin higher than the front is and one that climbs away from it, as steeply as they come, and of the front's own wall with its coping, whose top falls to both sides, where the walls go askew, too.
    @Test(arguments: [
        [9.0, 6, 0],
        [5, 9.5, 0],
        [6.8, 6.8, 0],
        [9, 5, 3],
        [6, 9, 6],
        [9, 6, -0.3]
    ]) func theEarthStaysBelowWhatIsDrawn(wall: [Double]) throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006), askew = wall[2]
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
            lat: place.latitude,
            lon: place.longitude,
            top: 7,
            side: 7,
            fill: 4,
            wings: [[-3.4, 0, -3.4 - askew, -9, wall[0], wall[1]], [3.4, 0, 3.4 + askew, -9, wall[0], wall[1]]]
        )]))))
        // (what is held stands 1.8 m behind the walls, higher than all of them: up to that all is to be filled)
        let was = { (p: SIMD2<Double>) -> Double in
            p.y > 0.4 ? 5 : p.y < -9.5 || abs(p.x) < 5.2 + askew * max(0, -p.y) / 9 ? 0 : 12
        }, land = try self.land(
            index,
            round: place,
            was
        )
        let walls = index.cells.keys.flatMap { triangles(TunnelMesh(index, $0), round: place) }
            .filter { $0.v[0].tone == TunnelMesh.wall }.map { $0.p.map { $0 - SIMD3(
                0,
                0,
                700
            ) } }
        var (tops, close, over) = (0, 0, [String]())
        /// How high the wall's top is there, and whether the land is over it.
        func top(_ p: SIMD2<Double>) throws -> Double {
            30 - 40 * (try #require(
                hit(SIMD3(p.x, p.y, 30), SIMD3(p.x, p.y, -10), walls),
                "no wall at \(p)"
            ))
        }
        func look(_ p: SIMD2<Double>) throws {
            let high = land(p.x, p.y) - (try top(p))
            tops += 1
            if high > -0.02 { over.append(String(format: "%.2f over it at %.2f, %.2f", high, p.x, p.y)) }
        }
        for side in [-1.0, 1] {
            let a = SIMD2(3.4 * side, 0), way = simd_normalize(SIMD2(askew * side, -9)),
                away = SIMD2(-way.y, way.x) * side
            for t in stride(from: 0.8, through: 7.8, by: 0.23) {
                for back in [0.06, 0.2, 0.3, 0.37] { try look(a + way * t + away * back) }
                // (and right behind it the earth is there)
                let p = a + way * t, q = p + away * 0.5
                if land(q.x, q.y) - (try top(p + away * 0.37)) > -0.35 { close += 1 }
            }
            for x in stride(from: 3.5, through: 4.6, by: 0.11) { for y in [-0.1, 0.05, 0.2, 0.3] { try look(SIMD2(
                x * side,
                y
            )) } }
        }
        #expect(over.isEmpty, "\(over.count) of \(tops): \(over.prefix(5))")
        #expect(close > 45, "\(close) of 62")
    }

    /// Where a front's wall ends right beside the wall along the way, and comes down steeply to that end, the earth behind the other one goes on as high as the end is, and does not go down as steeply on and on: there was a ditch. And none lies over that steep end.
    @Test(arguments: [-0.6, 0, -4]) func pastTheFrontsEndTheEarthGoesOn(askew: Double) throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006), walls = [
            [-3.4, 0, -12, askew, 7, 6],
            [3.4, 0, 12, askew, 7, 6]
        ]
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(
            lat: place.latitude,
            lon: place.longitude,
            top: 7,
            side: 4.5,
            fill: 0.5,
            sideUp: 3,
            wings: walls
        )]))))
        // (what the walls hold stands two metres behind them)
        let way = simd_normalize(SIMD2(8.6, askew)), was = { (p: SIMD2<Double>) -> Double in abs(p.x) > 12 || simd_dot(
            SIMD2(abs(p.x) - 3.4, p.y),
            SIMD2(-way.y, way.x)
        ) > 2.1 ? 9 : 0 }, land = try self.land(index, round: place, was)
        var (low, over, asked) = ([String](), [String](), 0)
        for side in [-1.0, 1] {
            // (over the wall's last metre it comes back to the land as that was)
            for t in stride(from: 1.8, through: 7.5, by: 0.3) { for back in [0.5, 0.9, 1.2] {
                let p = SIMD2(3.4, 0) + way * t + SIMD2(-way.y, way.x) * back, h = land(p.x * side, p.y)
                guard p.x > 4.6, p.y > -0.1 else { continue }
                asked += 1
                if abs(h - 2.95) > 0.25 { low.append(String(format: "%.2f at %.2f, %.2f", h, p.x * side, p.y)) }
            } }
            // (its top falls from 7 to 3 m over the last 90 cm)
            for x in stride(from: 3.65, through: 4.45, by: 0.1) { for y in [0.5, 0.6] {
                let top = 7 - 4 * (x - 3.6) / 0.9, h = land(x * side, y)
                if h > top - 0.02 { over.append(String(format: "%.2f over %.2f at %.2f, %.2f", h, top, x * side, y)) }
            } }
        }
        #expect(low.isEmpty && asked > (askew < -1 ? 3 : 90), "\(low.count) of \(asked): \(low.prefix(6))")
        #expect(over.isEmpty, "\(over.count): \(over.prefix(6))")
    }

    /// So it is behind every wall of the whole file, wherever the land there would let it.
    @Test func noEarthLiesOverAnyWallsTop() throws {
        let index = try #require(Self.whole)
        var (asked, walls, over) = (0, 0, [String]())
        for k in index.cells.keys {
            let r = GroundPages.rect(k), feet = index.cuts(in: r, level: 18).filter { $0.foot?.back != nil },
                m = TunnelMesh(
                    index,
                    k
                ), unit = m.step * m.frame.metre
            guard !feet.isEmpty else { continue }
            walls += feet.count { r.holds($0.foot!.from.x, $0.foot!.from.y) }
            for t in stride(from: 0, to: m.indices.count, by: 3) {
                let v = (0 ..< 3).map { m.vertices[Int(m.indices[t + $0])] }
                guard v[0].tone == TunnelMesh.wall, v[0].nz > 40 else { continue }
                let p = v.map { SIMD3(
                    m.frame.x + Double($0.x) * unit,
                    m.frame.y - Double($0.y) * unit,
                    m.base + Double($0.z) * m.step
                ) }, low = simd_min(simd_min(p[0], p[1]), p[2]), high = simd_max(simd_max(p[0], p[1]), p[2])
                for c in feet where c.rect.meets(MercatorRect(west: low.x, north: low.y, east: high.x, south: high.y)) {
                    let foot = c.foot!, back = foot.back!, metre = simd_length(foot.out), long = simd_distance(
                        foot.from,
                        foot.to
                    ) / metre
                    let way: SIMD2<Double> = (foot.to - foot.from) / (long * metre),
                        out: SIMD2<Double> = foot.out / metre, u: SIMD3<Double> = p[1] - p[0],
                        w: SIMD3<Double> = p[2] - p[0]
                    for i in 0 ... 8 { for j in 0 ... (8 - i) {
                        let q: SIMD3<Double> = p[0] + u * (Double(i) / 8) + w * (Double(j) / 8),
                            e: SIMD2<Double> = (SIMD2(
                                q.x,
                                q.y
                            ) - foot.from) / metre
                        let along: Double = simd_dot(e, way), away: Double = -simd_dot(e, out)
                        guard along >= 0, along <= long, away >= LandCut.Back.begins,
                              away <= LandCut.far else { continue }
                        asked += 1
                        let more: Double = back.most(along, away, long) - q.z
                        if more > 0.04 {
                            let latitude: Double = atan(sinh(.pi * (1 - 2 * q.y))) * 180 / .pi
                            over.append(String(
                                format: "%.2f at %.6f, %.6f, %.2f of %.2f m along, %.2f behind",
                                more,
                                latitude,
                                q.x * 360 - 180,
                                along,
                                long,
                                away
                            ))
                        }
                    } }
                }
            }
        }
        print("tunnels: earth behind \(walls) walls, \(asked) places on their tops, \(over.count) lower than that")
        #expect(
            walls > 5000 && asked > 100_000 && over.isEmpty,
            "\(over.count) of \(asked), behind \(walls) walls: \(over.prefix(8))"
        )
    }

    /// Beside a gallery's open edge the land falls to what lies below, and the edge of that was ragged, up to 1.7 m outside of the pillars. It goes down along the gallery's edge now, as low as it is a little further out; under the gallery it is its floor.
    @Test func theLandEndsAlongAGallerysEdge() throws {
        let place = CLLocationCoordinate2D(latitude: 46.8004, longitude: 8.2006)
        let index = TunnelIndex(try #require(TunnelFile(try Self.file(
            [Front(lat: 46.9)],
            roofs: [Roof(
                lat: place.latitude,
                lon: place.longitude,
                corners: [[-5, -30, 5, -30, 0, 5, 6, 7], [-5, 0, 5, 0, 0, 5, 6, 7], [-7, 30, 3, 32, 0, 5, 6.5, 7]]
            )]
        ))))
        /// The open edge is the left one. The roof is part of the land, and its step stands now here and now there, at most outside of the edge, but in places up to 40 cm inside.
        func edge(_ y: Double) -> Double {
            y < 0 ? -5 : -5 - 2 * y / 30
        }
        let was = { (p: SIMD2<Double>) -> Double in
            let out = edge(p.y) - p.x,
                step = 0.65 + 1.05 * sin(p.y * 2.1); return abs(p.y) > 31 ? 0 : out > step + 0.3 ? -8 : out > step ? 6 -
                14 *
                (out - step) / 0.3 : p.x > 5 ? 9 : 6
        }
        let spots = try spots(index, round: place, was),
            land = { (x: Double, y: Double) in spots(x, y).map { Double($0.height) - 700 } ?? .nan }
        var short = 0
        for y in stride(from: -27.0, through: 27, by: 0.7) {
            // (the step between them is one straight wall, and has one light: a steep slope's)
            let step = try #require(spots(edge(y) - 0.12, y))
            #expect(abs(step.lean.x + 0.94) < 0.03 && abs(step.lean.y) < 0.1 && step.wall > 1.5, "\(step) at \(y)")
            for out in [0.45, 0.9, 1.4, 2, 2.4, 4] { #expect(
                abs(land(edge(y) - out, y) + 8) < 0.5,
                "\(land(edge(y) - out, y)) at \(out) m outside, \(y)"
            ) }
            // (and where the land falls away before the edge already it is the same wall)
            let inside = try #require(spots(edge(y) + 0.12, y))
            if Double(inside.height) - 700 < -1.5 { short += 1; #expect(
                abs(inside.lean.x + 0.94) < 0.03 && abs(inside.lean.y) < 0.1 && inside.wall > 1.5,
                "\(inside) before the edge at \(y)"
            ) }
            for out in [-0.9, -2, -6] { #expect(
                abs(land(edge(y) - out, y)) < 0.15,
                "\(land(edge(y) - out, y)) at \(-out) m inside, \(y)"
            ) }
        }
        #expect(short > 5, "\(short)")
        // A path along the edge stays, a metre lower than the floor and as wide as it is, where the file has one, and goes with the step where it has none; what is higher than it is as even there, and beside it the land falls as it did.
        let two = [[-5, -30, 5, -30, 0, 5, 6, 7, -1, .nan], [-5, 0, 5, 0, 0, 5, 6, 7], [-5, 30, 5, 30, 0, 5, 6, 7]],
            path = try self.land(
                TunnelIndex(try #require(TunnelFile(try Self.file(
                    [Front(lat: 46.9)],
                    roofs: [Roof(lat: place.latitude, lon: place.longitude, corners: two)]
                )))),
                round: place
            ) { p in
                let out = -5 - p.x
                return abs(p.y) > 31 ? 0 : out > 1.7 ? -8 : out > 0.3 + 0.2 * sin(p.y * 2.1) ? -1 : p.x > 5 ? 9 : 6
            }
        for y in stride(from: -26.0, through: 26, by: 0.9) where abs(y) > 3 {
            for out in [0.45, 0.8, 1.2] { #expect(
                abs(path(-5 - out, y) - (y < 0 ? -1 : -8)) < 0.35,
                "\(path(-5 - out, y)) at \(out) m outside, \(y)"
            ) }
            #expect(
                abs(path(-7.3, y) + 8) < 0.5 && abs(path(-4, y)) < 0.15,
                "\(path(-7.3, y)) and \(path(-4, y)) at \(y)"
            )
        }
        // It keeps that light as the tile goes over into the coarser one: at the step's head it was chance whether that or the way was found there.
        let key = LandGrid.key(18, place), fine = try sheet(index, key, round: place, was), over = try sheet(
            index,
            LandGrid.parent(key),
            round: place,
            was
        ), m = try #require(LandMesh(fine.blob)), r = LandGrid.rect(key), own = LocalFrame(place)
        let vertices = UnsafeMutablePointer<LandVertex>.allocate(capacity: fine.points)
        defer { vertices.deallocate() }
        _ = fine.write(to: vertices, above: over)
        var steps = 0, other: [String] = []
        for i in Set(m.triangles[..<m.drawn]) {
            let p = m.points[Int(i)], x = (r.west + Double(p.x & 0x7fff) / 32767 * r.width - own.x) / own.metre,
                y = (own.y - r.north - Double(p.y) / 32767 * r.height) / own.metre, above = vertices[Int(i)].leanAbove
            guard p.wall == 2, p.lean.x < -95, abs(y) < 27, x > edge(y) - 0.4, x < edge(y) + 0.05 else { continue }
            steps += 1
            if above.x > -90 { other.append("\(above) at \(x), \(y)") }
        }
        // (but for a few where the coarser one has the whole step a little further in)
        #expect(steps > 60 && other.count * 20 < steps, "\(steps), of them \(other)")
    }

    /// The same before the front's own wall, beside its opening. But the earth over another tube under that wall stays, or one would look into it; that over its own does not, which reaches out before a front whose way goes in very askew, and stood in the opening
    /// as a white wedge. And where a tile ends along the wall, right before it, both tiles have the same land.
    @Test func theLandBeforeAFrontKeepsWhatItCovers() throws {
        let level = 18, row = Int(LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2006)).y),
            edge = Double(row) / Double(1 << level) * 180 - 90, east = 1 / (111_320 * cos(46.8 * .pi / 180)),
            north = 1 / 111_190.0
        let askew = Front(
            lat: edge + 7 * north,
            lon: 8.2006,
            side: 14,
            wings: [],
            holes: [Hole(
                kind: 2,
                wide: 10,
                high: 5.6,
                earth: 20,
                tracks: [],
                before: SIMD3(-8.5, -5.3, 0),
                line: [SIMD3(0, 0, 0), SIMD3(2.5, 1.56, 0), SIMD3(17, 10.6, 0), SIMD3(30, 18.7, 0)]
            )]
        )
        for (before, isAskew) in [(7.0, false), (1, false), (7, true)] {
            let lat = edge + before * north, lower = Front(
                lat: lat - 10 * north,
                lon: 8.2006 + 7 * east,
                sea: 696,
                side: 3,
                wings: [],
                holes: [Hole(earth: 20)]
            )
            let index = TunnelIndex(try #require(TunnelFile(try Self.file(isAskew ? [askew] : [
                Front(lat: lat, lon: 8.2006, side: 12, wings: []),
                lower
            ])))), own = LocalFrame(index.file.fronts[0].place), column = Int(LandGrid.key(
                level,
                index.file.fronts[0].place
            ).x)
            var sheets: [TileKey: LandSheet] = [:]
            for y in [row - 1, row] { for x in -1 ... 1 {
                let key = TileKey(level, column + x, y), r = LandGrid.rect(key), c = index.changes(in: r, level: level)
                let data = LandTests.tile(160, low: 690, high: 730, normals: true) { x, y in 700 + 9 * max(
                    0,
                    min(1, 1 + (own.y - (r.south - y * r.height)) / own.metre / 1.8)
                ) }
                let blob = LandCut.apply(c.cuts, tubes: c.tubes, to: try LandMesh(QuantizedMesh(data), key).blob(), key)
                #expect(isWhole(try #require(LandMesh(blob))))
                sheets[key] = try #require(LandSheet(key, blob))
            } }
            /// How high it is so far east of the front's middle and before it.
            func land(_ x: Double, _ y: Double) -> Double {
                let at = SIMD2(own.x + x * own.metre, own.y - y * own.metre)
                return sheets.first { LandGrid.rect($0.key).holds(at.x, at.y) }?.value.spot(mercator: at.x, at.y)
                    .map { Double($0.height) } ?? .nan
            }
            for y in stride(from: -2.4, through: -0.1, by: 0.23) {
                if isAskew { for x in [-11.5, 6.5, 7.5, 8.5, 9.5, 11.5] { #expect(
                    abs(land(x, y) - 700) < 0.3,
                    "\(land(x, y)) at \(x), \(y), askew"
                ) }; continue }
                if before > 2.5 { for x in [-10.5, -8, -5, -3.6, 3.4] { #expect(
                    abs(land(x, y) - 700) < 0.3,
                    "\(land(x, y)) at \(x), \(y)"
                ) } }
                for x in [5.0, 7, 9] { #expect(land(x, y) > 701.9, "\(land(x, y)) at \(x), \(y)") }
            }
            let tile = LandGrid.rect(TileKey(level, column, row))
            for x in stride(from: tile.west, through: tile.east, by: tile.width / 200) {
                let (a, b) = (
                    try #require(sheets[TileKey(level, column, row)]?.spot(mercator: x, tile.south)).height,
                    try #require(sheets[TileKey(level, column, row - 1)]?.spot(mercator: x, tile.south)).height
                )
                #expect(abs(a - b) < 0.03, "\(a) and \(b) at \((x - own.x) / own.metre)")
            }
        }
    }

    /// Beside a way that goes in lower the land is as low as that, and the wall goes down as far, on that side only. And over a tube the wall ends above its ceiling.
    @Test func aWallGoesDownToTheLand() throws {
        func walls(_ others: Front...) throws
            -> (at: (ClosedRange<Double>) -> Double, side: (Double) -> Double, end: (Double) -> Double)
        {
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(wings: [])] + others)))),
                all = index.cells.keys.flatMap { triangles(
                    TunnelMesh(index, $0),
                    round: index.file.fronts[0].place
                ) }.filter { $0.v[0].tone == TunnelMesh.wall }
            func low(_ isIn: (SIMD3<Double>) -> Bool) -> Double {
                all.filter { $0.p.allSatisfy(isIn) }
                    .flatMap { $0.p.map(\.z) }.min() ?? .nan
            }
            let face = all.filter { $0.p.allSatisfy { abs($0.y) < 0.02 } }.flatMap(\.p)
            // (the front's wall itself, that at one place, and its ends, which are as thick as it is)
            return (
                { x in low { x.contains($0.x) && abs($0.y) < 0.02 } },
                { x in face.filter { abs($0.x - x) < 0.03 }.map(\.z).min() ?? .nan },
                { x in low { abs($0.x - x) < 0.03 && $0.y > -0.02 && $0.y < TunnelMouth.wall + 0.1 } }
            )
        }
        /// On both sides of its opening. Its ends go down as far as the wall does there: they hung down into a tube the wall itself ends above.
        func lows(_ others: Front) throws -> (left: Double, right: Double) {
            let w = try walls(others), out = (left: w.at(-6.05 ... -2.6), right: w.at(2.6 ... 6.05))
            #expect(
                abs(w.end(-6) - w.side(-6)) < 0.06 && abs(w.end(6) - w.side(6)) < 0.06,
                "\(w.end(-6)) and \(w.side(-6)), \(w.end(6)) and \(w.side(6))"
            )
            return out
        }
        let east = 1 / (111_320 * cos(46.8 * .pi / 180)), north = 1 / 111_190.0
        // Far away, beside it on the right 2 m lower, so much lower that it is another road's, and under it.
        let alone = try lows(Front(lat: 46.803)), beside = try lows(Front(
            lon: 8.2 + 10 * east,
            sea: 698,
            side: 3,
            wings: []
        )), deep = try lows(Front(lon: 8.2 + 10 * east, sea: 690, side: 3, wings: []))
        let under = try lows(Front(lat: 46.8 - 10 * north, lon: 8.2 + 4 * east, sea: 693.2, side: 3, wings: []))
        #expect(abs(alone.left - 698.4) < 0.06 && abs(alone.right - 698.4) < 0.06, "\(alone)")
        #expect(abs(beside.left - 698.4) < 0.06 && abs(beside.right - 696.4) < 0.06, "\(beside)")
        #expect(abs(deep.left - 698.4) < 0.06 && abs(deep.right - 698.4) < 0.06, "\(deep)")
        // (its ceiling is at 699.1, and 0.1 m higher ten metres in)
        #expect(abs(under.left - 698.4) < 0.06 && abs(under.right - 699.25) < 0.08, "\(under)")
        // Only as far as it is so: a tube is under the outer part of its right side, and beside that the wall goes down as elsewhere.
        let part = try walls(Front(lat: 46.8 - 10 * north, lon: 8.2 + 6.5 * east, sea: 693.2, side: 3, wings: []))
        #expect(
            abs(part.at(2.6 ... 3.75) - 698.4) < 0.06 && abs(part.at(3.65 ... 6.05) - 699.25) < 0.08 &&
                abs(part.end(6) - 699.25) < 0.08,
            "\(part.at(2.6 ... 3.75)), \(part.at(3.65 ... 6.05)), \(part.end(6))"
        )
        // Nor does that keep it up beside a lower way on the same side: that part goes down for it, and to its end, also what is further than 3 m from it: at the Langstrasse the land was still low there, and one saw the sky in a corner.
        let both = try walls(
            Front(lat: 46.8 - 10 * north, lon: 8.2 + 0.5 * east, sea: 693.2, side: 3, wings: []),
            Front(lon: 8.2 + 10 * east, sea: 698, side: 3, wings: [])
        )
        #expect(
            abs(both.at(2.6 ... 3.35) - 699.25) < 0.08 && abs(both.at(3.25 ... 3.65) - 698.4) < 0.06 &&
                abs(both.at(3.55 ... 6.05) - 696.4) < 0.06,
            "\(both.at(2.6 ... 3.35)), \(both.at(3.25 ... 3.65)), \(both.at(3.55 ... 6.05))"
        )
        #expect(abs(try walls(Front(lon: 8.2 + 11.5 * east, sea: 698, side: 3, wings: [])).side(3.6) - 696.4) < 0.06)
        // A crown that comes up to the floor does not lift it over that.
        let close = try walls(Front(lat: 46.8 - 10 * north, lon: 8.2 + 4 * east, sea: 694.2, side: 3, wings: []))
        #expect(abs(close.at(2.6 ... 6.05) - 699.9) < 0.06, "\(close.at(2.6 ... 6.05))")
        // Where the front ends at its opening's edge its end goes down as elsewhere, not to the arch only.
        let narrow = TunnelIndex(try #require(TunnelFile(try Self.file([Front(side: 2.7, wings: [])])))),
            ends = narrow.cells.keys.flatMap { triangles(
                TunnelMesh(narrow, $0),
                round: narrow.file.fronts[0].place
            ) }.filter { t in t.v[0].tone == TunnelMesh.wall && t.p.allSatisfy { abs($0.x - 2.7) < 0.03 } }
        #expect(abs((ends.flatMap { $0.p.map(\.z) }.min() ?? .nan) - 698.4) < 0.06)
        // The end of the floor in the opening goes a metre deeper than the wall beside it, since it stands further in, and over a tube it ends above that, there only: its right half lies over one, and what is left and right of that is as deep as elsewhere.
        func floors(_ others: Front...) throws -> (Double) -> Double {
            let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(wings: [])] + others)))),
                all = index.cells.keys.flatMap { triangles(
                    TunnelMesh(index, $0),
                    round: index.file.fronts[0].place
                ) }
                .filter { t in
                    t.v[0].tone & TunnelMesh.inside != 0 && t.v[0].high < 0 && t.p
                        .allSatisfy { abs($0.y - TunnelMesh.end) < 0.05 }
                }.map(\.p)
            return { x in (0 ..< 500).map { 700.02 - Double($0) * 0.02 }.last { hit(
                SIMD3(x, 0, $0),
                SIMD3(x, 3, $0),
                all
            ) != nil } ?? .nan }
        }
        let usual = try floors(), over = try floors(Front(
            lat: 46.8 - 10 * north,
            lon: 8.2 + 3.5 * east,
            sea: 693.2,
            side: 3,
            wings: []
        )), high = try floors(Front(lat: 46.8 - 10 * north, lon: 8.2 + 3.5 * east, sea: 694.2, side: 3, wings: [])),
        side = try floors(Front(
            lat: 46.8 - 10 * north,
            lon: 8.2 + 7 * east,
            sea: 693.2,
            side: 3,
            wings: []
        ))
        for x in [-2.5, -1, 0.4, 1.2, 2.5] {
            #expect(abs(usual(x) - 697.4) < 0.08 && abs(side(x) - 697.4) < 0.08, "\(usual(x)) and \(side(x)) at \(x)")
            #expect(
                abs(over(x) - (x < 0.7 ? 697.4 : 699.25)) < 0.1 && abs(high(x) - (x < 0.7 ? 697.4 : 699.9)) < 0.1,
                "\(over(x)) and \(high(x)) at \(x)"
            )
        }
        // A wall beside the way in that crosses a tube is up only over that.
        let way = Front(wings: [[4, -0.5, 4, -14, 7, 2]]), index = TunnelIndex(try #require(TunnelFile(try Self.file([
            way,
            Front(lat: 46.8 - 8 * north, lon: 8.2 + 10 * east, sea: 693, turn: 90, side: 3, wings: [], holes: [Hole(
                before: SIMD3(8, 0, 0),
                line: [SIMD3(0, 0, 0), SIMD3(-20, 0, 0.2), SIMD3(-36, 0, 0.4)]
            )])
        ]))))
        let wing = index.cells.keys.flatMap { triangles(TunnelMesh(index, $0), round: index.file.fronts[0].place) }
            .filter { t in
                t.v[0].tone == TunnelMesh.wall && t.p.allSatisfy { abs($0.x - 4) < 0.03 && $0.y < -0.4 && $0.y > -14.1 }
            }
        func foot(_ y: ClosedRange<Double>) -> Double {
            wing.filter { $0.p.allSatisfy { y.contains($0.y) } }
                .flatMap { $0.p.map(\.z) }.min() ?? .nan
        }
        #expect(
            abs(foot(-5.25 ... -0.4) - 698.4) < 0.1 && foot(-10.85 ... -5.15) > 698.9 &&
                abs(foot(-14.1 ... -10.75) - 698.4) < 0.1,
            "\(foot(-5.25 ... -0.4)), \(foot(-10.85 ... -5.15)), \(foot(-14.1 ... -10.75))"
        )
    }

    /// Whether a place is beside a line's pieces by less than so much, from so many metres along the first on; and how high the line is there.
    private func over(_ p: SIMD2<Double>, _ line: [SIMD3<Double>], _ half: Double, from: Double = 0) -> Double? {
        for i in line.indices.dropLast() {
            let a = line[i], b = line[i + 1], d = SIMD2<Double>(b.x - a.x, b.y - a.y), long = simd_length(d),
                v = SIMD2<Double>(
                    p.x - a.x,
                    p.y - a.y
                )
            let s: Double = simd_dot(v, d) / long, x: Double = abs(v.x * d.y - v.y * d.x) / long
            if s > (i == 0 ? from : 0), s < long, x < half { return a.z + (b.z - a.z) * s / long }
        }
        return nil
    }

    /// The land goes over the way in to a front. Where another tunnel ends right before it, or lies beside it, that took the land off the other one's tube: 141 did.
    @Test func noWayInGoesThroughAnothersTube() throws {
        let file = try #require(Self.whole).file, cell = 0.001
        func key(_ p: CLLocationCoordinate2D) -> SIMD2<Int> {
            SIMD2(
                Int((p.longitude / cell).rounded(.down)),
                Int((p.latitude / cell).rounded(.down))
            )
        }
        let near: [SIMD2<Int>: [Int]] = Dictionary(grouping: file.fronts.indices) { key(file.fronts[$0].place) }
        var ways = 0, wrong: [String] = []
        for (n, f) in file.fronts.enumerated() {
            let own = LocalFrame(f.place), k = key(f.place)
            var tubes: [(line: [SIMD3<Double>], half: Double, high: Double)] = []
            for x in -1 ... 1 { for y in -1 ... 1 { for i in near[k &+ SIMD2(x, y)] ?? [] where i != n {
                let o = file.fronts[i], at = own.metres(o.place), up = o.sea - f.sea
                guard simd_length(at) < 62 else { continue }
                for g in file.holes[o.holes] { tubes.append((
                    file.points[g.line].map { SIMD3($0.x + at.x, $0.y + at.y, $0.z + up) },
                    g.wide / 2 - 0.3,
                    g.high - 0.5
                )) }
            } } }
            for h in file.holes[f.holes] {
                let a = file.points[h.line.lowerBound], way = h.before - a, long = simd_length(SIMD2(way.x, way.y))
                guard long > 0.5 else { continue }
                ways += 1
                let across = SIMD2<Double>(way.y, -way.x) / long, half = max(0.3, h.wide / 2 - 0.6)
                var isCut = false
                for t in stride(from: 0.4, to: long, by: 0.5) { for v in [-half, 0, half] {
                    let p = a + way * (t / long), q = SIMD2<Double>(p.x, p.y) + across * v
                    for b in tubes { if let floor = over(q, b.line, b.half, from: 0.5),
                                        p.z < floor + b.high { isCut = true }
                    }
                } }
                if isCut { wrong.append(String(format: "%.5f,%.5f", f.place.latitude, f.place.longitude)) }
            }
        }
        #expect(ways > 6000 && wrong.isEmpty, "\(ways) ways in, wrong \(wrong.count): \(wrong.prefix(5))")
    }

    /// The survey's line for one direction of a divided road is the left edge of that carriageway: where two lay three metres apart one opening of 13 m stood in the middle of both.
    @Test func aMotorwayHasTwoTubes() throws {
        let file = try #require(Self.whole).file
        // One front for both (in the Vallée de Tavannes and the Knonaueramt), and one 30 m behind the other (at Saint-Maurice).
        for (lat, lon) in [(47.23058, 7.27570), (47.28129, 8.42663), (46.20950, 7.00987)] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            var some: [(at: SIMD2<Double>, way: SIMD2<Double>, wide: Double)] = []
            for f in file.fronts
                where simd_length(at.metres(f.place)) < 40
            { for h in file.holes[f.holes] where h.way == .motorway {
                let p = file.points[h.line.lowerBound], way = try #require(TunnelMouth(file, f, h)).way
                some.append((at.metres(f.place) + SIMD2(p.x, p.y), way, h.wide))
            } }
            #expect(
                some.count == 2 && some.allSatisfy { $0.wide > 9.5 && $0.wide < 10.1 },
                "\(lat), \(lon): \(some.map(\.wide))"
            )
            guard some.count == 2 else { continue }
            let off = some[1].at - some[0].at, way = some[0].way, aside = abs(off.x * way.y - off.y * way.x)
            #expect(aside > 10.3 && aside < 14, "\(lat), \(lon): \(aside) m apart")
        }
    }

    /// Where a way goes off from the road in a gallery into the mountain, the step in the land that was taken for its front's was the edge of the roof: a wall stood along the gallery's open side (at the Axenstrasse, 21 m long).
    @Test func noFrontStandsAlongAGallery() throws {
        let file = try #require(Self.whole).file
        for r in file.roofs {
            let at = LocalFrame(r.place), some = Array(file.corners[r.corners])
            for f in file.fronts
                where abs(f.place.latitude - r.place.latitude) < 0.002 && abs(f.place.longitude - r.place.longitude) <
                0.003
            {
                let p = at.metres(f.place)
                func local(_ q: SIMD2<Double>) -> SIMD2<Double> {
                    SIMD2(
                        simd_dot(q - p, f.right),
                        simd_dot(q - p, f.inward)
                    )
                }
                var long = 0.0
                for (a, b) in zip(some, some.dropFirst()) where abs(r.sea + (a.floor + b.floor) / 2 - f.sea) < 2.5 {
                    for side in [r.isOpenLeft ? (a.left, b.left) : nil, r.isOpenRight ? (a.right, b.right) : nil]
                        .compactMap(\.self)
                    {
                        let u = local(side.0), v = local(side.1), middle = (u.y + v.y) / 2
                        guard abs(v.y - u.y) < 0.6 * abs(v.x - u.x), middle > -2, middle < 5 else { continue }
                        long += max(0, min(max(u.x, v.x), f.rightEnd) - max(min(u.x, v.x), -f.left))
                    }
                }
                #expect(long < 0.7 * (f.left + f.rightEnd), "\(f.place): \(long) m")
            }
        }
    }

    /// But the Gotthard's road tunnel is one tube for both, and has one wide mouth at Göschenen; so has the Vedeggio–Cassarate.
    @Test func oneTubeForBothHasOneMouth() throws {
        let file = try #require(Self.whole).file
        for (lat, lon) in [(46.67170, 8.59246), (46.03061, 8.96684)] {
            let at = LocalFrame(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            let some: [Double] = file.fronts.filter { simd_length(at.metres($0.place)) < 12 }
                .flatMap { f in file.holes[f.holes].map(\.wide) }
            #expect(some.count == 1 && some[0] > 15 && some[0] < 20.5, "\(lat), \(lon): \(some)")
        }
    }

    /// For the same reason the outer edge of a motorway's gallery was found only here and there: at Wassen the A2's was in pieces, with holes in the roof between them.
    @Test func aMotorwaysGalleryIsWhole() throws {
        let file = try #require(Self.whole).file, at = LocalFrame(CLLocationCoordinate2D(
            latitude: 46.71645,
            longitude: 8.61389
        ))
        let places = [
            CLLocationCoordinate2D(latitude: 46.71780, longitude: 8.61509),
            CLLocationCoordinate2D(latitude: 46.71645, longitude: 8.61389),
            CLLocationCoordinate2D(latitude: 46.71526, longitude: 8.61313)
        ]
        let line = places.map { p in let m = at.metres(p); return SIMD3(m.x, m.y, 0) }
        var roofs: [[SIMD3<Double>]] = []
        for r in file.roofs where r.way == .motorway {
            let o = at.metres(r.place)
            if simd_length(o) < 500 { roofs.append(file.corners[r.corners].map { SIMD3(
                o.x + $0.middle.x,
                o.y + $0.middle.y,
                0
            ) }) }
        }
        for i in line.indices.dropLast() { for t in stride(from: 0.02, through: 0.98, by: 0.04) {
            let p = line[i] + (line[i + 1] - line[i]) * t
            #expect(roofs.contains { over(SIMD2(p.x, p.y), $0, 11) != nil }, "\(p)")
        } }
        // And no wall across it.
        #expect(!file.fronts.contains { over(at.metres($0.place), line, 12) != nil })
    }

    /// Between the road and the paths beside it at Zürich's Langstrasse the walls of the paths ended above the road's: one saw the sky under them. And under the end of their floors.
    @Test func underTheWallsOfTheLangstrasseIsNoSky() throws {
        let index = try #require(Self.whole), place = CLLocationCoordinate2D(latitude: 47.38073, longitude: 8.52840),
            f = index.file.fronts
        let near = f.indices.filter { simd_length(LocalFrame(place).metres(f[$0].place)) < 14 },
            road = try #require(near.min { f[$0].sea < f[$1].sea }),
            square = try #require(index.cells.first { $0.value.fronts.contains(Int32(road)) }?.key)
        #expect(near.count == 3)
        let whole = triangles(TunnelMesh(index, square), round: f[road].place),
            all = whole.filter { $0.v[0].tone == TunnelMesh.wall },
            ends = whole.filter { $0.v[0].tone & TunnelMesh.inside != 0 && $0.v[0].high < 0 }
        for i in near where i != road {
            let at = LocalFrame(f[road].place).metres(f[i].place), isRight = simd_dot(at, f[road].right) > 0,
                end = isRight ? -f[i].left : f[i].rightEnd
            // (at the end of its wall that is beside the road)
            let some = all.filter { t in t.p.allSatisfy { p in let q = SIMD2(p.x, p.y) - at; return abs(simd_dot(
                q,
                f[i].inward
            )) < 0.03 && abs(simd_dot(q, f[i].right) - end) < 1.4 } }
            let low = try #require(some.flatMap { $0.p.map(\.z) }.min())
            #expect(low < f[road].sea - 1.5, "down to \(low - f[road].sea) over the road")
            let foot = try #require(ends.filter { t in
                t.p.allSatisfy { simd_distance(SIMD2($0.x, $0.y), at) < 4 }
            }.flatMap { $0.p.map(\.z) }.min())
            #expect(foot < f[road].sea - 1.5, "the floor down to \(foot - f[road].sea) over the road")
        }
    }

    /// A tube's lining looks inwards all over: from outside it is not drawn (`TunnelShader`).
    @Test func theLiningLooksInwards() throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([
            Front(),
            Front(lon: 8.2005, holes: [Hole(kind: 3, wide: 9, high: 4.6)]),
            Front(
                lon: 8.201,
                holes: [Hole(
                    kind: 3 | 8,
                    wide: 12,
                    high: 6,
                    line: [SIMD3(0, 0, 0), SIMD3(-12, 18, 0), SIMD3(-26, 36, 0.4)]
                )]
            )
        ])))), key = BridgeIndex.key(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2), TunnelIndex.level)
        let m = TunnelMesh(index, key), axes: [[SIMD3<Double>]] = index.file.fronts.map { f in
            let own = LocalFrame(f.place), h = index.file.holes[f.holes.lowerBound]
            return index.file.points[h.line].map { SIMD3(
                (own.x - m.frame.x) / m.frame.metre + $0.x,
                (m.frame.y - own.y) / m.frame.metre + $0.y,
                f.sea + $0.z + h.high / 2
            ) }
        }
        /// How far the nearest tube's middle is, and how it goes there.
        func axis(_ p: SIMD3<Double>) -> (away: Double, way: SIMD3<Double>) {
            axes.flatMap { line in zip(line, line.dropFirst()).map { a, b in let d = b - a, t = max(
                0,
                min(1, simd_dot(p - a, d) / simd_length_squared(d))
            ); return (simd_distance(p, a + d * t), simd_normalize(d)) } }.min { $0.0 < $1.0 } ?? (.infinity, .zero)
        }
        /// (The dark end looks along the tube, back to the front.)
        func isInwards(_ p: SIMD3<Double>, _ n: SIMD3<Double>) -> Bool {
            let (away, way) = axis(p), along = simd_dot(n, way)
            return abs(along) > 0.8 ? along < 0 : axis(p + n * 0.3).away < away
        }
        var some = 0
        for v in m.vertices where v.tone == TunnelMesh.lining | TunnelMesh.inside {
            let p = SIMD3(Double(v.x), Double(v.y), Double(v.z)) * m.step + SIMD3(0, 0, m.base), n = SIMD3(
                Double(v.nx),
                Double(v.ny),
                Double(v.nz)
            ) / 127
            #expect(isInwards(p, n), "\(p): \(n)")
            some += 1
        }
        #expect(some > 100)
        // Each flat piece of it knows where it looks itself, however askew the front is: whether it is drawn hangs on that, and one that was wrong was a hole in the wall.
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let v = (0 ..< 3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.tone == TunnelMesh.lining | TunnelMesh.inside }) else { continue }
            let p = v.map { SIMD3(Double($0.x), Double($0.y), Double($0.z)) * m.step + SIMD3(0, 0, m.base) },
                n = simd_normalize(simd_cross(
                    p[1] - p[0],
                    p[2] - p[0]
                ))
            for (v, p) in zip(v, p) {
                let own = simd_normalize(v.face)
                // (corners are known to 5 cm: 8° on the smallest pieces)
                #expect(abs(simd_dot(own, n)) > 0.99 && isInwards(p, own), "\(p): \(own), \(n)")
            }
        }
    }

    /// Land over a tube has the light of the slope it lies in; where the front's own wall was, that of what is there now.
    @Test func movedLandKeepsItsLight() throws {
        let frame = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), square = [
            SIMD2(0.0, 0),
            SIMD2(10, 0),
            SIMD2(10, 10),
            SIMD2(0, 10)
        ]
        func lean(_ was: SIMD2<Double>, _ keeps: Double,
                  _ slope: SIMD2<Double> = .zero) throws -> SIMD2<Double>
        {
            try #require(LandCut(
                most: nil,
                least: 700,
                frame,
                square,
                slope: slope,
                keeps: keeps
            )).lean(was)
        }
        let level = try lean(SIMD2(0.3, 0.2), 0), kept = try lean(SIMD2(0.3, 0.2), 0.6), under = try lean(
            SIMD2(0.9, 0),
            0.15
        ), over = try lean(SIMD2(0.9, 0), 0.6)
        #expect(level == .zero && kept == SIMD2(0.3, 0.2))
        #expect(simd_length(under) < 0.03 && simd_length(over) < 0.41)
        // (a way in that climbs to the north looks to the south)
        let climbs = try lean(.zero, 0, SIMD2(0, 0.1)), same = try lean(SIMD2(0, -0.1), 0.15, SIMD2(0, 0.1))
        #expect(simd_distance(climbs, SIMD2(0, -0.0995)) < 1e-3 && simd_distance(same, SIMD2(0, -0.1)) < 1e-9)
        // (a way in begins as light as the land before it, or its edge was seen, and has its own light at the front)
        let way = try #require(LandCut(
            most: 700,
            least: nil,
            frame,
            square,
            keeps: 0.15,
            fades: (SIMD2(5, 0), SIMD2(5, 2.5))
        ))
        let along = [-1.0, 0, 0.5, 1, 1.5, 2, 2.5, 9].map { y in simd_length(way.lean(
            SIMD2(0.37, 0),
            SIMD2(frame.x + 3 * frame.metre, frame.y - y * frame.metre)
        )) }
        #expect(
            abs(along[1] - 0.37) < 1e-6 && along[0] == along[1] && zip(along, along.dropFirst())
                .allSatisfy { $0 >= $1 && $0 - $1 < 0.11 } && along[6] < 0.07 && along[7] == along[6],
            "\(along)"
        )
    }

    /// From above and behind nothing dark is seen where a tube's crown is higher than the land.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aTubeIsNotSeenThroughTheLand() async throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front()])))),
            folder = FileManager.default.temporaryDirectory.appending(path: "tunnel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // (the land behind the front lies 20 cm lower than the tube is high: more than that the app's own is never, `TunnelIndex.changes`)
        let feed = TileFeed(
            folder: folder,
            fetch: { url in
                url.path.hasSuffix(".terrain") ? (await Self.land(url) { $0.y < 0.4 ? 700 : 705.7 }, 200) : (
                    Data(),
                    url.path.hasSuffix(".json") ? 200 : 404
                )
            }
        )
        let part = TunnelPart { index }, land = LandPart()
        let p = try #require(await WorldPicture(feed: feed) { r in r.add(land); r.add(part) })
        p.renderer.context.isSeen = true
        /// How many places in the picture's middle are as dark as a tube's inside.
        func dark(_ bearing: Double) async throws -> Int {
            let camera = p.camera(46.80006, 8.2, 18.6, 60, bearing)
            let isThere = await p.rest(camera, within: 60) { part.numbers.drawn == 1 && land.isThere }
            #expect(isThere)
            // (until it is there for good)
            for _ in 0 ..< 40 { await p.draw(camera); try await Task.sleep(for: .milliseconds(20)) }
            let some = (0 ..< 140).flatMap { i in (0 ..< 160).map { j in CGPoint(x: 60 + 2 * i, y: 200 + 3 * j) } }
            return p.colours(some).count { simd_reduce_max($0) < 0.5 }
        }
        let (behind, before) = (try await dark(180), try await dark(0))
        #expect(behind == 0 && before > 5, "\(behind) dark places from behind, \(before) from before it")
    }

    /// The part builds, draws a square once it is made, in one call, and gives its memory back.
    /// The tile of an address, as high as metres round (46.8, 8.2) say; the finest there with a point every metre.
    @MainActor static func land(_ url: URL, _ height: @Sendable (SIMD2<Double>) -> Double) -> Data {
        let k = url.path.split(separator: "/").suffix(3).map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let r = LandGrid.rect(TileKey(k[0], k[1], k[2])), own = LocalFrame(CLLocationCoordinate2D(
            latitude: 46.8,
            longitude: 8.2
        ))
        let beside = SIMD2(max(0, r.west - own.x, own.x - r.east), max(0, r.north - own.y, own.y - r.south)) / own.metre
        return LandTests
            .tile(k[0] > 16 && simd_length(beside) < 30 ? 64 : 4, low: 690, high: 710) { x, y in height(SIMD2(
                r.west + x * r.width - own.x,
                own.y - (r.south - y * r.height)
            ) / own.metre) }
    }
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aMouthIsDrawn() async throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front()])))),
            folder = FileManager.default.temporaryDirectory.appending(path: "tunnel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let level = LandTests.tile(4, low: 690, high: 710) { _, _ in 700 }
        let feed = TileFeed(
            folder: folder,
            fetch: { url in url.path.hasSuffix(".terrain") ? (level, 200) : (
                Data(),
                url.path.hasSuffix(".json") ? 200 : 404
            ) }
        )
        let part = TunnelPart { index }, land = LandPart()
        let p = try #require(await WorldPicture(feed: feed) { r in r.add(land); r.add(part) })
        p.renderer.context.isSeen = true
        let camera = p.camera(46.8, 8.2, 18.6, 60)
        _ = await p.rest(camera, within: 60) { part.numbers.drawn == 1 && land.isThere }
        #expect(part.numbers.drawn == 1 && part.numbers.triangles > 60 && part.numbers.triangles < 220)
        await p.draw(camera)
        part.shrink()
        #expect(part.numbers.squares == 1, "what is in the picture stays")
        await p.draw(p.camera(47.4, 9.4, 18, 60))
        part.shrink()
        #expect(part.numbers.bytes == 0)
    }

    /// A gallery is drawn where no tunnel's front is far and wide. And without room for it nothing is made again and again: what is made waits, and comes once there is room.
    /// To and fro over the border of what is far away nothing comes and goes: a square comes some way before the place where it goes.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func nothingFlickersOnTheBorder() async throws {
        #expect(!TunnelPart.isWithin(4200, 4500, was: false) && TunnelPart.isWithin(4200, 4500, was: true) && TunnelPart
            .isWithin(
                4000,
                4500,
                was: false
            ) && !TunnelPart.isWithin(4600, 4500, was: true))
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front()])))),
            folder = FileManager.default.temporaryDirectory.appending(path: "tunnel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let part = TunnelPart { index }, p = try #require(await WorldPicture(feed: TileFeed(
            folder: folder,
            fetch: { _ in (Data(), 404) }
        )) { r in r.add(LandPart()); r.add(part) })
        p.renderer.context.isSeen = true
        // (the camera looks north, over the southern edge of the front's square: so many metres before that is the picture's middle)
        let square = GroundPages.rect(try #require(index.cells.keys.first)),
            edge = atan(sinh(.pi * (1 - 2 * square.south))) * 180 / .pi
        func isThere(_ away: Double) -> Bool {
            p.prepare(p.camera(edge - away / 111_200, 8.2, 14, 60)); return part
                .numbers.squares == 1
        }
        #expect(isThere(-1000), "near")
        let steps = Array(stride(from: -1000.0, through: 2000, by: 50)),
            gone = try #require(steps.first { !isThere($0) }),
            back = try #require(steps.reversed().first { isThere($0) })
        #expect(gone - back > 300, "goes \(gone) m before the edge, comes \(back) m before it")
        // And round each of the two places it stays as it is.
        var changes = 0, last = isThere(back)
        for i in 0 ..<
            40 { let now = isThere(back + (i % 2 == 0 ? 60 : -60)); if now != last { changes += 1 }; last = now }
        #expect(last && changes == 0, "\(changes) changes where it comes")
        _ = isThere(gone)
        last = isThere(gone)
        for i in 0 ..<
            40 { let now = isThere(gone + (i % 2 == 0 ? 60 : -60)); if now != last { changes += 1 }; last = now }
        #expect(!last && changes == 0, "\(changes) changes where it goes")
    }
    /// The tunnels' part is built after the first picture, and may take its time: until its front stands there in full no tile is open for it. The app's own land is, at a front of its own.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theLandWaitsForTheFront() async throws {
        let index = try #require(TunnelIndex.app), all = index.file.fronts.map { Self.number(0, index.file, $0) },
            n = all.indices.min { all[$0] < all[$1] }!, f = index.file.fronts[n],
            folder = FileManager.default.temporaryDirectory.appending(path: "tunnel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let level = LandTests.tile(4, low: Float(f.sea - 10), high: Float(f.sea + 10)) { _, _ in f.sea }
        let feed = TileFeed(
            folder: folder,
            fetch: { url in url.path.hasSuffix(".terrain") ? (level, 200) : (
                Data(),
                url.path.hasSuffix(".json") ? 200 : 404
            ) }
        )
        let part = TunnelPart { index }, land = LandPart(), tile = LandGrid.key(17, f.place)
        let p = try #require(await WorldPicture(feed: feed) { r in r.add(land); r.add(part) })
        p.renderer.context.isSeen = true
        let camera = p.camera(f.place.latitude, f.place.longitude, 18.6, 45)
        #expect(!part.isOpen(tile), "nothing is made yet")
        // (frame by frame: it opens in the one in which the front has come in, and no earlier)
        var states: [Bool] = []
        _ = await p
            .rest(camera, within: 60) {
                states.append(part.isOpen(tile)); return states.last! && land.store.slots[tile] != nil
            }
        #expect(states.last == true && states.first == false && part.numbers.drawn > 0, "\(states.count) frames")
        #expect(
            part.isOpen(LandGrid.key(17, CLLocationCoordinate2D(latitude: 46.9, longitude: 7.9))),
            "there is no front"
        )
        // And it closes when the front goes.
        await p.draw(p.camera(47.4, 9.4, 18, 60))
        part.shrink()
        #expect(!part.isOpen(tile))
    }
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aGalleryAloneWaitsForRoomAndIsDrawn() async throws {
        let index = TunnelIndex(try #require(TunnelFile(try Self.file([Front(lat: 46.9)], roofs: [Roof(sea: 120)])))),
            folder = FileManager.default.temporaryDirectory.appending(path: "tunnel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let level = LandTests.tile(4, low: 110, high: 130) { _, _ in 120 }
        let feed = TileFeed(
            folder: folder,
            fetch: { url in url.path.hasSuffix(".terrain") ? (level, 200) : (
                Data(),
                url.path.hasSuffix(".json") ? 200 : 404
            ) }
        )
        let part = TunnelPart { index }, land = LandPart()
        let p = try #require(await WorldPicture(feed: feed) { r in r.add(land); r.add(part) })
        p.renderer.context.isSeen = true
        let arena = p.renderer.context.gpu.arena, room = arena.limit, far = p.camera(46.8, 8.2, 16, 60),
            camera = p.camera(
                46.8,
                8.2,
                18.6,
                60
            )
        // (without room there is no land either, and the camera stands on the sea: so it is a low gallery, seen from some way off)
        arena.limit = 0
        _ = await p.rest(far, within: 30) { part.made > 0 }
        for _ in 0 ..< 40 { await p.draw(far); try await Task.sleep(for: .milliseconds(20)) }
        #expect(part.made == 1 && part.numbers.drawn == 0 && part.numbers.bytes == 0, "made \(part.made) times")
        let tile = LandGrid.key(17, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
        #expect(!part.isOpen(tile), "the land is closed while the gallery has no room")
        arena.limit = room
        _ = await p.rest(camera, within: 60) { part.numbers.drawn == 1 && land.isThere }
        #expect(
            part.numbers.drawn == 1 && part.numbers.triangles > 20 && part.made == 1,
            "\(part.numbers), made \(part.made) times"
        )
        _ = await p.rest(camera, within: 30) { part.isOpen(tile) }
        #expect(part.isOpen(tile), "and open once it is there")
    }

    /// `TUNNEL_LOOK`: "name light|dark latitude,longitude,zoom,pitch,bearing", one after a semicolon: the real places, as the app draws them, into the folder `TUNNEL_SHOTS`.
    @MainActor @Test func pictures() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let list = environment["TUNNEL_LOOK"], let folder = environment["TUNNEL_SHOTS"] else { return }
        let resources = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources")
        GroundDrawing.folder = resources.appending(path: "Data/Map")
        let feed = TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-tunnels/world")), part = TunnelPart()
        let p = try #require(await WorldPicture(size: CGSize(width: 402, height: 560), scale: 2, feed: feed) { r in
            r.add(LandPart()); r
                .add(LandmarkPart { try? Data(contentsOf: resources.appending(path: "Landmarks/\($0)")) })
            r
                .add(BridgePart {
                    (try? Data(contentsOf: resources.appending(path: "Data/Map/bridges.bin")))
                        .flatMap { BridgeFile($0) }
                }); r.add(part); r.add(BuildingPart()); r.add(TreePart())
        })
        for t in p.renderer.troubles { print("TROUBLE \(t.prefix(1500))") }
        for row in list.split(separator: ";") {
            let w = row.split(separator: " ").map(String.init), n = w[2].split(separator: ",").compactMap { Double($0) }
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let camera = p.camera(n[0], n[1], n[2], n[3], n[4]), began = Date()
            // (done once nothing more has come for a while)
            var quiet = 0, last = -1, gpu: [Double] = []
            while quiet < 30, Date().timeIntervalSince(began) < 150 {
                gpu.append(await p.draw(camera).gpu)
                try await Task.sleep(for: .milliseconds(60))
                let c = feed.counts, now = c.disk + c.network + c.empty + part.numbers.drawn
                quiet = now == last && p.renderer.context.ground?.isThere == true && !feed.isBusy ? quiet + 1 : 0
                last = now
            }
            p.write("\(folder)/\(w[0]).png")
            print(
                "LOOK \(w[0]) \(part.numbers) gpu \(gpu.suffix(20).min() ?? 0) \(feed.counts) \(Int(Date().timeIntervalSince(began))) s"
            )
        }
    }
}

private extension LocalFrame {
    /// Metres from a frame's middle to a square.
    static func away(_ k: TileKey, _ at: LocalFrame) -> Double {
        let r = GroundPages.rect(k), dx = max(0, max(r.west - at.x, at.x - r.east)) / at.metre, dy = max(
            0,
            max(r.north - at.y, at.y - r.south)
        ) / at.metre
        return hypot(dx, dy)
    }
}
