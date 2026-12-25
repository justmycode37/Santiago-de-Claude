// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

nonisolated extension CablewayFile {
    /// All of Switzerland, read once for all tests.
    static let whole = (try? RepoFiles.data("ios/Santiago/Resources/Data/Map/cableways.bin")).flatMap { CablewayFile($0) }
}

/// The cableways in the app: the file itself, and that a damaged one is none.
struct CablewayFileTests {
    private static func at(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    @Test func allOfSwitzerlandIsThere() throws {
        let f = try #require(CablewayFile.whole)
        let n = Dictionary(grouping: f.lines, by: \.kind).mapValues(\.count)
        #expect((n[.tram] ?? 0) > 200 && (n[.gondola] ?? 0) > 120 && (n[.chair] ?? 0) > 300 && (n[.drag] ?? 0) > 600 && (n[.goods] ?? 0) > 900, "\(n)")
        #expect(Set(f.lines.map(\.id)).count == f.lines.count)
        #expect(f.lines.reduce(0) { $0 + $1.spots.count } == f.spots.count && f.lines.last?.spots.upperBound == f.spots.count)
        for l in f.lines {
            let s = f.spots[l.spots]
            #expect(s.first!.kind == .station && s.last!.kind == .station && s.last!.sag == 0 && s.last!.rope >= s.first!.rope - 100, "\(l.name)")
            // (a support is no taller than the tallest there is, and what hangs on the rope clears the land at it)
            for p in s where p.kind.isMast { #expect((100...12_000).contains(p.rope - p.point.z), "\(l.name): \(p.rope - p.point.z)") }
        }
    }

    /// Masts stand about square to the rope: uphill the foot is towards the upper station and on higher land, and where nothing leans it is right below.
    @Test func mastsLeanWithTheRope() throws {
        let f = try #require(CablewayFile.whole)
        for s in f.spots where s.lean == 0 { #expect(s.foot == s.point.z) }
        for s in f.spots where !s.kind.isMast { #expect(s.lean == 0) }
        let some = f.lines.filter { $0.kind == .chair || $0.kind == .gondola }.flatMap { l in l.spots.dropFirst().dropLast().filter { f.spots[$0].kind.isMast } }
        #expect(some.count > 4_000 && some.count(where: { f.spots[$0].lean >= 0 }) > some.count * 9 / 10)
        #expect(some.allSatisfy { abs(f.spots[$0].lean) < abs(f.spots[$0].rope - f.spots[$0].foot) + 100 })
        #expect(some.count(where: { f.spots[$0].foot >= f.spots[$0].point.z }) > some.count * 8 / 10)
    }

    /// The parabola between two spots: through both, and lowest where a rope is.
    @Test func theRopeHangs() {
        let a = CablewayFile.Spot(point: .init(0, 0, 0), rope: 100_000, kind: .tube, sag: 2_000), b = CablewayFile.Spot(point: .init(0, 0, 0), rope: 120_000, kind: .tube, sag: 0)
        #expect(CablewayFile.rope(a, b, at: 0) == 1000 && CablewayFile.rope(a, b, at: 1) == 1200 && CablewayFile.rope(a, b, at: 0.5) == 1080)
    }

    /// Rides between two stations of the timetable, both ways.
    @Test(arguments: [("Stand", 46.78251, 8.41734, "Titlis", 46.77068, 8.42285, CablewayFile.Kind.tram), ("Schwägalp", 47.25641, 9.31768, "Säntis", 47.24929, 9.34210, .tram),
                      ("Grindelwald Terminal", 46.62487, 8.01869, "Eigergletscher", 46.57548, 7.97518, .gondola), ("Adliswil", 47.31318, 8.52004, "Felsenegg", 47.31014, 8.50742, .tram)])
    func aRideFindsItsLine(_ from: String, _ lat: Double, _ lon: Double, _ to: String, _ lat2: Double, _ lon2: Double, _ kind: CablewayFile.Kind) throws {
        let f = try #require(CablewayFile.whole), a = Self.at(lat, lon), b = Self.at(lat2, lon2)
        let up = try #require(f.line(near: a, b), "\(from)–\(to)")
        #expect(f.line(near: b, a) == up && f.lines[up].kind == kind, "\(f.lines[up].name)")
        #expect(f.line(near: a, a) == nil && f.line(near: Self.at(47.0, 7.0), b) == nil)
    }

    /// The timetable has one ride where one changes from rope to rope, and stops at a support; both ways.
    @Test(arguments: [("Leiterli", 46.42887, 7.40895, "Lenk", 46.45302, 7.43702, 2), ("Belalp", 46.37170, 7.97456, "Erich/Tschuggen", 46.36484, 7.97976, 1),
                      ("Blatten (Lötschen)", 46.41797, 7.80671, "Wiler (Lötschen)", 46.40858, 7.79286, 1)])
    func aRideMayTakeSeveralLines(_ from: String, _ lat: Double, _ lon: Double, _ to: String, _ lat2: Double, _ lon2: Double, _ count: Int) throws {
        let f = try #require(CablewayFile.whole), a = Self.at(lat, lon), b = Self.at(lat2, lon2)
        let up = f.lines(near: a, b)
        #expect(up.count == count && Set(up).count == count && f.lines(near: b, a) == up.reversed(), "\(from)–\(to): \(up.map { f.lines[$0].name })")
        #expect((count == 1) == (f.line(near: a, b) != nil))
        #expect(f.lines(near: Self.at(47.0, 7.0), b).isEmpty)
    }

    /// Cut off anywhere, or with a wrong byte: no file, or one whose numbers can be; never a crash.
    @Test func aDamagedFileIsNone() throws {
        let whole = try RepoFiles.data("ios/Santiago/Resources/Data/Map/cableways.bin")
        #expect(CablewayFile(Data()) == nil && CablewayFile(Data("SNCW".utf8)) == nil && CablewayFile(Data("SNBR".utf8) + whole.dropFirst(4)) == nil)
        for n in stride(from: 13, to: whole.count, by: whole.count / 40) { #expect(CablewayFile(whole.prefix(n)) == nil) }
        let small = try #require(Self.packed(Self.unpacked(whole)))
        #expect(CablewayFile(small)?.lines.count == CablewayFile.whole?.lines.count)
        // (the same bytes unpacked, one wrong at a time, so that it is the reader that has to see it)
        var random = SystemRandomNumberGenerator()
        let raw = Self.unpacked(whole)
        for _ in 0..<25 {
            var d = raw
            let i = Bool.random(using: &random) ? Int.random(in: 0..<64, using: &random) : Int.random(in: 0..<d.count, using: &random)
            d[d.startIndex + i] = UInt8.random(in: 0...255, using: &random)
            guard let f = Self.packed(d).flatMap({ CablewayFile($0) }) else { continue }
            #expect(f.lines.allSatisfy { $0.spots.count > 1 && $0.spots.upperBound <= f.spots.count })
        }
    }

    private static func unpacked(_ file: Data) -> Data { (try? (file.subdata(in: file.startIndex + 12..<file.endIndex) as NSData).decompressed(using: .lzma) as Data) ?? Data() }
    private static func packed(_ raw: Data) -> Data? {
        guard let d = try? (raw as NSData).compressed(using: .lzma) as Data else { return nil }
        return Data("SNCW".utf8) + [CablewayFile.version, UInt32(raw.count)].reduce(into: Data()) { out, v in withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } } + d
    }
}
