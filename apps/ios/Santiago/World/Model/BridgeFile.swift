import CoreLocation
import Foundation
import simd

/// The decks of all bridges of Switzerland, in the app (`apps/ios/scripts/make-bridges.py` makes the file from swisstopo's swissTLM3D and tells what is in it): for the
/// bridges that are drawn, and for the height of what runs on them, with or without a connection.
nonisolated struct BridgeFile: Sendable {
    /// What runs on it.
    enum Way: UInt8, Sendable { case rail, narrow, motorway, road, lane, path, stairs, tram }
    /// Several of them, a bit each: asked for a thousand times in a frame.
    struct Ways: OptionSet, Sendable {
        let rawValue: UInt8
        init(rawValue: UInt8) {
            self.rawValue = rawValue
        }
        init(_ all: Way...) {
            rawValue = all.reduce(0) { $0 | 1 << $1.rawValue }
        }
        func has(_ w: Way) -> Bool {
            rawValue & 1 << w.rawValue != 0
        }
        static let rails = Ways(.rail, .narrow, .tram), roads = Ways(.motorway, .road, .lane), paths = Ways(
            .path,
            .stairs,
            .lane,
            .road
        )
    }
    /// (a dam is no bridge: the track between two of them, where the land's model has it too low. Nor is a ramp: the way behind an abutment, up on a bank which that model lacks or has too low,
    /// from the bridge's end to where the land has come up to it. Both are closed down to the land, a ramp with sloping sides.)
    enum Structure: UInt8, Sendable {
        case plain, beam, arch, truss, suspension, cable, dam, ramp
        var isBank: Bool { self == .dam || self == .ramp }
    }
    /// Of each end, the first and the last.
    struct Ends: Equatable, Sendable { var first = false, last = false }
    /// One line of the survey: a track, a carriageway, a footpath.
    struct Piece: Sendable {
        var way: Way, structure: Structure
        /// Another piece goes on at its first and at its last end; where none does, the land begins.
        var goesOn: Ends
        /// Metres.
        var width: Float
        /// The first eight digits of swisstopo's UUID.
        var id: UInt32
        /// What it lies on with others beside it; nil: on its own.
        var body: Int?
        var points: Range<Int>
        /// No map calls it a bridge: a part of a way that hangs over the land, since the survey has the road below as an underpass (Feldstrasse in Zug).
        var isCut = false
        /// What the maps call a tunnel or an underpass goes through below it at the height of the land; a real tunnel is far deeper.
        var isOpenBelow = false
        /// A funicular's: its ends stay as high as they are measured, for its cars keep to the track and not to the land.
        var isFunicular = false
        /// Metres its slab reaches beyond `width` to the left and to the right: to the survey's outline of the bridge where that is known, with its footways and parapets; else the usual ones of its kind.
        var margins = SIMD2<Float>.zero
        /// Metres the road is wide as the ground's picture has it where it goes on on the land; 0: as wide as the deck.
        var painted: Float = 0
        /// What holds it, for one on its own. nil: not known, it gets the usual spans; one that needs no pier has a `Build` without supports.
        var build: Int?
    }
    /// What several pieces side by side lie on.
    struct Body: Sendable { var structure: Structure, goesOn: Ends, points: Range<Int>, isFunicular = false,
                                build: Int? = nil
    }

    /// How a bridge stands: of a body, or of a piece on its own.
    struct Build: Sendable {
        /// Its supports are those of a survey or of a named source, and there are no others; else they are worked out: at the usual distances for its kind, and not in what runs below.
        var isMeasured: Bool
        /// Its arch or its truss stands over the deck, and the deck runs through it; else it is under the deck.
        var isAbove: Bool
        /// Metres from the top to the bottom of its truss or its beams; 0: not known.
        var depth: Float
        /// In the order in which they come along the line. None: it spans from one end to the other. Several may be side by side at one place.
        var supports: Range<Int>
    }
    struct Support: Sendable, Equatable {
        /// `pier`: from the land to the deck; of a bridge of arches (`Structure.arch`) there is an arch between each and the next one. `foot`: where a single great arch begins or ends: two that follow each other are
        /// the two feet of one arch, and piers between them stand on that. `pylon`: a pier that goes on over the deck and holds its ropes.
        enum Kind: UInt8, Sendable { case pier, foot, pylon }
        var kind: Kind, isRound = false
        /// Metres along the line of the body or the piece from its first point, and to the right of it (to the left: below 0).
        var at: Float, beside: Float = 0
        /// Metres it is thick along the line and wide across it; 0: not known, the usual ones. Without a width and beside the middle by nothing it stands for as many side by side as such a deck needs.
        var long: Float = 0, wide: Float = 0
        /// It stands turned by so much against the line, as a pier between the lanes of a road that crosses at a slant does: radians, seen from above against the clock.
        var turn: Float = 0
        /// A pylon: metres above the deck. A foot: metres under the deck where the arch begins; 0: at the land.
        var high: Float = 0
    }
    /// Quarters of a millionth of a degree to the east and to the north, and centimetres above the sea.
    typealias Point = SIMD3<Int32>

    private(set) var pieces: [Piece] = [], bodies: [Body] = []
    private(set) var points: [Point] = [], spines: [Point] = []
    /// Centimetres a body reaches to the left and to the right of its line.
    private(set) var sides: [SIMD2<Int32>] = []
    private(set) var builds: [Build] = [], supports: [Support] = []
    /// Deterministic FNV-1a hash of the raw file bytes, computed once off the main thread on load.
    let fingerprint: UInt64
    static let version = 3
    /// Whether a piece's ends stay as high as they are measured: a funicular's, and what lies on one body with it, or it would come down through that.
    func stays(_ i: Int) -> Bool {
        pieces[i].isFunicular || pieces[i].body.map { bodies[$0].isFunicular } ?? false
    }
    /// What there can be: round Switzerland and the heights of its land, as `Point` counts; and centimetres of a width.
    private static let there = [5 * 4_000_000 ... 12 * 4_000_000, 45 * 4_000_000 ... 48 * 4_000_000, 0 ... 500_000],
                       widest = 10_000
    /// Decimetres along a bridge, and of a pylon or down to an arch's foot.
    private static let longest = 100_000, tallest = 3_000

    /// nil: not such a file, or a damaged one.
    init?(_ file: Data) {
        guard file.count > 12, file.starts(with: Array("SNBR".utf8)) else { return nil }
        let head = file.withUnsafeBytes { (
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))),
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        ) }
        guard head.0 == Self.version, head.1 > 8, head.1 < 64 << 20,
              let raw = try? (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
                  .decompressed(using: .zlib) as Data, raw.count == head.1 else { return nil }
        fingerprint = Self.hash(file)
        let isWhole = raw.withUnsafeBytes { read(Columns($0)) }
        guard isWhole else { return nil }
    }

    private static func hash(_ data: Data) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt64) {
            h ^= v; h &*= 0x0000_0100_0000_01b3
        }
        mix(UInt64(Self.version))
        mix(UInt64(data.count))
        data.withUnsafeBytes { raw in
            let n = raw.count
            var i = 0
            while i + 8 <= n { mix(raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)); i += 8 }
            while i < n { mix(UInt64(raw[i])); i += 1 }
        }
        return h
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
            (self.all, at, end) = (all, min(8, all.count), min(8, all.count))
        }

        mutating func next() {
            isBroken = isBroken || at != end
            at = end
            guard at + 4 <= all.count else { isBroken = true; return }
            let n = Int(word())
            (at, end) = (end + 4, end + 4 + n)
            if end > all.count { (isBroken, end) = (true, at) }
        }
        private func word() -> UInt32 {
            UInt32(littleEndian: all.loadUnaligned(fromByteOffset: at, as: UInt32.self))
        }
        mutating func word4() -> UInt32 {
            guard at + 4 <= end else { isBroken = true; return 0 }
            defer { at += 4 }
            return word()
        }
        mutating func byte() -> UInt8 {
            guard at < end else { isBroken = true; return 0 }
            defer { at += 1 }
            return all[at]
        }
        mutating func number() -> Int {
            var out = 0, shift = 0
            while true {
                let b = byte()
                out |= Int(b & 127) << shift
                shift += 7
                if b < 128 { return out }
                if shift > 28 { isBroken = true; return 0 }
            }
        }
        mutating func step() -> Int {
            let v = number(); return v >> 1 ^ -(v & 1)
        }
        func start() -> (Int, Int) {
            all.count < 8 ? (0, 0) : (
                Int(UInt32(littleEndian: all.loadUnaligned(fromByteOffset: 0, as: UInt32.self))),
                Int(UInt32(littleEndian: all.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            )
        }
    }

    private mutating func read(_ from: Columns) -> Bool {
        var c = from
        let (n, m) = c.start()
        guard n > 0, n < 1 << 20, m < n else { return false }
        func ends(_ b: UInt8) -> Ends {
            Ends(first: b & 16 != 0, last: b & 32 != 0)
        }
        /// Ranges one after the other, from how long each is.
        func ranges(_ n: Int, _ c: inout Columns) -> [Range<Int>]? {
            var at = 0, out: [Range<Int>] = []
            out.reserveCapacity(n)
            for _ in 0 ..< n { let k = c.number(); guard k > 1 else { return nil }; out.append(at ..< at + k); at += k }
            return at < 1 << 23 ? out : nil
        }
        // (a damaged file may well unpack: what no bridge can have is not calculated with)
        var isRight = true
        func lines(_ n: Int, _ c: inout Columns) -> [Point] {
            var out = [Point](repeating: .zero, count: n)
            for axis in 0 ..<
                3
            {
                c
                    .next(); var v = 0; for i in 0 ..<
                    n
                {
                    v += c.step(); isRight = isRight && Self.there[axis]
                        .contains(v); out[i][axis] = Int32(truncatingIfNeeded: v)
                }
            }
            return out
        }
        c.next()
        guard let ofPieces = ranges(n, &c), !c.isBroken else { return false }
        c.next()
        let ways = (0 ..< n).map { _ in c.byte() }
        c.next()
        let structures = (0 ..< n).map { _ in c.byte() }
        c.next()
        let widths = (0 ..< n).map { _ in c.number() }
        c.next()
        let ids = (0 ..< n).map { _ in c.word4() }
        c.next()
        let on = (0 ..< n).map { _ in c.number() }
        guard !c.isBroken, on.allSatisfy({ $0 <= m }), widths.allSatisfy({ $0 <= Self.widest }) else { return false }
        for i in 0 ..< n {
            guard let way = Way(rawValue: ways[i] & 15),
                  let structure = Structure(rawValue: structures[i] & 127) else { return false }
            pieces.append(Piece(
                way: way,
                structure: structure,
                goesOn: ends(ways[i]),
                width: Float(widths[i]) / 100,
                id: ids[i],
                body: on[i] == 0 ? nil : on[i] - 1,
                points: ofPieces[i],
                isCut: ways[i] & 64 != 0,
                isOpenBelow: ways[i] & 128 != 0,
                isFunicular: structures[i] & 128 != 0
            ))
        }
        points = lines(ofPieces.last!.upperBound, &c)
        c.next()
        guard let ofBodies = ranges(m, &c), !c.isBroken else { return false }
        c.next()
        for r in ofBodies {
            let b = c.byte()
            guard b & 64 == 0, let structure = Structure(rawValue: b & 15) else { return false }
            bodies.append(Body(structure: structure, goesOn: ends(b), points: r, isFunicular: b & 128 != 0))
        }
        let k = ofBodies.last?.upperBound ?? 0
        spines = lines(k, &c)
        sides = [SIMD2<Int32>](repeating: .zero, count: k)
        for side in 0 ..<
            2
        {
            c
                .next(); var v = 0; for i in 0 ..<
                k
            {
                v += c.step(); isRight = isRight && (0 ... 2 * Self.widest)
                    .contains(v); sides[i][side] = Int32(truncatingIfNeeded: v)
            }
        }
        for side in 0 ..< 2 { c.next(); for i in 0 ..< n { pieces[i].margins[side] = Float(c.byte()) / 10 } }
        c.next()
        for i in 0 ..< n { pieces[i].painted = Float(c.byte()) / 10 }
        return isRight && stands(&c) && c.isAtTheEnd
    }

    /// Reads what holds them: the last columns.
    private mutating func stands(_ c: inout Columns) -> Bool {
        c.next()
        let count = c.number()
        guard count <= pieces.count + bodies.count else { return false }
        // (twice the number of a body, or of a piece and one more; each comes once)
        var owner = -1, owners: [Int] = []
        owners.reserveCapacity(count)
        for _ in 0 ..<
            count
        { let by = c.number(); owner += by; guard by > 0,
                                                  !c.isBroken else { return false }; owners.append(owner)
        }
        c.next()
        let kinds = (0 ..< count).map { _ in c.byte() }
        c.next()
        let depths = (0 ..< count).map { _ in c.number() }
        c.next()
        var at = 0
        for (k, o) in owners.enumerated() {
            let n = c.number(), i = o >> 1, isPiece = o & 1 == 1
            guard !c.isBroken, n < 1 << 12, kinds[k] < 4, depths[k] <= Self.tallest,
                  i < (isPiece ? pieces.count : bodies.count) else { return false }
            if isPiece { pieces[i].build = k } else { bodies[i].build = k }
            builds.append(Build(
                isMeasured: kinds[k] & 1 != 0,
                isAbove: kinds[k] & 2 != 0,
                depth: Float(depths[k]) / 10,
                supports: at ..< at + n
            ))
            at += n
        }
        guard at < 1 << 20 else { return false }
        c.next()
        supports.reserveCapacity(at)
        for _ in 0 ..< at {
            let b = c.byte()
            guard b & 0b1110_1100 == 0, let kind = Support.Kind(rawValue: b & 3) else { return false }
            supports.append(Support(kind: kind, isRound: b & 16 != 0, at: 0))
        }
        var isRight = true
        func metres(_ v: Int,
                    _ most: Int) -> Float
        {
            isRight = isRight && abs(v) <= most; return isRight ? Float(v) / 10 : 0
        }
        c.next()
        for b in builds { var s = 0; for i in b.supports { s = min(s + c.number(), 1 << 20); supports[i].at = metres(
            s,
            Self.longest
        ) } }
        c.next()
        for i in 0 ..< at { supports[i].beside = metres(c.step(), Self.widest / 10) }
        c.next()
        for i in 0 ..< at { supports[i].long = metres(c.number(), Self.widest / 10) }
        c.next()
        for i in 0 ..< at { supports[i].wide = metres(c.number(), Self.widest / 10) }
        c.next()
        // (in steps of two degrees, at most a right angle to either side)
        for i in 0 ..<
            at
        {
            let v = c.step(); isRight = isRight && abs(v) <= 45; supports[i].turn = isRight ? Float(v) * .pi / 90 : 0
        }
        c.next()
        for i in 0 ..< at { supports[i].high = metres(c.number(), Self.tallest) }
        return isRight
    }

    /// The app's; nil without an app round this.
    static func app() -> BridgeFile? {
        (Bundle.main.url(forResource: "bridges", withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(
            forResource: "bridges",
            withExtension: "bin"
        ))
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(BridgeFile.init)
    }

    static func place(_ p: Point) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: Double(p.y) / 4e6,
            longitude: Double(p.x) / 4e6
        )
    }
}

/// Which bridges are where, and how high one is on them.
nonisolated struct BridgeIndex: Sendable {
    let file: BridgeFile
    /// Squares whose bridges are drawn together: some 1.7 km.
    static let level = 14
    /// What is drawn of a square: bodies, and all pieces.
    struct Cell: Sendable {
        var bodies: [Int32] = [], pieces: [Int32] = []
        /// What they cover of Mercator's square, which may well be more than the square they belong to, and metres above the sea.
        private(set) var rect = MercatorRect(west: 1, north: 1, east: 0, south: 0), low = Double.infinity,
                         high = -Double.infinity
        /// (from the corners of what lies there: point by point it would take most of the time in which the world is made)
        private mutating func cover(_ from: BridgeFile.Point, _ to: BridgeFile.Point, _ wide: Double) {
            let a = BridgeFile.place(from), b = BridgeFile.place(to),
                r = wide / (LocalFrame.equatorM * cos(b.latitude * .pi / 180))
            rect = MercatorRect(
                west: min(rect.west, LocalFrame.x(a.longitude) - r),
                north: min(rect.north, LocalFrame.y(b.latitude) - r),
                east: max(rect.east, LocalFrame.x(b.longitude) + r),
                south: max(rect.south, LocalFrame.y(a.latitude) + r)
            )
            (low, high) = (min(low, Double(from.z) / 100), max(high, Double(to.z) / 100))
        }
        fileprivate mutating func add(body: Int, _ from: BridgeFile.Point, _ to: BridgeFile.Point, _ wide: Double) {
            bodies.append(Int32(body)); cover(
                from,
                to,
                wide
            )
        }
        fileprivate mutating func add(piece: Int, _ from: BridgeFile.Point, _ to: BridgeFile.Point, _ wide: Double) {
            pieces.append(Int32(piece)); cover(
                from,
                to,
                wide
            )
        }
    }

    /// The pieces by where they are, to look a place up in: squares of some 300 by 450 m, one list for all of them. (An array for each square, in a dictionary, has to be
    /// allocated and grown tens of thousands of times, and the world waits for this.)
    private struct Near {
        static let shift: Int32 = 14
        private var first = SIMD2<Int32>.zero, wide = 0, tall = 0
        /// Where each square's pieces begin in `all`, and after the last where they end.
        private var starts: [Int32] = [], all: [Int32] = []

        init() {}
        /// - Parameters: what each piece covers
        init(_ low: [SIMD2<Int32>], _ high: [SIMD2<Int32>]) {
            guard !low.isEmpty else { return }
            let first = low.reduce(SIMD2(repeating: .max)) { simd_min($0, $1) } &>> Self.shift,
                last = high.reduce(SIMD2(repeating: .min)) { simd_max(
                    $0,
                    $1
                ) } &>> Self.shift
            let wide = Int(last.x - first.x) + 1, tall = Int(last.y - first.y) + 1
            func each(_ i: Int, _ body: (Int) -> Void) {
                let a = low[i] &>> Self.shift &- first, b = high[i] &>> Self.shift &- first
                // (none is that long: a damaged file)
                guard b.x - a.x < 64, b.y - a.y < 64 else { return }
                for y in Int(a.y) ... Int(b.y) { for x in Int(a.x) ... Int(b.x) { body(y * wide + x) } }
            }
            var next = [Int32](repeating: 0, count: wide * tall + 1)
            for i in low.indices { each(i) { next[$0 + 1] += 1 } }
            for s in 1 ..< next.count { next[s] += next[s - 1] }
            starts = next
            all = [Int32](repeating: 0, count: Int(next[next.count - 1]))
            for i in low.indices { each(i) { all[Int(next[$0])] = Int32(i); next[$0] += 1 } }
            (self.first, self.wide, self.tall) = (first, wide, tall)
        }

        func at(_ p: SIMD2<Int32>) -> ArraySlice<Int32> {
            let s = p &>> Self.shift &- first, x = Int(s.x), y = Int(s.y)
            guard x >= 0, y >= 0, x < wide, y < tall else { return [] }
            return all[Int(starts[y * wide + x]) ..< Int(starts[y * wide + x + 1])]
        }
        /// The same for all squares of a box, given by its lowest and its highest corner, with the square.
        func each(_ low: SIMD2<Int32>, _ high: SIMD2<Int32>, _ body: (Int32, SIMD2<Int32>) -> Void) {
            let a = low &>> Self.shift, b = high &>> Self.shift
            for y in stride(from: a.y, through: b.y, by: 1) { for x in stride(from: a.x, through: b.x, by: 1) {
                let s = SIMD2(x, y) &- first
                guard s.x >= 0, s.y >= 0, s.x < wide, s.y < tall else { continue }
                let k = Int(s.y) * wide + Int(s.x)
                for i in Int(starts[k]) ..< Int(starts[k + 1]) { body(all[i], SIMD2(x, y)) }
            } }
        }
    }
    private(set) var cells: [TileKey: Cell] = [:]
    private var near = Near()
    /// Of each piece, as `Point` counts: what it covers.
    private var low: [SIMD2<Int32>] = [], high: [SIMD2<Int32>] = []
    /// The few that are cut out of the land (`Piece.isCut`).
    private var cut: [Int] = []
    /// The pieces' ids, sorted, and the square each is drawn in.
    private var ids: [(id: UInt32, square: TileKey)] = []
    /// A slip road as it is drawn: on beside the carriageway it runs into, where the survey's line turns square onto that one's middle (`BridgeJoints.Lane`). What drives there goes as the road does.
    struct Led: Sendable {
        /// Its line, and centimetres from that to its left and its right edge.
        var points: [BridgeFile.Point], sides: [SIMD2<Int32>]
        /// Metres at its two ends that are not the survey's (0: that end is as the survey has it), and metres the survey's line is long.
        var lanes: SIMD2<Double>, length: Double
        /// The carriageway's pieces.
        var onto: Set<Int>
        /// What it covers, as `Point` counts.
        fileprivate(set) var low = SIMD2<Int32>.zero, high = SIMD2<Int32>.zero
    }
    /// The few of which that is so, by piece; and by the squares of `Near` they reach into.
    private(set) var led: [Int: Led] = [:]
    /// The short pieces at the end of a bridge, and those before them.
    private(set) var chains: [Int: BridgeChain] = [:]
    private var ledNear: [SIMD2<Int32>: [Int]] = [:]

    /// - Parameter modelled: what a landmark's model stands for, or may (`BuildingMesh.key` of the ids)
    init(_ file: BridgeFile, modelled: Set<UInt64> = []) {
        self.file = file
        let squares = file.bodies.map { Self.key(
            file.spines[($0.points.lowerBound + $0.points.upperBound) / 2],
            Self.level
        ) }
        for (i, b) in file.bodies.enumerated() {
            var from = BridgeFile.Point(repeating: .max), to = BridgeFile.Point(repeating: .min), wide: Int32 = 0
            for j in b.points { from = simd_min(from, file.spines[j]); to = simd_max(to, file.spines[j]); wide = max(
                wide,
                file.sides[j].x,
                file.sides[j].y
            ) }
            cells[squares[i], default: Cell()].add(body: i, from, to, Double(wide) / 100)
        }
        low.reserveCapacity(file.pieces.count)
        high.reserveCapacity(file.pieces.count)
        ids.reserveCapacity(file.pieces.count)
        for (i, p) in file.pieces.enumerated() {
            // (with what it lies on: they come and go together)
            let square = p.body.map { squares[$0] } ?? self.square(i)
            var corner = BridgeFile.Point(repeating: .max), other = BridgeFile.Point(repeating: .min)
            for j in p.points { corner = simd_min(corner, file.points[j]); other = simd_max(other, file.points[j]) }
            cells[square, default: Cell()].add(piece: i, corner, other, Double(p.width) / 2 + 1)
            ids.append((p.id, square))
            if p.isCut { cut.append(i) }
            var a = SIMD2(corner.x, corner.y), b = SIMD2(other.x, other.y)
            // (and as far as its edge and a little more)
            let room = Self.room(Double(p.width) / 2)
            a &-= room
            b &+= room
            low.append(a)
            high.append(b)
        }
        near = Near(low, high)
        ids.sort { $0.id < $1.id }
        chains = BridgeChain.all(self)
        unchain(modelled)
        led = BridgeJoints.led(self)
        for i in led.keys.sorted() {
            var a = SIMD2<Int32>(repeating: .max), b = SIMD2<Int32>(repeating: .min), wide: Int32 = 0
            for p in led[i]!.points { a = simd_min(a, SIMD2(p.x, p.y)); b = simd_max(b, SIMD2(p.x, p.y)) }
            for s in led[i]!.sides { wide = max(wide, s.x, s.y) }
            let room = Self.room(Double(wide) / 100)
            (a, b) = (a &- room, b &+ room)
            (led[i]!.low, led[i]!.high) = (a, b)
            let from = a &>> Near.shift, to = b &>> Near.shift
            // (none is that long: a damaged file)
            guard to.x - from.x < 64, to.y - from.y < 64 else { continue }
            for y in from.y ... to.y { for x in from.x ... to.x { ledNear[SIMD2(x, y), default: []].append(i) } }
        }
    }
    /// A landmark's model stays as high as it is, so what is beside it comes to the land alone: these are in none of the `chains`, for whoever draws and whoever drives there alike.
    /// - Returns: the squares drawn otherwise from now on, and of which of these: a chain may lie in two of them
    @discardableResult mutating func unchain(_ keys: Set<UInt64>) -> [TileKey: Set<UInt32>] {
        let ids = Set(keys.map { UInt32(truncatingIfNeeded: $0 >> 16) })
        var out: [TileKey: Set<UInt32>] = [:]
        for (k, c) in ids.isEmpty ? [:] : chains {
            let both = [c.last, c.before], of = ids.intersection(both.map { file.pieces[$0].id })
            guard !of.isEmpty else { continue }
            chains[k] = nil
            for i in both { out[square(i), default: []].formUnion(of) }
        }
        return out
    }
    /// The square a piece that lies on no body is drawn in.
    private func square(_ i: Int) -> TileKey {
        let r = file.pieces[i].points; return Self.key(
            file.points[(r.lowerBound + r.upperBound) / 2],
            Self.level
        )
    }
    /// So many metres and as far as anything beside an edge is still asked for, in these units: 1 to the north is 2.8 cm, to the east 1.9.
    private static func room(_ half: Double) -> SIMD2<Int32> {
        SIMD2(
            Int32((half + beside.rails) / 0.019),
            Int32((half + beside.rails) / 0.0278)
        )
    }

    /// The squares in which something of these is a bridge, and which: what else a landmark or a station stands for (`WorldContext.replaced`) is none of the bridges' business.
    func squares(of keys: Set<UInt64>) -> [TileKey: Set<UInt32>] {
        var out: [TileKey: Set<UInt32>] = [:]
        for k in keys {
            let id = UInt32(truncatingIfNeeded: k >> 16)
            var low = 0, up = ids.count
            while low < up { let m = (low + up) / 2; if ids[m].id < id { low = m + 1 } else { up = m } }
            while low < ids.count, ids[low].id == id { out[ids[low].square, default: []].insert(id); low += 1 }
        }
        return out
    }

    static func key(_ p: BridgeFile.Point, _ level: Int) -> TileKey {
        key(BridgeFile.place(p), level)
    }
    static func key(_ p: CLLocationCoordinate2D, _ level: Int) -> TileKey {
        let n = Double(1 << level)
        return TileKey(level, Int(LocalFrame.x(p.longitude) * n), Int(LocalFrame.y(p.latitude) * n))
    }

    /// A place on a piece: which, metres above the sea, metres beside its middle, metres to its nearer end that meets the land (infinite: neither does), and how well it runs in the direction asked for (0…1).
    /// `last`: the piece that comes to the land there with its end `end`: this one, or a short one that goes on from it (`BridgeChain`); `length`: metres long is a deck with as much room for that.
    /// `right`: metres its middle lies to the right of where it goes. `sides`: of a slip road as it is drawn, metres it reaches to the left and to the right from there; `isLane`: there it is not the survey's.
    struct Spot: Sendable { var piece: Int, height: Double, beside: Double, toLand: Double, along: Double, last: Int,
                                end: Int, length: Double, right = 0.0, sides: SIMD2<Double>? = nil, isLane = false
    }
    /// Where a line comes nearest to a place: how near, its height there, metres along it, how well and how far to the right it runs, and between which two of its points; and how long it is.
    private struct Nearest { var away = Double.infinity, height = 0.0, here = 0.0, along = 1.0, right = 0.0,
                                 isBack = false, from = 0, part = 0.0, length = 0.0
    }
    /// - Parameter m: metres of one of the points' units
    @inline(__always) private static func nearest(
        _ points: [BridgeFile.Point],
        _ r: Range<Int>,
        _ q: SIMD2<Double>,
        _ m: SIMD2<Double>,
        _ toward: SIMD2<Double>,
        _ far: Double
    ) -> Nearest {
        var out = Nearest(), run = 0.0
        for j in r.dropLast() {
            let a = points[j], b = points[j + 1]
            let u = (SIMD2(Double(a.x), Double(a.y)) - q) * m, d = SIMD2(Double(b.x &- a.x), Double(b.y &- a.y)) * m,
                l2 = simd_length_squared(d), l = l2.squareRoot()
            let t = l2 > 0 ? min(1, max(0, -simd_dot(u, d) / l2)) : 0, away = simd_length(u + d * t)
            if away < out.away {
                (out.away, out.height, out.here, out.from, out.part) = (
                    away,
                    (Double(a.z) + Double(b.z &- a.z) * t) / 100,
                    run + l * t,
                    j,
                    t
                )
                let c = far > 0 && l > 0 ? simd_dot(d, toward) / (l * far) : 1, to = u + d * t
                (out.along, out.isBack) = (abs(c), c < 0)
                out.right = far > 0 ? (to.x * toward.y - to.y * toward.x) / far : 0
            }
            run += l
        }
        out.length = run
        return out
    }

    /// Calls `body` with every piece over or under a place, no further than `room` metres beside its edge.
    /// - Parameter asDrawn: slip roads where they are drawn (`led`): so whoever drives there asks. Else all as the survey has them.
    func each(
        at p: CLLocationCoordinate2D,
        toward: SIMD2<Double> = .zero,
        room: Double = 0,
        asDrawn: Bool = false,
        _ body: (Spot) -> Void
    ) {
        // (a tile may name points far outside of the world: they have no place in these numbers)
        guard abs(p.longitude) <= 180, abs(p.latitude) <= 90 else { return }
        let q = SIMD2(p.longitude * 4e6, p.latitude * 4e6), at = SIMD2(Int32(q.x), Int32(q.y)), list = near.at(at),
            lanes = asDrawn && !ledNear.isEmpty ? ledNear[at &>> Near.shift] ?? [] : []
        guard !list.isEmpty || !lanes.isEmpty else { return }
        // (metres of one of the points' units here)
        let m = SIMD2(cos(p.latitude * .pi / 180), 1) * (111_320 / 4e6), far = simd_length(toward)
        for i in list {
            let i = Int(i)
            guard at.x >= low[i].x, at.y >= low[i].y, at.x <= high[i].x, at.y <= high[i].y,
                  !asDrawn || led[i] == nil else { continue }
            let piece = file.pieces[i], n = Self.nearest(file.points, piece.points, q, m, toward, far)
            guard n.away <= Double(piece.width) / 2 + room else { continue }
            let to = toLand(i, n.here, n.length - n.here, n.length)
            body(Spot(
                piece: i,
                height: n.height,
                beside: n.away,
                toLand: to.far,
                along: n.along,
                last: to.last,
                end: to.end,
                length: to.length,
                right: n.right
            ))
        }
        for i in lanes {
            guard let l = led[i], at.x >= l.low.x, at.y >= l.low.y, at.x <= l.high.x, at.y <= l.high.y else { continue }
            let piece = file.pieces[i], n = Self.nearest(l.points, l.points.indices, q, m, toward, far)
            let a = SIMD2<Double>(l.sides[n.from]), s = (a + (SIMD2<Double>(l.sides[min(
                n.from + 1,
                l.sides.count - 1
            )]) - a) * n.part) / 100
            guard n.away <= max(s.x, s.y) + room else { continue }
            let to = toLand(i, n.here, n.length - n.here, l.length)
            body(Spot(
                piece: i,
                height: n.height,
                beside: n.away,
                toLand: to.far,
                along: n.along,
                last: to.last,
                end: to.end,
                length: to.length,
                right: n.right,
                sides: n.isBack ? SIMD2(s.y, s.x) : s,
                isLane: n.here < l.lanes.x || n.length - n.here < l.lanes.y
            ))
        }
    }

    /// Metres to the nearer end at which a piece, or the short one that goes on from it, comes to the land, and which end that is.
    /// - Parameters: metres from its first end and to its last one, and how long it is
    private func toLand(_ i: Int, _ here: Double, _ beyond: Double,
                        _ length: Double) -> (far: Double, last: Int, end: Int, length: Double)
    {
        let p = file.pieces[i]
        func to(_ e: Int, _ s: Double, isOn: Bool) -> (far: Double, last: Int, end: Int, length: Double) {
            guard let c = chains[i * 2 + e] else { return (isOn ? .infinity : s, i, e, length) }
            return (c.far + s, c.last, c.end, c.length)
        }
        // (the one in whose half it is; a damaged file may have a deck of no length)
        let a = to(0, here, isOn: p.goesOn.first), b = to(1, beyond, isOn: p.goesOn.last)
        return a.far * max(b.length, 1e-6) <= b.far * max(a.length, 1e-6) ? a : b
    }

    /// The slip roads that run out beside a carriageway and reach into a box as they are drawn, given by two of its corners.
    func lanes(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> [Int] {
        guard let one = Self.units(a), let two = Self.units(b) else { return [] }
        let from = simd_min(one, two), to = simd_max(one, two)
        return led
            .filter {
                $0.value.low.x <= to.x && $0.value.low.y <= to.y && $0.value.high.x >= from.x && $0.value.high.y >= from
                    .y
            }
            .keys.sorted()
    }
    /// nil: not in the world, or not a number.
    private static func units(_ p: CLLocationCoordinate2D) -> SIMD2<Int32>? {
        abs(p.longitude) <= 180 &&
            abs(p.latitude) <= 90 ? SIMD2(
                Int32(p.longitude * 4e6),
                Int32(p.latitude * 4e6)
            ) : nil
    }

    /// Calls `body` with each piece that may reach into a box, given by two of its corners: for who has many places to ask about there.
    func pieces(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D, _ body: (Int) -> Void) {
        guard let one = Self.units(a), let two = Self.units(b) else { return }
        let from = simd_min(one, two), to = simd_max(one, two)
        // (in several of the grid's squares it comes with the first that both have)
        near.each(from, to) { i, square in
            let i = Int(i)
            if low[i].x <= to.x, low[i].y <= to.y, high[i].x >= from.x, high[i].y >= from.y,
               simd_max(low[i], from) &>> Near.shift == square { body(i) }
        }
    }

    /// Metres a deck is drawn higher (or lower) here than it was measured: near its end it comes to the land. - Parameter land: metres above the sea
    func gap(_ s: Spot, _ land: (CLLocationCoordinate2D) -> Double?) -> Double {
        guard s.toLand < BridgeMesh.farthest, !file.stays(s.piece) else { return 0 }
        let r = file.pieces[s.last].points, end = file.points[s.end == 0 ? r.lowerBound : r.upperBound - 1]
        guard let l = land(BridgeFile.place(end)) else { return 0 }
        let z = Double(end.z) / 100
        let gap = BridgeMesh.comes(BridgeMesh.bank(z, under: l) { land(behind(s, $0)) } + 0.06 - z)
        return gap * (1 - BridgeMesh.eased(s.toLand, s.length, gap))
    }

    /// The place so many metres behind the end of its deck that is nearer.
    private func behind(_ s: Spot, _ metres: Double) -> CLLocationCoordinate2D {
        let r = file.pieces[s.last].points, k = s.end == 0 ? r.lowerBound : r.upperBound - 1,
            end = BridgeFile.place(file.points[k])
        guard r.count > 1 else { return end }
        let before = BridgeFile.place(file.points[s.end == 0 ? k + 1 : k - 1]), wide = cos(end.latitude * .pi / 180),
            d = SIMD2(
                (end.longitude - before.longitude) * wide,
                end.latitude - before.latitude
            ), l = simd_length(d)
        guard l > 0 else { return end }
        let far = d / l * (metres / 111_320)
        return CLLocationCoordinate2D(latitude: end.latitude + far.y, longitude: end.longitude + far.x / wide)
    }

    /// Metres above the sea of what is on a deck: where the bank covers the deck's end it is on the bank.
    func height(_ s: Spot, at p: CLLocationCoordinate2D, _ land: (CLLocationCoordinate2D) -> Double?) -> Double {
        var up = gap(s, land)
        // (a lane beside a carriageway comes down to the land with that one)
        if s.isLane, let onto = led[s.piece]?.onto {
            var near: Spot?
            each(at: p, room: BridgeJoints.furthest) { o in
                if onto.contains(o.piece), o.beside < near?.beside ?? .infinity { near = o }
            }
            if let near { up = gap(near, land) }
        }
        let h = s.height + up
        guard up > 0, let l = land(p), l > h, l - h < BridgeMesh.most else { return h }
        return l
    }

    /// The piece something of this kind runs on here: the one whose middle is nearest among those that run its way. Without a direction only where there is
    /// no doubt: all there are lie equally high.
    func on(
        _ ways: BridgeFile.Ways,
        at p: CLLocationCoordinate2D,
        toward: SIMD2<Double>,
        room: Double = 1.5,
        asDrawn: Bool = true
    ) -> Spot? {
        var best: Spot?, least = Double.infinity, low = Double.infinity, high = -Double.infinity
        each(at: p, toward: toward, room: room, asDrawn: asDrawn) { s in
            guard ways.has(file.pieces[s.piece].way), s.along > 0.8 else { return }
            (low, high) = (min(low, s.height), max(high, s.height))
            let bad = s.beside + (1 - s.along) * 10
            if bad < least { (best, least) = (s, bad) }
        }
        return toward == .zero && high - low > 1 ? nil : best
    }

    /// From where to where the road reaches that something at this height drives on, metres to the right of it (to its left: below 0), as wide as it is drawn: its deck, with those that lie close beside it.
    func road(at p: CLLocationCoordinate2D, toward: SIMD2<Double>, height: Double) -> ClosedRange<Double>? {
        var all: [ClosedRange<Double>] = [], own: ClosedRange<Double>?, least = (Double.infinity, Double.infinity)
        each(at: p, toward: toward, room: 8, asDrawn: true) { s in
            let piece = file.pieces[s.piece], half = Double(piece.width) / 2 + Double(max(
                piece.margins.x,
                piece.margins.y
            )), sides = s.sides ?? SIMD2(half, half), isRoad = BridgeFile.Ways.roads.has(piece.way)
            // (beyond its end is the land)
            guard isRoad || piece.way == .tram, abs(s.height - height) < 2, s.toLand > 0, s.along > 0.6 else { return }
            let reach = s.right - sides.x ... max(s.right - sides.x, s.right + sides.y)
            all.append(reach)
            // (the one it is on, however wide that is, and not a narrower one whose middle is nearer)
            if isRoad, s.along > 0.85, case let far = (
                s.sides == nil ? max(0, s.beside - half) : max(0, reach.lowerBound, -reach.upperBound),
                s.beside
            ), far < least { (own, least) = (reach, far) }
        }
        guard var out = own else { return nil }
        for _ in all {
            for r in all where r.lowerBound < out.upperBound + 0.3 && r.upperBound > out.lowerBound - 0.3 { out = min(
                out.lowerBound,
                r.lowerBound
            ) ... max(out.upperBound, r.upperBound) }
        }
        return out
    }

    /// The same for a way of the timetable's or the traveller's, which is drawn by other people and simplified: beside the deck it is still on it, as far as `beside`
    /// metres, for a way over a valley does not hang next to its bridge. Rails, that go nowhere but there, further than streets.
    func carries(_ ways: BridgeFile.Ways, at p: CLLocationCoordinate2D, toward: SIMD2<Double>) -> Spot? {
        on(ways, at: p, toward: toward) ?? (toward == .zero ? nil : on(
            ways,
            at: p,
            toward: toward,
            room: ways == .rails ? Self.beside.rails : Self.beside.others
        ))
    }
    static let beside = (rails: 8.0, others: 4.0)

    /// The decks no map calls a bridge (`Piece.isCut`) that reach into a square of these levels: some 400 m to 14 km.
    func cuts(in k: TileKey) -> [Int] {
        guard 11 ... 16 ~= k.level else { return [] }
        let n = Double(1 << Int(k.level))
        func at(_ x: Double, _ y: Double) -> SIMD2<Int32> {
            SIMD2(
                Int32((x / n * 360 - 180) * 4e6),
                Int32(atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi * 4e6)
            )
        }
        let from = at(Double(k.x), Double(k.y) + 1), to = at(Double(k.x) + 1, Double(k.y))
        return cut.filter { low[$0].x <= to.x && low[$0].y <= to.y && high[$0].x >= from.x && high[$0].y >= from.y }
    }

    /// Whether one of these decks is over a place, or carries what runs there in this direction (not what is still before its end).
    private func isAt(_ cuts: [Int], _ p: CLLocationCoordinate2D, toward: SIMD2<Double>,
                      on ways: BridgeFile.Ways?) -> Bool
    {
        var found = false
        each(at: p, toward: toward, room: ways == nil ? 0 : 1) { s in
            if file.pieces[s.piece].isCut,
               ways.map({ $0.has(file.pieces[s.piece].way) && s.along > 0.8 && s.toLand > 0 }) ?? true { found = true }
        }
        return found
    }

    /// How far a line on the land goes on below the edge of such a deck, metres, so that no gap is seen between its end and the deck's own rails or road.
    static let under = 2.5

    /// What such decks leave on the land of a line of the flat map's: from where to where, as numbers of its points and parts of the way to the next one. nil: all of it.
    /// - Parameter at: where its points are
    func left(_ ways: BridgeFile.Ways, by cuts: [Int], _ count: Int,
              _ at: (Int) -> CLLocationCoordinate2D) -> [ClosedRange<Double>]?
    {
        guard count > 1, touches(cuts, count, at) else { return nil }
        var out: [ClosedRange<Double>] = [], from: Double? = 0, any = false, a = at(0)
        for i in 0 ..< count - 1 {
            let b = at(i + 1), d = SIMD2(
                (b.longitude - a.longitude) * cos(a.latitude * .pi / 180),
                b.latitude - a.latitude
            ) * 111_320, long = simd_length(d), start = a
            a = b
            guard long > 0.01 else { continue }
            func isOn(_ t: Double) -> Bool {
                isAt(
                    cuts,
                    CLLocationCoordinate2D(latitude: start.latitude + (b.latitude - start.latitude) * t,
                                           longitude: start.longitude + (b.longitude - start.longitude) * t),
                    toward: d,
                    on: ways
                )
            }
            let n = min(500, max(1, Int((long / 2).rounded(.up))))
            for j in 0 ... n {
                let t = Double(j) / Double(n), on = isOn(t)
                guard on == (from != nil) else { continue }
                // (between the last place and this one: to 10 cm or so)
                var low = max(0, Double(j - 1) / Double(n)), up = t
                if j > 0 { for _ in 0 ..< 4 { let m = (low + up) / 2; if isOn(m) == on { up = m } else { low = m } } }
                if on { if let f = from, Double(i) + up > f { out.append(f ... Double(i) + up) }; (from, any) = (
                    nil,
                    true
                ) } else { from = Double(i) + up }
            }
        }
        if let f = from, Double(count - 1) > f { out.append(f ... Double(count - 1)) }
        guard any else { return nil }
        let m = Metres(count, at)
        return out.indices.map { k in
            let r = out[k], a = m.along(r.lowerBound), b = m.along(r.upperBound)
            // (over a short one a third of it, so that nothing is left to lie on what goes below)
            let before = k == 0 ? a : a - m.along(out[k - 1].upperBound),
                after = (k == out.count - 1 ? m.long : m.along(out[k + 1].lowerBound)) - b
            return (r.lowerBound > 0 ? m.number(a - min(Self.under, before / 3)) : r.lowerBound) ...
                (r.upperBound < Double(count - 1) ? m.number(b + min(
                    Self.under,
                    after / 3
                )) : r.upperBound)
        }
    }

    /// The points of a line as metres along it, and back.
    private struct Metres {
        private var at = [0.0]
        var long: Double { at[at.count - 1] }
        init(_ count: Int, _ place: (Int) -> CLLocationCoordinate2D) {
            var a = place(0)
            for i in 1 ..< count { let b = place(i); at.append(at[i - 1] + simd_length(SIMD2(
                (b.longitude - a.longitude) * cos(a.latitude * .pi / 180),
                b.latitude - a.latitude
            )) * 111_320); a = b }
        }
        func along(_ v: Double) -> Double {
            let i = min(at.count - 2, Int(v)); return at[i] + (at[i + 1] - at[i]) *
                (v - Double(i))
        }
        func number(_ m: Double) -> Double {
            let i = min(
                at.count - 2,
                max(0, (at.firstIndex { $0 > m } ?? at.count) - 1)
            ), l = at[i + 1] - at[i]; return Double(i) + (l > 0 ? min(1, max(0, (m - at[i]) / l)) : 0)
        }
    }

    /// Metres of an underpass between two decks, or between one and its portal, that are open, too: the land is as low there.
    static let between = 12.0

    /// The parts of a tunnel or an underpass of the flat map's that are none, as such a deck is over them and the land below it is where they are (`Piece.isOpenBelow`): as numbers of its points, as `left` has them.
    /// The rest of it stays a tunnel: the one of the motorway at Seelisberg is 2 km long in one tile.
    func open(below cuts: [Int], _ count: Int, _ at: (Int) -> CLLocationCoordinate2D) -> [ClosedRange<Double>] {
        let cuts = cuts.filter { file.pieces[$0].isOpenBelow }
        guard count > 1, touches(cuts, count, at) else { return [] }
        let m = Metres(count, at), n = min(5000, max(1, Int(m.long.rounded(.up))))
        guard m.long > 0.01 else { return [] }
        var out: [ClosedRange<Double>] = []
        for j in 0 ... n {
            let s = m.long * Double(j) / Double(n), v = m.number(s), i = min(count - 2, Int(v)), a = at(i),
                b = at(i + 1), t = v - Double(i)
            var isBelow = false
            each(
                at: CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                           longitude: a.longitude + (b.longitude - a.longitude) * t),
                toward: .zero,
                room: 0
            ) { isBelow = isBelow || file.pieces[$0.piece].isOpenBelow }
            guard isBelow else { continue }
            if let l = out.last,
               s - l.upperBound <= Self.between { out[out.count - 1] = l.lowerBound ... s } else { out.append(s ... s) }
        }
        return out
            .map { r in
                m
                    .number(r.lowerBound <= Self.between ? 0 : r.lowerBound - Self.under) ...
                    (r.upperBound >= m.long - Self.between ? Double(count - 1) : m.number(r.upperBound + Self.under))
            }
    }

    private func touches(_ cuts: [Int], _ count: Int, _ at: (Int) -> CLLocationCoordinate2D) -> Bool {
        guard !cuts.isEmpty else { return false }
        var a = SIMD2<Int32>(repeating: .max), b = SIMD2<Int32>(repeating: .min)
        for i in 0 ..< count {
            let p = at(i)
            guard abs(p.longitude) <= 180, abs(p.latitude) <= 90 else { return false }
            let q = SIMD2(Int32(p.longitude * 4e6), Int32(p.latitude * 4e6)); a = simd_min(a, q); b = simd_max(b, q)
        }
        return cuts.contains { low[$0].x <= b.x && low[$0].y <= b.y && high[$0].x >= a.x && high[$0].y >= a.y }
    }

    /// The parts of a line of the flat map's that no deck of this kind carries, as ranges of its points: some bridges are not in the file (no readable shape, or beyond the border).
    /// - Parameter count: how many points it has, two or more; at: where they are
    func bare(_ ways: BridgeFile.Ways, _ count: Int, _ at: (Int) -> CLLocationCoordinate2D) -> [Range<Int>] {
        var out: [Range<Int>] = [], from: Int?, a = at(0), run = 0.0, isCarried = false
        // (what is left over at the end of one that is there is no bridge)
        func close(_ i: Int) {
            if let f = from, run > 8 || !isCarried && i == count - 1 { out.append(f ..< i + 1) }; (
                from,
                run
            ) = (nil, 0)
        }
        for i in 0 ..< count - 1 {
            let b = at(i + 1), d = SIMD2(
                (b.longitude - a.longitude) * cos(a.latitude * .pi / 180),
                b.latitude - a.latitude
            ) * 111_320, long = simd_length(d)
            defer { a = b }
            guard long > 0.01 else { continue }
            // (two maps, drawn by different people: some metres beside each other)
            let n = Int(min(64, max(1, long / 8))), there = (0 ..< n).count { j in
                let t = (Double(j) + 0.5) / Double(n)
                let p = CLLocationCoordinate2D(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t
                )
                // (a slip road may turn onto the carriageway as the survey's line does, too: no part of it is painted on the land below)
                return on(ways, at: p, toward: d, room: 5) != nil || on(
                    ways,
                    at: p,
                    toward: d,
                    room: 5,
                    asDrawn: false
                ) != nil
            }
            if there * 2 >= n { close(i); isCarried = true } else { from = from ?? i; run += long }
        }
        close(count - 1)
        return out
    }
}
