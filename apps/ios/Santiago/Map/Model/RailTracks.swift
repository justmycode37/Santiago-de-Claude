import CoreLocation
import Foundation
import simd

/// The middle line of every track of Switzerland with its height above the sea, in tunnels and on bridges too (swisstopo's swissTLM3D; `apps/ios/scripts/make-rails.py` makes the file and tells
/// what is in it): what a train's height is taken from.
nonisolated struct RailTracks: Sendable {
    struct Kind: OptionSet, Sendable {
        let rawValue: UInt8
        static let bridge = Kind(rawValue: 1), under = Kind(rawValue: 2), inside = Kind(rawValue: 4),
                   tram = Kind(rawValue: 8), rack = Kind(rawValue: 16), funicular = Kind(rawValue: 32)
    }
    /// A track beside a place. `point`: the one of all points it lies after.
    struct Spot: Sendable { var line: Int32, point: Int32, kind: Kind, sea: Double, away: Double, along: Double }

    private var starts: [Int32] = [0], kinds: [Kind] = []
    /// Millionths of a degree to the east and to the north, and steps of 5 cm above the sea.
    private var points: [SIMD3<Int32>] = []
    /// The pieces between two points by the squares they come near, sorted: the square, the line, the first point.
    private var squares: [Entry] = []
    private struct Entry: Sendable { var square: UInt64, line: Int32, point: Int32 }
    /// Millionths of a degree: some 230 by 220 metres.
    private static let wide: Int32 = 3000, tall: Int32 = 2000
    var count: Int { kinds.count }
    var pointCount: Int { points.count }

    /// nil: not such a file, or a damaged one.
    init?(_ file: Data) {
        guard file.count > 12, file.starts(with: Array("SNRL".utf8)) else { return nil }
        func word(_ d: Data, _ at: Int) -> Int {
            Int(UInt32(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(
                fromByteOffset: at,
                as: UInt32.self
            ) }))
        }
        guard word(file, 4) == 1, case let size = word(file, 8), size > 8, size < 64 << 20,
              let raw = try? (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
                  .decompressed(using: .zlib) as Data, raw.count == size else { return nil }
        let isWhole = raw.withUnsafeBytes { read($0) }
        guard isWhole, sort() else { return nil }
    }

    private mutating func read(_ all: UnsafeRawBufferPointer) -> Bool {
        var at = 8, end = 8, isBroken = false
        func word(_ i: Int) -> Int {
            Int(UInt32(littleEndian: all.loadUnaligned(fromByteOffset: i, as: UInt32.self)))
        }
        func next() {
            isBroken = isBroken || at != end
            guard end + 4 <= all.count, case let n = word(end),
                  end + 4 + n <= all.count else { isBroken = true; at = end; return }
            (at, end) = (end + 4, end + 4 + n)
        }
        func byte() -> UInt8 {
            guard at < end else { isBroken = true; return 0 }; defer { at += 1 }; return all[at]
        }
        func number() -> Int {
            var out = 0, shift = 0
            while true {
                let b = byte()
                out |= Int(b & 127) << shift
                shift += 7
                if b < 128 { return out >> 1 ^ -(out & 1) }
                if shift > 35 { isBroken = true; return 0 }
            }
        }
        let n = word(0), m = word(4)
        guard n > 0, n < 1 << 20, m >= 2 * n, m < 1 << 23 else { return false }
        next()
        guard !isBroken else { return false }
        starts.reserveCapacity(n + 1)
        for _ in 0 ..<
            n
        { let k = number(); guard k > 1,
                                  k <= m - Int(starts[starts.count - 1])
            else { return false }; starts.append(starts[starts.count - 1] + Int32(k))
        }
        guard Int(starts[n]) == m else { return false }
        next()
        guard !isBroken, end - at == n else { return false }
        kinds = (0 ..< n).map { _ in Kind(rawValue: byte()) }
        points = [SIMD3<Int32>](repeating: .zero, count: m)
        let there = [5_000_000 ... 12_000_000, 45_000_000 ... 48_500_000, 0 ... 100_000]
        for axis in 0 ..< 3 {
            next()
            guard !isBroken else { return false }
            var v = 0
            for i in 0 ..<
                m { v += number(); guard there[axis].contains(v) else { return false }; points[i][axis] = Int32(v) }
        }
        return !isBroken && at == end
    }

    private static func key(_ x: Int32,
                            _ y: Int32) -> UInt64
    {
        UInt64(UInt32(bitPattern: x)) << 32 | UInt64(UInt32(bitPattern: y))
    }

    /// false: pieces that go across the whole country, as only a damaged file has them.
    private mutating func sort() -> Bool {
        let most = points.count * 4 + 100
        squares.reserveCapacity(points.count * 5 / 4)
        for l in kinds.indices { for p in starts[l] ..< starts[l + 1] - 1 {
            let a = points[Int(p)], b = points[Int(p) + 1], low = simd_min(a, b), high = simd_max(a, b)
            guard squares
                .count + (Int(high.x / Self.wide - low.x / Self.wide) + 1) *
                (Int(high.y / Self.tall - low.y / Self.tall) + 1) <= most else { return false }
            for x in low.x / Self.wide ... high.x / Self
                .wide
            { for y in low.y / Self.tall ... high.y / Self.tall { squares.append(Entry(
                square: Self.key(x, y),
                line: Int32(l),
                point: p
            )) } }
        } }
        squares.sort { ($0.square, $0.point) < ($1.square, $1.point) }
        return true
    }

    /// The nearest place of each line no more than `room` metres from here that runs in this direction or against it. - Parameter toward: metres east and north, of any length
    func near(_ c: CLLocationCoordinate2D, toward: SIMD2<Double>, room: Double, into out: inout [Spot]) {
        out.removeAll(keepingCapacity: true)
        guard room >= 0, room < 10_000, abs(c.latitude) < 80, abs(c.longitude) < 180 else { return }
        let m = SIMD2(cos(c.latitude * .pi / 180), 1) * 0.111_320, q = SIMD2(c.longitude * 1e6, c.latitude * 1e6),
            far = simd_length(toward), reach = SIMD2(
                room,
                room
            ) / m
        for x in Int32((q.x - reach.x) / Double(Self.wide)) ...
            Int32((q.x + reach.x) / Double(Self.wide))
        {
            for y in Int32((q.y - reach.y) / Double(Self.tall)) ... Int32((q.y + reach.y) / Double(Self.tall)) {
                let k = Self.key(x, y)
                var low = 0, up = squares.count
                while low < up { let i = (low + up) / 2; if squares[i].square < k { low = i + 1 } else { up = i } }
                while low < squares.count, squares[low].square == k {
                    let e = squares[low], a = points[Int(e.point)], b = points[Int(e.point) + 1]
                    low += 1
                    let u = (SIMD2(Double(a.x), Double(a.y)) - q) * m, d = SIMD2(
                        Double(b.x &- a.x),
                        Double(b.y &- a.y)
                    ) * m,
                        l2 = simd_length_squared(d)
                    guard l2 > 0 else { continue }
                    let t = min(1, max(0, -simd_dot(u, d) / l2)), away = simd_length(u + d * t)
                    guard away <= room else { continue }
                    let s = Spot(
                        line: e.line,
                        point: e.point,
                        kind: kinds[Int(e.line)],
                        sea: (Double(a.z) + Double(b.z &- a.z) * t) / 20,
                        away: away,
                        along: far > 0 ? abs(simd_dot(d, toward)) / (l2.squareRoot() * far) : 1
                    )
                    if let i = out.firstIndex(where: { $0.line == s.line }) { if away < out[i].away { out[i] = s } }
                    else { out.append(s) }
                }
            }
        }
    }

    // MARK: The lines themselves, for the net they make (`TrackNet`)

    func points(of line: Int32)
        -> ArraySlice<SIMD3<Int32>>
    {
        points[Int(starts[Int(line)]) ..< Int(starts[Int(line) + 1])]
    }
    func kind(of line: Int32) -> Kind {
        kinds[Int(line)]
    }

    /// A place on a line: between its points `point` and the next one, a share `t` of the way.
    struct Place: Sendable { var line: Int32, point: Int, t: Double, away: Double, toward: SIMD2<Double> }

    /// The nearest place of each line within `room` metres. `toward` of each: the way the line goes there, a metre long, to the east and to the north.
    func places(near c: CLLocationCoordinate2D, room: Double) -> [Place] {
        guard room >= 0, room < 10_000, abs(c.latitude) < 80, abs(c.longitude) < 180 else { return [] }
        var out: [Place] = []
        let m = SIMD2(cos(c.latitude * .pi / 180), 1) * 0.111_320, q = SIMD2(c.longitude * 1e6, c.latitude * 1e6),
            reach = SIMD2(
                room,
                room
            ) / m
        for x in Int32((q.x - reach.x) / Double(Self.wide)) ...
            Int32((q.x + reach.x) / Double(Self.wide))
        {
            for y in Int32((q.y - reach.y) / Double(Self.tall)) ... Int32((q.y + reach.y) / Double(Self.tall)) {
                let k = Self.key(x, y)
                var low = 0, up = squares.count
                while low < up { let i = (low + up) / 2; if squares[i].square < k { low = i + 1 } else { up = i } }
                while low < squares.count, squares[low].square == k {
                    let e = squares[low], a = points[Int(e.point)], b = points[Int(e.point) + 1]
                    low += 1
                    let u = (SIMD2(Double(a.x), Double(a.y)) - q) * m, d = SIMD2(
                        Double(b.x &- a.x),
                        Double(b.y &- a.y)
                    ) * m,
                        l2 = simd_length_squared(d)
                    guard l2 > 0 else { continue }
                    let t = min(1, max(0, -simd_dot(u, d) / l2)), away = simd_length(u + d * t)
                    guard away <= room else { continue }
                    let p = Place(
                        line: e.line,
                        point: Int(e.point - starts[Int(e.line)]),
                        t: t,
                        away: away,
                        toward: d / l2.squareRoot()
                    )
                    if let i = out.firstIndex(where: { $0.line == p.line }) { if away < out[i].away { out[i] = p } }
                    else { out.append(p) }
                }
            }
        }
        return out.sorted { $0.away < $1.away }
    }

    // MARK: Once in memory

    /// The app's own, some 12 MB, for whoever needs it to keep: read once, away from the main thread, for all who have it at the same time, and gone with the last of them. nil without an app round this.
    static func load() async -> RailTracks? {
        await app.get()
    }
    private static let app = Shared {
        (Bundle.main.url(forResource: "rails", withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(
            forResource: "rails",
            withExtension: "bin"
        ))
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(RailTracks.init)
    }

    /// Whoever has the tracks has this too: as long as it lives they are in memory.
    private final class Kept: Sendable {
        let tracks: RailTracks
        init(_ tracks: RailTracks) {
            self.tracks = tracks
        }
    }
    private var kept: Kept?
    /// Whether both are the same ones in memory, not only alike.
    static func isOne(_ a: RailTracks, _ b: RailTracks) -> Bool {
        a.points.withUnsafeBufferPointer { p in
            b.points.withUnsafeBufferPointer { p.baseAddress == $0.baseAddress }
        }
    }
    private init(kept: Kept) {
        self = kept.tracks; self.kept = kept
    }

    actor Shared {
        private weak var kept: Kept?
        private var reading: Task<Kept?, Never>?
        private let read: @Sendable () async -> RailTracks?
        init(_ read: @escaping @Sendable @concurrent () async -> RailTracks?) {
            self.read = read
        }

        func get() async -> RailTracks? {
            if let kept { return RailTracks(kept: kept) }
            let task = reading ?? Task { [read] in await read().map { Kept($0) } }
            reading = task
            let new = await task.value
            // (it holds them itself for as long as it is kept)
            if reading == task { (reading, kept) = (nil, new) }
            return new.map { RailTracks(kept: $0) }
        }
    }
}
