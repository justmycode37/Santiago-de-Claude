import Compression
import CoreLocation
import Foundation
import simd

/// All stations of the country in one file (`ios/scripts/world-stations`), each packed by itself. The format is in `ios/docs/world-stations.md`.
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
        let total = data.count
        guard total >= Self.head else { throw Failure.notStations }
        let (step, rows, own) = try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> (Float, [Row], [(key: UInt64, row: Int)]) in
            guard let base = raw.baseAddress else { throw Failure.notStations }
            @inline(__always) func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T {
                base.loadUnaligned(fromByteOffset: i, as: T.self)
            }
            guard at(0, UInt32.self) == 0x3154_5353, at(4, UInt32.self) == 1 else { throw Failure.notStations }
            let count = Int(at(8, UInt32.self)), ids = Int(at(12, UInt32.self))
            let step: Float = at(20)
            guard count < 100_000, ids < 1_000_000, total >= Self.head + count * Self.row + ids * Self.id, step > 0 else { throw Failure.damaged }
            var rows: [Row] = []
            rows.reserveCapacity(count)
            for i in 0..<count {
                let o = Self.head + i * Self.row
                let place = CLLocationCoordinate2D(latitude: at(o + 8), longitude: at(o))
                let start = Int(at(o + 32, UInt32.self)), packed = Int(at(o + 36, UInt32.self)), rawLen = Int(at(o + 40, UInt32.self))
                guard CLLocationCoordinate2DIsValid(place), start <= total, packed <= total - start, rawLen < 1 << 24 else { throw Failure.damaged }
                rows.append(Row(
                    place: place, frame: LocalFrame(place),
                    level: Double(at(o + 16, Float.self)), reach: Double(at(o + 20, Float.self)),
                    low: Double(at(o + 24, Float.self)), high: Double(at(o + 28, Float.self)),
                    number: Int(at(o + 44, UInt32.self)), at: start, packed: packed, raw: rawLen
                ))
            }
            var own: [(key: UInt64, row: Int)] = []
            own.reserveCapacity(ids)
            let idsBase = Self.head + count * Self.row
            for i in 0..<ids {
                let o = idsBase + i * Self.id, row = Int(at(o + 6, UInt32.self))
                guard row < count else { throw Failure.damaged }
                own.append((UInt64(at(o, UInt32.self)) | UInt64(at(o + 4, UInt16.self)) << 32, row))
            }
            return (step, rows, own)
        }
        (self.step, self.rows, self.own, self.data) = (step, rows, own, data)
    }

    /// The app's own.
    static func bundled(_ name: String = "stations") -> StationFile? {
        (Bundle.main.url(forResource: name, withExtension: "bin") ?? Bundle.main.url(forResource: name, withExtension: "bin", subdirectory: "Stations"))
            .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.flatMap { try? StationFile($0) }
    }

    func plan(_ i: Int) throws -> WorldStationPlan {
        let r = rows[i]
        let raw = try [UInt8](unsafeUninitializedCapacity: r.raw) { dst, used in
            let n = data.withUnsafeBytes { all in
                guard let dstBase = dst.baseAddress, let srcBase = all.baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, r.raw, srcBase.assumingMemoryBound(to: UInt8.self) + r.at, r.packed, nil, COMPRESSION_ZLIB)
            }
            guard n == r.raw else { throw Failure.damaged }
            used = n
        }
        return try raw.withUnsafeBufferPointer { buf in
            var reader = FastStationReader(p: buf.baseAddress ?? UnsafePointer(bitPattern: 1)!, end: (buf.baseAddress ?? UnsafePointer(bitPattern: 1)!) + buf.count, step: step)
            return try WorldStationPlan(&reader)
        }
    }
}

/// Raw-pointer varint reader used internally by `StationFile.plan`.
fileprivate nonisolated struct FastStationReader {
    var p: UnsafePointer<UInt8>
    let end: UnsafePointer<UInt8>
    let step: Float

    @inline(__always) var isDone: Bool { p == end }

    @inline(__always) mutating func n() throws -> Int {
        guard p < end else { throw StationFile.Failure.damaged }
        let b0 = p.pointee
        p += 1
        if b0 < 128 { return Int(b0) }
        guard p < end else { throw StationFile.Failure.damaged }
        let b1 = p.pointee
        p += 1
        if b1 < 128 { return Int(b0 & 127) | (Int(b1) << 7) }
        return try nSlow(Int(b0 & 127) | (Int(b1 & 127) << 7))
    }

    private mutating func nSlow(_ initial: Int) throws -> Int {
        var v = initial, shift = 14
        while true {
            guard p < end, shift < 56 else { throw StationFile.Failure.damaged }
            let b = p.pointee
            p += 1
            v |= Int(b & 127) << shift
            if b < 128 { return v }
            shift += 7
        }
    }

    @inline(__always) mutating func z() throws -> Int {
        let v = try n()
        return (v & 1) == 0 ? (v >> 1) : -(v >> 1) - 1
    }

    @inline(__always) mutating func count() throws -> Int {
        let v = try n()
        guard v <= end - p else { throw StationFile.Failure.damaged }
        return v
    }

    @inline(__always) mutating func metres() throws -> Float { Float(try n()) * 0.01 }
    @inline(__always) mutating func turn() throws -> Float { Float(try n()) * (2 * .pi / 1024) }

    mutating func text() throws -> String {
        let c = try count()
        let s = String(decoding: UnsafeBufferPointer(start: p, count: c), as: UTF8.self)
        p += c
        return s
    }

    mutating func points() throws -> [SIMD3<Float>] { try points(count()) }

    mutating func points(_ c: Int) throws -> [SIMD3<Float>] {
        var px = 0, py = 0, pz = 0
        let st = step
        return try [SIMD3<Float>](unsafeUninitializedCapacity: c) { dst, used in
            let dP = dst.baseAddress!
            for idx in 0..<c {
                px &+= try z(); py &+= try z(); pz &+= try z()
                dP[idx] = SIMD3(Float(px) * st, Float(py) * st, Float(pz) * st)
            }
            used = c
        }
    }

    mutating func corners(_ limit: Int) throws -> [Int32] {
        let nTris = try count()
        let total = nTris * 3
        var v = 0
        return try [Int32](unsafeUninitializedCapacity: total) { dst, used in
            let dP = dst.baseAddress!
            for idx in 0..<total {
                v &+= try z()
                guard v >= 0 && v < limit else { throw StationFile.Failure.damaged }
                dP[idx] = Int32(v)
            }
            used = total
        }
    }
}

/// Whole numbers one after the other: see `sst.py`.
nonisolated struct StationReader {
    let bytes: [UInt8], step: Float
    private var i = 0

    init(bytes: [UInt8], step: Float) { (self.bytes, self.step) = (bytes, step) }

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
    mutating func z() throws -> Int { let v = try n(); return v & 1 == 0 ? v / 2 : -(v / 2) - 1 }
    /// A number of things that follow, each at least one byte.
    mutating func count() throws -> Int {
        let v = try n()
        guard v <= bytes.count - i else { throw StationFile.Failure.damaged }
        return v
    }
    mutating func metres() throws -> Float { Float(try n()) / 100 }
    /// Radians from the east, against the clock.
    mutating func turn() throws -> Float { Float(try n()) / 1024 * 2 * .pi }
    mutating func text() throws -> String {
        let c = try count()
        defer { i += c }
        return String(decoding: bytes[i..<i + c], as: UTF8.self)
    }
    mutating func points() throws -> [SIMD3<Float>] { try points(count()) }
    mutating func points(_ c: Int) throws -> [SIMD3<Float>] {
        var p = SIMD3<Int>()
        return try (0..<c).map { _ in
            p = SIMD3(p.x + (try z()), p.y + (try z()), p.z + (try z()))
            return SIMD3(Float(p.x), Float(p.y), Float(p.z)) * step
        }
    }
    /// Triangles over `limit` corners.
    mutating func corners(_ limit: Int) throws -> [Int32] {
        var v = 0
        return try (0..<count() * 3).map { _ in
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

    var name = "", tracks: [Track] = [], platforms: [Platform] = [], bodies: [Body] = [], flights: [Flight] = [], lifts: [Lift] = [], decks: [Deck] = [], masts: [Mast] = [], things: [Thing] = [], beds: [Bed] = [], piers: [Pier] = []

    init() {}

    init(_ r: inout StationReader) throws {
        self = try r.bytes.withUnsafeBufferPointer { buf in
            var fr = FastStationReader(p: buf.baseAddress ?? UnsafePointer(bitPattern: 1)!, end: (buf.baseAddress ?? UnsafePointer(bitPattern: 1)!) + buf.count, step: r.step)
            return try WorldStationPlan(&fr)
        }
    }

    fileprivate init(_ r: inout FastStationReader) throws {
        name = try r.text()
        let nTracks = try r.count()
        tracks.reserveCapacity(nTracks)
        for _ in 0..<nTracks {
            let gauge = try r.metres(), f = try r.n(), line = try r.points()
            var wires: [ClosedRange<Float>] = []
            if f & 256 != 0 {
                let nw = try r.count()
                wires.reserveCapacity(nw)
                for _ in 0..<nw {
                    let from = Float(try r.n()) * 0.1
                    wires.append(from...(from + Float(try r.n()) * 0.1))
                }
            }
            tracks.append(Track(line: line, gauge: gauge, onBridge: f & 3 == 1, rack: f & 8 != 0, funicular: f & 16 != 0, inStreet: f & 32 != 0, wires: wires, fades: (f & 64 != 0, f & 128 != 0)))
        }
        let nPlatforms = try r.count()
        platforms.reserveCapacity(nPlatforms)
        for _ in 0..<nPlatforms {
            let over = try r.metres(), deep = try r.metres()
            let nRings = try r.count()
            var rings: [[SIMD3<Float>]] = []
            rings.reserveCapacity(nRings)
            var n = 0
            for _ in 0..<nRings { let pts = try r.points(); n += pts.count; rings.append(pts) }
            var kerbs = [Bool](repeating: false, count: n), at = 0, on = false
            let nRuns = try r.count()
            for _ in 0..<nRuns {
                let to = at + (try r.n())
                guard to <= n else { throw StationFile.Failure.damaged }
                if on { for i in at..<to { kerbs[i] = true } }
                (at, on) = (to, !on)
            }
            platforms.append(Platform(rings: rings, corners: try r.corners(n), kerbs: kerbs, over: over, deep: deep))
        }
        let nBodies = try r.count()
        bodies.reserveCapacity(nBodies)
        for _ in 0..<nBodies {
            guard let kind = Body.Kind(rawValue: try r.n()) else { throw StationFile.Failure.damaged }
            let key = UInt64(try r.n()), points = try r.points(), corners = try r.corners(points.count), nc = try r.count(), feet = try r.points(nc)
            var cols: [SIMD4<Float>] = []
            cols.reserveCapacity(nc)
            for f in feet { cols.append(SIMD4(f, Float(try r.n()) * r.step)) }
            bodies.append(Body(kind: kind, key: key, points: points, corners: corners, columns: cols))
        }
        let nFlights = try r.count()
        flights.reserveCapacity(nFlights)
        for _ in 0..<nFlights {
            let f = try r.n(), width = try r.metres(), steps = try r.n()
            guard let kind = Flight.Kind(rawValue: f & 3) else { throw StationFile.Failure.damaged }
            flights.append(Flight(kind: kind, line: try r.points(), width: width, steps: steps, isWell: f & 4 != 0))
        }
        let nLifts = try r.count()
        lifts.reserveCapacity(nLifts)
        for _ in 0..<nLifts {
            guard let at = try r.points().first else { throw StationFile.Failure.damaged }
            lifts.append(Lift(at: at, up: try r.metres(), turn: try r.turn()))
        }
        let nDecks = try r.count()
        decks.reserveCapacity(nDecks)
        for _ in 0..<nDecks {
            let width = try r.metres(), covered = try r.n() != 0
            decks.append(Deck(line: try r.points(), width: width, isCovered: covered))
        }
        let feet = try r.count()
        if feet > 0 {
            let pts = try r.points()
            masts.reserveCapacity(pts.count)
            for p in pts { masts.append(Mast(at: p, turn: try r.turn(), reach: try r.metres(), height: try r.metres())) }
        }
        let nWords = try r.count()
        var words: [String] = []
        words.reserveCapacity(nWords)
        for _ in 0..<nWords { words.append(try r.text()) }
        let nThings = try r.count()
        if nThings > 0 {
            let pts = try r.points()
            things.reserveCapacity(pts.count)
            for p in pts {
                guard let kind = Thing.Kind(rawValue: try r.n()) else { throw StationFile.Failure.damaged }
                let turn = try r.turn(), word = try r.n()
                guard words.indices.contains(word) else { throw StationFile.Failure.damaged }
                things.append(Thing(kind: kind, at: p, turn: turn, text: words[word], size: try r.metres()))
            }
        }
        let nBeds = try r.count()
        beds.reserveCapacity(nBeds)
        for _ in 0..<nBeds {
            let points = try r.points()
            beds.append(Bed(points: points, corners: try r.corners(points.count)))
        }
        if try r.count() > 0 {
            let pts = try r.points()
            piers.reserveCapacity(pts.count)
            for p in pts { piers.append(Pier(at: p, height: try r.metres(), turn: try r.turn(), wide: try r.metres())) }
        }
        guard r.isDone else { throw StationFile.Failure.damaged }
    }
}
