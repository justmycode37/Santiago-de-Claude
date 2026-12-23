import CoreLocation
import Foundation

/// Every stop with what the map needs to choose which to draw, the most important first. Made once from the
/// `PlatformPack`, off the main actor.
nonisolated struct StopIndex: Sendable {
    struct Entry: Sendable {
        /// The stop's place in the pack.
        var stop: Int32
        var mode: PlatformStop.Mode
        /// From which zoom it is drawn.
        var minZoom: Double
        /// The middle of its edges.
        var lon: Double
        var lat: Double
        /// What its edges span.
        var span: GeoBox
        /// Another stop's sign stands where this one's would. Only close in, where its edges are drawn all the same.
        var isCrowded = false
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    let pack: PlatformPack
    /// By importance: stations by their platforms, then boats and cable cars, then trams and buses by their bays.
    let entries: [Entry]
    /// Prefix boundaries in `entries` for zoom tiers 9, 10, 11, 12, 13 (entries are monotonic in `minZoom`).
    private let tierEnd: (z9: Int, z10: Int, z11: Int, z12: Int, z13: Int)
    /// Flat sorted CSR spatial cell grid (`0.02°` cells) storing entry indices in ascending priority order.
    private let cellKeys: [Int64]
    private let cellStarts: [Int32]
    private let cellEntries: [Int32]

    /// From this zoom each edge is drawn (the web's PLATFORM_MIN_ZOOM).
    static let edgeZoom = 17.0
    /// From this zoom a stop of trams and buses is a sign rather than a dot, and has its name.
    static let signZoom = 15.5
    static let minZoom = 9.0
    static let limit = 140
    private static let gridCell = 0.02

    init(_ pack: PlatformPack) {
        self.pack = pack
        if PerfFlags.useOld {
            var list: [(rank: Int, entry: Entry)] = []
            list.reserveCapacity(pack.count)
            for s in 0..<pack.count {
                let edges = pack.edges(at: s)
                guard !edges.isEmpty else { continue }
                var x = 0.0, y = 0.0, west = Int32.max, east = Int32.min, south = Int32.max, north = Int32.min
                for e in edges {
                    let (ex, ey) = (Int32(pack.x[e]), Int32(pack.y[e]))
                    x += Double(ex)
                    y += Double(ey)
                    (west, east, south, north) = (min(west, ex), max(east, ex), min(south, ey), max(north, ey))
                }
                let span = GeoBox(west: Double(west) / 1e5, south: Double(south) / 1e5, east: Double(east) / 1e5, north: Double(north) / 1e5)
                let mode = pack.mode(at: s), n = edges.count
                let zoom = Self.minZoom(mode, edges: n)
                let kind = mode == .train ? 0 : mode == .boat || mode == .cable ? 1 : 2
                list.append((kind * 1000 - min(n, 999), Entry(stop: Int32(s), mode: mode, minZoom: zoom, lon: x / Double(n) / 1e5, lat: y / Double(n) / 1e5, span: span)))
            }
            entries = list.sorted { ($0.rank, $0.entry.stop) < ($1.rank, $1.entry.stop) }.map(\.entry)
            tierEnd = (entries.count, entries.count, entries.count, entries.count, entries.count)
            cellKeys = []; cellStarts = []; cellEntries = []
            return
        }

        let count = pack.count
        var unsorted: [Entry] = []
        unsorted.reserveCapacity(count)
        var order: [UInt64] = []
        order.reserveCapacity(count)
        let px = pack.x, py = pack.y, pFirst = pack.first
        for s in 0..<count {
            let startE = pFirst[s], endE = pFirst[s + 1]
            let n = endE - startE
            guard n > 0 else { continue }
            var sumX: Int64 = 0, sumY: Int64 = 0
            var west = Int32.max, east = Int32.min, south = Int32.max, north = Int32.min
            for e in startE..<endE {
                let ex = px[e], ey = py[e]
                sumX &+= Int64(ex); sumY &+= Int64(ey)
                if ex < west { west = ex }; if ex > east { east = ex }
                if ey < south { south = ey }; if ey > north { north = ey }
            }
            let span = GeoBox(west: Double(west) * 1e-5, south: Double(south) * 1e-5, east: Double(east) * 1e-5, north: Double(north) * 1e-5)
            let mode = pack.mode(at: s)
            let zoom = Self.minZoom(mode, edges: n)
            let kind = mode == .train ? 0 : mode == .boat || mode == .cable ? 1 : 2
            let rank = kind * 1000 - min(n, 999) + 1024 // always >= 0
            let idx = unsorted.count
            let invN = 1e-5 / Double(n)
            unsorted.append(Entry(stop: Int32(s), mode: mode, minZoom: zoom, lon: Double(sumX) * invN, lat: Double(sumY) * invN, span: span))
            order.append((UInt64(rank) << 32) | UInt64(idx))
        }
        order.sort()

        var sorted: [Entry] = []
        sorted.reserveCapacity(order.count)
        var z9 = 0, z10 = 0, z11 = 0, z12 = 0, z13 = 0
        var pairs: [(key: Int64, idx: Int32)] = []
        pairs.reserveCapacity(order.count + order.count / 8)
        let invCell = 1.0 / Self.gridCell

        for (i, packed) in order.enumerated() {
            let e = unsorted[Int(packed & 0xFFFF_FFFF)]
            sorted.append(e)
            let z = e.minZoom
            if z <= 9 { z9 = i + 1 }
            if z <= 10 { z10 = i + 1 }
            if z <= 11 { z11 = i + 1 }
            if z <= 12 { z12 = i + 1 }
            if z <= 13 { z13 = i + 1 }
            let gx0 = Int(floor(e.span.west * invCell)), gx1 = Int(floor(e.span.east * invCell))
            let gy0 = Int(floor(e.span.south * invCell)), gy1 = Int(floor(e.span.north * invCell))
            let i32 = Int32(i)
            for gx in gx0...gx1 {
                for gy in gy0...gy1 {
                    pairs.append((Self.gridKey(gx, gy), i32))
                }
            }
        }
        entries = sorted
        tierEnd = (z9, z10, z11, z12, z13)

        pairs.sort { $0.key != $1.key ? $0.key < $1.key : $0.idx < $1.idx }
        var ck: [Int64] = [], cs: [Int32] = [], ce: [Int32] = []
        ck.reserveCapacity(pairs.count / 2 + 1)
        cs.reserveCapacity(pairs.count / 2 + 2)
        ce.reserveCapacity(pairs.count)
        var prevKey = Int64.min
        for p in pairs {
            if p.key != prevKey {
                ck.append(p.key)
                cs.append(Int32(ce.count))
                prevKey = p.key
            }
            ce.append(p.idx)
        }
        cs.append(Int32(ce.count))
        cellKeys = ck; cellStarts = cs; cellEntries = ce
    }

    private static func gridKey(_ gx: Int, _ gy: Int) -> Int64 { Int64(gx) * 100_000 + Int64(gy) }

    private func entriesInCell(_ key: Int64) -> ArraySlice<Int32> {
        var lo = 0, hi = cellKeys.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let k = cellKeys[mid]
            if k == key { return cellEntries[Int(cellStarts[mid]) ..< Int(cellStarts[mid + 1])] }
            if k < key { lo = mid + 1 } else { hi = mid - 1 }
        }
        return []
    }

    /// Large stations show from far, small ones nearer; trams and buses once streets can be told apart.
    static func minZoom(_ mode: PlatformStop.Mode, edges n: Int) -> Double {
        switch mode {
        case .train: return n >= 10 ? 9 : n >= 6 ? 10 : n >= 3 ? 11 : 12
        case .boat, .cable: return 13
        case .tram, .bus: return 14
        }
    }

    /// How far apart signs are at least, in points: names want room when far out, close in every stop counts.
    static func room(_ mode: PlatformStop.Mode, zoom: Double) -> Double {
        if mode == .train { return zoom < 13 ? 44 : 26 }
        return zoom < signZoom ? 14 : 24
    }

    /// The stops to draw in a box: the more important first, none on top of another. Where each edge is drawn, every stop
    /// with an edge that may be in the box: a large station's platforms are in view while its middle is not.
    func select(in box: GeoBox, zoom: Double, limit: Int = limit) -> [Entry] {
        guard zoom >= Self.minZoom else { return [] }
        let perDegree = MapZoom.tile * pow(2, zoom) / 360, squeeze = 1 / max(0.2, cos(box.center.latitude * .pi / 180)), cell = 44.0
        var taken: [Int64: [(x: Double, y: Double, room: Double)]] = [:], out: [Entry] = []
        out.reserveCapacity(min(limit, 64))
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
        let near = zoom >= Self.edgeZoom - 0.01 // (where `fit` stops)

        if PerfFlags.useOld || cellKeys.isEmpty {
            for var e in entries where zoom >= e.minZoom {
                let s = near ? e.span : GeoBox(west: e.lon, south: e.lat, east: e.lon, north: e.lat)
                guard s.east >= box.west, s.west <= box.east, s.north >= box.south, s.south <= box.north else { continue }
                let x = e.lon * perDegree, y = e.lat * perDegree * squeeze, room = Self.room(e.mode, zoom: zoom)
                let cx = Int((x / cell).rounded(.down)), cy = Int((y / cell).rounded(.down))
                var free = true
                search: for i in -1...1 {
                    for j in -1...1 {
                        for t in taken[key(cx + i, cy + j)] ?? [] where hypot(t.x - x, t.y - y) < min(room, t.room) { free = false; break search }
                    }
                }
                guard free || near else { continue }
                e.isCrowded = !free
                if free { taken[key(cx, cy), default: []].append((x, y, room)) }
                out.append(e)
                if out.count >= limit { break }
            }
            return out
        }

        let maxIdx = zoom < 10 ? tierEnd.z9 : zoom < 11 ? tierEnd.z10 : zoom < 12 ? tierEnd.z11 : zoom < 13 ? tierEnd.z12 : zoom < 14 ? tierEnd.z13 : entries.count
        let invCell = 1.0 / Self.gridCell
        let gx0 = Int(floor(box.west * invCell)), gx1 = Int(floor(box.east * invCell))
        let gy0 = Int(floor(box.south * invCell)), gy1 = Int(floor(box.north * invCell))
        let cellCount = max(0, gx1 - gx0 + 1) * max(0, gy1 - gy0 + 1)
        let invRoomCell = 1.0 / cell

        func tryAdd(_ entry: Entry) -> Bool {
            var e = entry
            if near {
                guard e.span.east >= box.west, e.span.west <= box.east, e.span.north >= box.south, e.span.south <= box.north else { return false }
            } else {
                guard e.lon >= box.west, e.lon <= box.east, e.lat >= box.south, e.lat <= box.north else { return false }
            }
            let x = e.lon * perDegree, y = e.lat * perDegree * squeeze, room = Self.room(e.mode, zoom: zoom)
            let cx = Int(floor(x * invRoomCell)), cy = Int(floor(y * invRoomCell))
            var free = true
            search: for i in -1...1 {
                for j in -1...1 {
                    if let bucket = taken[key(cx + i, cy + j)] {
                        for t in bucket {
                            let dx = t.x - x, dy = t.y - y, r = min(room, t.room)
                            if dx * dx + dy * dy < r * r { free = false; break search }
                        }
                    }
                }
            }
            guard free || near else { return false }
            e.isCrowded = !free
            if free { taken[key(cx, cy), default: []].append((x, y, room)) }
            out.append(e)
            return out.count >= limit
        }

        // Far out (zoom < 12): entries prefix is tiny (~60–550 stops). Close in: query spatial CSR cells directly!
        if maxIdx <= 600 || cellCount > 400 {
            for i in 0..<maxIdx {
                if tryAdd(entries[i]) { break }
            }
            return out
        }

        let maxIdx32 = Int32(maxIdx)
        if cellCount == 1 {
            for idx in entriesInCell(Self.gridKey(gx0, gy0)) {
                if idx >= maxIdx32 { break }
                if tryAdd(entries[Int(idx)]) { break }
            }
            return out
        }

        var candidates: [Int32] = []
        candidates.reserveCapacity(min(cellCount * 8, 512))
        for gx in gx0...gx1 {
            for gy in gy0...gy1 {
                for idx in entriesInCell(Self.gridKey(gx, gy)) {
                    if idx >= maxIdx32 { break }
                    candidates.append(idx)
                }
            }
        }
        candidates.sort()
        var prev: Int32 = -1
        for idx in candidates where idx != prev {
            prev = idx
            if tryAdd(entries[Int(idx)]) { break }
        }
        return out
    }
}
