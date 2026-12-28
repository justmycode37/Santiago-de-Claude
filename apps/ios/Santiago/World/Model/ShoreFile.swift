import CoreLocation
import Foundation
import simd

/// The quays of Switzerland, in the app (`apps/ios/scripts/make-shores.py` makes the file from swisstopo's vector map and its land, `shore_file.py` tells what is in it): where the water that is painted on the land ends at a wall.
/// The land's mesh knows a quay only as a row of teeth, up to some metres before or behind the painted edge. Banks, steps and landing places are not in it: that land stays as it is.
/// The retaining walls beside the railways round the big stations are such a file, too (`apps/ios/scripts/make-walls.py`): what the water is to a quay is the bed at its foot to them.
nonisolated struct ShoreFile: Sendable {
    /// A place on the painted edge, 16 bytes: there are some hundred thousand of them.
    struct Point: BitwiseCopyable, Sendable {
        /// `ShoreFile.unit` of them are a degree, east and north.
        var at: SIMD2<Int32>
        /// Metres above the sea of the water.
        var level: Float
        /// As in the file: 5 cm, and halves of a metre.
        fileprivate var up: UInt16 = 0, behind: UInt8 = 0, before: UInt8 = 0
        /// Metres from there up to the land behind the wall.
        var high: Float { Float(up) / 20 }
        /// Metres up to which the land behind the edge is put right, and the water before it.
        var land: Float { Float(behind) / 2 }
        var water: Float { Float(before) / 2 }
    }
    /// The land is on its right.
    struct Wall: Sendable {
        var points: Range<Int>
        /// It goes round an island, or round a basin.
        var isClosed: Bool
    }
    /// So many steps of a place are a degree: one is some 5 cm.
    static let unit = 2e6
    private(set) var walls: [Wall] = [], points: [Point] = []
    /// Another number for another file: what was made with it is made again.
    let fingerprint: UInt64

    static let version = 1
    /// Metres land and water are put right at most.
    static let reach = 8.0

    /// nil for anything that is not such a file, or is damaged.
    init?(_ file: Data) {
        guard file.count > 12, file.starts(with: Array("SNSH".utf8)) else { return nil }
        let head = file.withUnsafeBytes { (
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))),
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        ) }
        guard head.0 == Self.version, head.1 > 8, head.1 < 32 << 20,
              let raw = try? (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
                  .decompressed(using: .zlib) as Data, raw.count == head.1 else { return nil }
        fingerprint = TunnelFile.fingerprint(of: file)
        guard raw.withUnsafeBytes({ read($0) }) else { return nil }
    }

    private mutating func read(_ all: UnsafeRawBufferPointer) -> Bool {
        var at = 0, isWhole = true
        func word() -> Int {
            guard at + 4 <= all.count else { isWhole = false; return 0 }
            defer { at += 4 }
            return Int(UInt32(littleEndian: all.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
        /// The next column: so many numbers, one after the other.
        func column(_ n: Int, _ body: (Int, Int) -> Void) {
            let end = at + 4 + word()
            guard isWhole, end <= all.count else { isWhole = false; return }
            for i in 0 ..< n {
                var v = 0, shift = 0, isOpen = true
                while isOpen {
                    guard at < end, shift <= 28 else { isWhole = false; return }
                    let b = all[at]
                    at += 1
                    v |= Int(b & 127) << shift
                    shift += 7
                    isOpen = b > 127
                }
                body(i, v)
            }
            isWhole = isWhole && at == end
        }
        let n = word(), m = word()
        // (each number is a byte at least, a point is six of them, and a wall is one more and two points: what is reserved for them is no more than a few times the file)
        guard isWhole, n > 0, n <= all.count / 13, m <= all.count / 6 else { return false }
        var from = 0
        walls.reserveCapacity(n)
        column(n) { _, v in walls.append(Wall(points: from ..< from + v >> 1, isClosed: v & 1 != 0)); from += v >> 1 }
        guard isWhole, from == m, walls.allSatisfy({ $0.points.count > 1 }) else { return false }
        points = [Point](repeating: Point(at: .zero, level: 0), count: m)
        func steps(_ body: (Int, Int) -> Bool) {
            var last = 0
            column(m) { i, v in
                last += v >> 1 ^ -(v & 1)
                if !body(i, last) { isWhole = false }
            }
        }
        // (a damaged file may well unpack: what no quay can have is not calculated with)
        steps { i, v in
            guard (11_500_000 ... 21_500_000).contains(v) else { return false }; points[i].at.x = Int32(v); return true
        }
        steps { i, v in
            guard (91_000_000 ... 96_000_000).contains(v) else { return false }; points[i].at.y = Int32(v); return true
        }
        steps { i, v in points[i].level = Float(v) / 20; return (2000 ... 94_000).contains(v) }
        steps { i, v in guard (4 ... 600).contains(v) else { return false }; points[i].up = UInt16(v); return true }
        steps { i, v in guard (1 ... 12).contains(v) else { return false }; points[i].behind = UInt8(v); return true }
        steps { i, v in guard (1 ... 16).contains(v) else { return false }; points[i].before = UInt8(v); return true }
        guard isWhole, at == all.count else { return false }
        return walls.allSatisfy { w in w.points.dropLast().allSatisfy { points[$0].at != points[$0 + 1].at } }
    }

    /// The number of the app's file, for what is kept on the disk (`TunnelFile.appFingerprint`).
    static let appFingerprint: UInt64 = Name.shores.bytes().map { TunnelFile.fingerprint(of: $0) } ?? 0
    static let wallsFingerprint: UInt64 = Name.walls.bytes().map { TunnelFile.fingerprint(of: $0) } ?? 0

    /// The app's two. Without one of them, or if it is damaged, the land there stays as it comes.
    enum Name: String {
        case shores, walls

        func file() -> ShoreFile? {
            bytes().flatMap(ShoreFile.init)
        }

        /// The app's; without an app round this the repo's, if a test says where that is.
        fileprivate func bytes() -> Data? {
            (Bundle.main.url(forResource: rawValue, withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(
                forResource: rawValue,
                withExtension: "bin"
            )
                ?? ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
                .map { URL(filePath: $0 + "/Map/\(rawValue).bin") })
                .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
        }
    }
}

/// A quay near a tile of the land, as `LandCut` puts it there.
nonisolated struct ShoreLine: Sendable {
    struct Point: Sendable { var at: SIMD2<Double>, level: Double, high: Double, land: Double, water: Double }
    /// On Mercator's square; the land is on the right.
    var points: [Point]
    /// Whether its first and its last place are the wall's own ends: there it goes back into the land that is there. Otherwise it goes on out of sight.
    var begins: Bool, ends: Bool
    /// A retaining wall: no water lies before it.
    var isDry = false
}

/// The quays by where they are.
nonisolated struct ShoreIndex: Sendable {
    let file: ShoreFile
    /// Whether they are retaining walls.
    let isDry: Bool
    /// Some of a wall's points in a row, and the box round them.
    private struct Piece: Sendable { var wall: Int32, from: Int32, to: Int32, rect: MercatorRect }
    private var pieces: [Piece] = [], cells: [TileKey: [Int32]] = [:]
    /// The level of the squares they are sorted into; and how many sides of a wall are looked at together.
    private static let level = 14, together = 24
    /// Coarser tiles stay as they are: they are only seen from so far that a quay is a line.
    static let from = 15
    /// Metres a wall may be beside its place on the two coarsest of them: there it has fewer corners.
    private static func loose(_ level: Int) -> Double {
        level >= 17 ? 0 : level == 16 ? 0.15 : 0.3
    }

    init(_ file: ShoreFile, isDry: Bool = false) {
        (self.file, self.isDry) = (file, isDry)
        for (n, w) in file.walls.enumerated() {
            var i = w.points.lowerBound
            while i < w.points.upperBound - 1 {
                let j = min(i + Self.together, w.points.upperBound - 1), p = file.points[i ... j]
                let west = p.map(\.at.x).min()!, east = p.map(\.at.x).max()!, south = p.map(\.at.y).min()!,
                    north = p.map(\.at.y).max()!
                let rect = MercatorRect(
                    west: LocalFrame.x(Double(west) / ShoreFile.unit),
                    north: LocalFrame.y(Double(north) / ShoreFile.unit),
                    east: LocalFrame.x(Double(east) / ShoreFile.unit),
                    south: LocalFrame.y(Double(south) / ShoreFile.unit)
                )
                pieces.append(Piece(wall: Int32(n), from: Int32(i), to: Int32(j), rect: rect))
                for k in Self.squares(rect) { cells[k, default: []].append(Int32(pieces.count - 1)) }
                i = j
            }
        }
    }
    private static func squares(_ r: MercatorRect) -> [TileKey] {
        let n = Double(1 << level), x = Int(r.west * n) ... Int(r.east * n), y = Int(r.north * n) ... Int(r.south * n)
        return y.flatMap { y in x.map { TileKey(level, $0, y) } }
    }

    /// The quays that change something of the land in a square, as much of each as lies near it.
    func lines(in r: MercatorRect, level: Int) -> [ShoreLine] {
        guard level >= Self.from else { return [] }
        let room = ShoreFile.reach * cosh(.pi * (1 - 2 * r.north)) / LocalFrame.equatorM
        let wide = MercatorRect(west: r.west - room, north: r.north - room, east: r.east + room, south: r.south + room)
        var found: [Int32] = []
        for k in Self
            .squares(wide) { for i in cells[k] ?? [] where pieces[Int(i)].rect.meets(wide) { found.append(i) } }
        guard !found.isEmpty else { return [] }
        found.sort()
        var out: [ShoreLine] = [], from = 0, ring: (wall: Int32, line: Int)?
        while from < found.count {
            // (what goes on from piece to piece is one line; and one that stands in two squares was found twice)
            var to = from
            let first = pieces[Int(found[from])]
            while to + 1 < found.count, found[to + 1] - found[to] <= 1,
                  pieces[Int(found[to + 1])].wall == first.wall { to += 1 }
            let last = pieces[Int(found[to])], wall = file.walls[Int(first.wall)],
                range = Int(first.from) ... Int(last.to)
            var some = Array(range)
            if case let most = Self.loose(level), most > 0 {
                // (each piece by itself, so that every tile leaves out the same)
                some = [range.lowerBound]
                for k in Int(found[from]) ... Int(found[to]) { simplify(
                    Int(pieces[k].from),
                    Int(pieces[k].to),
                    most,
                    &some
                ) }
            }
            let points = some.map { i in
                let p = file.points[i]
                return ShoreLine.Point(
                    at: SIMD2(LocalFrame.x(Double(p.at.x) / ShoreFile.unit),
                              LocalFrame.y(Double(p.at.y) / ShoreFile.unit)),
                    level: Double(p.level),
                    high: Double(p.high),
                    land: Double(p.land),
                    water: Double(p.water)
                )
            }
            let isFirst = range.lowerBound == wall.points.lowerBound,
                isLast = range.upperBound == wall.points.upperBound - 1
            // (round an island the last piece goes on into the first)
            if wall.isClosed, isFirst, !isLast { ring = (first.wall, out.count) }
            if wall.isClosed, isLast, !isFirst, let r = ring,
               r.wall == first.wall { out[r.line].points = points + out[r.line].points.dropFirst() } else
            {
                out.append(ShoreLine(
                    points: points,
                    begins: !wall.isClosed && isFirst,
                    ends: !wall.isClosed && isLast,
                    isDry: isDry
                ))
            }
            from = to + 1
        }
        return out
    }

    /// The points between two that are needed, for the line to stay where it is to within `most` metres, and as high to within twice that; and the last one.
    private func simplify(_ a: Int, _ b: Int, _ most: Double, _ out: inout [Int]) {
        let p = file.points[a], q = file.points[b],
            east = cos(Double(p.at.y) / ShoreFile.unit * .pi / 180) * LocalFrame.equatorM / 360 / ShoreFile.unit,
            north = LocalFrame.equatorM / 360 / ShoreFile.unit
        func from(_ i: Int) -> SIMD2<Double> {
            SIMD2(
                Double(file.points[i].at.x - p.at.x) * east,
                Double(file.points[i].at.y - p.at.y) * north
            )
        }
        let way = from(b), long = max(1e-6, simd_length_squared(way))
        var worst = (off: most, i: -1)
        for i in a + 1 ..< max(a + 1, b) {
            let e = from(i), t = max(0, min(1, simd_dot(e, way) / long)), r = file.points[i], f = Float(t)
            let off = max(
                simd_length(e - way * t),
                Double(max(
                    abs(r.high - p.high - (q.high - p.high) * f),
                    abs(r.level - p.level - (q.level - p.level) * f)
                )) / 2
            )
            if off > worst.off { worst = (off, i) }
        }
        guard worst.i > 0 else { out.append(b); return }
        simplify(a, worst.i, most, &out)
        simplify(worst.i, b, most, &out)
    }

    /// The app's quays and its retaining walls, read once, by whoever is first.
    /// (Each in a declaration of its own: Swift 6.3.3 takes the first one's closure for both in `static let a = x.map { … }, b = y.map { … }`, optimised or not, and the walls were quays.)
    static let app = of(.shores, isDry: false)
    static let walls = of(.walls, isDry: true)

    private static func of(_ name: ShoreFile.Name, isDry: Bool) -> ShoreIndex? {
        guard let file = name.file() else { return nil }
        return ShoreIndex(file, isDry: isDry)
    }
}
