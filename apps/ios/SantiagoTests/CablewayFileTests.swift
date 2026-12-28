// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

nonisolated extension CablewayFile {
    /// All of Switzerland, read once for all tests.
    static let whole = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/cableways.bin"))
        .flatMap { CablewayFile($0) }
}

/// The cableways in the app: the file itself, and that a damaged one is none.
struct CablewayFileTests {
    private static func at(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: lat,
            longitude: lon
        )
    }

    @Test func allOfSwitzerlandIsThere() throws {
        let f = try #require(CablewayFile.whole)
        let n = Dictionary(grouping: f.lines, by: \.kind).mapValues(\.count)
        #expect(
            (n[.tram] ?? 0) > 200 && (n[.gondola] ?? 0) > 120 && (n[.chair] ?? 0) > 300 && (n[.drag] ?? 0) > 600 &&
                (n[.goods] ?? 0) > 900,
            "\(n)"
        )
        #expect(Set(f.lines.map(\.id)).count == f.lines.count)
        #expect(f.lines.reduce(0) { $0 + $1.spots.count } == f.spots.count && f.lines.last?.spots.upperBound == f.spots
            .count)
        for l in f.lines {
            let s = f.spots[l.spots]
            #expect(
                s.first!.kind == .station && s.last!.kind == .station && s.last!.sag == 0 && s.last!.rope >= s.first!
                    .rope - 100,
                "\(l.name)"
            )
            // (a support is no taller than the tallest there is, and what hangs on the rope clears the land at it)
            for p in s where p.kind.isMast { #expect(
                (100 ... 12_000).contains(p.rope - p.point.z),
                "\(l.name): \(p.rope - p.point.z)"
            ) }
        }
    }

    /// Masts stand about square to the rope: uphill the foot is towards the upper station and on higher land, and where nothing leans it is right below.
    @Test func mastsLeanWithTheRope() throws {
        let f = try #require(CablewayFile.whole)
        for s in f.spots where s.lean == 0 { #expect(s.foot == s.point.z) }
        for s in f.spots where !s.kind.isMast { #expect(s.lean == 0) }
        let some = f.lines.filter { $0.kind == .chair || $0.kind == .gondola }
            .flatMap { l in l.spots.dropFirst().dropLast().filter { f.spots[$0].kind.isMast } }
        #expect(some.count > 4_000 && some.count(where: { f.spots[$0].lean >= 0 }) > some.count * 9 / 10)
        #expect(some.allSatisfy { abs(f.spots[$0].lean) < abs(f.spots[$0].rope - f.spots[$0].foot) + 100 })
        #expect(some.count(where: { f.spots[$0].foot >= f.spots[$0].point.z }) > some.count * 8 / 10)
    }

    /// The parabola between two spots: through both, and lowest where a rope is.
    @Test func theRopeHangs() {
        let a = CablewayFile.Spot(point: .init(0, 0, 0), rope: 100_000, kind: .tube, sag: 2_000), b = CablewayFile.Spot(
            point: .init(0, 0, 0),
            rope: 120_000,
            kind: .tube,
            sag: 0
        )
        #expect(CablewayFile.rope(a, b, at: 0) == 1000 && CablewayFile.rope(a, b, at: 1) == 1200 && CablewayFile.rope(
            a,
            b,
            at: 0.5
        ) == 1080)
    }

    /// Some spots as `cableway_file.read` has them, in the units of the file: on lines with a bend to either side, a mast that leans, a halt in the middle, a drag lift and a ropeway for goods.
    @Test(arguments: [
        (0x8848cc24, 28, [4_616_701, 23_422_635, 16_217, 16_306, 0, 1, 0, 16_217]),
        (0x7c38d503, 5, [4_478_760, 23_269_898, 15_728, 15_808, 5, 15, 0, 15_728]),
        (0x71d552bb, 3, [3_862_431, 23_002_514, 18_191, 18_259, 0, 0, 0, 18_191]),
        (0xae909bb1, 17, [3_989_802, 23_310_681, 16_074, 16_286, 0, 2, 0, 16_074]),
        (0xad6597c1, 1, [4_666_015, 23_626_121, 18_975, 19_660, 2, 60, 179, 19_102]),
        (0xacaf056c, 2, [4_007_519, 23_309_756, 10_022, 10_488, 2, 443, -39, 10_023]),
        (0xc75b7aab, 3, [3_051_826, 23_225_342, 12_156, 12_218, 1, 0, 0, 12_156]),
        (0x9f356eac, 1, [3_593_185, 23_195_799, 17_097, 17_205, 1, 17, 0, 17_097])
    ] as [(Int, Int, [Int])])
    func aSpotIsWhereTheScriptPutIt(_ id: Int, _ at: Int, _ units: [Int]) throws {
        let f = try #require(CablewayFile.whole), l = try #require(f.lines.first { $0.id == UInt32(id) }),
            s = f.spots[l.spots.lowerBound + at]
        #expect(
            [Int(s.point.x) / 8, Int(s.point.y) / 8, Int(s.point.z) / 10, Int(s.rope) / 10, Int(s.kind.rawValue),
             Int(s.sag) / 10, Int(s.lean) / 10, Int(s.foot) / 10] == units,
            "\(l.name)"
        )
    }

    @Test func aLineHasItsFacts() throws {
        let f = try #require(CablewayFile.whole), l = try #require(f.lines.first { $0.id == 0xad65_97c1 })
        #expect(l.kind == .tram && l.isMeasured && l.stops == (8_506_268, 8_506_269) && l.gauge == 9.2 && l
            .ropes == 1 && l.cabins == 2 && l.seats == 85 && l.spots.count == 4 && l.name.contains("Säntis"))
    }

    /// Rides of the timetable, both ways: over one line, over two or three where one changes from rope to rope, and to a halt at a support.
    @Test(arguments: [
        ("Stand – Titlis", (46.78251, 8.41734), (46.77068, 8.42285), [0x910c12c2]),
        ("Schwägalp – Säntis", (47.25641, 9.31768), (47.24929, 9.34210), [0xad6597c1]),
        ("Grindelwald Terminal – Eigergletscher", (46.62487, 8.01869), (46.57548, 7.97518), [0xacaf056c]),
        ("Adliswil – Felsenegg", (47.31318, 8.52004), (47.31014, 8.50742), [0x8ec07edc]),
        ("Belalp – Erich/Tschuggen", (46.37170, 7.97456), (46.36484, 7.97976), [0xe22a382f]),
        ("Blatten – Wiler (Lötschen)", (46.41797, 7.80671), (46.40858, 7.79286), [0x27ac32eb]),
        ("Leiterli – Lenk", (46.42887, 7.40895), (46.45302, 7.43702), [0xd8142d6a, 0xda0f783f]),
        ("Adelboden Oey – Sillerenbühl", (46.48789, 7.56043), (46.47178, 7.51807), [0x8ca557f9, 0x74abaab7, 0x2b27d044])
    ] as [(String, (Double, Double), (Double, Double), [Int])])
    func aRideFindsItsLines(_ ride: String, _ from: (Double, Double), _ to: (Double, Double), _ ids: [Int]) throws {
        let f = try #require(CablewayFile.whole), a = Self.at(from.0, from.1), b = Self.at(to.0, to.1)
        let there = f.lines(near: a, b).map { Int(f.lines[$0].id) },
            back = f.lines(near: b, a).map { Int(f.lines[$0].id) }
        #expect(there == ids && back == ids.reversed(), "\(ride)")
        #expect(f.line(near: a, b).map { Int(f.lines[$0].id) } == (ids.count == 1 ? ids[0] : nil), "\(ride)")
        #expect(f.lines(near: Self.at(47.0, 7.0), b).isEmpty && f.lines(near: a, Self.at(47.0, 7.0)).isEmpty)
    }

    /// From a station to itself, or to its other door, is no ride, though there may be two ropes that go away from it and come back.
    @Test func aStationHasNoRideToItself() throws {
        let f = try #require(CablewayFile.whole)
        for l in f.lines.filter({ $0.kind.rawValue < CablewayFile.Kind.drag.rawValue }) {
            let p = f.spots[l.spots.lowerBound].point, a = Self.at(Double(p.y) / 4e6, Double(p.x) / 4e6), b = Self.at(
                a.latitude + 0.0002,
                a.longitude
            )
            #expect(
                f.line(near: a, a) == nil && f.lines(near: a, a).isEmpty && f.lines(near: a, b).isEmpty,
                "\(l.name)"
            )
        }
    }

    /// Cut off anywhere, or with a wrong byte: no file, or one whose numbers can be; never a crash.
    @Test func aDamagedFileIsNone() throws {
        let whole = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/cableways.bin")
        #expect(CablewayFile(Data()) == nil && CablewayFile(Data("SNCW".utf8)) == nil &&
            CablewayFile(Data("SNBR".utf8) + whole.dropFirst(4)) == nil)
        for n in stride(from: 13, to: whole.count, by: whole.count / 40) {
            #expect(CablewayFile(whole.prefix(n)) == nil)
        }
        // (the same bytes unpacked, one wrong at a time, so that it is the reader that has to see it; the same ones at each run)
        var random = SplitMix(state: 1)
        let raw = try Self.unpacked(whole)
        #expect(CablewayFile(unpacked: raw)?.lines.count == CablewayFile.whole?.lines
            .count && CablewayFile(unpacked: Data()) == nil && CablewayFile(unpacked: raw + [0]) == nil)
        for _ in 0 ..< 60 {
            var d = raw
            let i = Bool.random(using: &random) ? Int.random(in: 0 ..< 64, using: &random) : Int.random(
                in: 0 ..< d.count,
                using: &random
            )
            d[d.startIndex + i] = UInt8.random(in: 0 ... 255, using: &random)
            guard let f = CablewayFile(unpacked: d) else { continue }
            #expect(f.lines.allSatisfy { $0.spots.count > 1 && $0.spots.upperBound <= f.spots.count })
        }
    }

    /// A file made to break the reader: each column of numbers in turn full of the greatest, or the least, that there can be. None may be calculated with until it is too much for a whole number.
    @Test func numbersThatCannotBeAreNone() throws {
        let raw = try Self.unpacked(RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/cableways.bin"))
        var columns: [Data] = [], at = 8
        while at + 4 <= raw.count {
            let n = (0 ..< 4).reduce(0) { $0 | Int(raw[raw.startIndex + at + $1]) << (8 * $1) }
            columns.append(raw.subdata(in: raw.startIndex + at + 4 ..< raw.startIndex + at + 4 + n))
            at += 4 + n
        }
        #expect(columns.count == 25)
        func file(_ c: [Data]) -> Data {
            c.reduce(into: Data(raw.prefix(8))) { out, d in
                withUnsafeBytes(of: UInt32(d.count).littleEndian) { out.append(contentsOf: $0) }; out.append(d)
            }
        }
        #expect(CablewayFile(unpacked: file(columns)) != nil)
        // (1, 2, 6 and 20 are bytes and numbers of a fixed length, 10 the names; the end of a number is a byte below 128)
        for i in columns.indices where ![1, 2, 6, 10, 20].contains(i) {
            for last: UInt8 in [0xfe, 0xff] {
                var c = columns
                c[i] = Data((0 ..< columns[i].count(where: { $0 < 128 })).flatMap { _ in
                    [last, 0xff, 0xff, 0xff, 0x7f]
                })
                #expect(CablewayFile(unpacked: file(c)) == nil, "column \(i)")
            }
        }
        // (and all that is added up for one height at once)
        var c = columns
        for i in [9, 21, 22, 23, 24] { c[i] = Data((0 ..< columns[i].count(where: { $0 < 128 })).flatMap { _ in [
            0xfe,
            0xff,
            0xff,
            0xff,
            0x7f
        ] as [UInt8] }) }
        #expect(CablewayFile(unpacked: file(c)) == nil)
    }

    private static func unpacked(_ file: Data) throws
        -> Data
    {
        try (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
            .decompressed(using: .lzma) as Data
    }
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = (state ^ state >> 30) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ z >> 27) &* 0x94d0_49bb_1331_11eb
            return z ^ z >> 31
        }
    }
}
