import CoreLocation
import Foundation
import os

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

/// Every stop of Switzerland with its edges, in the web app's packed form ("PLF2", src/platform-pack.ts): columns that are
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
    /// Contiguous UTF-8 stop names separated by '\n', with byte start offsets (avoids 27k eager String heap allocs).
    private let namesBlob: Data
    private let nameOffsets: [UInt32]
    private let modes: [UInt8]
    private let ref: [UInt8]
    private let bearing: [Int16]
    private let recorded: [UInt8]
    private let level: [Int: Int]
    /// Sorted CSR spatial cell grid (~1.5 km cells) — flat arrays without per-cell heap allocations.
    private let cellKeys: [Int64]
    private let cellStarts: [Int32]
    private let cellStops: [Int32]

    /// The header's tables for the map: platform sectors and tram stopping marks (JSON, decoded lazily on first read).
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

    private let headData: Data
    private let detailCache = OSAllocatedUnfairLock<Detail?>(initialState: nil)

    var detail: Detail {
        if let cached = detailCache.withLock({ $0 }) { return cached }
        let decoded = (try? JSONDecoder().decode(Detail.self, from: headData)) ?? Detail()
        return detailCache.withLock { slot in
            if let existing = slot { return existing }
            slot = decoded
            return decoded
        }
    }

    private struct Head: Decodable {
        var date: String
        var refs: [String]
        var levels: [[Int]]
        var sizes: [Int]
    }

    private static let cell = 2000

    /// nil when the bytes are not a whole pack.
    init?(_ data: Data) {
        guard data.count >= 8 else { return nil }
        let start = data.startIndex
        guard data[start] == 0x50, data[start + 1] == 0x4C, data[start + 2] == 0x46, data[start + 3] == 0x32 else { return nil } // "PLF2"
        let headLength = Int(data[start + 4]) | (Int(data[start + 5]) << 8) | (Int(data[start + 6]) << 16) | (Int(data[start + 7]) << 24)
        guard headLength >= 0, headLength <= data.count - 8 else { return nil }
        let headData = Data(data[(start + 8)..<(start + 8 + headLength)])
        guard let head = try? JSONDecoder().decode(Head.self, from: headData), head.sizes.count == 8, head.sizes.allSatisfy({ $0 >= 0 }) else { return nil }
        var total = 8 + headLength
        for sz in head.sizes {
            guard sz <= data.count - total else { return nil }
            total += sz
        }
        guard total == data.count else { return nil }

        var at = start + 8 + headLength
        var ranges: [Range<Data.Index>] = []
        ranges.reserveCapacity(8)
        for sz in head.sizes {
            ranges.append(at..<(at + sz))
            at += sz
        }
        // names, ids, modes, counts, xy, refs, bearings, recorded
        let namesBlob = Data(data[ranges[0]])
        guard namesBlob.count < Int(UInt32.max) else { return nil }
        var nameOffsets: [UInt32] = [0]
        nameOffsets.reserveCapacity(max(16, namesBlob.count / 14))
        namesBlob.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<p.count where p[i] == 0x0A {
                nameOffsets.append(UInt32(i + 1))
            }
        }
        let n = nameOffsets.count
        var ids = Varints(data, range: ranges[1]), counts = Varints(data, range: ranges[3])
        var xy = Varints(data, range: ranges[4]), bearings = Varints(data, range: ranges[6])
        var uics = [Int](), first = [Int]()
        uics.reserveCapacity(n)
        first.reserveCapacity(n + 1)
        first.append(0)
        var id = 0
        for _ in 0..<n {
            guard let d = ids.next(), let c = counts.next(), c > 0, c < 10_000 else { return nil }
            let (nextID, overflow) = id.addingReportingOverflow(d)
            guard !overflow else { return nil }
            id = nextID
            uics.append(id)
            first.append(first[first.count - 1] + c)
        }
        let edges = first[n]
        guard ranges[2].count == n, ranges[5].count == edges, ranges[7].count == edges else { return nil }
        let modes = [UInt8](data[ranges[2]])
        let ref = [UInt8](data[ranges[5]])
        let recorded = [UInt8](data[ranges[7]])
        guard modes.allSatisfy({ $0 < 5 }), ref.allSatisfy({ Int($0) < head.refs.count }) else { return nil }

        var x = [Int32](repeating: 0, count: edges), y = x, bearing = [Int16](repeating: -1, count: edges)
        var pairs: [(key: Int64, stop: Int32)] = []
        pairs.reserveCapacity(edges)
        var lx = 0, ly = 0
        for s in 0..<n {
            var px = lx, py = ly
            var lastKey = Int64.min
            let stop32 = Int32(s)
            for e in first[s]..<first[s + 1] {
                guard let dx = xy.next(), let dy = xy.next(), let b = bearings.next(), b <= Int(Int16.max) else { return nil }
                px += Self.unzigzag(dx)
                py += Self.unzigzag(dy)
                guard abs(px) <= 18_000_000, abs(py) <= 9_000_000 else { return nil }
                x[e] = Int32(px); y[e] = Int32(py); bearing[e] = Int16(b - 1)
                if e == first[s] { (lx, ly) = (px, py) }
                let k = Self.cellKey(px, py)
                if k != lastKey {
                    pairs.append((k, stop32))
                    lastKey = k
                }
            }
        }
        guard ids.finished, counts.finished, xy.finished, bearings.finished else { return nil }

        // Build sorted CSR cell grid from (cellKey, stopIndex) pairs.
        pairs.sort { $0.key != $1.key ? $0.key < $1.key : $0.stop < $1.stop }
        var cellKeys: [Int64] = []
        var cellStarts: [Int32] = []
        var cellStops: [Int32] = []
        cellKeys.reserveCapacity(pairs.count / 2 + 1)
        cellStarts.reserveCapacity(pairs.count / 2 + 2)
        cellStops.reserveCapacity(pairs.count)
        var prevKey = Int64.min, prevStop: Int32 = -1
        for pair in pairs {
            if pair.key != prevKey {
                cellKeys.append(pair.key)
                cellStarts.append(Int32(cellStops.count))
                cellStops.append(pair.stop)
                prevKey = pair.key
                prevStop = pair.stop
            } else if pair.stop != prevStop {
                cellStops.append(pair.stop)
                prevStop = pair.stop
            }
        }
        cellStarts.append(Int32(cellStops.count))

        date = head.date
        self.uics = uics; self.first = first; self.x = x; self.y = y; self.bearing = bearing
        self.namesBlob = namesBlob; self.nameOffsets = nameOffsets
        self.cellKeys = cellKeys; self.cellStarts = cellStarts; self.cellStops = cellStops
        refNames = head.refs
        refKeys = head.refs.map(Self.platformKey)
        self.modes = modes; self.ref = ref; self.recorded = recorded
        level = Dictionary(head.levels.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }, uniquingKeysWith: { a, _ in a })
        self.headData = headData
    }

    var count: Int { uics.count }

    /// The stop at an index (0..<count).
    func stop(at s: Int) -> PlatformStop {
        PlatformStop(uic: uics[s], name: name(at: s), mode: PlatformStop.Mode(rawValue: modes[s]) ?? .bus, edges: (first[s]..<first[s + 1]).map { e in
            PlatformEdge(ref: refNames[Int(ref[e])], key: refKeys[Int(ref[e])], bearing: bearing[e] < 0 ? nil : Double(bearing[e]),
                         recordedBearing: recorded[e] == 1, level: level[e], longitude: Double(x[e]) / 1e5, latitude: Double(y[e]) / 1e5)
        })
    }

    func name(at s: Int) -> String {
        let lo = Int(nameOffsets[s])
        let hi = s + 1 < nameOffsets.count ? Int(nameOffsets[s + 1]) - 1 : namesBlob.count
        guard lo <= hi, hi <= namesBlob.count else { return "" }
        return String(decoding: namesBlob[(namesBlob.startIndex + lo)..<(namesBlob.startIndex + hi)], as: UTF8.self)
    }

    func mode(at s: Int) -> PlatformStop.Mode { PlatformStop.Mode(rawValue: modes[s]) ?? .bus }

    private func cellRange(for key: Int64) -> Range<Int>? {
        var lo = 0, hi = cellKeys.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let k = cellKeys[mid]
            if k == key { return Int(cellStarts[mid])..<Int(cellStarts[mid + 1]) }
            if k < key { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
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
    func stop(id: String) -> PlatformStop? { Self.uic(id).flatMap(stop(uic:)) }

    static func uic(_ id: String) -> Int? {
        let tail = id.split(separator: ":").last.map(String.init) ?? id
        guard let n = Int(tail) else { return nil }
        return id.contains("sloid:") && n < 100_000 ? 8_500_000 + n : n
    }

    /// The stops with an edge within `metres` of a point, nearest first, with that distance and which edge it is.
    func stops(near c: CLLocationCoordinate2D, within metres: Double) -> [(stop: PlatformStop, distance: Double, edge: Int)] {
        guard c.latitude.isFinite, c.longitude.isFinite, abs(c.latitude) < 80 else { return [] }
        let dLat = (metres + 1) / 111_195, dLon = dLat / max(0.1, cos(c.latitude * .pi / 180))
        let x0 = Int(floor((c.longitude - dLon) * 1e5)), x1 = Int(ceil((c.longitude + dLon) * 1e5))
        let y0 = Int(floor((c.latitude - dLat) * 1e5)), y1 = Int(ceil((c.latitude + dLat) * 1e5))
        var seen = Set<Int32>(), out: [(PlatformStop, Double, Int)] = []
        for gx in Self.floorDiv(x0)...Self.floorDiv(x1) {
            for gy in Self.floorDiv(y0)...Self.floorDiv(y1) {
                guard let range = cellRange(for: Self.cellKey(gx * Self.cell, gy * Self.cell)) else { continue }
                for idx in range {
                    let s = cellStops[idx]
                    guard seen.insert(s).inserted else { continue }
                    var best = Double.infinity, at = 0
                    for (i, e) in (first[Int(s)]..<first[Int(s) + 1]).enumerated() {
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
        let x0 = Int((west * 1e5).rounded(.down)), x1 = Int((east * 1e5).rounded(.up)), y0 = Int((south * 1e5).rounded(.down)), y1 = Int((north * 1e5).rounded(.up))
        func inside(_ s: Int) -> Bool { edges(at: s).contains { Int(x[$0]) >= x0 && Int(x[$0]) <= x1 && Int(y[$0]) >= y0 && Int(y[$0]) <= y1 } }
        let gx0 = Self.floorDiv(x0), gx1 = Self.floorDiv(x1), gy0 = Self.floorDiv(y0), gy1 = Self.floorDiv(y1)
        // a box over much of the country has more cells than there are stops
        if (gx1 - gx0 + 1) * (gy1 - gy0 + 1) > count { return (0..<count).filter(inside) }
        var seen = Set<Int>()
        for gx in gx0...gx1 {
            for gy in gy0...gy1 {
                guard let range = cellRange(for: Self.cellKey(gx * Self.cell, gy * Self.cell)) else { continue }
                for idx in range {
                    let s = Int(cellStops[idx])
                    if inside(s) { seen.insert(s) }
                }
            }
        }
        return seen.sorted()
    }

    /// A stop's edges, as indices into the pack's columns.
    func edges(at s: Int) -> Range<Int> { first[s]..<first[s + 1] }

    /// Haversine metres.
    static func metres(_ a: CLLocationCoordinate2D, _ lat: Double, _ lon: Double) -> Double {
        let r = Double.pi / 180, dLat = (lat - a.latitude) * r, dLon = (lon - a.longitude) * r
        let h = pow(sin(dLat / 2), 2) + cos(a.latitude * r) * cos(lat * r) * pow(sin(dLon / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, sqrt(h)))
    }

    /// The comparable form of an edge's name (src/util.ts): "Gleis 7" → "7", "7A-D" → "7", "Kante H" → "H", "K 1" → "K1".
    static func platformKey(_ p: String?) -> String {
        let s = (p ?? "").uppercased().replacing(#/^(?:GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/#, with: "")
            .trimmingCharacters(in: .whitespaces)
        if let m = s.prefixMatch(of: #/[0-9]+/#) { return String(m.output) }
        return s.replacing(#/[^0-9A-Z]/#, with: "")
    }

    private static func unzigzag(_ v: Int) -> Int { v % 2 != 0 ? -(v + 1) / 2 : v / 2 }
    private static func floorDiv(_ v: Int) -> Int { v >= 0 ? v / cell : -((-v + cell - 1) / cell) }
    private static func cellKey(_ x: Int, _ y: Int) -> Int64 { Int64(floorDiv(x)) * 100_000 + Int64(floorDiv(y)) }

    private struct Varints {
        private let data: Data
        private var at: Data.Index
        private let end: Data.Index
        init(_ data: Data, range: Range<Data.Index>) { self.data = data; at = range.lowerBound; end = range.upperBound }
        var finished: Bool { at == end }
        mutating func next() -> Int? {
            var v = 0, shift = 0
            while at < end, shift < 56 {
                let b = data[at]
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
            guard let url = Bundle.main.url(forResource: "platforms", withExtension: "bin")
                    ?? Bundle.main.url(forResource: "platforms", withExtension: "bin", subdirectory: "Data/Stops"),
                  let zipped = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return Self.unpack(zipped)
        }
        task = t
        return await t.value
    }

    /// The gzipped file → the pack.
    nonisolated static func unpack(_ gz: Data) -> PlatformPack? {
        // gzip's header (10 bytes, no name: Node writes none) and trailer (8) around a deflate stream
        guard gz.count > 18, gz[gz.startIndex] == 0x1f, gz[gz.startIndex + 1] == 0x8b, gz[gz.startIndex + 3] == 0,
              let raw = try? (gz.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) else { return nil }
        return PlatformPack(raw as Data)
    }
}
