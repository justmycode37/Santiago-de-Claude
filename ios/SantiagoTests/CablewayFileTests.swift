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

    /// The parabola between two spots: through both, and lowest where a rope is.
    @Test func theRopeHangs() {
        let a = CablewayFile.Spot(point: .init(0, 0, 0), rope: 100_000, kind: .tube, sag: 2_000), b = CablewayFile.Spot(point: .init(0, 0, 0), rope: 120_000, kind: .tube, sag: 0)
        #expect(CablewayFile.rope(a, b, at: 0) == 1000 && CablewayFile.rope(a, b, at: 1) == 1200 && CablewayFile.rope(a, b, at: 0.5) == 1080)
    }

    /// Rides between two stations of the timetable, both ways.
    @Test(arguments: [("Stand", 46.78561, 8.42033, "Titlis", 46.77068, 8.42291, CablewayFile.Kind.tram), ("Schwägalp", 47.25641, 9.31768, "Säntis", 47.24929, 9.34210, .tram),
                      ("Grindelwald Terminal", 46.62487, 8.01869, "Eigergletscher", 46.57548, 7.97518, .gondola), ("Adliswil", 47.31318, 8.52004, "Felsenegg", 47.31014, 8.50742, .tram)])
    func aRideFindsItsLine(_ from: String, _ lat: Double, _ lon: Double, _ to: String, _ lat2: Double, _ lon2: Double, _ kind: CablewayFile.Kind) throws {
        let f = try #require(CablewayFile.whole), a = Self.at(lat, lon), b = Self.at(lat2, lon2)
        let up = try #require(f.line(near: a, b), "\(from)–\(to)")
        #expect(f.line(near: b, a) == up && f.lines[up].kind == kind, "\(f.lines[up].name)")
        #expect(f.line(near: a, a) == nil && f.line(near: Self.at(47.0, 7.0), b) == nil)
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
        for _ in 0..<60 {
            var d = raw
            let i = Bool.random(using: &random) ? Int.random(in: 0..<64, using: &random) : Int.random(in: 0..<d.count, using: &random)
            d[d.startIndex + i] = UInt8.random(in: 0...255, using: &random)
            guard let f = Self.packed(d).flatMap({ CablewayFile($0) }) else { continue }
            #expect(f.lines.allSatisfy { $0.spots.count > 1 && $0.spots.upperBound <= f.spots.count })
        }
    }

    private static func unpacked(_ file: Data) -> Data { (try? (file.subdata(in: file.startIndex + 12..<file.endIndex) as NSData).decompressed(using: .zlib) as Data) ?? Data() }
    private static func packed(_ raw: Data) -> Data? {
        guard let d = try? (raw as NSData).compressed(using: .zlib) as Data else { return nil }
        return Data("SNCW".utf8) + [CablewayFile.version, UInt32(raw.count)].reduce(into: Data()) { out, v in withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } } + d
    }
}
