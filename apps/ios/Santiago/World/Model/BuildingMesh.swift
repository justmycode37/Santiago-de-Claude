import CoreLocation
import Foundation
import simd

/// A corner of a building's face as the graphics chip gets it: 12 bytes.
nonisolated struct BuildingVertex: BitwiseCopyable, Equatable, Sendable {
    /// Tenths of a metre: east and north of the cell's middle, up from its `level`.
    var x: Int16, y: Int16, z: Int16
    /// Which building of the part it is of; `foot`: it stands on the ground.
    var building: UInt16
    /// Where its face looks, of 127.
    var nx: Int8 = 0, ny: Int8 = 0, nz: Int8 = 127
    /// The way out of its face, where it is on the border of a roof (`BuildingFaces.way`); 255: none; 254: a wall that is partly indoors.
    var way: UInt8 = 255
    static let indoors: UInt8 = 254
    static let foot: UInt16 = 1 << 15
}

/// What is the same for a whole building: 16 bytes.
nonisolated struct BuildingInfo: BitwiseCopyable, Equatable, Sendable {
    /// Its foot and its highest point, metres above the cell's `level`.
    var foot: Float, top: Float
    /// The first 32 bits of its number in swisstopo's data.
    var key: UInt32
    /// 1: a station's. 2: under the land or a roof on posts, no shade at its foot. 4: left out, a landmark stands there.
    /// 8: a roof without walls, drawn as a thin sheet one sees a little through. The upper 16 bits: the levels of a station that reach under it (`StandingCell.open`).
    var flags: UInt32

    static let station: UInt32 = 1, floats: UInt32 = 2, hidden: UInt32 = 4, canopy: UInt32 = 8
}

/// The buildings of one cell, ready to be drawn.
nonisolated struct BuildingMesh: Sendable {
    /// What fits 16-bit numbers together; most cells have one. All ranges are of the mesh's own arrays.
    struct Part: BitwiseCopyable, Sendable {
        var vertices = Span(), infos = Span()
        /// The triangles: every wall and roof; without what is smaller than about 1 m; without what is smaller than 3 m, and without sheds;
        /// and each building in its simplest form, small ones as boxes.
        var near = Span(), middle = Span(), far = Span(), block = Span()
    }
    struct Span: BitwiseCopyable, Sendable {
        var start: UInt32 = 0, count: UInt32 = 0
        var range: Range<Int> { Int(start) ..< Int(start) + Int(count) }
        init() {}
        init(_ r: Range<Int>) {
            (start, count) = (UInt32(r.lowerBound), UInt32(r.count))
        }
    }
    struct Head: BitwiseCopyable, Sendable {
        /// Metres above the sea of the height 0; the lowest and the highest point above it.
        var level: Double, low: Float, high: Float
        /// The furthest corner from the cell's middle, metres: some buildings reach out of their cell.
        var reach: SIMD2<Float>
    }

    var head: Head
    var parts: [Part] = [], vertices: [BuildingVertex] = [], indices: [UInt16] = [], infos: [BuildingInfo] = []
    /// The number of each building (48 bits) and its middle, in the order of `infos`.
    var keys: [UInt64] = [], middles: [SIMD2<Float>] = []

    /// A new number makes the phone decode its tiles again.
    static let version = 16
    static let foot = 0.3
    /// Walls go on this far under the ground, metres: the land is drawn a little higher or lower than it is.
    static let below = 12.0
    private static let earth = 6_378_137.0
    private static let most = 2000

    // MARK: Made from a file

    /// A corner further from the middle than this is a broken number: metres. The largest cell is 9 km wide.
    private static let furthest = 100_000.0

    /// - Parameter origin: the middle of the cell
    /// - Returns: nil: there is no building in it. One that is damaged throws.
    /// - Parameter hung: houses of which walls hang over a river (`hung`)
    init?(_ file: BuildingFile, origin: CLLocationCoordinate2D, hung: Set<UInt32> = BuildingMesh.hung) throws {
        // Every corner in metres round the cell's middle, its height above the sea.
        let frame = EarthFrame(origin), middle = file.middle
        var totalVerts = 0, totalCorners = 0
        for m in file.meshes {
            totalVerts += m.mesh.positions.count / 3
            totalCorners += m.mesh.corners.count
        }
        var xyz: [SIMD3<Double>] = []
        var corners: [Int32] = []
        var owners: [Int32] = []
        xyz.reserveCapacity(totalVerts)
        corners.reserveCapacity(totalCorners)
        owners.reserveCapacity(totalCorners / 3)

        let inv2Earth = 0.5 / Self.earth
        var maxOwner: Int32 = -1, minOwner: Int32 = .max
        var lowest = Double.infinity

        for m in file.meshes {
            let base = Int32(xyz.count)
            let t = m.transform
            // Pre-combine EarthFrame basis * glTF Y-up->ECEF swap * node transform once per mesh!
            let c0 = frame.rotate(SIMD3(t.columns.0.x, -t.columns.0.z, t.columns.0.y))
            let c1 = frame.rotate(SIMD3(t.columns.1.x, -t.columns.1.z, t.columns.1.y))
            let c2 = frame.rotate(SIMD3(t.columns.2.x, -t.columns.2.z, t.columns.2.y))
            let c3 = frame.local(SIMD3(t.columns.3.x, -t.columns.3.z, t.columns.3.y) + middle)

            let posCount = m.mesh.positions.count
            try m.mesh.positions.withUnsafeBufferPointer { posP in
                var i = 0
                while i + 2 < posCount {
                    let x = Double(posP[i]), y = Double(posP[i + 1]), z = Double(posP[i + 2])
                    var p = c0 * x + c1 * y + c2 * z + c3
                    guard abs(p.x) < Self.furthest && abs(p.y) < Self.furthest && abs(p.z) < Self.furthest else {
                        throw BuildingFile.Failure.damaged
                    }
                    p.z += (p.x * p.x + p.y * p.y) * inv2Earth
                    xyz.append(p)
                    i += 3
                }
            }
            let cCount = m.mesh.corners.count
            let hasBatches = !m.mesh.batches.isEmpty
            m.mesh.corners.withUnsafeBufferPointer { corP in
                m.mesh.batches.withUnsafeBufferPointer { batP in
                    var c = 0
                    while c + 2 < cCount {
                        let c0i = corP[c] &+ base, c1i = corP[c + 1] &+ base, c2i = corP[c + 2] &+ base
                        corners.append(c0i); corners.append(c1i); corners.append(c2i)
                        let o: Int32 = hasBatches ? batP[c] : 0
                        owners.append(o)
                        if o > maxOwner { maxOwner = o }
                        if o < minOwner { minOwner = o }
                        c += 3
                    }
                }
            }
        }
        // The triangles of each building together.
        let count = Int(maxOwner) + 1
        guard count > 0, count <= 65_536, minOwner >= 0 else { return nil }
        var starts = [Int](repeating: 0, count: count + 1)
        owners.withUnsafeBufferPointer { owP in
            for i in 0 ..< owP.count { starts[Int(owP[i]) + 1] += 1 }
        }
        for i in 0 ..< count { starts[i + 1] += starts[i] }
        var sorted = [Int32](repeating: 0, count: owners.count)
        var at = starts
        owners.withUnsafeBufferPointer { owP in
            sorted.withUnsafeMutableBufferPointer { sP in
                for t in 0 ..< owP.count {
                    let o = Int(owP[t])
                    sP[at[o]] = Int32(t)
                    at[o] += 1
                }
            }
        }

        xyz.withUnsafeBufferPointer { xp in
            corners.withUnsafeBufferPointer { cp in
                for i in 0 ..< cp.count {
                    let z = xp[Int(cp[i])].z
                    if z < lowest { lowest = z }
                }
            }
        }
        // (some files have a building far under the land by mistake)
        lowest = max(-100, lowest)
        let lvl = (lowest - Self.below).rounded(.down)
        head = Head(level: lvl, low: .infinity, high: -.infinity, reach: .zero)

        // Pre-quantize each vertex to 0.1 m integer grid ONCE (instead of 6x per triangle!).
        let xyzCount = xyz.count
        let xyzQ = [SIMD3<Int32>](unsafeUninitializedCapacity: xyzCount) { dst, used in
            let d = dst.baseAddress!
            xyz.withUnsafeBufferPointer { xp in
                let xP = xp.baseAddress!
                for i in 0 ..< xyzCount {
                    let p = xP[i]
                    d[i] = SIMD3(
                        Int32(max(-32_767.0, min(32_767.0, (p.x * 10).rounded()))),
                        Int32(max(-32_767.0, min(32_767.0, (p.y * 10).rounded()))),
                        Int32(max(-32_767.0, min(32_767.0, ((p.z - lvl) * 10).rounded())))
                    )
                }
            }
            used = xyzCount
        }

        let roofs = try xyz.withUnsafeBufferPointer { xp in
            try corners.withUnsafeBufferPointer { cp in
                try BuildingRoofs(xyz: xp, corners: cp)
            }
        }
        let grounds = Self.grounds(file.table, count, starts, sorted, corners, xyz)
        var build = Builder(level: head.level, hung: hung)
        vertices.reserveCapacity(min(65_536, totalVerts * 2))
        indices.reserveCapacity(totalCorners * 2)
        infos.reserveCapacity(count)
        keys.reserveCapacity(count)
        middles.reserveCapacity(count)

        let topArr = file.table.top, kindArr = file.table.kind, nameArr = file.table.name
        try xyz.withUnsafeBufferPointer { xp in
            try xyzQ.withUnsafeBufferPointer { xqp in
                try corners.withUnsafeBufferPointer { cp in
                    try sorted.withUnsafeBufferPointer { sp in
                        try roofs.withPointer { roofsPtr in
                            for b in 0 ..< count {
                                let s0 = starts[b], s1 = starts[b + 1]
                                guard s0 < s1 else { continue }
                                let kind = b < kindArr.count ? kindArr[b] : nil
                                let isCanopy = kind.map { Self.canopies.contains($0) } ?? false
                                let isBridge = kind.map { Self.bridges.contains($0) } ?? false
                                let top = b < topArr.count ? topArr[b] : nil
                                let keyVal = Self.key(b < nameArr.count ? nameArr[b] : nil)
                                let triCount = s1 - s0
                                // (one that is too large to be looked at closely is a block)
                                try build.add(
                                    xyz: xp.baseAddress!, xyzQ: xqp.baseAddress!, corners: cp.baseAddress!,
                                    sorted: sp.baseAddress! + s0, triCount: triCount,
                                    under: triCount * 3 < 60_000 ? roofs : nil, roofsPtr: roofsPtr,
                                    key: keyVal, isBridge: isBridge, isCanopy: isCanopy, top: top, ground: grounds(b),
                                    into: &self
                                )
                            }
                        }
                    }
                }
            }
        }
        build.close(&self)
        guard !parts.isEmpty else { return nil }
        var reachX: Int32 = 0, reachY: Int32 = 0
        var lowZ: Int16 = .max, highZ: Int16 = .min
        vertices.withUnsafeBufferPointer { vp in
            for i in 0 ..< vp.count {
                let v = vp[i]
                let ax = abs(Int32(v.x)), ay = abs(Int32(v.y))
                if ax > reachX { reachX = ax }
                if ay > reachY { reachY = ay }
                if v.z < lowZ { lowZ = v.z }
                if v.z > highZ { highZ = v.z }
            }
        }
        head.reach = SIMD2(Float(reachX) / 10, Float(reachY) / 10)
        head.low = Float(lowZ) / 10
        head.high = Float(highZ) / 10
    }

    /// Roofs on posts, and covered bridges, of a river or between two houses: they do not reach the ground.
    private static let canopies: Set<String> = ["Offenes Gebaeude", "Flugdach"]
    private static let bridges: Set<String> = [
        "Verbindungsbrücke",
        "Verbindungsbruecke",
        "Bruecke gedeckt",
        "Brücke gedeckt"
    ]
    /// Covered bridges that swisstopo has as ordinary houses, together with the mill or the houses at their ends, by the first eight digits of their numbers. They are not on slopes: a wall that ends high over the lowest corner hangs over the
    /// water there, and stays as it is. The lowest corners go into the ground as every house's do. (Counted against the height of the land: 22 such corners, 1.7 to 10 m over it. Two more such bridges, in Thun and at 47.4374, 7.5275, have none.)
    static let hung: Set<UInt32> = [
        0x13D7FD8D, // Olten, Alte Brücke
        0xBA497FD8, // Aarberg
        0x6B0D9D41, // Worblaufen
        0x71ABC4BC, 0xEF8A23F0, // Luzern, two footbridges between houses, 47.0486, 8.3124 and 47.0477, 8.3128
        0x0789E1BE, // a mill at 47.0936, 8.3583
        0xFFE549D1, // Luzern, the museum at the Spreuerbrücke with that bridge's roof and chapel
    ]

    /// The first 48 bits of "ID_XXXXXXXX-XXXX-…"; 0: none. Zero-allocation UTF-8 hex scan.
    static func key(_ name: String?) -> UInt64 {
        guard let name else { return 0 }
        var s = name
        return s.withUTF8 { buf in
            let n = buf.count
            var i = 0
            if n >= 3 && buf[0] == 0x49 && buf[1] == 0x44 && buf[2] == 0x5f { i = 3 } // "ID_"
            if i < n && buf[i] == 0x7b { i += 1 } // "{"
            // Need 8 hex + '-' + 4 hex = 13 chars
            guard i + 13 <= n, buf[i + 8] == 0x2d else { return 0 }
            // Verify there is either end or another '-' after >=4 hex chars, matching `split(separator: "-", maxSplits: 2)`
            @inline(__always) func hex(_ b: UInt8) -> UInt64 {
                if b >= 0x30 && b <= 0x39 { return UInt64(b - 0x30) }
                if b >= 0x41 && b <= 0x46 { return UInt64(b - 0x41 + 10) }
                if b >= 0x61 && b <= 0x66 { return UInt64(b - 0x61 + 10) }
                return 0xff
            }
            var a: UInt64 = 0
            for k in 0 ..< 8 {
                let d = hex(buf[i + k])
                if d == 0xff { return 0 }
                a = (a << 4) | d
            }
            var b: UInt64 = 0
            for k in 0 ..< 4 {
                let d = hex(buf[i + 9 + k])
                if d == 0xff { return 0 }
                b = (b << 4) | d
            }
            return (a << 16) | b
        }
    }

    /// The ground at each building as the table has it: its own, or the nearest known.
    private static func grounds(
        _ table: BuildingFile.Table,
        _ count: Int,
        _ starts: [Int],
        _ sorted: [Int32],
        _ corners: [Int32],
        _ xyz: [SIMD3<Double>]
    ) -> (Int) -> Double? {
        let gArr = table.ground
        var allKnown = gArr.count >= count
        if allKnown {
            for b in 0 ..< count where starts[b] < starts[b + 1] && gArr[b] == nil { allKnown = false; break }
        }
        if allKnown { return { b in gArr[b] } }

        func middle(_ b: Int) -> SIMD2<Double>? {
            guard starts[b] < starts[b + 1] else { return nil }
            let p = xyz[Int(corners[Int(sorted[starts[b]]) * 3])]
            return SIMD2(p.x, p.y)
        }
        var known: [(at: SIMD2<Double>, ground: Double)] = []
        known.reserveCapacity(gArr.count)
        for b in 0 ..< min(count, gArr.count) {
            if let g = gArr[b], let m = middle(b) { known.append((m, g)) }
        }
        return { b in
            if b < gArr.count, let g = gArr[b] { return g }
            guard !known.isEmpty, let m = middle(b) else { return nil }
            var bestG = known[0].ground, bestD = simd_length_squared(known[0].at - m)
            for i in 1 ..< known.count {
                let d = simd_length_squared(known[i].at - m)
                if d < bestD { bestD = d; bestG = known[i].ground }
            }
            return bestG
        }
    }

    // MARK: On the disk

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add(value: head); w.add(parts); w.add(vertices); w.add(indices); w.add(infos); w.add(keys); w.add(middles)
        return try w.blob()
    }
    /// The blocks of the blob.
    enum Block: Int { case head, parts, vertices, indices, infos, keys, middles }
}

/// From the earth's own coordinates to metres round a place, x and y as the map has them there, z above the ellipsoid.
nonisolated struct EarthFrame: Sendable {
    private let origin: SIMD3<Double>, east: SIMD3<Double>, north: SIMD3<Double>, up: SIMD3<Double>
    private static let a = 6_378_137.0, e2 = (1 / 298.257223563) * (2 - 1 / 298.257223563)

    init(_ p: CLLocationCoordinate2D) {
        let l = p.longitude * .pi / 180, b = p.latitude * .pi / 180, s = sin(b), w = 1 - Self.e2 * s * s,
            n = Self.a / w.squareRoot()
        origin = SIMD3(n * cos(b) * cos(l), n * cos(b) * sin(l), n * (1 - Self.e2) * s)
        // (the map takes the earth for a ball: a metre is a little more or less of it here)
        east = SIMD3(-sin(l), cos(l), 0) * w.squareRoot()
        north = SIMD3(-s * cos(l), -s * sin(l), cos(b)) * (w * w.squareRoot() / (1 - Self.e2))
        up = SIMD3(cos(b) * cos(l), cos(b) * sin(l), s)
    }

    @inline(__always) func rotate(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(simd_dot(east, v), simd_dot(north, v), simd_dot(up, v))
    }

    @inline(__always) func local(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let d = p - origin
        return SIMD3(simd_dot(east, d), simd_dot(north, d), simd_dot(up, d))
    }
}

/// Deduplicates `BuildingVertex`es using the shared generation-stamped `FlatMap`.
private nonisolated struct VertexDeduper {
    private struct Key: FlatKey {
        var k0: UInt64, k1: UInt32
        static let empty = Key(k0: 0, k1: 0)
        @inline(__always) var flatHash: UInt64 { (k0 ^ (UInt64(k1) &* 0x517C_C1B7_2722_0A95)) &* 0x9E37_79B9_7F4A_7C15 }
    }
    private var table = FlatMap<Key, UInt32>(defaultValue: 0)

    mutating func reset(minCapacity: Int) {
        table.reset(minCapacity: max(16, minCapacity))
    }

    @inline(__always) mutating func atQuantized(
        _ p: SIMD3<Int32>, isFoot: Bool, nx: Int8, ny: Int8, nz: Int8, way: UInt8,
        building: UInt16, down: Int32, list: inout [BuildingVertex]
    ) -> UInt32 {
        let pzKey = p.z &* 2 &+ (isFoot ? 1 : 0)
        let key = Key(
            k0: UInt64(UInt16(bitPattern: Int16(clamping: p.x))) << 48
                | UInt64(UInt16(bitPattern: Int16(clamping: p.y))) << 32
                | UInt64(UInt32(bitPattern: pzKey)),
            k1: UInt32(way) << 24 | UInt32(UInt8(bitPattern: nx)) << 16 | UInt32(UInt8(bitPattern: ny)) << 8 |
                UInt32(UInt8(bitPattern: nz))
        )
        return table.getOrInsert(key) {
            let v = UInt32(list.count)
            list.append(BuildingVertex(
                x: Int16(clamping: p.x), y: Int16(clamping: p.y), z: Int16(clamping: isFoot ? p.z - down : p.z),
                building: building | (isFoot ? BuildingVertex.foot : 0),
                nx: nx, ny: ny, nz: nz, way: way
            ))
            return v
        }.value
    }

    @inline(__always) mutating func at(
        _ p: SIMD3<Int32>, isFoot: Bool, _ normal: SIMD3<Float>, way: UInt8,
        building: UInt16, down: Int32, list: inout [BuildingVertex]
    ) -> UInt32 {
        let nx: Int8 = normal.x.isFinite ? Int8(clamping: Int32((normal.x * 127).rounded(.toNearestOrAwayFromZero))) : 0
        let ny: Int8 = normal.y.isFinite ? Int8(clamping: Int32((normal.y * 127).rounded(.toNearestOrAwayFromZero))) : 0
        let nz: Int8 = normal.z
            .isFinite ? Int8(clamping: Int32((normal.z * 127).rounded(.toNearestOrAwayFromZero))) : 127
        return atQuantized(
            p,
            isFoot: isFoot,
            nx: nx,
            ny: ny,
            nz: nz,
            way: way,
            building: building,
            down: down,
            list: &list
        )
    }
}

/// Puts the buildings of a cell together, one after the other.
private nonisolated struct Builder {
    let level: Double
    private var near: [UInt16] = [], middle: [UInt16] = [], far: [UInt16] = [], block: [UInt16] = [], open = false
    private var start = (vertices: 0, infos: 0)

    // Reusable scratch across all buildings in the cell
    private let facesScratch = BuildingFacesScratch()
    private var deduper = VertexDeduper()
    private var cornerList: [BuildingVertex] = []
    private var l0: [UInt32] = [], l1: [UInt32] = [], l2: [UInt32] = [], l3: [UInt32] = []
    private var trisBuf: [(Corner, Corner, Corner)] = []
    private var placesMap = FlatU64Map<Int32>(defaultValue: -1)
    private var pointsBuf: [Corner] = []
    private var isFootBuf: [Bool] = []
    private var listBuf: [SIMD3<Int32>] = []
    private var allPairsBuf: [(corners: SIMD3<Int32>, face: Int32)] = []
    private var faceNormsQ: [SIMD3<Int8>] = []
    private var wfColumns = FlatU64Map<SIMD2<Int32>>(defaultValue: .zero)
    private var wfRoofed = FlatU64Set()
    private var wfOut = FlatU64Set()
    private var wfFlat: [Int] = []
    private struct AcrossTri {
        var minX: Double, maxX: Double, minY: Double, maxY: Double, maxZ: Double
        var ax: Double, ay: Double, az: Double
        var bx: Double, by: Double, bz: Double
        var cx: Double, cy: Double, cz: Double
        var invD: Double
    }
    private var wfAcross: [AcrossTri] = []
    /// At most fifty million flat-against-wall checks across all buildings in a tile.
    private var wallFeetWork = 0
    static let maxWallFeetWork = 50_000_000

    init(level: Double, hung: Set<UInt32>) {
        (self.level, self.hung) = (level, hung)
    }
    private let hung: Set<UInt32>

    private typealias Corner = SIMD3<Int32>

    @inline(__always) private static func whole(_ v: Double) -> Int32 {
        Int32(max(-32_767.0, min(32_767.0, (v * 10).rounded())))
    }
    /// Whether this is the edge of a wall: upright, and longer than any roof is thick (0.2 to 0.5 m). Faces do not tell it: those of a silo are high, but no wider than a roof is thick.
    @inline(__always) private static func isUpright(_ a: Corner, _ b: Corner) -> Bool {
        let d = a &- b
        return abs(d.z) > 5 && 16 &* (Int64(d.x) * Int64(d.x) + Int64(d.y) * Int64(d.y)) <= Int64(d.z) * Int64(d.z)
    }

    @inline(__always) private static func key(_ c: Corner) -> UInt64 {
        UInt64(UInt16(bitPattern: Int16(c.x))) << 32 | UInt64(UInt16(bitPattern: Int16(c.y))) << 16 |
            UInt64(UInt16(bitPattern: Int16(c.z)))
    }

    mutating func add(
        xyz: UnsafePointer<SIMD3<Double>>,
        xyzQ: UnsafePointer<SIMD3<Int32>>,
        corners corP: UnsafePointer<Int32>,
        sorted: UnsafePointer<Int32>,
        triCount: Int,
        under roofs: BuildingRoofs?,
        roofsPtr: UnsafePointer<Float>,
        key: UInt64,
        isBridge: Bool,
        isCanopy: Bool,
        top: Double?,
        ground: Double?,
        into m: inout BuildingMesh
    ) throws {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        trisBuf.removeAll(keepingCapacity: true); trisBuf.reserveCapacity(triCount)
        let lvl = level
        var hasWall = false
        for i in 0 ..< triCount {
            let t = Int(sorted[i]) * 3
            let c0 = Int(corP[t]), c1 = Int(corP[t + 1]), c2 = Int(corP[t + 2])
            let p0 = xyz[c0], p1 = xyz[c1], p2 = xyz[c2]
            low = simd_min(low, simd_min(p0, simd_min(p1, p2)))
            high = simd_max(high, simd_max(p0, simd_max(p1, p2)))
            let q0 = xyzQ[c0], q1 = xyzQ[c1], q2 = xyzQ[c2]
            trisBuf.append((q0, q1, q2))
            if !hasWall && !isCanopy { hasWall = Self.isUpright(q0, q1) || Self.isUpright(q1, q2) || Self.isUpright(
                q2,
                q0
            ) }
        }

        // It begins above the ground where its highest point, less its own height, is above that: a roof on posts, an upper storey.
        let gap = top.flatMap { t in ground.map { t - (high.z - low.z) - $0 } } ?? 0
        // (A covered bridge has nothing that goes down into the ground, whatever is known of that: its lowest corners alone would be pulled into the river, and its roof with them. Nor has any solid without a wall, such as a house's roof that is one of its own, nor a roof on posts, wall or not: its upright edges are the band round it, or a storey over a passage.)
        let floats = isBridge || isCanopy || !hasWall || gap > BuildingMesh.foot,
            foot = gap > BuildingMesh.foot ? low.z - min(
                gap,
                40
            ) : low.z
        let info = BuildingInfo(
            foot: Float(foot - lvl),
            top: Float(high.z - lvl),
            key: UInt32(truncatingIfNeeded: key >> 16),
            flags: (floats ? BuildingInfo.floats : 0) | (isCanopy ? BuildingInfo.canopy : 0)
        )
        let middle = SIMD2(Float((low.x + high.x) / 2), Float((low.y + high.y) / 2))

        guard let roofs else { boxed(info, key, middle, into: &m); return }

        let footZ = Self.whole(foot + BuildingMesh.foot - lvl)
        let hasFeet = try !floats && !hung.contains(info.key) && computeWallFeet(footZ: footZ)

        // Walls that nobody can see go, and those of which one sees a part stand back a little.
        placesMap.reset(minCapacity: triCount)
        pointsBuf.removeAll(keepingCapacity: true); pointsBuf.reserveCapacity(triCount)
        isFootBuf.removeAll(keepingCapacity: true); isFootBuf.reserveCapacity(triCount)
        listBuf.removeAll(keepingCapacity: true); listBuf.reserveCapacity(triCount)

        @inline(__always) func addPoint(
            _ c: Corner,
            _ points: inout [Corner],
            _ isFoot: inout [Bool],
            _ map: inout FlatU64Map<Int32>,
            _ wfOut: FlatU64Set
        ) -> Int32 {
            let k = Self.key(c)
            let (inserted, v) = map.getOrInsertVal(k, Int32(points.count))
            if inserted {
                points.append(c)
                isFoot.append(!floats && (c.z <= footZ || (hasFeet && wfOut.contains(k))))
            }
            return v
        }

        var hasPartly = false
        for i in 0 ..< triCount {
            let t = Int(sorted[i]) * 3
            let s = roofs.sightUnchecked(xyz[Int(corP[t])], xyz[Int(corP[t + 1])], xyz[Int(corP[t + 2])], roofsPtr)
            if s == .hidden { continue }
            if s == .partly { hasPartly = true }
            let tr = trisBuf[i]
            let a = addPoint(tr.0, &pointsBuf, &isFootBuf, &placesMap, wfOut)
            let b = addPoint(tr.1, &pointsBuf, &isFootBuf, &placesMap, wfOut)
            let c = addPoint(tr.2, &pointsBuf, &isFootBuf, &placesMap, wfOut)
            listBuf.append(SIMD3(a, b, c))
        }

        let own = BuildingFaces(pointsBuf, isFoot: isFootBuf, listBuf, scratch: facesScratch)
        guard !own.triangles.isEmpty else { return }

        var indoors = [Bool](repeating: false, count: own.normals.count)
        if hasPartly {
            var areas = [SIMD2<Float>](repeating: .zero, count: own.normals.count)
            for i in 0 ..< own.triangles.count {
                let t = own.triangles[i], f = Int(own.faces[i])
                let a = simd_length(simd_cross(own.at(t.y) - own.at(t.x), own.at(t.z) - own.at(t.x)))
                let p0 = own.points[Int(t.x)], p1 = own.points[Int(t.y)], p2 = own.points[Int(t.z)]
                let da = SIMD3<Double>(Double(p0.x) / 10, Double(p0.y) / 10, Double(p0.z) / 10 + lvl)
                let db = SIMD3<Double>(Double(p1.x) / 10, Double(p1.y) / 10, Double(p1.z) / 10 + lvl)
                let dc = SIMD3<Double>(Double(p2.x) / 10, Double(p2.y) / 10, Double(p2.z) / 10 + lvl)
                let s = roofs.sightUnchecked(da, db, dc, roofsPtr)
                areas[f] += SIMD2(s == .open ? 0 : a, a)
            }
            for f in 0 ..< indoors.count { indoors[f] = areas[f].x > 0.3 * areas[f].y }
        }

        if m.infos.count - start.infos >= 1024 { close(&m) }
        let buildingID = UInt16(m.infos.count - start.infos)
        let down = Int32(BuildingMesh.below * 10)
        deduper.reset(minCapacity: own.triangles.count * 2)
        cornerList.removeAll(keepingCapacity: true)
        l0.removeAll(keepingCapacity: true); l1.removeAll(keepingCapacity: true); l2
            .removeAll(keepingCapacity: true); l3.removeAll(keepingCapacity: true)

        // Pre-quantize flat face normals ONCE per face (reused across all triangles & LOD levels!)
        faceNormsQ.removeAll(keepingCapacity: true); faceNormsQ.reserveCapacity(own.normals.count)
        for n in own.normals {
            faceNormsQ.append(SIMD3(
                Int8(clamping: Int32((n.x * 127).rounded(.toNearestOrAwayFromZero))),
                Int8(clamping: Int32((n.y * 127).rounded(.toNearestOrAwayFromZero))),
                Int8(clamping: Int32((n.z * 127).rounded(.toNearestOrAwayFromZero)))
            ))
        }

        let hasBent = own.hasBent
        func putLevel(
            _ dst: inout [UInt32],
            _ list: [(corners: SIMD3<Int32>, face: Int32)],
            bent: Bool,
            deduper: inout VertexDeduper,
            cornerList: inout [BuildingVertex],
            faceNormsQ: [SIMD3<Int8>]
        ) {
            guard !list.isEmpty else { return }
            dst.reserveCapacity(list.count * 3)
            let useBent = bent && hasBent
            own.waysRoofBytes(list, indoors: indoors, bent: useBent, scratch: facesScratch)
            facesScratch.wayByteMap.withReader { wayMap in
                own.points.withUnsafeBufferPointer { ptsP in
                    own.isFoot.withUnsafeBufferPointer { footP in
                        own.normals.withUnsafeBufferPointer { normP in
                            faceNormsQ.withUnsafeBufferPointer { qnP in
                                indoors.withUnsafeBufferPointer { indP in
                                    if !useBent {
                                        for (t, f) in list {
                                            let fi = Int(f), isInd = indP[fi], isRoof = normP[fi].z > 0.25, qn = qnP[fi]
                                            let px = t.x, py = t.y, pz = t.z
                                            let wx: UInt8 = isInd ? BuildingVertex
                                                .indoors : (isRoof ? (wayMap.get(BuildingFaces.of(
                                                    px,
                                                    f
                                                )) ?? 255) : 255)
                                            let wy: UInt8 = isInd ? BuildingVertex
                                                .indoors : (isRoof ? (wayMap.get(BuildingFaces.of(
                                                    py,
                                                    f
                                                )) ?? 255) : 255)
                                            let wz: UInt8 = isInd ? BuildingVertex
                                                .indoors : (isRoof ? (wayMap.get(BuildingFaces.of(
                                                    pz,
                                                    f
                                                )) ?? 255) : 255)
                                            dst.append(deduper.atQuantized(
                                                ptsP[Int(px)],
                                                isFoot: footP[Int(px)],
                                                nx: qn.x,
                                                ny: qn.y,
                                                nz: qn.z,
                                                way: wx,
                                                building: buildingID,
                                                down: down,
                                                list: &cornerList
                                            ))
                                            dst.append(deduper.atQuantized(
                                                ptsP[Int(py)],
                                                isFoot: footP[Int(py)],
                                                nx: qn.x,
                                                ny: qn.y,
                                                nz: qn.z,
                                                way: wy,
                                                building: buildingID,
                                                down: down,
                                                list: &cornerList
                                            ))
                                            dst.append(deduper.atQuantized(
                                                ptsP[Int(pz)],
                                                isFoot: footP[Int(pz)],
                                                nx: qn.x,
                                                ny: qn.y,
                                                nz: qn.z,
                                                way: wz,
                                                building: buildingID,
                                                down: down,
                                                list: &cornerList
                                            ))
                                        }
                                    } else {
                                        for (t, f) in list {
                                            let fi = Int(f), isInd = indP[fi]
                                            let px = t.x, py = t.y, pz = t.z
                                            let nx = own.normal(f, at: px)
                                            let wx: UInt8 = isInd ? BuildingVertex
                                                .indoors : (nx.z > 0.25 ? (wayMap.get(BuildingFaces.of(
                                                    px,
                                                    f
                                                )) ?? 255) : 255)
                                            dst.append(deduper.at(
                                                ptsP[Int(px)],
                                                isFoot: footP[Int(px)],
                                                nx,
                                                way: wx,
                                                building: buildingID,
                                                down: down,
                                                list: &cornerList
                                            ))
                                            let ny = own.normal(f, at: py)
                                            let wy: UInt8 = isInd ? BuildingVertex
                                                .indoors : (ny.z > 0.25 ? (wayMap.get(BuildingFaces.of(
                                                    py,
                                                    f
                                                )) ?? 255) : 255)
                                            dst.append(deduper.at(
                                                ptsP[Int(py)],
                                                isFoot: footP[Int(py)],
                                                ny,
                                                way: wy,
                                                building: buildingID,
                                                down: down,
                                                list: &cornerList
                                            ))
                                            let nz = own.normal(f, at: pz)
                                            let wz: UInt8 = isInd ? BuildingVertex
                                                .indoors : (nz.z > 0.25 ? (wayMap.get(BuildingFaces.of(
                                                    pz,
                                                    f
                                                )) ?? 255) : 255)
                                            dst.append(deduper.at(
                                                ptsP[Int(pz)],
                                                isFoot: footP[Int(pz)],
                                                nz,
                                                way: wz,
                                                building: buildingID,
                                                down: down,
                                                list: &cornerList
                                            ))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        allPairsBuf.removeAll(keepingCapacity: true); allPairsBuf.reserveCapacity(own.triangles.count)
        for i in 0 ..< own.triangles.count { allPairsBuf.append((own.triangles[i], own.faces[i])) }
        putLevel(&l0, allPairsBuf, bent: true, deduper: &deduper, cornerList: &cornerList, faceNormsQ: faceNormsQ)
        guard cornerList.count <= 65_535 else { boxed(info, key, middle, into: &m); return }

        let size = high - low, wide = max(size.x, size.y)
        let unchanged12 = own.coarserInto(12, scratch: facesScratch)
        if unchanged12 {
            if !hasBent { l1 = l0 }
            else { putLevel(
                &l1,
                allPairsBuf,
                bent: false,
                deduper: &deduper,
                cornerList: &cornerList,
                faceNormsQ: faceNormsQ
            ) }
        } else {
            putLevel(
                &l1,
                facesScratch.coarserOut,
                bent: false,
                deduper: &deduper,
                cornerList: &cornerList,
                faceNormsQ: faceNormsQ
            )
        }
        // (a shed is not seen from afar)
        if size.z > 5 || wide > 14 {
            if own.coarserInto(35, scratch: facesScratch) {
                if unchanged12 { l2 = l1 }
                else if !hasBent { l2 = l0 }
                else { putLevel(
                    &l2,
                    allPairsBuf,
                    bent: false,
                    deduper: &deduper,
                    cornerList: &cornerList,
                    faceNormsQ: faceNormsQ
                ) }
            } else {
                putLevel(
                    &l2,
                    facesScratch.coarserOut,
                    bent: false,
                    deduper: &deduper,
                    cornerList: &cornerList,
                    faceNormsQ: faceNormsQ
                )
            }
        }
        // The simplest form: big ones by their outline, small ones as a box along their longest wall.
        if wide > 6 {
            if !isCanopy && wide <= 26, let box = Self.box(own: own) {
                Self.emitSides(
                    box,
                    building: buildingID,
                    down: down,
                    stands: !floats,
                    deduper: &deduper,
                    cornerList: &cornerList,
                    into: &l3
                )
            } else {
                let unchanged65 = own.coarserInto(65, scratch: facesScratch)
                let count65 = unchanged65 ? allPairsBuf.count : facesScratch.coarserOut.count
                if !isCanopy, count65 < 10 || wide <= 26, let box = Self.box(own: own) {
                    Self.emitSides(
                        box,
                        building: buildingID,
                        down: down,
                        stands: !floats,
                        deduper: &deduper,
                        cornerList: &cornerList,
                        into: &l3
                    )
                } else if unchanged65 {
                    if unchanged12 { l3 = l1 }
                    else if !hasBent { l3 = l0 }
                    else { putLevel(
                        &l3,
                        allPairsBuf,
                        bent: false,
                        deduper: &deduper,
                        cornerList: &cornerList,
                        faceNormsQ: faceNormsQ
                    ) }
                } else {
                    putLevel(
                        &l3,
                        facesScratch.coarserOut,
                        bent: false,
                        deduper: &deduper,
                        cornerList: &cornerList,
                        faceNormsQ: faceNormsQ
                    )
                }
            }
        }
        // (a palace that would need too many numbers is drawn as it is from afar too)
        if cornerList.count > 65_535 {
            deduper.reset(minCapacity: own.triangles.count * 2)
            cornerList.removeAll(keepingCapacity: true)
            l0.removeAll(keepingCapacity: true)
            putLevel(&l0, allPairsBuf, bent: true, deduper: &deduper, cornerList: &cornerList, faceNormsQ: faceNormsQ)
            l1 = l0; l2 = l0; l3 = l0
        }

        finishBuilding(info, key, middle, into: &m)
    }

    /// A building of too many corners: only the box round it, from near as well.
    private mutating func boxed(
        _ info: BuildingInfo,
        _ key: UInt64,
        _ middle: SIMD2<Float>,
        into m: inout BuildingMesh
    ) {
        guard let box = Self.box(tris: trisBuf) else { return }
        if m.infos.count - start.infos >= 1024 { close(&m) }
        let buildingID = UInt16(m.infos.count - start.infos)
        let down = Int32(BuildingMesh.below * 10)
        deduper.reset(minCapacity: 32)
        cornerList.removeAll(keepingCapacity: true)
        l0.removeAll(keepingCapacity: true)
        Self.emitSides(
            box,
            building: buildingID,
            down: down,
            stands: info.flags & BuildingInfo.floats == 0,
            deduper: &deduper,
            cornerList: &cornerList,
            into: &l0
        )
        l1 = l0; l2 = l0; l3 = l0
        finishBuilding(info, key, middle, into: &m)
    }

    private static func emitSides(
        _ box: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>,
                SIMD3<Float>),
        building: UInt16,
        down: Int32,
        stands: Bool,
        deduper: inout VertexDeduper,
        cornerList: inout [BuildingVertex],
        into dst: inout [UInt32]
    ) {
        dst.reserveCapacity(30)
        @inline(__always) func pt(_ idx: Int) -> SIMD3<Float> {
            switch idx {
            case 0: return box.0; case 1: return box.1; case 2: return box.2; case 3: return box.3
            case 4: return box.4; case 5: return box.5; case 6: return box.6; default: return box.7
            }
        }
        @inline(__always) func corner(_ idx: Int, _ n: SIMD3<Float>) -> UInt32 {
            let p = pt(idx)
            return deduper.at(
                Corner(Int32(p.x.rounded()), Int32(p.y.rounded()), Int32(p.z.rounded())),
                isFoot: idx < 4 && stands,
                n,
                way: 255,
                building: building,
                down: down,
                list: &cornerList
            )
        }
        @inline(__always) func side(_ i0: Int, _ i1: Int, _ i2: Int, _ i3: Int, _ n: SIMD3<Float>) {
            let c0 = corner(i0, n), c1 = corner(i1, n), c2 = corner(i2, n), c3 = corner(i3, n)
            dst.append(c0); dst.append(c1); dst.append(c2); dst.append(c0); dst.append(c2); dst.append(c3)
        }
        for i in 0 ..< 4 {
            let j = (i + 1) & 3
            let pi = pt(i), pj = pt(j)
            let dx = pj.x - pi.x, dy = pj.y - pi.y, l = max((dx * dx + dy * dy).squareRoot(), 1)
            side(i, j, 4 + j, 4 + i, SIMD3(dy / l, -dx / l, 0))
        }
        side(4, 5, 6, 7, SIMD3(0, 0, 1))
    }

    /// The building is whole: it joins the others of its part, or begins a new one.
    private mutating func finishBuilding(
        _ info: BuildingInfo,
        _ key: UInt64,
        _ middle: SIMD2<Float>,
        into m: inout BuildingMesh
    ) {
        if m.vertices.count - start.vertices + cornerList.count > 65_535 {
            close(&m)
            for i in 0 ..< cornerList.count { cornerList[i].building &= BuildingVertex.foot }
        }
        open = true
        m.infos.append(info)
        m.keys.append(key)
        m.middles.append(middle)
        let base = UInt32(m.vertices.count - start.vertices)
        m.vertices.append(contentsOf: cornerList)
        @inline(__always) func appendShift(_ src: [UInt32], to dst: inout [UInt16]) {
            guard !src.isEmpty else { return }
            let oldCount = dst.count
            dst.reserveCapacity(oldCount + src.count)
            for x in src { dst.append(UInt16(x &+ base)) }
        }
        appendShift(l0, to: &near)
        appendShift(l1, to: &self.middle)
        appendShift(l2, to: &far)
        appendShift(l3, to: &block)
    }

    private typealias Box8 = (
        SIMD3<Float>,
        SIMD3<Float>,
        SIMD3<Float>,
        SIMD3<Float>,
        SIMD3<Float>,
        SIMD3<Float>,
        SIMD3<Float>,
        SIMD3<Float>
    )

    /// The box round a building that lies along its longest edge: four corners at its foot and four above, tenths of a metre.
    private static func box(own: BuildingFaces) -> Box8? {
        var along = SIMD2<Float>(1, 0), longest: Float = 0, low = Float.infinity, area: Float = 0, height: Float = 0
        own.points.withUnsafeBufferPointer { ptsP in
            own.triangles.withUnsafeBufferPointer { trisP in
                for i in 0 ..< trisP.count {
                    let t = trisP[i]
                    let a = SIMD3<Float>(ptsP[Int(t.x)]), b = SIMD3<Float>(ptsP[Int(t.y)]),
                        c = SIMD3<Float>(ptsP[Int(t.z)])
                    @inline(__always) func edge(_ p: SIMD3<Float>, _ q: SIMD3<Float>) {
                        if abs(q.z - p.z) < 3 {
                            let dx = q.x - p.x, dy = q.y - p.y, l = dx * dx + dy * dy
                            if l > longest { longest = l; along = SIMD2(dx, dy) }
                        }
                    }
                    edge(a, b); edge(b, c); edge(c, a)
                    let m = min(a.z, min(b.z, c.z))
                    if m < low { low = m }
                    let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                    area += flat
                    height += flat * (a.z + b.z + c.z) / 3
                }
            }
        }
        guard longest > 0, area > 0 else { return nil }
        let e = along / longest.squareRoot(), n = SIMD2(-e.y, e.x), meanH = height / area
        var from = SIMD2<Float>(repeating: .infinity), to = -from, roof: Float = 0, over: Float = 0
        own.points.withUnsafeBufferPointer { ptsP in
            own.triangles.withUnsafeBufferPointer { trisP in
                for i in 0 ..< trisP.count {
                    let t = trisP[i]
                    let a = SIMD3<Float>(ptsP[Int(t.x)]), b = SIMD3<Float>(ptsP[Int(t.y)]),
                        c = SIMD3<Float>(ptsP[Int(t.z)])
                    @inline(__always) func proj(_ p: SIMD3<Float>) {
                        let q = SIMD2(e.x * p.x + e.y * p.y, n.x * p.x + n.y * p.y)
                        from = simd_min(from, q); to = simd_max(to, q)
                    }
                    proj(a); proj(b); proj(c)
                    let z = (a.z + b.z + c.z) / 3
                    if z > meanH {
                        let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                        roof += flat * z; over += flat
                    }
                }
            }
        }
        let top = over > 0 ? roof / over : meanH
        guard top - low > 5 else { return nil }
        let c0 = e * from.x + n * from.y, c1 = e * to.x + n * from.y, c2 = e * to.x + n * to.y,
            c3 = e * from.x + n * to.y
        return (SIMD3(c0.x, c0.y, low), SIMD3(c1.x, c1.y, low), SIMD3(c2.x, c2.y, low), SIMD3(c3.x, c3.y, low),
                SIMD3(c0.x, c0.y, top), SIMD3(c1.x, c1.y, top), SIMD3(c2.x, c2.y, top), SIMD3(c3.x, c3.y, top))
    }

    private static func box(tris: [(Corner, Corner, Corner)]) -> Box8? {
        var along = SIMD2<Float>(1, 0), longest: Float = 0, low = Float.infinity, area: Float = 0, height: Float = 0
        for t in tris {
            let a = SIMD3<Float>(t.0), b = SIMD3<Float>(t.1), c = SIMD3<Float>(t.2)
            @inline(__always) func edge(_ p: SIMD3<Float>, _ q: SIMD3<Float>) {
                if abs(q.z - p.z) < 3 {
                    let dx = q.x - p.x, dy = q.y - p.y, l = dx * dx + dy * dy
                    if l > longest { longest = l; along = SIMD2(dx, dy) }
                }
            }
            edge(a, b); edge(b, c); edge(c, a)
            let m = min(a.z, min(b.z, c.z))
            if m < low { low = m }
            let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
            area += flat
            height += flat * (a.z + b.z + c.z) / 3
        }
        guard longest > 0, area > 0 else { return nil }
        let e = along / longest.squareRoot(), n = SIMD2(-e.y, e.x), meanH = height / area
        var from = SIMD2<Float>(repeating: .infinity), to = -from, roof: Float = 0, over: Float = 0
        for t in tris {
            let a = SIMD3<Float>(t.0), b = SIMD3<Float>(t.1), c = SIMD3<Float>(t.2)
            @inline(__always) func proj(_ p: SIMD3<Float>) {
                let q = SIMD2(e.x * p.x + e.y * p.y, n.x * p.x + n.y * p.y)
                from = simd_min(from, q); to = simd_max(to, q)
            }
            proj(a); proj(b); proj(c)
            let z = (a.z + b.z + c.z) / 3
            if z > meanH {
                let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                roof += flat * z; over += flat
            }
        }
        let top = over > 0 ? roof / over : meanH
        guard top - low > 5 else { return nil }
        let c0 = e * from.x + n * from.y, c1 = e * to.x + n * from.y, c2 = e * to.x + n * to.y,
            c3 = e * from.x + n * to.y
        return (SIMD3(c0.x, c0.y, low), SIMD3(c1.x, c1.y, low), SIMD3(c2.x, c2.y, low), SIMD3(c3.x, c3.y, low),
                SIMD3(c0.x, c0.y, top), SIMD3(c1.x, c1.y, top), SIMD3(c2.x, c2.y, top), SIMD3(c3.x, c3.y, top))
    }

    mutating func close(_ m: inout BuildingMesh) {
        guard open else { return }
        var part = BuildingMesh.Part()
        part.vertices = .init(start.vertices ..< m.vertices.count)
        part.infos = .init(start.infos ..< m.infos.count)
        func put(_ list: [UInt16]) -> BuildingMesh
            .Span
        {
            let at = m.indices.count; m.indices.append(contentsOf: list); return .init(at ..< m.indices.count)
        }
        (part.near, part.middle, part.far, part.block) = (put(near), put(middle), put(far), put(block))
        if part.near.count > 0 { m.parts.append(part) }
        near.removeAll(keepingCapacity: true); middle.removeAll(keepingCapacity: true); far
            .removeAll(keepingCapacity: true); block.removeAll(keepingCapacity: true)
        open = false
        start = (m.vertices.count, m.infos.count)
    }

    /// The lowest corners of walls that end above the building's lowest point: on a slope the uphill side stands on the ground higher
    /// up. A corner is one when a wall of 2.5 m or more goes up from it and no roof or terrace is there.
    /// Returns false immediately when no column can contribute a foot above `footZ` (80-90% of buildings on flat ground).
    private mutating func computeWallFeet(footZ: Int32) throws -> Bool {
        let over: Int32 = 25
        let nTris = trisBuf.count
        wfColumns.reset(minCapacity: nTris)

        @inline(__always) func columnKey(_ c: Corner) -> UInt64 {
            UInt64(UInt16(bitPattern: Int16(c.x))) << 32 | UInt64(UInt16(bitPattern: Int16(c.y))) << 16
        }

        // Pass 1: build (minZ, maxZ) per (x, y) column using exact Int64 cross product (zero Double/sqrt/div!)
        trisBuf.withUnsafeBufferPointer { tP in
            for i in 0 ..< nTris {
                let t = tP[i]
                let ux = Int64(t.1.x &- t.0.x), uy = Int64(t.1.y &- t.0.y), uz = Int64(t.1.z &- t.0.z)
                let vx = Int64(t.2.x &- t.0.x), vy = Int64(t.2.y &- t.0.y), vz = Int64(t.2.z &- t.0.z)
                let nx = uy &* vz &- uz &* vy
                let ny = uz &* vx &- ux &* vz
                let nz = ux &* vy &- uy &* vx
                if nx == 0 && ny == 0 && nz == 0 { continue }
                wfColumns.updateMinMax(columnKey(t.0), t.0.z)
                wfColumns.updateMinMax(columnKey(t.1), t.1.z)
                wfColumns.updateMinMax(columnKey(t.2), t.2.z)
            }
        }

        // Early exit if NO column has minZ > footZ && maxZ - minZ >= 25!
        var minCandZ: Int32 = .max
        wfColumns.forEach { _, r in
            if r.x > footZ && r.y - r.x >= over && r.x < minCandZ { minCandZ = r.x }
        }
        guard minCandZ != .max else { return false }

        // Pass 2 (slope buildings only): build flat/across triangle lists.
        wfFlat.removeAll(keepingCapacity: true)
        wfAcross.removeAll(keepingCapacity: true)
        trisBuf.withUnsafeBufferPointer { tP in
            for i in 0 ..< nTris {
                let t = tP[i]
                let a = SIMD3<Double>(t.0), b = SIMD3<Double>(t.1), c = SIMD3<Double>(t.2)
                let n = simd_cross(b - a, c - a)
                let l2 = n.x * n.x + n.y * n.y + n.z * n.z
                guard l2 > 1e-12 else { continue }
                let nz2 = n.z * n.z
                if nz2 >= 0.04 * l2 && (t.0.z > footZ || t.1.z > footZ || t.2.z > footZ) {
                    wfFlat.append(i)
                }
                if nz2 > 0.0001 * l2 {
                    let maxZ = max(a.z, max(b.z, c.z))
                    let d = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
                    if abs(d) > 1e-9 {
                        wfAcross.append(AcrossTri(
                            minX: min(a.x, min(b.x, c.x)), maxX: max(a.x, max(b.x, c.x)),
                            minY: min(a.y, min(b.y, c.y)), maxY: max(a.y, max(b.y, c.y)),
                            maxZ: maxZ,
                            ax: a.x, ay: a.y, az: a.z, bx: b.x, by: b.y, bz: b.z, cx: c.x, cy: c.y, cz: c.z,
                            invD: 1.0 / d
                        ))
                    }
                }
            }
        }

        @inline(__always) func isFoot(_ c: Corner, _ cols: FlatU64Map<SIMD2<Int32>>) -> Bool {
            guard let r = cols.get(columnKey(c)) else { return false }
            return r.x == c.z && r.y - c.z >= over
        }

        wfRoofed.reset(minCapacity: max(16, wfFlat.count * 3))
        try trisBuf.withUnsafeBufferPointer { tP in
            try wfAcross.withUnsafeBufferPointer { acP in
                let acCount = acP.count
                for i in wfFlat {
                    let t = tP[i]
                    if isFoot(t.0, wfColumns) && isFoot(t.1, wfColumns) && isFoot(t.2, wfColumns) {
                        let (nextWork, overflow) = wallFeetWork.addingReportingOverflow(acCount)
                        guard !overflow, nextWork <= Self.maxWallFeetWork else { throw BuildingFile.Failure.damaged }
                        wallFeetWork = nextWork
                        let px = Double(t.0.x) * 0.3141 + Double(t.1.x) * 0.3359 + Double(t.2.x) * 0.35
                        let py = Double(t.0.y) * 0.3141 + Double(t.1.y) * 0.3359 + Double(t.2.y) * 0.35
                        let pz = Double(t.0.z) * 0.3141 + Double(t.1.z) * 0.3359 + Double(t.2.z) * 0.35 + 0.5
                        var isCov = false
                        for j in 0 ..< acCount {
                            let q = acP[j]
                            if q.maxZ <= pz || px < q.minX || px > q.maxX || py < q.minY || py > q.maxY { continue }
                            let dx = px - q.cx, dy = py - q.cy
                            let l1 = ((q.by - q.cy) * dx + (q.cx - q.bx) * dy) * q.invD
                            if l1 < 0 { continue }
                            let l2 = ((q.cy - q.ay) * dx + (q.ax - q.cx) * dy) * q.invD
                            if l2 < 0 || l1 + l2 > 1 { continue }
                            if l1 * q.az + l2 * q.bz + (1 - l1 - l2) * q.cz > pz { isCov = true; break }
                        }
                        if isCov { continue }
                    }
                    if t.0.z > footZ { _ = wfRoofed.insert(Self.key(t.0)) }
                    if t.1.z > footZ { _ = wfRoofed.insert(Self.key(t.1)) }
                    if t.2.z > footZ { _ = wfRoofed.insert(Self.key(t.2)) }
                }
                wfOut.reset(minCapacity: nTris)
                for i in 0 ..< nTris {
                    let t = tP[i]
                    if t.0
                        .z > footZ &&
                        isFoot(t.0, wfColumns)
                    {
                        let k = Self.key(t.0); if !wfRoofed.contains(k) { _ = wfOut.insert(k) }
                    }
                    if t.1
                        .z > footZ &&
                        isFoot(t.1, wfColumns)
                    {
                        let k = Self.key(t.1); if !wfRoofed.contains(k) { _ = wfOut.insert(k) }
                    }
                    if t.2
                        .z > footZ &&
                        isFoot(t.2, wfColumns)
                    {
                        let k = Self.key(t.2); if !wfRoofed.contains(k) { _ = wfOut.insert(k) }
                    }
                }
            }
        }
        return wfOut.count > 0
    }
}
