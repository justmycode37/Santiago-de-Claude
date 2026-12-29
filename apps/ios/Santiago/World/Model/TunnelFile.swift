import CoreLocation
import Foundation
import simd

/// The mouths of all rail and road tunnels of Switzerland and their galleries, in the app (`apps/ios/scripts/make-tunnels.py` makes the file from swisstopo's swissTLM3D and tells what is in it): for the
/// fronts that are drawn, and for the land that opens before them.
///
/// A front is a wall across the slope. Its places are metres east and north of its middle (`LocalFrame`) and above its floor; `right` is to the right of who goes in.
nonisolated struct TunnelFile: Sendable {
    /// What goes in.
    enum Way: UInt8, Sendable {
        case rail, narrow, motorway, road, lane, path
        var isRail: Bool { self == .rail || self == .narrow }
    }
    struct Front: Sendable {
        /// Quarters of a millionth of a degree, east and north.
        var at: SIMD2<Int32>
        /// Metres above the sea of its floor.
        var sea: Double
        var right: SIMD2<Double>
        /// Metres above the floor: the wall's top, and the top at its two ends; and how far it reaches there.
        var top: Double, left: Double, leftUp: Double, rightEnd: Double, rightUp: Double
        /// Metres behind it up to which the land is lower than the wall's top: that is filled up.
        var fill: Double
        var wings: Range<Int>, holes: Range<Int>
        /// Into the mountain.
        var inward: SIMD2<Double> { SIMD2(-right.y, right.x) }
        var place: CLLocationCoordinate2D { CLLocationCoordinate2D(
            latitude: Double(at.y) / 4e6,
            longitude: Double(at.x) / 4e6
        ) }
    }
    /// A wall that holds the slope beside the way in: from the front outwards, and its top there.
    struct Wing: Sendable { var from: SIMD3<Double>, to: SIMD3<Double> }
    struct Hole: Sendable {
        var way: Way
        var isArch: Bool
        /// One sees the other end.
        var isThrough: Bool
        /// A bridge ends right at it, or the land falls away there as under one.
        var meetsBridge: Bool
        /// The maps have its mouth further out, by up to 220 m, where the land is open.
        var isFurtherIn: Bool
        /// It only goes below another way.
        var isUnderpass: Bool
        /// Metres; `deep`: how far behind the front the land takes the tube in.
        var wide: Double, high: Double, deep: Double
        /// Metres behind the front up to which the land dips below the tube's ceiling here or there: over the tube it is raised. 0: nowhere.
        var earth: Double
        /// From here on the land lies over the way in, and goes.
        var before: SIMD3<Double>
        /// The tracks in it, metres to the right of its middle.
        var tracks: Range<Int>
        /// The middle of its floor, from the front inwards; where the tube stands free for longer than one looks in, of all of that.
        var line: Range<Int>
    }

    /// A piece of a gallery: a roof over the way, one side or both open. Its places are metres round `at`, too.
    struct Roof: Sendable {
        /// What is beyond an end of it.
        enum End: UInt8, Sendable { case open, more, tunnel }
        var way: Way
        var at: SIMD2<Int32>, sea: Double
        var isOpenLeft: Bool, isOpenRight: Bool
        var first: End, last: End
        /// Metres from the floor to the ceiling.
        var high: Double
        /// The ways in it, metres to the right of the first.
        var ways: [Double]
        var corners: Range<Int>
        var place: CLLocationCoordinate2D { CLLocationCoordinate2D(
            latitude: Double(at.y) / 4e6,
            longitude: Double(at.x) / 4e6
        ) }
    }
    /// A section of a gallery; between two of them all goes straight.
    struct Corner: Sendable {
        var left: SIMD2<Double>, right: SIMD2<Double>
        /// Metres above the roof's `sea`; metres from the left edge to the middle of the first way; and from the floor to the top of the roof, at both edges.
        var floor: Double, way: Double, leftUp: Double, rightUp: Double
        /// How high the highest way is that runs right beside the left and the right edge, from here to the next section: metres over the floor. nil: none does.
        var besideLeft: Double?, besideRight: Double?
        var middle: SIMD2<Double> { (left + right) / 2 }
    }

    /// A long tunnel of a road, from one mouth to the other: for who goes through it.
    struct Passage: Sendable { var way: Way, places: Range<Int> }

    /// A way that goes over a short tunnel's or an underpass's floor nearly along it, as far as it does: who is on it is not on the floor.
    struct Over: Sendable { var way: Way, places: Range<Int> }

    private(set) var overs: [Over] = []
    /// Of those: quarters of a millionth of a degree, east and north.
    private(set) var overPlaces: [SIMD2<Int32>] = []
    private(set) var passages: [Passage] = []
    /// Of the passages: quarters of a millionth of a degree, east and north, and centimetres above the sea.
    private(set) var places: [SIMD3<Int32>] = []
    private(set) var roofs: [Roof] = [], corners: [Corner] = []
    private(set) var fronts: [Front] = [], wings: [Wing] = [], holes: [Hole] = [], tracks: [Double] = [],
                     points: [SIMD3<Double>] = []
    /// Of each point of a floor: how many metres the ceiling is lower over it than at the front, since the land over it is.
    private(set) var lower: [Double] = []
    /// Whether nothing but underpasses goes in there.
    func isUnderpass(_ f: Front) -> Bool {
        holes[f.holes].allSatisfy(\.isUnderpass)
    }
    /// Another number for another file: what was made with it is made again.
    let fingerprint: UInt64

    static let version = 6
    /// Metres anything of a front may be away from its middle.
    private static let reach = 280.0

    /// nil for anything that is not such a file, or is damaged.
    init?(_ file: Data) {
        guard file.count > 12, file.starts(with: Array("SNTN".utf8)) else { return nil }
        let head = file.withUnsafeBytes { (
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))),
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        ) }
        guard head.0 == Self.version, head.1 > 48, head.1 < 32 << 20,
              let raw = try? (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
                  .decompressed(using: .zlib) as Data, raw.count == head.1 else { return nil }
        fingerprint = Self.fingerprint(of: file)
        guard raw.withUnsafeBytes({ read(Columns($0)) }) else { return nil }
    }

    /// The columns of the file one after the other, each with its length before it.
    private struct Columns {
        private let all: UnsafeRawBufferPointer
        private var at = 0, end = 0
        /// Something was not there.
        private(set) var isBroken = false
        var isAtTheEnd: Bool { !isBroken && at == end && end == all.count }

        init(_ all: UnsafeRawBufferPointer) {
            self.all = all
        }

        mutating func word() -> Int {
            guard at + 4 <= all.count else { isBroken = true; return 0 }
            defer { at += 4; end = max(end, at) }
            return Int(UInt32(littleEndian: all.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
        private mutating func number() -> Int {
            var out = 0, shift = 0
            while at < end, shift <= 28 {
                let b = all[at]
                at += 1
                out |= Int(b & 127) << shift
                shift += 7
                if b < 128 { return out }
            }
            isBroken = true
            return 0
        }
        /// The whole next column, of that many numbers.
        mutating func next(_ n: Int, folded: Bool = false) -> [Int] {
            guard !isBroken, at == end else { isBroken = true; return [] }
            let bytes = word()
            // (each number is a byte at least)
            guard !isBroken, bytes >= n, bytes <= all.count - at else { isBroken = true; return [] }
            end = at + bytes
            var out = [Int](repeating: 0, count: n)
            for i in 0 ..< n { let v = number(); out[i] = folded ? v >> 1 ^ -(v & 1) : v }
            isBroken = isBroken || at != end
            return isBroken ? [] : out
        }
    }

    private mutating func read(_ from: Columns) -> Bool {
        var c = from
        let n = (0 ..< 12).map { _ in c.word() }
        guard !c.isBroken, n[0] > 0, n.allSatisfy({ $0 < 1 << 20 }) else { return false }
        let lon = c.next(n[0], folded: true), lat = c.next(n[0], folded: true), sea = c.next(n[0], folded: true)
        let turn = c.next(n[0]), top = c.next(n[0]), left = c.next(n[0]), leftUp = c.next(n[0]), right = c.next(n[0]),
            rightUp = c.next(n[0]), fill = c.next(n[0]), parts = c.next(n[0])
        let wingAt = c.next(n[1] * 4, folded: true), wingUp = c.next(n[1] * 2, folded: true)
        let kind = c.next(n[2]), wide = c.next(n[2]), high = c.next(n[2]), deep = c.next(n[2]), earth = c.next(n[2]),
            many = c.next(n[2]), before = c.next(
                n[2] * 2,
                folded: true
            ), beforeUp = c.next(n[2], folded: true)
        let beside = c.next(n[3], folded: true), way = c.next(n[4] * 2, folded: true), wayUp = c.next(
            n[4],
            folded: true
        ), wayLow = c.next(n[4])
        let roof = Roofs(
            lon: c.next(n[5], folded: true),
            lat: c.next(n[5], folded: true),
            sea: c.next(n[5], folded: true),
            kind: c.next(n[5]),
            high: c.next(n[5]),
            many: c.next(n[5]),
            ways: c.next(n[7], folded: true),
            at: c.next(n[6] * 4, folded: true),
            floor: c.next(n[6], folded: true),
            way: c.next(n[6]),
            up: c.next(n[6] * 2),
            beside: c.next(n[6] * 2)
        )
        let through = c.next(n[8]), throughAt = c.next(n[9] * 2, folded: true), throughUp = c.next(n[9], folded: true),
            over = c.next(n[10]), overAt = c.next(
                n[11] * 2,
                folded: true
            )
        guard c.isAtTheEnd else { return false }

        // (a damaged file may well unpack: what no tunnel can have is not calculated with)
        func isNear(_ p: SIMD3<Double>) -> Bool {
            abs(p.x) < Self.reach && abs(p.y) < Self.reach && abs(p.z) < Self
                .reach
        }
        func metres(_ v: Int) -> Double {
            Double(v) / 100
        }
        tracks = beside.map(metres)
        guard tracks.allSatisfy({ abs($0) < 15 }) else { return false }
        for i in 0 ..< n[1] {
            let w = Wing(
                from: SIMD3(metres(wingAt[i * 4]), metres(wingAt[i * 4 + 1]), metres(wingUp[i * 2])),
                to: SIMD3(metres(wingAt[i * 4 + 2]), metres(wingAt[i * 4 + 3]), metres(wingUp[i * 2 + 1]))
            )
            guard isNear(w.from), isNear(w.to),
                  simd_distance(SIMD2(w.from.x, w.from.y), SIMD2(w.to.x, w.to.y)) > 0.1 else { return false }
            wings.append(w)
        }
        points.reserveCapacity(n[4]); lower.reserveCapacity(n[4])
        var (track, point) = (0, 0)
        for i in 0 ..< n[2] {
            let t = many[i] & 7, k = many[i] >> 3
            guard let w = Way(rawValue: UInt8(kind[i] & 7)), kind[i] < 256, (100 ... 3000).contains(wide[i]),
                  (150 ... 1500).contains(high[i]), (5 ... 2400).contains(deep[i]), earth[i] <= 400, k > 1,
                  track + t <= n[3], point + k <= n[4] else { return false }
            var at = SIMD3<Double>.zero, was = SIMD2<Double>.zero
            for j in point ..< point + k {
                let step = SIMD3(metres(way[j * 2]), metres(way[j * 2 + 1]), metres(wayUp[j])), flat = SIMD2(
                    step.x,
                    step.y
                )
                // (no line stands still or doubles back: what is built along it needs a direction everywhere)
                guard j == point || simd_length(flat) > 0.02 && simd_dot(flat, was) >= 0 else { return false }
                was = j == point ? .zero : flat
                at += step
                guard isNear(at), high[i] - wayLow[j] >= 130 else { return false }
                points.append(at)
                lower.append(metres(wayLow[j]))
            }
            let h = Hole(
                way: w,
                isArch: kind[i] & 8 != 0,
                isThrough: kind[i] & 16 != 0,
                meetsBridge: kind[i] & 32 != 0,
                isFurtherIn: kind[i] & 64 != 0,
                isUnderpass: kind[i] & 128 != 0,
                wide: metres(wide[i]),
                high: metres(high[i]),
                deep: Double(deep[i]) / 10,
                earth: Double(earth[i]) / 10,
                before: SIMD3(metres(before[i * 2]), metres(before[i * 2 + 1]), metres(beforeUp[i])),
                tracks: track ..< track + t,
                line: point ..< point + k
            )
            guard isNear(h.before) else { return false }
            holes.append(h)
            (track, point) = (track + t, point + k)
        }
        var (wing, hole, at) = (0, 0, SIMD3<Int>.zero)
        fronts.reserveCapacity(n[0])
        for i in 0 ..< n[0] {
            at = SIMD3(at.x &+ lon[i], at.y &+ lat[i], at.z &+ sea[i])
            let w = parts[i] & 3, h = parts[i] >> 2, a = Double(turn[i]) / 100 * .pi / 180
            guard Self.isInTheCountry(at), turn[i] < 36000, h > 0, wing + w <= n[1], hole + h <= n[2],
                  [top[i], leftUp[i], rightUp[i]].allSatisfy({ (50 ... 2500).contains($0) }),
                  [left[i], right[i]].allSatisfy({ (100 ... 6000).contains($0) }), fill[i] < 400 else { return false }
            fronts.append(Front(
                at: SIMD2(Int32(at.x), Int32(at.y)),
                sea: metres(at.z),
                right: SIMD2(cos(a), sin(a)),
                top: metres(top[i]),
                left: metres(left[i]),
                leftUp: metres(leftUp[i]),
                rightEnd: metres(right[i]),
                rightUp: metres(rightUp[i]),
                fill: Double(fill[i]) / 10,
                wings: wing ..< wing + w,
                holes: hole ..< hole + h
            ))
            (wing, hole) = (wing + w, hole + h)
        }
        return wing == n[1] && hole == n[2] && track == n[3] && point == n[4] && read(roof) && read(
            through,
            throughAt,
            throughUp
        ) && read(over, overAt)
    }

    private mutating func read(_ through: [Int], _ at: [Int], _ up: [Int]) -> Bool {
        var p = SIMD3<Int>.zero, i = 0
        for t in through {
            guard let way = Way(rawValue: UInt8(t & 7)), !way.isRail, way != .path, t >> 3 > 1,
                  i + (t >> 3) <= up.count else { return false }
            let all = i ..< i + (t >> 3)
            for j in all {
                p = SIMD3(p.x &+ at[j * 2], p.y &+ at[j * 2 + 1], p.z &+ up[j])
                guard Self.isInTheCountry(p) else { return false }
                places.append(SIMD3(Int32(p.x), Int32(p.y), Int32(p.z)))
            }
            passages.append(Passage(way: way, places: all))
            i = all.upperBound
        }
        return i == up.count
    }

    private mutating func read(_ over: [Int], _ at: [Int]) -> Bool {
        var p = SIMD2<Int>.zero, i = 0
        for t in over {
            guard let way = Way(rawValue: UInt8(t & 7)), t >> 3 > 1, i + (t >> 3) <= at.count / 2 else { return false }
            let all = i ..< i + (t >> 3)
            for j in all {
                p = SIMD2(p.x &+ at[j * 2], p.y &+ at[j * 2 + 1])
                guard Self.isInTheCountry(SIMD3(p.x, p.y, 100_000)) else { return false }
                overPlaces.append(SIMD2(Int32(p.x), Int32(p.y)))
            }
            overs.append(Over(way: way, places: all))
            i = all.upperBound
        }
        return i == at.count / 2
    }

    /// The columns of the galleries.
    private struct Roofs { var lon: [Int], lat: [Int], sea: [Int], kind: [Int], high: [Int], many: [Int], ways: [Int],
                               at: [Int], floor: [Int], way: [Int], up: [Int], beside: [Int]
    }
    private mutating func read(_ c: Roofs) -> Bool {
        var at = SIMD3<Int>.zero, corner = 0, way = 0
        func metres(_ v: Int) -> Double {
            Double(v) / 100
        }
        func high(_ v: Int) -> Double? {
            v > 0 ? 2 - Double(v - 1) / 10 : nil
        }
        for i in c.lon.indices {
            at = SIMD3(at.x &+ c.lon[i], at.y &+ c.lat[i], at.z &+ c.sea[i])
            let k = c.kind[i], ways = c.many[i] & 7, many = c.many[i] >> 3
            guard Self.isInTheCountry(at), k < 512, let w = Way(rawValue: UInt8(k & 7)), k >> 3 & 3 != 0,
                  let first = Roof.End(rawValue: UInt8(k >> 5 & 3)), let last = Roof.End(rawValue: UInt8(k >> 7)),
                  (200 ... 1200).contains(c.high[i]), many > 1, corner + many <= c.way.count,
                  way + ways <= c.ways.count else { return false }
            let beside = c.ways[way ..< way + ways].map(metres)
            guard beside.allSatisfy({ abs($0) < 20 }) else { return false }
            var p = SIMD4<Double>.zero, floor = 0.0, before = SIMD2<Double>.zero
            for j in corner ..< corner + many {
                let was = p
                p += SIMD4(
                    metres(c.at[j * 4]),
                    metres(c.at[j * 4 + 1]),
                    metres(c.at[j * 4 + 2]),
                    metres(c.at[j * 4 + 3])
                )
                floor += metres(c.floor[j])
                let e = Corner(
                    left: SIMD2(p.x, p.y),
                    right: SIMD2(p.z, p.w),
                    floor: floor,
                    way: metres(c.way[j]),
                    leftUp: metres(c.up[j * 2]),
                    rightUp: metres(c.up[j * 2 + 1]),
                    besideLeft: high(c.beside[j * 2]),
                    besideRight: high(c.beside[j * 2 + 1])
                ), wide = simd_distance(e.left, e.right)
                guard simd_reduce_max(simd_abs(p)) < Self.reach, abs(floor) < 100, (2 ... 45).contains(wide),
                      e.way < wide, (200 ... 4000).contains(c.up[j * 2]), (200 ... 4000).contains(c.up[j * 2 + 1]),
                      c.beside[j * 2] < 256, c.beside[j * 2 + 1] < 256 else { return false }
                // (each a step further than the one before, on the middle and on both edges; it does not double back, and lies across the way: a piece between two that lie along it would have no face)
                if j > corner {
                    let (left, right) = (SIMD2(was.x, was.y), SIMD2(was.z, was.w)), go = e.middle - (left + right) / 2,
                        long = simd_length(go)
                    func isAcross(_ d: SIMD2<Double>) -> Bool {
                        abs(go.x * d.y - go.y * d.x) > 0.2 * long *
                            simd_length(d)
                    }
                    guard long > 0.05, simd_distance(left, e.left) > 0.005, simd_distance(right, e.right) > 0.005,
                          simd_dot(
                              go,
                              before
                          ) >= 0, isAcross(right - left), isAcross(e.right - e.left), simd_dot(
                              right - left,
                              e.right - e.left
                          ) > 0 else { return false }
                    before = go
                }
                corners.append(e)
            }
            roofs.append(Roof(
                way: w,
                at: SIMD2(Int32(at.x), Int32(at.y)),
                sea: metres(at.z),
                isOpenLeft: k & 8 != 0,
                isOpenRight: k & 16 != 0,
                first: first,
                last: last,
                high: metres(c.high[i]),
                ways: [0] + beside,
                corners: corner ..< corner + many
            ))
            (corner, way) = (corner + many, way + ways)
        }
        return corner == c.way.count && way == c.ways.count
    }
    private static func isInTheCountry(_ p: SIMD3<Int>) -> Bool {
        (23_000_000 ... 43_000_000)
            .contains(p.x) && (182_000_000 ... 192_000_000).contains(p.y) && (10_000 ... 470_000).contains(p.z)
    }

    /// The number of a file.
    static func fingerprint(of file: Data) -> UInt64 {
        file.withUnsafeBytes { $0.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 } }
    }
    /// That of the app's, for what is kept on the disk: worked out from its bytes, in a fraction of what it takes to read it. (Still not for the main thread.)
    static let appFingerprint: UInt64 = bytes().map { fingerprint(of: $0) } ?? 0

    static func app() -> TunnelFile? {
        bytes().flatMap(TunnelFile.init)
    }

    /// The app's; without an app round this the repo's, if a test says where that is.
    private static func bytes() -> Data? {
        (Bundle.main.url(forResource: "tunnels", withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(
            forResource: "tunnels",
            withExtension: "bin"
        )
            ?? ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { URL(filePath: $0 + "/Map/tunnels.bin") })
            .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
    }
}

/// Which fronts are where.
nonisolated struct TunnelIndex: Sendable {
    let file: TunnelFile
    /// Squares whose fronts are drawn together, some 3.3 km; and those the land asks by, a quarter of that.
    static let level = 13, fine = 15
    struct Cell: Sendable {
        var fronts: [Int32] = [], roofs: [Int32] = []
        /// Metres above the sea.
        var low = Double.infinity, high = -Double.infinity

        /// Where one of them is: on Mercator's square, on the earth, and its height above the sea.
        struct Spot: Sendable { let at: SIMD2<Double>, place: CLLocationCoordinate2D, sea: Double }
        /// The tunnels' fronts, and the galleries and underpasses, for which the land opens only on finer tiles.
        fileprivate(set) var plain: [Spot] = [], others: [Spot] = []
    }
    private(set) var cells: [TileKey: Cell] = [:]
    /// Metres something of a front or a gallery may be beside the square its middle is in: a tube that stands free, or half a piece of a gallery.
    static let beside = 122.0
    private var near: [SIMD2<Int32>: [Int32]] = [:], nearRoofs: [SIMD2<Int32>: [Int32]] = [:]
    let floors: TunnelFloors

    /// The app's, read once, by whoever is first.
    static let app = TunnelFile.app().map(TunnelIndex.init)

    init(_ file: TunnelFile) {
        (self.file, floors) = (file, TunnelFloors(file))
        for (i, f) in file.fronts
            .enumerated()
        {
            put(f.place, f.sea, \.near, file.isUnderpass(f) ? \.others : \.plain) {
                $0.fronts.append(Int32(i)); return Int32(i)
            }
        }
        for (i, r) in file.roofs
            .enumerated() { put(r.place, r.sea, \.nearRoofs, \.others) { $0.roofs.append(Int32(i)); return Int32(i) } }
    }
    /// The square a point of Mercator's square is in.
    static func square(of p: SIMD2<Double>) -> TileKey {
        let n = Double(1 << level); return TileKey(
            level,
            Int(p.x * n),
            Int(p.y * n)
        )
    }
    private mutating func put(
        _ place: CLLocationCoordinate2D,
        _ sea: Double,
        _ to: WritableKeyPath<TunnelIndex, [SIMD2<Int32>: [Int32]]>,
        _ kind: WritableKeyPath<Cell, [Cell.Spot]>,
        _ add: (inout Cell) -> Int32
    ) {
        let p = SIMD2(LocalFrame.x(place.longitude), LocalFrame.y(place.latitude)), k = Self.square(of: p),
            fine = Double(1 << Self.fine)
        var c = cells[k] ?? Cell()
        let i = add(&c)
        c[keyPath: kind].append(Cell.Spot(at: p, place: place, sea: sea))
        (c.low, c.high) = (min(c.low, sea - 40), max(c.high, sea + 40))
        cells[k] = c
        self[keyPath: to][SIMD2(Int32(p.x * fine), Int32(p.y * fine)), default: []].append(i)
    }

    /// The fronts whose middle lies in a part of Mercator's square, or at most so many metres beside it, by their number.
    func fronts(in r: MercatorRect, room: Double) -> [Int] {
        some(in: r, room, near) { file.fronts[$0].place }
    }
    /// The same for the pieces of galleries.
    func roofs(in r: MercatorRect, room: Double) -> [Int] {
        some(in: r, room, nearRoofs) { file.roofs[$0].place }
    }

    private func some(
        in r: MercatorRect,
        _ room: Double,
        _ near: [SIMD2<Int32>: [Int32]],
        _ place: (Int) -> CLLocationCoordinate2D
    ) -> [Int] {
        let wide = room / LocalFrame.equatorM * cosh(.pi * (1 - r.north - r.south)), n = Double(1 << Self.fine)
        let a = SIMD2(r.west - wide, r.north - wide), b = SIMD2(r.east + wide, r.south + wide), x0 = Int32(a.x * n),
            x1 = Int32(b.x * n), y0 = Int32(a.y * n), y1 = Int32(b.y * n)
        guard x1 >= x0, y1 >= y0 else { return [] }
        var out: [Int] = []
        func add(_ some: [Int32]) {
            for i in some { let p = place(Int(i)), x = LocalFrame.x(p.longitude),
                                y = LocalFrame.y(p.latitude); if x >= a.x, x <= b.x, y >= a.y,
                                y <= b.y { out.append(Int(i)) }
            }
        }
        if Int(x1 - x0 + 1) * Int(y1 - y0 + 1) > near.count { near.values.forEach(add) }
        else { for y in y0 ... y1 { for x in x0 ... x1 { if let some = near[SIMD2(
            x,
            y
        )] { add(some) } } } }
        return out.sorted()
    }
}
