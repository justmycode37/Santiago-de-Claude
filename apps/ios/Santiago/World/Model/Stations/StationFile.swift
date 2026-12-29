import Compression
import CoreLocation
import Foundation
import simd

/// All stations of the country in one file (`apps/ios/scripts/world-stations`), each packed by itself. The format is in `apps/ios/docs/world-stations.md`.
///
/// Opening it reads the table only; `plan(_:)` unpacks one station, off the main thread.
nonisolated struct StationFile: Sendable {
    enum Failure: Error { case notStations, damaged }

    struct Row: Sendable {
        let place: CLLocationCoordinate2D, frame: LocalFrame
        /// Metres above the sea its heights are counted from.
        let level: Double
        /// How far it reaches from its middle, and its lowest and highest point over `level`, metres.
        let reach: Double, low: Double, high: Double
        let number: Int
        fileprivate let at: Int, packed: Int, raw: Int
    }

    let rows: [Row]
    /// The surveyed buildings (the first 48 bits of their number) the stations have themselves, with the station each belongs to: sorted.
    let own: [(key: UInt64, row: Int)]
    /// Metres of one step.
    let step: Float
    private let data: Data

    private static let head = 32, row = 64, id = 10

    init(_ data: Data) throws {
        guard data.count >= Self.head else { throw Failure.notStations }
        func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T {
            data.withUnsafeBytes { $0.loadUnaligned(
                fromByteOffset: i,
                as: T.self
            ) }
        }
        guard at(0, UInt32.self) == 0x3154_5353, at(4, UInt32.self) == 2 else { throw Failure.notStations }
        let count = Int(at(8, UInt32.self)), ids = Int(at(12, UInt32.self))
        step = at(20)
        guard count < 100_000, ids < 1_000_000, data.count >= Self.head + count * Self.row + ids * Self.id,
              step > 0 else { throw Failure.damaged }
        rows = try (0 ..< count).map { i in
            let o = Self.head + i * Self.row, place = CLLocationCoordinate2D(latitude: at(o + 8), longitude: at(o))
            let start = Int(at(o + 32, UInt32.self)), packed = Int(at(o + 36, UInt32.self)), raw = Int(at(
                o + 40,
                UInt32.self
            ))
            guard CLLocationCoordinate2DIsValid(place), start + packed <= data.count,
                  raw < 1 << 24 else { throw Failure.damaged }
            return Row(
                place: place,
                frame: LocalFrame(place),
                level: Double(at(o + 16, Float.self)),
                reach: Double(at(o + 20, Float.self)),
                low: Double(at(o + 24, Float.self)),
                high: Double(at(o + 28, Float.self)),
                number: Int(at(o + 44, UInt32.self)),
                at: start,
                packed: packed,
                raw: raw
            )
        }
        own = try (0 ..< ids).map { i in
            let o = Self.head + count * Self.row + i * Self.id, row = Int(at(o + 6, UInt32.self))
            guard row < count else { throw Failure.damaged }
            return (UInt64(at(o, UInt32.self)) | UInt64(at(o + 4, UInt16.self)) << 32, row)
        }
        self.data = data
    }

    /// The app's own.
    static func bundled(_ name: String = "stations") -> StationFile? {
        (Bundle.main.url(forResource: name, withExtension: "bin") ?? Bundle.main.url(
            forResource: name,
            withExtension: "bin",
            subdirectory: "Stations"
        ))
        .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.flatMap { try? StationFile($0) }
    }

    func plan(_ i: Int) throws -> WorldStationPlan {
        let r = rows[i]
        var raw = [UInt8](repeating: 0, count: r.raw)
        let n = data.withUnsafeBytes { all in raw.withUnsafeMutableBufferPointer {
            compression_decode_buffer(
                $0.baseAddress!,
                r.raw,
                all.baseAddress!.assumingMemoryBound(to: UInt8.self) + r.at,
                r.packed,
                nil,
                COMPRESSION_ZLIB
            )
        } }
        guard n == r.raw else { throw Failure.damaged }
        var reader = StationReader(bytes: raw, step: step)
        return try WorldStationPlan(&reader)
    }
}

/// Whole numbers one after the other: see `sst.py`.
nonisolated struct StationReader {
    let bytes: [UInt8], step: Float
    private var i = 0

    init(bytes: [UInt8], step: Float) {
        (self.bytes, self.step) = (bytes, step)
    }

    var isDone: Bool { i == bytes.count }

    mutating func n() throws -> Int {
        var v = 0, shift = 0
        while true {
            guard i < bytes.count, shift < 56 else { throw StationFile.Failure.damaged }
            let b = bytes[i]
            i += 1
            v |= Int(b & 127) << shift
            if b < 128 { return v }
            shift += 7
        }
    }
    mutating func z() throws -> Int {
        let v = try n(); return v & 1 == 0 ? v / 2 : -(v / 2) - 1
    }
    /// A number of things that follow, each at least one byte.
    mutating func count() throws -> Int {
        let v = try n()
        guard v <= bytes.count - i else { throw StationFile.Failure.damaged }
        return v
    }
    mutating func metres() throws -> Float {
        Float(try n()) / 100
    }
    /// Radians from the east, against the clock.
    mutating func turn() throws -> Float {
        Float(try n()) / 1024 * 2 * .pi
    }
    mutating func text() throws -> String {
        let c = try count()
        defer { i += c }
        return String(decoding: bytes[i ..< i + c], as: UTF8.self)
    }
    mutating func points() throws -> [SIMD3<Float>] {
        try points(count())
    }
    mutating func points(_ c: Int) throws -> [SIMD3<Float>] {
        var p = SIMD3<Int>()
        return try (0 ..< c).map { _ in
            p = SIMD3(p.x + (try z()), p.y + (try z()), p.z + (try z()))
            return SIMD3(Float(p.x), Float(p.y), Float(p.z)) * step
        }
    }
    /// Triangles over `limit` corners.
    mutating func corners(_ limit: Int) throws -> [Int32] {
        var v = 0
        return try (0 ..< count() * 3).map { _ in
            v += try z()
            guard v >= 0, v < limit else { throw StationFile.Failure.damaged }
            return Int32(v)
        }
    }
}

/// What a station is made of. Metres round its middle, heights over its `level`.
nonisolated struct WorldStationPlan: Sendable {
    struct Track: Sendable {
        /// The middle between the rails, at the height of their heads.
        var line: [SIMD3<Float>], gauge: Float
        var onBridge: Bool, rack: Bool, funicular: Bool, inStreet: Bool
        /// Where its wire hangs, metres along it: not where a roof is.
        var wires: [ClosedRange<Float>]
        /// Its beginning or its end is only where the station's piece of it ends.
        var fades: (Bool, Bool)
    }
    struct Platform: Sendable {
        /// The outline, then the holes; heights are the surface's.
        var rings: [[SIMD3<Float>]], corners: [Int32]
        /// For each edge, ring after ring: whether a track lies along it.
        var kerbs: [Bool]
        /// How far it is over the rail, and how far down its outer walls go: to the land where that is lower.
        var over: Float, deep: Float
    }
    struct Body: Sendable {
        enum Kind: Int, Sendable { case roof, hall, house, glass, skylight }
        var kind: Kind, key: UInt64
        var points: [SIMD3<Float>], corners: [Int32]
        /// Where each stands, and how long it is.
        var columns: [SIMD4<Float>]
    }
    struct Flight: Sendable {
        enum Kind: Int, Sendable { case stairs, escalator, ramp }
        /// From the top down.
        var kind: Kind, line: [SIMD3<Float>], width: Float, steps: Int
        /// It goes under the ground: one looks into it from above.
        var isWell: Bool
    }
    /// `up`: how far it goes over where it stands, 0: only down.
    struct Lift: Sendable { var at: SIMD3<Float>, up: Float, turn: Float }
    struct Deck: Sendable { var line: [SIMD3<Float>], width: Float, isCovered: Bool }
    /// `reach`: how far its arm goes over the tracks, 0: none (the far foot of a portal).
    struct Mast: Sendable { var at: SIMD3<Float>, turn: Float, reach: Float, height: Float }
    struct Thing: Sendable {
        enum Kind: Int, Sendable { case number, sector, name, clock, machine, bench, shelter, buffer, stop }
        var kind: Kind, at: SIMD3<Float>, turn: Float, text: String, size: Float
    }

    /// Ballast between the tracks of one group and up to the platforms.
    struct Bed: Sendable { var points: [SIMD3<Float>], corners: [Int32] }

    /// What a bridge, or a platform on one, stands on. `turn`: along the track; `wide`: across it.
    struct Pier: Sendable { var at: SIMD3<Float>, height: Float, turn: Float, wide: Float }

    var name = "", tracks: [Track] = [], platforms: [Platform] = [], bodies: [Body] = [], flights: [Flight] = [],
        lifts: [Lift] = [], decks: [Deck] = [], masts: [Mast] = [], things: [Thing] = [], beds: [Bed] = [],
        piers: [Pier] = []

    init() {}

    init(_ r: inout StationReader) throws {
        name = try r.text()
        tracks = try (0 ..< r.count()).map { _ in
            let gauge = try r.metres(), f = try r.n(), line = try r.points()
            let wires: [ClosedRange<Float>] = f & 256 == 0 ? [] : try (0 ..< r.count()).map { _ -> ClosedRange<Float> in
                let from = Float(try r.n()) / 10
                return from ... (from + Float(try r.n()) / 10)
            }
            return Track(
                line: line,
                gauge: gauge,
                onBridge: f & 3 == 1,
                rack: f & 8 != 0,
                funicular: f & 16 != 0,
                inStreet: f & 32 != 0,
                wires: wires,
                fades: (f & 64 != 0, f & 128 != 0)
            )
        }
        platforms = try (0 ..< r.count()).map { _ in
            let over = try r.metres(), deep = try r.metres(), rings = try (0 ..< r.count()).map { _ in try r.points() },
                n = rings.reduce(0) { $0 + $1.count }
            var kerbs = [Bool](repeating: false, count: n), at = 0, on = false
            for _ in 0 ..< (try r.count()) {
                let to = at + (try r.n())
                guard to <= n else { throw StationFile.Failure.damaged }
                if on { for i in at ..< to { kerbs[i] = true } }
                (at, on) = (to, !on)
            }
            return Platform(rings: rings, corners: try r.corners(n), kerbs: kerbs, over: over, deep: deep)
        }
        bodies = try (0 ..< r.count()).map { _ in
            guard let kind = Body.Kind(rawValue: try r.n()) else { throw StationFile.Failure.damaged }
            let key = UInt64(try r.n()), points = try r.points(), corners = try r.corners(points.count),
                n = try r.count(), feet = try r.points(n)
            return Body(
                kind: kind,
                key: key,
                points: points,
                corners: corners,
                columns: try feet.map { SIMD4($0, Float(try r.n()) * r.step) }
            )
        }
        flights = try (0 ..< r.count()).map { _ in
            let f = try r.n(), width = try r.metres(), steps = try r.n()
            guard let kind = Flight.Kind(rawValue: f & 3) else { throw StationFile.Failure.damaged }
            return Flight(kind: kind, line: try r.points(), width: width, steps: steps, isWell: f & 4 != 0)
        }
        lifts = try (0 ..< r.count()).map { _ in
            guard let at = try r.points().first else { throw StationFile.Failure.damaged }
            return Lift(at: at, up: try r.metres(), turn: try r.turn())
        }
        decks = try (0 ..< r.count()).map { _ in
            let width = try r.metres(), covered = try r.n() != 0
            return Deck(line: try r.points(), width: width, isCovered: covered)
        }
        let feet = try r.count()
        if feet > 0 { masts = try r.points().map { Mast(
            at: $0,
            turn: try r.turn(),
            reach: try r.metres(),
            height: try r.metres()
        ) } }
        let words = try (0 ..< r.count()).map { _ in try r.text() }, n = try r.count()
        if n > 0 {
            things = try r.points().map {
                guard let kind = Thing.Kind(rawValue: try r.n()) else { throw StationFile.Failure.damaged }
                let turn = try r.turn(), word = try r.n()
                guard words.indices.contains(word) else { throw StationFile.Failure.damaged }
                return Thing(kind: kind, at: $0, turn: turn, text: words[word], size: try r.metres())
            }
        }
        beds = try (0 ..< r.count()).map { _ in
            let points = try r.points()
            return Bed(points: points, corners: try r.corners(points.count))
        }
        if try r.count() > 0 { piers = try r.points().map { Pier(
            at: $0,
            height: try r.metres(),
            turn: try r.turn(),
            wide: try r.metres()
        ) } }
        guard r.isDone else { throw StationFile.Failure.damaged }
    }
}
