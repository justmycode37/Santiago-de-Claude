import CoreLocation
import Foundation
import Synchronization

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

/// Every stop of Switzerland with its edges, in the packed form ("PLF3" / legacy "PLF2", src/platform-pack.ts) or
/// ready-mapped binary cache ("PLM1"): columns that are read as they are, a stop made only when it is asked for.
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
    /// Contiguous UTF-8 stop names separated by '\n', plus byte start offsets (avoids 27k String heap allocs at launch).
    private let namesBlob: Data
    private let nameOffsets: [UInt32]
    /// Populated only when `PerfFlags.useOld` is enabled for A/B comparison.
    private let eagerNames: [String]?
    private let modes: [UInt8]
    private let ref: [UInt8]
    private let bearing: [Int16]
    private let recorded: [UInt8]
    private let level: [Int: Int]
    /// Sorted CSR spatial cell grid (~1.5 km cells) for zero-dict-overhead lookups.
    private let cellKeys: [Int64]
    private let cellStarts: [Int32]
    private let cellStops: [Int32]
    /// Legacy hash-table cell grid (populated only when `PerfFlags.useOld`).
    private let legacyCells: [Int64: [Int32]]?

    /// The header's tables for the map: platform sectors and tram stopping marks (decoded lazily on first access).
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

    private enum DetailSource: Sendable {
        case json(Data)
        case deflated(Data)
    }

    private let detailSource: DetailSource
    private let detailCache = Mutex<Detail?>(nil)

    var detail: Detail {
        if let cached = detailCache.withLock({ $0 }) { return cached }
        let decoded = Self.decodeDetail(detailSource)
        return detailCache.withLock { slot in
            if let existing = slot { return existing }
            slot = decoded
            return decoded
        }
    }

    private static func decodeDetail(_ source: DetailSource) -> Detail {
        let json: Data
        switch source {
        case .json(let d): json = d
        case .deflated(let z):
            guard let raw = try? (z as NSData).decompressed(using: .zlib) else { return Detail() }
            json = raw as Data
        }
        return (try? JSONDecoder().decode(Detail.self, from: json)) ?? Detail()
    }

    private struct Head: Decodable {
        var date: String
        var refs: [String]
        var levels: [[Int]]
        var sizes: [Int]
    }

    private static let cell = 2000

    /// nil when the bytes are not a whole pack. Supports PLF3 (binary header + lazy deflated detail),
    /// PLM1 (mmap-ready flat cache), and legacy PLF2.
    init?(_ data: Data) {
        guard data.count >= 8 else { return nil }
        let m0 = data[data.startIndex], m1 = data[data.startIndex + 1], m2 = data[data.startIndex + 2], m3 = data[data.startIndex + 3]
        if m0 == 0x50, m1 == 0x4C, m2 == 0x46, m3 == 0x33 { // "PLF3"
            guard let parsed = Self.parsePLF3(data) else { return nil }
            (date, uics, first, x, y, refNames, refKeys, namesBlob, nameOffsets, eagerNames, modes, ref, bearing, recorded, level, cellKeys, cellStarts, cellStops, legacyCells, detailSource) = parsed
            if PerfFlags.useOld { _ = detail }
            return
        }
        if m0 == 0x50, m1 == 0x4C, m2 == 0x4D, m3 == 0x31 { // "PLM1"
            guard let parsed = Self.parsePLM1(data) else { return nil }
            (date, uics, first, x, y, refNames, refKeys, namesBlob, nameOffsets, eagerNames, modes, ref, bearing, recorded, level, cellKeys, cellStarts, cellStops, legacyCells, detailSource) = parsed
            return
        }
        guard m0 == 0x50, m1 == 0x4C, m2 == 0x46, m3 == 0x32 else { return nil } // "PLF2"
        guard let parsed = Self.parsePLF2(data) else { return nil }
        (date, uics, first, x, y, refNames, refKeys, namesBlob, nameOffsets, eagerNames, modes, ref, bearing, recorded, level, cellKeys, cellStarts, cellStops, legacyCells, detailSource) = parsed
        if PerfFlags.useOld { _ = detail }
    }

    private typealias Parsed = (
        date: String, uics: [Int], first: [Int], x: [Int32], y: [Int32],
        refNames: [String], refKeys: [String],
        namesBlob: Data, nameOffsets: [UInt32], eagerNames: [String]?,
        modes: [UInt8], ref: [UInt8], bearing: [Int16], recorded: [UInt8],
        level: [Int: Int],
        cellKeys: [Int64], cellStarts: [Int32], cellStops: [Int32],
        legacyCells: [Int64: [Int32]]?,
        detailSource: DetailSource
    )

    private static func parsePLF3(_ data: Data) -> Parsed? {
        guard data.count >= 20 else { return nil }
        let base = data.startIndex
        func u32(_ off: Int) -> Int {
            Int(data[base + off]) | (Int(data[base + off + 1]) << 8) | (Int(data[base + off + 2]) << 16) | (Int(data[base + off + 3]) << 24)
        }
        let coreDeflateLen = u32(8), detailDeflateLen = u32(16)
        guard coreDeflateLen >= 0, detailDeflateLen >= 0,
              coreDeflateLen <= data.count - 20, detailDeflateLen == data.count - 20 - coreDeflateLen else { return nil }
        let coreZ = data[base + 20 ..< base + 20 + coreDeflateLen]
        let detailZ = Data(data[base + 20 + coreDeflateLen ..< base + data.count])
        guard let coreNS = try? (coreZ as NSData).decompressed(using: .zlib) else { return nil }
        let core = coreNS as Data

        var pos = core.startIndex
        let end = core.endIndex
        func readU16() -> Int? {
            guard pos + 2 <= end else { return nil }
            let v = Int(core[pos]) | (Int(core[pos + 1]) << 8)
            pos += 2
            return v
        }
        func readI16() -> Int? {
            guard let u = readU16() else { return nil }
            return Int(Int16(bitPattern: UInt16(u)))
        }
        func readU32() -> Int? {
            guard pos + 4 <= end else { return nil }
            let v = Int(core[pos]) | (Int(core[pos + 1]) << 8) | (Int(core[pos + 2]) << 16) | (Int(core[pos + 3]) << 24)
            pos += 4
            return v
        }
        guard let dateLen = readU16(), pos + dateLen <= end else { return nil }
        let date = String(decoding: core[pos ..< pos + dateLen], as: UTF8.self)
        pos += dateLen
        guard let stopCount = readU32(), let edgeCount = readU32(), let refCount = readU16() else { return nil }

        var refNames: [String] = [], refKeys: [String] = []
        refNames.reserveCapacity(refCount); refKeys.reserveCapacity(refCount)
        let recomputeKeys = PerfFlags.useOld
        for _ in 0..<refCount {
            guard let nLen = readU16(), pos + nLen <= end else { return nil }
            let rName = String(decoding: core[pos ..< pos + nLen], as: UTF8.self)
            pos += nLen
            guard let kLen = readU16(), pos + kLen <= end else { return nil }
            let rKey = recomputeKeys ? Self.platformKey(rName) : String(decoding: core[pos ..< pos + kLen], as: UTF8.self)
            pos += kLen
            refNames.append(rName)
            refKeys.append(rKey)
        }

        guard let levelCount = readU32() else { return nil }
        var level: [Int: Int] = Dictionary(minimumCapacity: levelCount)
        for _ in 0..<levelCount {
            guard let edgeIdx = readU32(), let lvl = readI16() else { return nil }
            level[edgeIdx] = lvl
        }

        var sizes: [Int] = []
        sizes.reserveCapacity(8)
        for _ in 0..<8 { guard let s = readU32() else { return nil }; sizes.append(s) }
        guard pos + sizes.reduce(0, +) == end else { return nil }

        var slices: [Data.SubSequence] = []
        slices.reserveCapacity(8)
        for s in sizes { slices.append(core[pos ..< pos + s]); pos += s }

        return buildColumns(date: date, refNames: refNames, refKeys: refKeys, level: level,
                            slices: slices, expectedStops: stopCount, expectedEdges: edgeCount,
                            detailSource: .deflated(detailZ))
    }

    private static func parsePLF2(_ data: Data) -> Parsed? {
        let base = data.startIndex
        let headLength = Int(data[base + 4]) | (Int(data[base + 5]) << 8) | (Int(data[base + 6]) << 16) | (Int(data[base + 7]) << 24)
        guard headLength <= data.count - 8 else { return nil }
        let headData = Data(data[base + 8 ..< base + 8 + headLength])
        guard let head = try? JSONDecoder().decode(Head.self, from: headData), head.sizes.count == 8, head.sizes.allSatisfy({ $0 >= 0 }),
              8 + headLength + head.sizes.reduce(0, +) == data.count else { return nil }
        var pos = base + 8 + headLength
        var slices: [Data.SubSequence] = []
        slices.reserveCapacity(8)
        for sz in head.sizes { slices.append(data[pos ..< pos + sz]); pos += sz }
        let level = Dictionary(head.levels.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }, uniquingKeysWith: { a, _ in a })
        let refKeys = head.refs.map(Self.platformKey)
        return buildColumns(date: head.date, refNames: head.refs, refKeys: refKeys, level: level,
                            slices: slices, expectedStops: nil, expectedEdges: nil,
                            detailSource: .json(headData))
    }

    private static func buildColumns(
        date: String, refNames: [String], refKeys: [String], level: [Int: Int],
        slices: [Data.SubSequence], expectedStops: Int?, expectedEdges: Int?,
        detailSource: DetailSource
    ) -> Parsed? {
        let useOld = PerfFlags.useOld
        let namesData = Data(slices[0])
        var nameOffsets: [UInt32] = []
        var eagerNames: [String]?
        let n: Int
        if useOld {
            let list = String(decoding: namesData, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            eagerNames = list
            n = list.count
        } else {
            nameOffsets.reserveCapacity((expectedStops ?? 28_000) + 1)
            nameOffsets.append(0)
            namesData.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: UInt8.self)
                for i in 0..<ptr.count where ptr[i] == 0x0A {
                    nameOffsets.append(UInt32(i + 1))
                }
            }
            nameOffsets.append(UInt32(namesData.count + 1))
            n = nameOffsets.count - 1
        }
        if let expectedStops, n != expectedStops { return nil }

        var ids = DataVarints(slices[1]), counts = DataVarints(slices[3]), xy = DataVarints(slices[4]), bearings = DataVarints(slices[6])
        var uics = [Int](), first = [Int]()
        uics.reserveCapacity(n); first.reserveCapacity(n + 1)
        first.append(0)
        var id = 0, running = 0
        for _ in 0..<n {
            guard let d = ids.next(), let c = counts.next(), c > 0, c < 10_000 else { return nil }
            id += d
            uics.append(id)
            running += c
            first.append(running)
        }
        let edges = running
        if let expectedEdges, edges != expectedEdges { return nil }
        guard slices[2].count == n, slices[5].count == edges, slices[7].count == edges,
              slices[2].allSatisfy({ $0 < 5 }), slices[5].allSatisfy({ $0 < refNames.count }) else { return nil }

        var x = [Int32](repeating: 0, count: edges), y = [Int32](repeating: 0, count: edges), bearing = [Int16](repeating: -1, count: edges)
        var legacyCells: [Int64: [Int32]]? = useOld ? [:] : nil
        var pairs: [(key: Int64, stop: Int32)] = []
        if !useOld { pairs.reserveCapacity(edges) }

        var lx = 0, ly = 0
        for s in 0..<n {
            var px = lx, py = ly
            let s32 = Int32(s)
            var lastKey = Int64.min
            let startE = first[s], endE = first[s + 1]
            for e in startE..<endE {
                guard let dx = xy.next(), let dy = xy.next(), let b = bearings.next(), b <= Int(Int16.max) else { return nil }
                px += Self.unzigzag(dx)
                py += Self.unzigzag(dy)
                guard abs(px) <= 18_000_000, abs(py) <= 9_000_000 else { return nil }
                x[e] = Int32(px); y[e] = Int32(py); bearing[e] = Int16(b - 1)
                if e == startE { (lx, ly) = (px, py) }
                let k = Self.cellKey(px, py)
                if useOld {
                    if legacyCells![k]?.last != s32 { legacyCells![k, default: []].append(s32) }
                } else if k != lastKey {
                    pairs.append((k, s32))
                    lastKey = k
                }
            }
        }
        guard ids.finished, counts.finished, xy.finished, bearings.finished else { return nil }

        var cellKeys: [Int64] = [], cellStarts: [Int32] = [], cellStops: [Int32] = []
        if !useOld {
            pairs.sort { $0.key != $1.key ? $0.key < $1.key : $0.stop < $1.stop }
            cellKeys.reserveCapacity(pairs.count / 2 + 1)
            cellStarts.reserveCapacity(pairs.count / 2 + 2)
            cellStops.reserveCapacity(pairs.count)
            var prevKey = Int64.min, prevStop: Int32 = -1
            for p in pairs {
                if p.key != prevKey {
                    cellKeys.append(p.key)
                    cellStarts.append(Int32(cellStops.count))
                    cellStops.append(p.stop)
                    prevKey = p.key; prevStop = p.stop
                } else if p.stop != prevStop {
                    cellStops.append(p.stop)
                    prevStop = p.stop
                }
            }
            cellStarts.append(Int32(cellStops.count))
        }

        return (date, uics, first, x, y, refNames, refKeys, namesData, nameOffsets, eagerNames,
                Array(slices[2]), Array(slices[5]), bearing, Array(slices[7]), level,
                cellKeys, cellStarts, cellStops, legacyCells, detailSource)
    }

    // MARK: Flat mmap cache ("PLM1")

    func serializePLM1() -> Data? {
        guard eagerNames == nil, case .deflated(let detailZ) = detailSource else { return nil }
        var out = Data()
        out.reserveCapacity(2_400_000)
        func putU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
        func putU16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
        func putI16(_ v: Int16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
        func align8() { let r = out.count & 7; if r != 0 { out.append(contentsOf: repeatElement(UInt8(0), count: 8 - r)) } }

        out.append(contentsOf: "PLM1".utf8)
        putU32(UInt32(uics.count))
        putU32(UInt32(x.count))
        putU32(UInt32(cellKeys.count))
        putU32(UInt32(cellStops.count))
        putU32(UInt32(namesBlob.count))
        putU32(UInt32(detailZ.count))

        let dateBytes = Data(date.utf8)
        putU16(UInt16(dateBytes.count)); out.append(dateBytes)
        putU16(UInt16(refNames.count))
        for i in 0..<refNames.count {
            let nb = Data(refNames[i].utf8), kb = Data(refKeys[i].utf8)
            putU16(UInt16(nb.count)); out.append(nb)
            putU16(UInt16(kb.count)); out.append(kb)
        }
        putU32(UInt32(level.count))
        for (k, v) in level { putU32(UInt32(k)); putI16(Int16(v)) }

        align8()
        let uics32 = uics.map(Int32.init)
        let first32 = first.map(Int32.init)
        uics32.withUnsafeBytes { out.append(contentsOf: $0) }
        first32.withUnsafeBytes { out.append(contentsOf: $0) }
        x.withUnsafeBytes { out.append(contentsOf: $0) }
        y.withUnsafeBytes { out.append(contentsOf: $0) }
        bearing.withUnsafeBytes { out.append(contentsOf: $0) }
        align8()
        nameOffsets.withUnsafeBytes { out.append(contentsOf: $0) }
        align8()
        cellKeys.withUnsafeBytes { out.append(contentsOf: $0) }
        cellStarts.withUnsafeBytes { out.append(contentsOf: $0) }
        cellStops.withUnsafeBytes { out.append(contentsOf: $0) }
        out.append(contentsOf: modes)
        out.append(contentsOf: ref)
        out.append(contentsOf: recorded)
        out.append(namesBlob)
        out.append(detailZ)
        return out
    }

    private static func parsePLM1(_ data: Data) -> Parsed? {
        guard data.count >= 28 else { return nil }
        return data.withUnsafeBytes { raw -> Parsed? in
            guard let base = raw.baseAddress else { return nil }
            var off = 4
            func need(_ n: Int) -> Bool { off + n <= raw.count }
            func rU32() -> Int? { guard need(4) else { return nil }; let v = base.loadUnaligned(fromByteOffset: off, as: UInt32.self).littleEndian; off += 4; return Int(v) }
            func rU16() -> Int? { guard need(2) else { return nil }; let v = base.loadUnaligned(fromByteOffset: off, as: UInt16.self).littleEndian; off += 2; return Int(v) }
            func rI16() -> Int? { guard need(2) else { return nil }; let v = base.loadUnaligned(fromByteOffset: off, as: Int16.self).littleEndian; off += 2; return Int(v) }
            func align8() { let r = off & 7; if r != 0 { off += 8 - r } }

            guard let n = rU32(), let edges = rU32(), let nCells = rU32(), let nCellStops = rU32(),
                  let namesLen = rU32(), let detailLen = rU32(),
                  let dateLen = rU16(), need(dateLen) else { return nil }
            let date = String(decoding: UnsafeRawBufferPointer(start: base.advanced(by: off), count: dateLen), as: UTF8.self)
            off += dateLen
            guard let refCount = rU16() else { return nil }
            var refNames: [String] = [], refKeys: [String] = []
            refNames.reserveCapacity(refCount); refKeys.reserveCapacity(refCount)
            for _ in 0..<refCount {
                guard let nl = rU16(), need(nl) else { return nil }
                refNames.append(String(decoding: UnsafeRawBufferPointer(start: base.advanced(by: off), count: nl), as: UTF8.self)); off += nl
                guard let kl = rU16(), need(kl) else { return nil }
                refKeys.append(String(decoding: UnsafeRawBufferPointer(start: base.advanced(by: off), count: kl), as: UTF8.self)); off += kl
            }
            guard let levelCount = rU32() else { return nil }
            var level = Dictionary<Int, Int>(minimumCapacity: levelCount)
            for _ in 0..<levelCount {
                guard let k = rU32(), let v = rI16() else { return nil }
                level[k] = v
            }
            align8()
            func readArray<T>(_ count: Int, as type: T.Type) -> [T]? {
                let bytes = count * MemoryLayout<T>.stride
                guard need(bytes) else { return nil }
                let arr = [T](unsafeUninitializedCapacity: count) { dst, initialized in
                    memcpy(dst.baseAddress!, base.advanced(by: off), bytes)
                    initialized = count
                }
                off += bytes
                return arr
            }
            guard let uics32 = readArray(n, as: Int32.self),
                  let first32 = readArray(n + 1, as: Int32.self),
                  let x = readArray(edges, as: Int32.self),
                  let y = readArray(edges, as: Int32.self),
                  let bearing = readArray(edges, as: Int16.self) else { return nil }
            align8()
            guard let nameOffsets = readArray(n + 1, as: UInt32.self) else { return nil }
            align8()
            guard let cellKeys = readArray(nCells, as: Int64.self),
                  let cellStarts = readArray(nCells + 1, as: Int32.self),
                  let cellStops = readArray(nCellStops, as: Int32.self),
                  let modes = readArray(n, as: UInt8.self),
                  let ref = readArray(edges, as: UInt8.self),
                  let recorded = readArray(edges, as: UInt8.self),
                  need(namesLen + detailLen), off + namesLen + detailLen == raw.count else { return nil }

            let namesBlob = data[data.startIndex + off ..< data.startIndex + off + namesLen]
            off += namesLen
            let detailZ = data[data.startIndex + off ..< data.startIndex + off + detailLen]
            let uics = uics32.map(Int.init)
            let first = first32.map(Int.init)
            return (date, uics, first, x, y, refNames, refKeys, namesBlob, nameOffsets, nil,
                    modes, ref, bearing, recorded, level, cellKeys, cellStarts, cellStops, nil, .deflated(detailZ))
        }
    }

    var count: Int { uics.count }

    /// The stop at an index (0..<count).
    func stop(at s: Int) -> PlatformStop {
        let startE = first[s], endE = first[s + 1]
        var edgeList: [PlatformEdge] = []
        edgeList.reserveCapacity(endE - startE)
        for e in startE..<endE {
            let ri = Int(ref[e])
            edgeList.append(PlatformEdge(ref: refNames[ri], key: refKeys[ri], bearing: bearing[e] < 0 ? nil : Double(bearing[e]),
                                         recordedBearing: recorded[e] == 1, level: level[e], longitude: Double(x[e]) / 1e5, latitude: Double(y[e]) / 1e5))
        }
        return PlatformStop(uic: uics[s], name: name(at: s), mode: PlatformStop.Mode(rawValue: modes[s]) ?? .bus, edges: edgeList)
    }

    func name(at s: Int) -> String {
        if let eagerNames { return eagerNames[s] }
        let start = Int(nameOffsets[s])
        let end = Int(nameOffsets[s + 1]) - 1
        return String(decoding: namesBlob[namesBlob.startIndex + start ..< namesBlob.startIndex + end], as: UTF8.self)
    }
    func mode(at s: Int) -> PlatformStop.Mode { PlatformStop.Mode(rawValue: modes[s]) ?? .bus }

    func stop(uic: Int) -> PlatformStop? {
        var lo = 0, hi = uics.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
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

    private func stopsInCell(_ key: Int64) -> ArraySlice<Int32> {
        if let legacyCells { return (legacyCells[key] ?? [])[...] }
        var lo = 0, hi = cellKeys.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let k = cellKeys[mid]
            if k == key { return cellStops[Int(cellStarts[mid]) ..< Int(cellStarts[mid + 1])] }
            if k < key { lo = mid + 1 } else { hi = mid - 1 }
        }
        return []
    }

    /// The stops with an edge within `metres` of a point, nearest first, with that distance and which edge it is.
    func stops(near c: CLLocationCoordinate2D, within metres: Double) -> [(stop: PlatformStop, distance: Double, edge: Int)] {
        guard c.latitude.isFinite, c.longitude.isFinite, abs(c.latitude) < 80 else { return [] }
        let dLat = (metres + 1) / 111_195, dLon = dLat / max(0.1, cos(c.latitude * .pi / 180))
        let x0 = Int(floor((c.longitude - dLon) * 1e5)), x1 = Int(ceil((c.longitude + dLon) * 1e5))
        let y0 = Int(floor((c.latitude - dLat) * 1e5)), y1 = Int(ceil((c.latitude + dLat) * 1e5))
        let bx0 = Int32(x0 - 2), bx1 = Int32(x1 + 2), by0 = Int32(y0 - 2), by1 = Int32(y1 + 2)
        var seen = Set<Int32>(), out: [(PlatformStop, Double, Int)] = []
        for gx in Self.floorDiv(x0)...Self.floorDiv(x1) {
            for gy in Self.floorDiv(y0)...Self.floorDiv(y1) {
                for s in stopsInCell(Self.cellKey(gx * Self.cell, gy * Self.cell)) where seen.insert(s).inserted {
                    var best = Double.infinity, at = 0
                    let startE = first[Int(s)], endE = first[Int(s) + 1]
                    for e in startE..<endE {
                        let ex = x[e], ey = y[e]
                        if !PerfFlags.useOld, (ex < bx0 || ex > bx1 || ey < by0 || ey > by1) { continue }
                        let d = Self.metres(c, Double(ey) / 1e5, Double(ex) / 1e5)
                        if d < best { (best, at) = (d, e - startE) }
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
            for gy in gy0...gy1 { for s in stopsInCell(Self.cellKey(gx * Self.cell, gy * Self.cell)) where inside(Int(s)) { seen.insert(Int(s)) } }
        }
        return seen.sorted()
    }

    /// A stop's edges, as indices into the pack's columns.
    func edges(at s: Int) -> Range<Int> { first[s]..<first[s + 1] }

    /// Haversine metres.
    static func metres(_ a: CLLocationCoordinate2D, _ lat: Double, _ lon: Double) -> Double {
        let r = Double.pi / 180, dLat = (lat - a.latitude) * r, dLon = (lon - a.longitude) * r
        let sdLat = sin(dLat * 0.5), sdLon = sin(dLon * 0.5)
        let h = sdLat * sdLat + cos(a.latitude * r) * cos(lat * r) * sdLon * sdLon
        return 2 * 6_371_008.8 * asin(min(1, sqrt(h)))
    }

    /// The comparable form of an edge's name (src/util.ts): "Gleis 7" → "7", "7A-D" → "7", "Kante H" → "H", "K 1" → "K1".
    static func platformKey(_ p: String?) -> String {
        guard let p, !p.isEmpty else { return "" }
        if PerfFlags.useOld {
            let s = p.uppercased().replacing(#/^(?:GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/#, with: "")
                .trimmingCharacters(in: .whitespaces)
            if let m = s.prefixMatch(of: #/[0-9]+/#) { return String(m.output) }
            return s.replacing(#/[^0-9A-Z]/#, with: "")
        }
        // Pure ASCII fast path: uppercase into a tiny byte buffer, strip leading label word, extract digits or alnum.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(p.utf8.count)
        for b in p.utf8 {
            bytes.append(b >= 97 && b <= 122 ? b - 32 : b)
        }
        var i = 0
        let count = bytes.count
        func matches(_ lit: StaticString) -> Bool {
            let len = lit.utf8CodeUnitCount
            guard count - i >= len else { return false }
            return lit.withUTF8Buffer { buf in
                for k in 0..<len where bytes[i + k] != buf[k] { return false }
                return true
            }
        }
        if matches("GLEIS") { i += 5 }
        else if matches("GL.") { i += 3 }
        else if matches("KANTE") { i += 5 }
        else if matches("QUAI") { i += 4 }
        else if matches("VOIE") { i += 4 }
        else if matches("BINARIO") { i += 7 }
        else if matches("STEG") { i += 4 }
        else if matches("PERRON") { i += 6 }
        while i < count && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
        var end = count
        while end > i && (bytes[end - 1] == 32 || bytes[end - 1] == 9) { end -= 1 }
        guard i < end else { return "" }
        if bytes[i] >= 48 && bytes[i] <= 57 {
            var j = i + 1
            while j < end && bytes[j] >= 48 && bytes[j] <= 57 { j += 1 }
            return String(decoding: bytes[i..<j], as: UTF8.self)
        }
        var out: [UInt8] = []
        out.reserveCapacity(end - i)
        for k in i..<end {
            let b = bytes[k]
            if (b >= 48 && b <= 57) || (b >= 65 && b <= 90) { out.append(b) }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func unzigzag(_ v: Int) -> Int { (v & 1) != 0 ? -((v + 1) >> 1) : (v >> 1) }
    private static func floorDiv(_ v: Int) -> Int { v >= 0 ? v / cell : -((-v + cell - 1) / cell) }
    private static func cellKey(_ x: Int, _ y: Int) -> Int64 { Int64(floorDiv(x)) * 100_000 + Int64(floorDiv(y)) }

    private struct DataVarints {
        private let data: Data.SubSequence
        private var at: Int
        private let end: Int
        init(_ b: Data.SubSequence) { data = b; at = b.startIndex; end = b.endIndex }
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
                  let raw = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            if !PerfFlags.useOld, let cacheURL = Self.cacheURL(for: raw),
               let mapped = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
               let fast = PlatformPack(mapped) {
                return fast
            }
            guard let pack = Self.unpack(raw) else { return nil }
            if !PerfFlags.useOld, let cacheURL = Self.cacheURL(for: raw) {
                Task.detached(priority: .background) {
                    if let plm = pack.serializePLM1() { try? plm.write(to: cacheURL, options: .atomic) }
                }
            }
            return pack
        }
        task = t
        return await t.value
    }

    /// Cache path keyed by size + header bytes (no dot in name to keep asset checks clean).
    private nonisolated static func cacheURL(for raw: Data) -> URL? {
        guard raw.count >= 20,
              let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        var h: UInt64 = 14_695_981_039_346_656_037
        for b in raw.prefix(32) { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        h = (h ^ UInt64(raw.count)) &* 1_099_511_628_211
        return dir.appendingPathComponent("platforms-plm1-\(String(h, radix: 16))")
    }

    /// The bundled file (PLF3 or legacy gzipped PLF2) → the pack.
    nonisolated static func unpack(_ data: Data) -> PlatformPack? {
        if data.count >= 20, data[data.startIndex] == 0x50, data[data.startIndex + 1] == 0x4C,
           data[data.startIndex + 2] == 0x46, data[data.startIndex + 3] == 0x33 {
            return PlatformPack(data)
        }
        // gzip's header (10 bytes, no name: Node writes none) and trailer (8) around a deflate stream
        guard data.count > 18, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b, data[data.startIndex + 3] == 0,
              let raw = try? (data.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) else { return nil }
        return PlatformPack(raw as Data)
    }
}
