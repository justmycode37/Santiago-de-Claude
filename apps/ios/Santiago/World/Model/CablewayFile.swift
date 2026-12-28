import CoreLocation
import Foundation
import simd

/// Every cableway of Switzerland with its supports, how high the rope is on each and how far it hangs between them, in the app
/// (`apps/ios/scripts/make-cableways.py` makes the file and `docs/cableways.md` tells from what): for the ropes and masts that are drawn, and for the height of what hangs on them.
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
        /// Centimetres the foot of the mast stands from its head, along the straight line from the spot before to the one after, towards the upper station +: masts stand about square to the rope, not upright. `point` is the land straight below the head.
        var lean: Int32 = 0
        /// Centimetres above the sea of the land where the foot stands; the same as `point`'s where nothing leans.
        var foot: Int32 = 0
    }

    private(set) var lines: [Line] = [], spots: [Spot] = []
    static let version: UInt32 = 2
    /// What there can be: round Switzerland and its heights, as the file counts, and the most a rope is above or below its land and hangs through, and a foot is from its head (decimetres); its weight for each metre over its pull (1e-7/m).
    private static let there = [2_500_000 ... 6_000_000, 22_500_000 ... 24_000_000, 0 ... 50_000],
                       over = -500 ... 5_000,
                       sags = 0 ... 5_000, leans = -1_000 ... 1_000, pulls = 0 ... 100_000

    /// How the file counts (`scripts/cableway_file.py` writes it with the same, to the last bit): places in 2 millionths of a degree, heights in decimetres, and what can be calculated only by how far it is off.
    private enum Count {
        /// A degree to the east for one to the north; metres of a unit to the north; how much masts lean, of the rope's slope on them.
        static let across = 0.6845, metres = 0.22239, lean = 0.55
        /// To the next whole number; far out for what is none.
        static func whole(_ v: Double) -> Int {
            let r = (v + 0.5)
                .rounded(.down); return abs(r) < 0x1p50 ? Int(r) : 1 << 50
        }
        static func along(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> SIMD3<Double> {
            [
                Double(b.x - a.x) * across * metres,
                Double(b.y - a.y) * metres,
                Double(b.z - a.z) / 10
            ]
        }
        /// What a rope hangs between two places by its weight for each metre over its pull (1e-7/m).
        static func sag(_ a: SIMD3<Int>, _ b: SIMD3<Int>,
                        _ pull: Int)
            -> Int
        {
            let d = along(a, b); return whole(Double(pull) * 1e-7 * (d.x * d.x + d.y * d.y + d.z * d.z) / 8 * 10)
        }
        /// How far a mast's foot usually is from its head: a part of the rope's slope in the middle, for its height.
        static func lean(_ a: SIMD3<Int>, _ s: SIMD3<Int>, _ b: SIMD3<Int>, foot: Int) -> Int {
            func slope(_ d: SIMD3<Double>) -> Double {
                d.z / max(1, (d.x * d.x + d.y * d.y).squareRoot())
            }
            let m = slope(along(a, s)), n = slope(along(s, b)), p = (1 + m * m).squareRoot(),
                q = (1 + n * n).squareRoot()
            return whole(lean * (m * q + n * p) / (p + q) * Double(s.z - foot))
        }
    }

    /// Lines made up, for tests.
    init(lines: [Line], spots: [Spot]) {
        (self.lines, self.spots) = (lines, spots)
    }

    /// nil: not such a file, or a damaged one.
    init?(_ file: Data) {
        guard file.count > 12, file.starts(with: Array("SNCW".utf8)) else { return nil }
        let (version, size) = file.withUnsafeBytes { (
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)),
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        ) }
        guard version == Self.version, size > 8, size < 8 << 20,
              let raw = try? (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
                  .decompressed(using: .lzma) as Data, raw.count == size else { return nil }
        self.init(unpacked: raw)
    }

    /// The columns themselves, which `init(_:)` has unpacked.
    init?(unpacked raw: Data) {
        guard raw.withUnsafeBytes({ read(Columns($0)) }) else { return nil }
    }

    /// The columns of the file one after the other, each with its length before it.
    private struct Columns {
        private let all: UnsafeRawBufferPointer
        private var at = 0, end = 0
        /// Something was not there.
        private(set) var isBroken = false
        /// All is read, and nothing comes after it.
        var isAtTheEnd: Bool { !isBroken && at == end && end == all.count }

        init(_ all: UnsafeRawBufferPointer) {
            (self.all, end) = (all, min(8, all.count))
        }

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
        mutating func signed() -> Int {
            let v = number(); return v >> 1 ^ -(v & 1)
        }
        mutating func rest()
            -> UnsafeRawBufferPointer
        {
            defer { at = end }; return UnsafeRawBufferPointer(rebasing: all[at ..< end])
        }
    }

    private mutating func read(_ from: Columns) -> Bool {
        var c = from
        let n = Int(c.word()), m = Int(c.word())
        guard !c.isBroken, n > 0, n < 1 << 14, m >= 2 * n, m < 1 << 18 else { return false }
        func column<T>(_ n: Int, _ one: (inout Columns) -> T) -> [T] {
            c.next(); return (0 ..< n).map { _ in one(&c) }
        }
        // Of each line.
        let counts = column(n) { $0.number() }, kinds = column(n) { $0.byte() }, ids = column(n) { $0.word() },
            lower = column(n) { $0.number() }, upper = column(n) { $0.number() }
        let gauges = column(n) { $0.number() }, ropes = column(n) { $0.byte() }, cabins = column(n) { $0.number() },
            seats = column(n) { $0.number() }, pulls = column(n) { $0.number() }
        c.next()
        let names = String(decoding: c.rest(), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        let ends = (0 ..< 6).map { _ in column(n) { $0.signed() } }
        // Of each spot between the stations, then of all.
        let along = column(m - 2 * n) { $0.signed() }, across = column(m - 2 * n) { $0.signed() },
            land = column(m - 2 * n) { $0.signed() }
        let what = column(m) { $0.byte() }, over = column(m) { $0.signed() }, sags = column(m) { $0.signed() },
            feet = column(m) { $0.signed() }, leans = column(m) { $0.signed() }
        // (a damaged file may well unpack: what no cableway can have is not calculated with)
        guard c.isAtTheEnd, names.count == n, counts.allSatisfy({ $0 > 1 }), counts.reduce(0, +) == m,
              (lower + upper).allSatisfy({ $0 < 1 << 24 }), gauges.allSatisfy({ $0 <= 5_000 }),
              (cabins + seats).allSatisfy({ $0 <= 2_000 }),
              pulls.allSatisfy(Self.pulls.contains), over.allSatisfy(Self.over.contains),
              feet.allSatisfy(Self.leans.contains) else { return false }
        func isThere(_ p: SIMD3<Int>) -> Bool {
            (0 ..< 3).allSatisfy { Self.there[$0].contains(p[$0]) }
        }
        spots.reserveCapacity(m)
        var first = SIMD3<Int>.zero, mid = 0, places: [SIMD3<Int>] = []
        for i in 0 ..< n {
            for k in 0 ..< 3 { first[k] += ends[k][i] }
            let last = SIMD3(first.x + ends[3][i], first.y + ends[4][i], first.z + ends[5][i]), start = spots.count,
                count = counts[i]
            guard isThere(first), isThere(last), let kind = Kind(rawValue: kinds[i] & 127), ropes[i] > 0,
                  ropes[i] < 5 else { return false }
            // The places: along the straight line from station to station, and beside it.
            let x = Double(last.x - first.x) * Count.across, y = Double(last.y - first.y), long = max(
                1,
                (x * x + y * y).squareRoot()
            ), e = x / long, u = y / long
            places.removeAll(keepingCapacity: true)
            places.append(first)
            var at = SIMD2<Int>.zero
            for k in mid ..< mid + count - 2 {
                let before = places[places.count - 1].z,
                    straight = Count.whole(Double((last.z - before) * along[k]) / max(
                        1,
                        long - Double(at.x)
                    ))
                at = [at.x + along[k], at.y + across[k]]
                let p = SIMD3(
                    first.x + Count.whole((e * Double(at.x) - u * Double(at.y)) / Count.across),
                    first.y + Count.whole(u * Double(at.x) + e * Double(at.y)),
                    land[k] + before + straight
                )
                guard isThere(p) else { return false }
                places.append(p)
            }
            places.append(last)
            mid += count - 2
            // The rope on them, and the masts.
            let top = places.enumerated().map { SIMD3($1.x, $1.y, $1.z + over[start + $0]) }
            for j in 0 ..< count {
                let k = start + j, p = places[j], foot = p.z + feet[k]
                guard let spot = SpotKind(rawValue: what[k]),
                      j > 0 && j < count - 1 || spot == .station else { return false }
                let sag = j == count - 1 ? 0 : sags[k] + Count.sag(top[j], top[j + 1], pulls[i]),
                    lean = leans[k] + (spot.isMast && kind.rawValue < Kind.drag.rawValue ? Count.lean(
                        top[j - 1],
                        top[j],
                        top[j + 1],
                        foot: foot
                    ) : 0)
                guard Self.sags.contains(sag), Self.leans.contains(lean) else { return false }
                spots.append(Spot(
                    point: .init(Int32(p.x * 8), Int32(p.y * 8), Int32(p.z * 10)),
                    rope: Int32(top[j].z * 10),
                    kind: spot,
                    sag: Int32(sag * 10),
                    lean: Int32(lean * 10),
                    foot: Int32(foot * 10)
                ))
            }
            lines.append(Line(
                kind: kind,
                id: ids[i],
                name: String(names[i]),
                stops: (UInt32(lower[i]), UInt32(upper[i])),
                gauge: Float(gauges[i]) / 100,
                ropes: ropes[i],
                cabins: UInt16(cabins[i]),
                seats: UInt16(seats[i]),
                spots: start ..< start + count,
                isMeasured: kinds[i] & 128 != 0
            ))
        }
        return true
    }

    /// The app's; nil without an app round this.
    static func app() -> CablewayFile? {
        (Bundle.main.url(forResource: "cableways", withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(
            forResource: "cableways",
            withExtension: "bin"
        ))
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap { CablewayFile($0) }
    }

    /// Metres a stop of the timetable may be from the end of its rope: it is put on the platform, on the building, at its door, or at the next lift's (Randolins: 317 m). Some lines also halt at a support (Belalp, Bluematt).
    static let farthest = (station: 350.0, support: 60.0)
    /// Metres that two lines may be apart where a ride goes on from one to the other, and the least a ride goes: from a station to itself there is none.
    static let change = 150.0, shortest = 30.0

    private static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        hypot(
            (a.longitude - b.longitude) * 111_320 * cos((a.latitude + b.latitude) / 2 * .pi / 180),
            (a.latitude - b.latitude) * 111_195
        )
    }
    private func place(_ s: Int) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: Double(spots[s].point.y) / 4e6,
            longitude: Double(spots[s].point.x) / 4e6
        )
    }

    /// The line a ride between these two stations takes, in either direction, or between two of a longer line; nil: none is there.
    /// Of two side by side it is the one whose stations are nearest, and one for goods only where none carries people.
    func line(near a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Int? {
        guard Self.metres(a, b) > Self.shortest else { return nil }
        var best = Double.infinity, out: Int?
        for (i, l) in lines.enumerated() where l.kind != .drag {
            var from = (Double.infinity, -1), to = from
            for s in l.spots where spots[s].kind != .bend {
                let isStation = spots[s].kind == .station, more = isStation ? 0 : 30.0,
                    most = isStation ? Self.farthest.station : Self.farthest.support + more
                let p = place(s), x = Self.metres(p, a) + more, y = Self.metres(p, b) + more
                if x < min(from.0, most) { from = (x, s) }
                if y < min(to.0, most) { to = (y, s) }
            }
            guard from.1 != to.1, from.1 >= 0, to.1 >= 0 else { continue }
            let far = from.0 + to.0 + (l.kind == .goods ? 2 * Self.farthest.station : 0)
            if far < best { (best, out) = (far, i) }
        }
        return out
    }

    /// The lines a ride takes one after the other: the one of `line(near:_:)`, or, where the timetable has one ride over several sections with ropes of their own (Lenk–Leiterli), two or three that begin where the last one ends;
    /// each is ridden from one of its stations to another. Empty: none are there.
    func lines(near a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> [Int] {
        if let one = line(near: a, b) { return [one] }
        guard Self.metres(a, b) > Self.shortest else { return [] }
        let stations = lines.indices.filter { lines[$0].kind.rawValue < Kind.drag.rawValue }
            .flatMap { i in lines[i].spots.filter { spots[$0].kind == .station }.map { (
                line: i,
                at: $0,
                place: place($0)
            ) } }
        func near(_ c: CLLocationCoordinate2D,
                  _ most: Double) -> [(Int, Double)]
        {
            stations.indices.compactMap { let d = Self.metres(
                stations[$0].place,
                c
            ); return d < most ? ($0, d) : nil }
        }
        let start = near(a, Self.farthest.station), end = Dictionary(uniqueKeysWithValues: near(
            b,
            Self.farthest.station
        ))
        guard !start.isEmpty, !end.isEmpty else { return [] }
        var best = Double.infinity, out: [Int] = [], changes: [Int: [(Int, Double)]] = [:]
        /// On from a station where the last of these lines was entered, to the end with so many lines more.
        func ride(from s: Int, _ taken: [Int], _ far: Double, more: Int) {
            // (a line's stations follow each other)
            func leave(_ t: Int) {
                if more == 0 {
                    if let last = end[t], far + last < best { (best, out) = (far + last, taken) }
                    return
                }
                let next = changes[t] ?? near(stations[t].place, Self.change)
                changes[t] = next
                for (n, d) in next where far + d < best && !taken.contains(stations[n].line) { ride(
                    from: n,
                    taken + [stations[n].line],
                    far + d,
                    more: more - 1
                ) }
            }
            var t = s - 1
            while t >= 0, stations[t].line == stations[s].line { leave(t); t -= 1 }
            t = s + 1
            while t < stations.count, stations[t].line == stations[s].line { leave(t); t += 1 }
        }
        for more in 1 ... 2
            where out.isEmpty { for (s, d) in start { ride(from: s, [stations[s].line], d, more: more) } }
        return out
    }

    /// Metres above the sea of the rope between two spots that follow each other, at a part (0…1) of the way in the plan: a parabola, which a rope is within centimetres of.
    static func rope(_ a: Spot, _ b: Spot, at t: Double) -> Double {
        (Double(a.rope) + Double(b.rope - a.rope) * t - Double(a.sag) * 4 * t * (1 - t)) / 100
    }
}
