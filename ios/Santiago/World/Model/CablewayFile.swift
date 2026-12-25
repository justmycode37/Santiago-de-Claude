import CoreLocation
import Foundation
import simd

/// Every cableway of Switzerland with its supports, how high the rope is on each and how far it hangs between them, in the app
/// (`ios/scripts/make-cableways.py` makes the file and `docs/cableways.md` tells from what): for the ropes and masts that are drawn, and for the height of what hangs on them.
nonisolated struct CablewayFile: Sendable {
    /// What runs on it.
    enum Kind: UInt8, Sendable {
        /// One or two cabins that go up and down in turn.
        case tram
        /// Many cabins that go round; chairs; both on one rope.
        case gondola, chair, mixed
        /// Many cabins, each on two ropes far apart.
        case funitel
        /// What pulls one uphill on the snow, and what carries hay and milk.
        case drag, goods
    }
    enum SpotKind: UInt8, Sendable {
        case station
        /// One round mast; one of a lattice; two legs with a beam.
        case tube, lattice, portal
        /// The rope lies on the rock, without a mast.
        case rock
        /// The rope changes its direction or its slope and nothing stands there: in a station, before its building.
        case bend
        var isMast: Bool { self == .tube || self == .lattice || self == .portal }
    }
    struct Line: Sendable {
        var kind: Kind
        /// The same in every edition of the file, from the source's own id.
        var id: UInt32
        /// As the source has it; empty for most ropeways for goods.
        var name: String
        /// The numbers (didok) of the lower and the upper station in the timetable, 0: it has none.
        var stops: (UInt32, UInt32)
        /// Metres between the middles of the two directions' ropes, 0: there is one direction only.
        var gauge: Float
        /// That carry, for each direction.
        var ropes: UInt8
        /// Vehicles on the whole line, and persons in one; 0: not known.
        var cabins: UInt16, seats: UInt16
        /// From the lower to the upper station.
        var spots: Range<Int>
        /// How high the rope is on the supports was measured; otherwise it is what is usual for its kind.
        var isMeasured: Bool
    }
    /// Both stations, those between them, and each support.
    struct Spot: Sendable {
        /// The land there: quarters of a millionth of a degree to the east and to the north, and centimetres above the sea.
        var point: BridgeFile.Point
        /// Centimetres above the sea of the rope: where it lies on the support, and in a station where the cabin hangs from.
        var rope: Int32
        var kind: SpotKind
        /// Centimetres the rope hangs below the straight line, in the middle between this spot and the next one; 0 at the last.
        var sag: Int32
    }

    private(set) var lines: [Line] = [], spots: [Spot] = []
    static let version: UInt32 = 1
    /// What there can be: round Switzerland and its heights, as `BridgeFile.Point` counts, and the most a rope is above or below its land, and hangs through (centimetres).
    private static let there = [5 * 4_000_000...12 * 4_000_000, 45 * 4_000_000...48 * 4_000_000, 0...500_000], over = -5_000...50_000, sags = 0...50_000
    /// The file counts places in eighths of what `Point` does (22 cm) and heights in decimetres.
    private static let step = [8, 8, 10]

    /// nil: not such a file, or a damaged one.
    init?(_ file: Data) {
        guard file.count > 12, file.starts(with: Array("SNCW".utf8)) else { return nil }
        let (version, size) = file.withUnsafeBytes { (UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)), Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))) }
        guard version == Self.version, size > 8, size < 8 << 20, let raw = try? (file.subdata(in: file.startIndex + 12..<file.endIndex) as NSData).decompressed(using: .zlib) as Data, raw.count == size,
              raw.withUnsafeBytes({ read(Columns($0)) }) else { return nil }
    }

    /// The columns of the file one after the other, each with its length before it.
    private struct Columns {
        private let all: UnsafeRawBufferPointer
        private var at = 0, end = 0
        /// Something was not there.
        private(set) var isBroken = false
        /// All is read, and nothing comes after it.
        var isAtTheEnd: Bool { !isBroken && at == end && end == all.count }

        init(_ all: UnsafeRawBufferPointer) { (self.all, end) = (all, min(8, all.count)) }

        /// Goes on to the next column; false: the last one was not read to its end, or there is none.
        mutating func next() {
            isBroken = isBroken || at != end
            (at, end) = (end, min(end + 4, all.count))
            let n = Int(word())
            guard !isBroken, n <= all.count - at else { isBroken = true; return }
            end = at + n
        }
        mutating func word() -> UInt32 {
            guard at + 4 <= end else { isBroken = true; return 0 }
            defer { at += 4 }
            return UInt32(littleEndian: all.loadUnaligned(fromByteOffset: at, as: UInt32.self))
        }
        mutating func byte() -> UInt8 {
            guard at < end else { isBroken = true; return 0 }
            defer { at += 1 }
            return all[at]
        }
        mutating func number() -> Int {
            var out = 0
            for shift in stride(from: 0, to: 35, by: 7) {
                let b = byte()
                out |= Int(b & 127) << shift
                if b < 128 { return out }
            }
            isBroken = true
            return 0
        }
        mutating func signed() -> Int { let v = number(); return v >> 1 ^ -(v & 1) }
        mutating func rest() -> UnsafeRawBufferPointer { defer { at = end }; return UnsafeRawBufferPointer(rebasing: all[at..<end]) }
    }

    private mutating func read(_ from: Columns) -> Bool {
        var c = from
        let n = Int(c.word()), m = Int(c.word())
        guard !c.isBroken, n > 0, n < 1 << 14, m >= 2 * n, m < 1 << 18 else { return false }
        func column<T>(_ n: Int, _ one: (inout Columns) -> T) -> [T] { c.next(); return (0..<n).map { _ in one(&c) } }
        let counts = column(n) { $0.number() }, kinds = column(n) { $0.byte() }, ids = column(n) { $0.word() }, lower = column(n) { $0.number() }, upper = column(n) { $0.number() }
        let gauges = column(n) { $0.number() }, ropes = column(n) { $0.byte() }, cabins = column(n) { $0.number() }, seats = column(n) { $0.number() }
        c.next()
        let names = String(decoding: c.rest(), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        let what = column(m) { $0.byte() }, places = (0..<3).map { _ in column(m) { $0.signed() } }, over = column(m) { $0.signed() }, sags = column(m) { $0.number() }
        // (a damaged file may well unpack: what no cableway can have is not calculated with)
        guard c.isAtTheEnd, names.count == n, counts.allSatisfy({ $0 > 1 }), counts.reduce(0, +) == m, (lower + upper).allSatisfy({ $0 < 1 << 24 }), gauges.allSatisfy({ $0 <= 5_000 }), (cabins + seats).allSatisfy({ $0 <= 2_000 }) else { return false }
        var at = SIMD3<Int>.zero
        spots.reserveCapacity(m)
        for i in 0..<m {
            for axis in 0..<3 {
                at[axis] += places[axis][i]
                guard Self.there[axis].contains(at[axis] * Self.step[axis]) else { return false }
            }
            guard let kind = SpotKind(rawValue: what[i]), Self.over.contains(over[i] * 10), Self.sags.contains(sags[i] * 10) else { return false }
            let p = BridgeFile.Point(Int32(at.x * Self.step[0]), Int32(at.y * Self.step[1]), Int32(at.z * Self.step[2]))
            spots.append(Spot(point: p, rope: p.z + Int32(over[i] * 10), kind: kind, sag: Int32(sags[i] * 10)))
        }
        var first = 0
        for i in 0..<n {
            guard let kind = Kind(rawValue: kinds[i] & 127), ropes[i] > 0, ropes[i] < 5, spots[first].kind == .station, spots[first + counts[i] - 1].kind == .station else { return false }
            lines.append(Line(kind: kind, id: ids[i], name: String(names[i]), stops: (UInt32(lower[i]), UInt32(upper[i])), gauge: Float(gauges[i]) / 100, ropes: ropes[i],
                              cabins: UInt16(cabins[i]), seats: UInt16(seats[i]), spots: first..<first + counts[i], isMeasured: kinds[i] & 128 != 0))
            first += counts[i]
        }
        return true
    }

    /// The app's; nil without an app round this.
    static func app() -> CablewayFile? {
        (Bundle.main.url(forResource: "cableways", withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(forResource: "cableways", withExtension: "bin"))
            .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(CablewayFile.init)
    }

    /// Metres a stop of the timetable may be from the end of its rope: it is put on the platform, on the building or at its door, and in a large station that is far.
    static let farthest = 220.0

    /// The line a ride between these two stations takes, in either direction, or between two of a longer line; nil: none is there.
    /// Of two side by side it is the one whose stations are nearest, and one that carries people before one for goods.
    func line(near a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Int? {
        let wide = 111_320 * cos(a.latitude * .pi / 180)
        func metres(_ p: BridgeFile.Point, _ c: CLLocationCoordinate2D) -> Double { hypot((Double(p.x) / 4e6 - c.longitude) * wide, (Double(p.y) / 4e6 - c.latitude) * 111_195) }
        // (what goes from a station to itself is no ride)
        guard hypot((a.longitude - b.longitude) * wide, (a.latitude - b.latitude) * 111_195) > 30 else { return nil }
        var best = Double.infinity, out: Int?
        for (i, l) in lines.enumerated() where l.kind != .drag {
            var from = (Double.infinity, -1), to = from
            for s in l.spots where spots[s].kind == .station {
                let p = spots[s].point, x = metres(p, a), y = metres(p, b)
                if x < from.0 { from = (x, s) }
                if y < to.0 { to = (y, s) }
            }
            guard from.1 != to.1, from.0 < Self.farthest, to.0 < Self.farthest else { continue }
            let far = from.0 + to.0 + (l.kind == .goods ? Self.farthest : 0)
            if far < best { (best, out) = (far, i) }
        }
        return out
    }

    /// Metres above the sea of the rope between two spots that follow each other, at a part (0…1) of the way in the plan: a parabola, which a rope is within centimetres of.
    static func rope(_ a: Spot, _ b: Spot, at t: Double) -> Double {
        (Double(a.rope) + Double(b.rope - a.rope) * t - Double(a.sag) * 4 * t * (1 - t)) / 100
    }
}
