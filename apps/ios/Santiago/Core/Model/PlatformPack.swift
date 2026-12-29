import CoreLocation
import Foundation

/// A stop's platform, bay or pier: a point with its name and the way its vehicles leave.
nonisolated struct PlatformEdge: Hashable, Sendable {
    /// "7", "B", "Kante H"; empty where it has no name.
    var ref: String
    /// Its comparable form ("Gleis 7" → "7").
    var key: String
    /// Degrees from north in which vehicles leave it.
    var bearing: Double?
    /// The bearing is the authority's own record, not worked out from the timetable.
    var recordedBearing: Bool
    var level: Int?
    var longitude: Double
    var latitude: Double

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

nonisolated struct PlatformStop: Identifiable, Hashable, Sendable {
    enum Mode: UInt8, Sendable { case train, tram, bus, boat, cable }

    var uic: Int
    var name: String
    var mode: Mode
    var edges: [PlatformEdge]
    var id: Int { uic }
}

/// Every stop of Switzerland with its edges, in the web app's packed form ("PLF2", apps/web/src/platform-pack.ts): columns that are
/// read as they are, a stop made only when it is asked for.
nonisolated final class PlatformPack: Sendable {
    /// The day of the data (atlas.app.sbb.ch).
    let date: String
    let uics: [Int]
    /// Where each stop's edges begin; one more than there are stops.
    let first: [Int]
    /// Each edge's place, in hundred-thousandths of a degree.
    let x: [Int32], y: [Int32]
    let refNames: [String]
    private let refKeys: [String]
    private let names: [String]
    private let modes: [UInt8]
    private let ref: [UInt8]
    private let bearing: [Int16]
    private let recorded: [UInt8]
    private let level: [Int: Int]
    /// Stop indices by cell of about 1.5 km, by each of their edges.
    private let cells: [Int64: [Int32]]

    /// The header's tables for the map: platform sectors and tram stopping marks (JSON, read by who draws them).
    struct Detail: Decodable, Sendable {
        /// id → [station number, platform, [[letters, x, y], …]]
        var sectors: [String: Sector]?
        /// stop → edge → its stopping mark
        var tramMarks: [String: [String: [Int]]]?

        struct Sector: Decodable, Sendable {
            var uic: String
            var ref: String
            var points: [Point]
            struct Point: Decodable, Sendable {
                var letter: String
                var x: Int, y: Int
                init(from d: Decoder) throws {
                    var c = try d.unkeyedContainer()
                    letter = try c.decode(String.self)
                    x = try c.decode(Int.self)
                    y = try c.decode(Int.self)
                }
            }
            init(from d: Decoder) throws {
                var c = try d.unkeyedContainer()
                uic = try c.decode(String.self)
                ref = try c.decode(String.self)
                points = try c.decode([Point].self)
            }
        }
    }
    let detail: Detail

    private struct Head: Decodable {
        var date: String
        var refs: [String]
        var levels: [[Int]]
        var sizes: [Int]
    }

    private static let cell = 2000

    /// nil when the bytes are not a whole pack.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[0 ..< 4].elementsEqual("PLF2".utf8) else { return nil }
        let headLength = bytes[4 ..< 8].reversed().reduce(0) { $0 << 8 | Int($1) }
        guard headLength <= bytes.count - 8 else { return nil }
        let headData = Data(bytes[8 ..< 8 + headLength])
        guard let head = try? JSONDecoder().decode(Head.self, from: headData), head.sizes.count == 8,
              head.sizes.allSatisfy({ $0 >= 0 }),
              8 + headLength + head.sizes.reduce(0, +) == bytes.count else { return nil }
        var at = 8 + headLength
        let col = head.sizes.map { n in defer { at += n }; return bytes[at ..< at + n] }
        // names, ids, modes, counts, xy, refs, bearings, recorded
        let names = String(decoding: col[0], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        let n = names.count
        var ids = Varints(col[1]), counts = Varints(col[3]), xy = Varints(col[4]), bearings = Varints(col[6])
        var uics = [Int](), first = [0], id = 0
        uics.reserveCapacity(n)
        for _ in 0 ..< n {
            guard let d = ids.next(), let c = counts.next(), c > 0, c < 10_000 else { return nil }
            id += d
            uics.append(id)
            first.append(first.last! + c)
        }
        let edges = first[n]
        guard col[2].count == n, col[5].count == edges, col[7].count == edges, col[2].allSatisfy({ $0 < 5 }),
              col[5].allSatisfy({ $0 < head.refs.count }) else { return nil }
        var x = [Int32](repeating: 0, count: edges), y = x, bearing = [Int16](repeating: -1, count: edges)
        var cells: [Int64: [Int32]] = [:]
        var lx = 0, ly = 0
        for s in 0 ..< n {
            var px = lx, py = ly
            for e in first[s] ..< first[s + 1] {
                guard let dx = xy.next(), let dy = xy.next(), let b = bearings.next(),
                      b <= Int(Int16.max) else { return nil }
                px += Self.unzigzag(dx)
                py += Self.unzigzag(dy)
                guard abs(px) <= 18_000_000, abs(py) <= 9_000_000 else { return nil }
                x[e] = Int32(px); y[e] = Int32(py); bearing[e] = Int16(b - 1)
                if e == first[s] { (lx, ly) = (px, py) }
                let k = Self.cellKey(px, py)
                if cells[k]?.last != Int32(s) { cells[k, default: []].append(Int32(s)) }
            }
        }
        guard ids.finished, counts.finished, xy.finished, bearings.finished else { return nil }
        date = head.date
        self.uics = uics; self.first = first; self.x = x; self.y = y; self.names = names; self.bearing = bearing; self
            .cells = cells
        refNames = head.refs
        refKeys = head.refs.map(Self.platformKey)
        modes = Array(col[2]); ref = Array(col[5]); recorded = Array(col[7])
        level = Dictionary(
            head.levels.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil },
            uniquingKeysWith: { a, _ in a }
        )
        detail = (try? JSONDecoder().decode(Detail.self, from: headData)) ?? Detail()
    }

    var count: Int { uics.count }

    /// The stop at an index (0..<count).
    func stop(at s: Int) -> PlatformStop {
        PlatformStop(
            uic: uics[s],
            name: names[s],
            mode: PlatformStop.Mode(rawValue: modes[s]) ?? .bus,
            edges: (first[s] ..< first[s + 1]).map { e in
                PlatformEdge(
                    ref: refNames[Int(ref[e])],
                    key: refKeys[Int(ref[e])],
                    bearing: bearing[e] < 0 ? nil : Double(bearing[e]),
                    recordedBearing: recorded[e] == 1,
                    level: level[e],
                    longitude: Double(x[e]) / 1e5,
                    latitude: Double(y[e]) / 1e5
                )
            }
        )
    }

    func name(at s: Int) -> String {
        names[s]
    }
    func mode(at s: Int) -> PlatformStop.Mode {
        PlatformStop.Mode(rawValue: modes[s]) ?? .bus
    }

    func stop(uic: Int) -> PlatformStop? {
        var lo = 0, hi = uics.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if uics[mid] == uic { return stop(at: mid) }
            if uics[mid] < uic { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
    }

    /// The stop a number ("8507000") or the engine's station id ("st:Parentch:1:sloid:7000") names.
    func stop(id: String) -> PlatformStop? {
        Self.uic(id).flatMap(stop(uic:))
    }

    static func uic(_ id: String) -> Int? {
        let tail = id.split(separator: ":").last.map(String.init) ?? id
        guard let n = Int(tail) else { return nil }
        return id.contains("sloid:") && n < 100_000 ? 8_500_000 + n : n
    }

    /// The stops with an edge within `metres` of a point, nearest first, with that distance and which edge it is.
    func stops(near c: CLLocationCoordinate2D, within metres: Double) -> [(
        stop: PlatformStop,
        distance: Double,
        edge: Int
    )] {
        guard c.latitude.isFinite, c.longitude.isFinite, abs(c.latitude) < 80 else { return [] }
        let dLat = (metres + 1) / 111_195, dLon = dLat / max(0.1, cos(c.latitude * .pi / 180))
        let x0 = Int(floor((c.longitude - dLon) * 1e5)), x1 = Int(ceil((c.longitude + dLon) * 1e5))
        let y0 = Int(floor((c.latitude - dLat) * 1e5)), y1 = Int(ceil((c.latitude + dLat) * 1e5))
        var seen = Set<Int32>(), out: [(PlatformStop, Double, Int)] = []
        for gx in Self.floorDiv(x0) ... Self.floorDiv(x1) {
            for gy in Self.floorDiv(y0) ... Self.floorDiv(y1) {
                for s in cells[Self.cellKey(gx * Self.cell, gy * Self.cell)] ?? [] where seen.insert(s).inserted {
                    var best = Double.infinity, at = 0
                    for (i, e) in (first[Int(s)] ..< first[Int(s) + 1]).enumerated() {
                        let d = Self.metres(c, Double(y[e]) / 1e5, Double(x[e]) / 1e5)
                        if d < best { (best, at) = (d, i) }
                    }
                    if best <= metres { out.append((stop(at: Int(s)), best, at)) }
                }
            }
        }
        return out.sorted { $0.1 < $1.1 }
    }

    /// The stops with an edge in a box of coordinates, by index: quick enough to ask whenever the map comes to rest (`stop(at:)` gives
    /// the ones to draw; `edges(at:)` their edges in the pack's own columns).
    func stops(west: Double, south: Double, east: Double, north: Double) -> [Int] {
        guard west <= east, south <= north else { return [] }
        let x0 = Int((west * 1e5).rounded(.down)), x1 = Int((east * 1e5).rounded(.up)),
            y0 = Int((south * 1e5).rounded(.down)), y1 = Int((north * 1e5).rounded(.up))
        func inside(_ s: Int) -> Bool {
            edges(at: s)
                .contains { Int(x[$0]) >= x0 && Int(x[$0]) <= x1 && Int(y[$0]) >= y0 && Int(y[$0]) <= y1 }
        }
        let gx0 = Self.floorDiv(x0), gx1 = Self.floorDiv(x1), gy0 = Self.floorDiv(y0), gy1 = Self.floorDiv(y1)
        // a box over much of the country has more cells than there are stops
        if (gx1 - gx0 + 1) * (gy1 - gy0 + 1) > count { return (0 ..< count).filter(inside) }
        var seen = Set<Int>()
        for gx in gx0 ... gx1 {
            for gy in gy0 ...
                gy1
            {
                for s in cells[Self.cellKey(gx * Self.cell, gy * Self.cell)] ?? []
                    where inside(Int(s)) { seen.insert(Int(s)) }
            }
        }
        return seen.sorted()
    }

    /// A stop's edges, as indices into the pack's columns.
    func edges(at s: Int) -> Range<Int> {
        first[s] ..< first[s + 1]
    }

    /// Haversine metres.
    static func metres(_ a: CLLocationCoordinate2D, _ lat: Double, _ lon: Double) -> Double {
        let r = Double.pi / 180, dLat = (lat - a.latitude) * r, dLon = (lon - a.longitude) * r
        let h = pow(sin(dLat / 2), 2) + cos(a.latitude * r) * cos(lat * r) * pow(sin(dLon / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, sqrt(h)))
    }

    /// The comparable form of an edge's name (apps/web/src/util.ts): "Gleis 7" → "7", "7A-D" → "7", "Kante H" → "H", "K 1" → "K1".
    static func platformKey(_ p: String?) -> String {
        let s = (p ?? "").uppercased().replacing(#/^(?:GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/#, with: "")
            .trimmingCharacters(in: .whitespaces)
        if let m = s.prefixMatch(of: #/[0-9]+/#) { return String(m.output) }
        return s.replacing(#/[^0-9A-Z]/#, with: "")
    }

    private static func unzigzag(_ v: Int) -> Int {
        v % 2 != 0 ? -(v + 1) / 2 : v / 2
    }
    private static func floorDiv(_ v: Int) -> Int {
        v >= 0 ? v / cell : -((-v + cell - 1) / cell)
    }
    private static func cellKey(_ x: Int, _ y: Int) -> Int64 {
        Int64(floorDiv(x)) * 100_000 + Int64(floorDiv(y))
    }

    private struct Varints {
        private let bytes: ArraySlice<UInt8>
        private var at: Int
        init(_ b: ArraySlice<UInt8>) {
            bytes = b; at = b.startIndex
        }
        var finished: Bool { at == bytes.endIndex }
        mutating func next() -> Int? {
            var v = 0, shift = 0
            while at < bytes.endIndex, shift < 56 {
                let b = bytes[at]
                at += 1
                v |= Int(b & 127) << shift
                if b & 128 == 0 { return v }
                shift += 7
            }
            return nil
        }
    }
}

/// The pack that comes with the app (Resources/Data/Stops/platforms.bin, made by scripts/build-platforms.sh), read once, off the main actor.
actor PlatformStore {
    static let shared = PlatformStore()
    private var task: Task<PlatformPack?, Never>?

    func pack() async -> PlatformPack? {
        if let task { return await task.value }
        let t = Task.detached(priority: .userInitiated) { () -> PlatformPack? in
            guard let url = Self.resourceURL(),
                  let zipped = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return Self.unpack(zipped)
        }
        task = t
        return await t.value
    }

    /// Locates `platforms.bin` in `bundle`, or in the containing `.app` bundle when running inside an `.appex`
    /// extension so the watch extension does not have to carry a duplicate 475 KB copy.
    nonisolated static func resourceURL(in bundle: Bundle = .main) -> URL? {
        var bundles = [bundle]
        if bundle.bundleURL.pathExtension == "appex",
           let parent = Bundle(url: bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent())
        {
            bundles.append(parent)
        }
        for b in bundles {
            if let url = b.url(forResource: "platforms", withExtension: "bin")
                ?? b.url(forResource: "platforms", withExtension: "bin", subdirectory: "Data/Stops")
            {
                return url
            }
        }
        return nil
    }

    /// The gzipped file → the pack.
    nonisolated static func unpack(_ gz: Data) -> PlatformPack? {
        // gzip's header (10 bytes, no name: Node writes none) and trailer (8) around a deflate stream
        guard gz.count > 18, gz[gz.startIndex] == 0x1f, gz[gz.startIndex + 1] == 0x8b, gz[gz.startIndex + 3] == 0,
              let raw = try? (gz.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) else { return nil }
        return PlatformPack(raw as Data)
    }
}
