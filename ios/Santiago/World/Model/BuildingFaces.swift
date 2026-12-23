import Foundation
import simd

/// Generation-stamped open-addressed hash map with `UInt64` keys for zero-allocation reuse across buildings.
nonisolated struct FlatU64Map<Value> {
    private var keys: [UInt64] = []
    private var gens: [UInt32] = []
    private var vals: [Value] = []
    private var mask: Int = 0
    private var shift: UInt64 = 64
    private var gen: UInt32 = 1
    private(set) var count: Int = 0
    private let defaultValue: Value

    init(defaultValue: Value) { self.defaultValue = defaultValue }

    @inline(__always) private static func mix(_ k: UInt64, _ shift: UInt64) -> Int {
        Int((k &* 0x9E37_79B9_7F4A_7C15) &>> shift)
    }

    mutating func reset(minCapacity: Int) {
        let want = max(16, minCapacity * 2)
        var cap = 16
        var bits: UInt64 = 4
        while cap < want { cap <<= 1; bits += 1 }
        if cap > keys.count {
            keys = [UInt64](repeating: 0, count: cap)
            gens = [UInt32](repeating: 0, count: cap)
            vals = [Value](repeating: defaultValue, count: cap)
            mask = cap - 1
            shift = 64 - bits
            gen = 1
        } else {
            gen &+= 1
            if gen == 0 {
                gens.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, $0.count * 4) }
                gen = 1
            }
        }
        count = 0
    }

    private mutating func grow() {
        let oldKeys = keys, oldGens = gens, oldVals = vals, oldGen = gen
        let cap = max(32, oldKeys.count << 1)
        var bits: UInt64 = 4
        var c = 16
        while c < cap { c <<= 1; bits += 1 }
        keys = [UInt64](repeating: 0, count: cap)
        gens = [UInt32](repeating: 0, count: cap)
        vals = [Value](repeating: defaultValue, count: cap)
        mask = cap - 1
        shift = 64 - bits
        gen = 1
        count = 0
        for i in 0..<oldKeys.count where oldGens[i] == oldGen {
            set(oldKeys[i], oldVals[i])
        }
    }

    @inline(__always) func get(_ key: UInt64) -> Value? {
        guard !keys.isEmpty else { return nil }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { return vals[idx] }
            idx = (idx + 1) & m
        }
        return nil
    }

    @inline(__always) mutating func set(_ key: UInt64, _ value: Value) {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { vals[idx] = value; return }
            idx = (idx + 1) & m
        }
        keys[idx] = key
        gens[idx] = g
        vals[idx] = value
        count += 1
    }

    /// Inserts `value` if absent and returns `(inserted: true, value)`; if present returns `(false, existing)`.
    @inline(__always) mutating func getOrInsert(_ key: UInt64, _ make: () -> Value) -> (inserted: Bool, value: Value) {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { return (false, vals[idx]) }
            idx = (idx + 1) & m
        }
        let v = make()
        keys[idx] = key
        gens[idx] = g
        vals[idx] = v
        count += 1
        return (true, v)
    }

    /// Single-probe get-or-insert returning `(inserted, value)`.
    @inline(__always) mutating func getOrInsertVal(_ key: UInt64, _ newValue: Value) -> (inserted: Bool, value: Value) {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { return (false, vals[idx]) }
            idx = (idx + 1) & m
        }
        keys[idx] = key
        gens[idx] = g
        vals[idx] = newValue
        count += 1
        return (true, newValue)
    }

    /// Single-probe min/max Z column tracker for `BuildingMesh.computeWallFeet`.
    @inline(__always) mutating func updateMinMax(_ key: UInt64, _ z: Int32) where Value == SIMD2<Int32> {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key {
                let r = vals[idx]
                vals[idx] = SIMD2(z < r.x ? z : r.x, z > r.y ? z : r.y)
                return
            }
            idx = (idx + 1) & m
        }
        keys[idx] = key
        gens[idx] = g
        vals[idx] = SIMD2(z, z)
        count += 1
    }

    /// Single-probe update keeping the vertex index with highest Z in each coarse grid cell.
    @inline(__always) mutating func updateIfHigherZ(_ key: UInt64, _ i: Int32, _ z: Int32, _ ptsP: UnsafePointer<SIMD3<Int32>>) where Value == Int32 {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key {
                if ptsP[Int(vals[idx])].z < z { vals[idx] = i }
                return
            }
            idx = (idx + 1) & m
        }
        keys[idx] = key
        gens[idx] = g
        vals[idx] = i
        count += 1
    }

    @inline(__always) mutating func addFloat(_ key: UInt64, _ delta: Float) where Value == Float {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { vals[idx] += delta; return }
            idx = (idx + 1) & m
        }
        keys[idx] = key
        gens[idx] = g
        vals[idx] = delta
        count += 1
    }

    @inline(__always) func forEach(_ body: (UInt64, Value) -> Void) {
        let g = gen
        for i in 0..<keys.count where gens[i] == g { body(keys[i], vals[i]) }
    }
}

/// Generation-stamped open-addressed hash set with `UInt64` keys.
nonisolated struct FlatU64Set {
    private var keys: [UInt64] = []
    private var gens: [UInt32] = []
    private var mask: Int = 0
    private var shift: UInt64 = 64
    private var gen: UInt32 = 1
    private(set) var count: Int = 0

    @inline(__always) private static func mix(_ k: UInt64, _ shift: UInt64) -> Int {
        Int((k &* 0x9E37_79B9_7F4A_7C15) &>> shift)
    }

    mutating func reset(minCapacity: Int) {
        let want = max(16, minCapacity * 2)
        var cap = 16
        var bits: UInt64 = 4
        while cap < want { cap <<= 1; bits += 1 }
        if cap > keys.count {
            keys = [UInt64](repeating: 0, count: cap)
            gens = [UInt32](repeating: 0, count: cap)
            mask = cap - 1
            shift = 64 - bits
            gen = 1
        } else {
            gen &+= 1
            if gen == 0 {
                gens.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, $0.count * 4) }
                gen = 1
            }
        }
        count = 0
    }

    private mutating func grow() {
        let oldKeys = keys, oldGens = gens, oldGen = gen
        let cap = max(32, oldKeys.count << 1)
        var bits: UInt64 = 4
        var c = 16
        while c < cap { c <<= 1; bits += 1 }
        keys = [UInt64](repeating: 0, count: cap)
        gens = [UInt32](repeating: 0, count: cap)
        mask = cap - 1
        shift = 64 - bits
        gen = 1
        count = 0
        for i in 0..<oldKeys.count where oldGens[i] == oldGen { _ = insert(oldKeys[i]) }
    }

    @inline(__always) func contains(_ key: UInt64) -> Bool {
        guard !keys.isEmpty else { return false }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { return true }
            idx = (idx + 1) & m
        }
        return false
    }

    @inline(__always) mutating func insert(_ key: UInt64) -> Bool {
        if (count + 1) * 10 >= keys.count * 7 { grow() }
        var idx = Self.mix(key, shift)
        let g = gen, m = mask
        while gens[idx] == g {
            if keys[idx] == key { return false }
            idx = (idx + 1) & m
        }
        keys[idx] = key
        gens[idx] = g
        count += 1
        return true
    }
}

/// Reusable scratch buffers shared across all buildings of a cell to eliminate per-building heap churn.
nonisolated final class BuildingFacesScratch {
    var joinTable = FlatU64Map<Int32>(defaultValue: -1)
    var joinNext: [Int32] = []
    var joinMap: [Int32] = []
    var joinBloom = [UInt64](repeating: 0, count: 64)
    var seenTris = FlatU64Set()

    var cross: [SIMD3<Float>] = []
    var area: [Float] = []
    var longest: [Float] = []
    var edgeStarts: [Int32] = []
    var edgeFill: [Int32] = []
    var edgePacked: [UInt64] = []
    var besideA: [Int32] = []
    var besideB: [Int32] = []
    var besideLong: [Float] = []
    var upright: [(of: Int32, x: Int32, y: Int32, low: Int32, high: Int32)] = []

    var adjStarts: [Int] = []
    var adjFill: [Int] = []
    var adjNext: [Int32] = []
    var seeds: [UInt64] = []
    var bfsStack: [Int32] = []

    var sums: [SIMD3<Float>] = []
    var areas: [Float] = []
    var givenAreas: [Float] = []
    var long: [Float] = []
    var lowZ: [Float] = []
    var highZ: [Float] = []
    var isWall: [Bool] = []
    var isStrip: [Bool] = []
    var isSmall: [Bool] = []
    var tones: [Int] = []

    var borders = FlatU64Map<Float>(defaultValue: 0)
    var borderList: [(key: UInt64, long: Float)] = []
    var bestRoof: [Int8] = []
    var bestLong: [Float] = []
    var bestArea: [Float] = []
    var bestFrom: [Int32] = []
    var bestTouched: [Int32] = []

    var softHead: [Int32] = []
    var softNext: [Int32] = []
    var softTo: [Int32] = []

    var coarserHash: [UInt64] = []
    var coarserStand = FlatU64Map<Int32>(defaultValue: -1)
    var coarserInstead: [Int32] = []
    var coarserSeen = FlatU64Set()

    struct WayEdge {
        var a: Int32, b: Int32, c: Int32, face: Int32, times: Int32
    }
    var wayEdgeMap = FlatU64Map<Int32>(defaultValue: -1)
    var wayEdges: [WayEdge] = []
    var waySumMap = FlatU64Map<Int32>(defaultValue: -1)
    var waySumKeys: [UInt64] = []
    var waySumVals: [SIMD3<Float>] = []
    var wayByteMap = FlatU64Map<UInt8>(defaultValue: 255)
    var wayFaceU: [SIMD3<Float>] = []
    var wayFaceV: [SIMD3<Float>] = []
    var wayFaceGen: [UInt32] = []
    var wayFaceCurGen: UInt32 = 1

    // Reusable output arrays for coarser levels
    var coarserOut: [(corners: SIMD3<Int32>, face: Int32)] = []
}

/// Which triangles of a building are one face, and the direction each face looks: so that a wall or a side of a roof has one calm tone,
/// however many pieces it was measured in. Lengths in tenths of a metre.
nonisolated struct BuildingFaces {
    typealias Point = SIMD3<Int32>

    private(set) var points: [Point], isFoot: [Bool]
    /// Three points each.
    private(set) var triangles: [SIMD3<Int32>] = []
    /// The face each triangle is of, and where each face looks: roofs up, walls to either side.
    private(set) var faces: [Int32] = [], normals: [SIMD3<Float>] = []
    /// The faces of a curved roof have their neighbours' light in at their edges: by point and face.
    private var bent: [UInt64: SIMD3<Float>] = [:]
    var hasBent: Bool { !bent.isEmpty }

    /// What is one: points closer than this; triangles that differ less, as the cosine.
    static let near: Int32 = 3, same: Float = 0.990, alike: Float = 0.996
    /// A face with less than 1.5 m² or 0.7 m across is not seen as one: it has its neighbour's tone.
    static let small: (area: Float, wide: Float) = (150, 7)
    /// So is a strip of up to 1.3 m on something eight times its size: the sides of a pillar, a ledge.
    static let strip: (wide: Float, of: Float) = (13, 8)
    /// A step in a roof is a part of the roof up to this height; above it, it is a wall.
    static let step: Float = 7
    /// A step of up to 35° between two faces narrower than 8 m is a bend, and one of up to 12° between faces narrower than 15 m.
    static let bend: (cosine: Float, wide: Float) = (0.819, 80), slight: (cosine: Float, wide: Float) = (0.978, 150)

    init(_ given: [Point], isFoot foot: [Bool], _ list: [SIMD3<Int32>]) {
        self.init(given, isFoot: foot, list, scratch: BuildingFacesScratch())
    }

    init(_ given: [Point], isFoot foot: [Bool], _ list: [SIMD3<Int32>], scratch: BuildingFacesScratch) {
        points = []
        isFoot = []
        points.reserveCapacity(given.count)
        isFoot.reserveCapacity(given.count)
        join(given, foot, scratch: scratch)
        scratch.seenTris.reset(minCapacity: list.count)
        triangles.reserveCapacity(list.count)
        let to = scratch.joinMap
        to.withUnsafeBufferPointer { toP in
            for t in list {
                let a = toP[Int(t.x)], b = toP[Int(t.y)], c = toP[Int(t.z)]
                // (faces that come twice, each wall has a back, are one)
                if a != b && b != c && a != c && scratch.seenTris.insert(Self.key(a, b, c)) {
                    triangles.append(SIMD3(a, b, c))
                }
            }
        }
        if !triangles.isEmpty { group(scratch: scratch) }
    }

    @inline(__always) static func key(_ a: Int32, _ b: Int32, _ c: Int32) -> UInt64 {
        let low = min(a, min(b, c)), high = max(a, max(b, c)), mid = a ^ b ^ c ^ low ^ high
        return UInt64(UInt32(bitPattern: low)) << 42 | UInt64(UInt32(bitPattern: mid)) << 21 | UInt64(UInt32(bitPattern: high))
    }
    @inline(__always) private static func pair(_ a: Int32, _ b: Int32) -> UInt64 {
        let lo = a < b ? a : b, hi = a < b ? b : a
        return UInt64(UInt32(bitPattern: lo)) << 32 | UInt64(UInt32(bitPattern: hi))
    }

    @inline(__always) func at(_ i: Int32) -> SIMD3<Float> { SIMD3<Float>(points[Int(i)]) }

    /// Where a face looks at one of its points.
    @inline(__always) func normal(_ face: Int32, at point: Int32) -> SIMD3<Float> {
        bent.isEmpty ? normals[Int(face)] : bent[UInt64(UInt32(bitPattern: point)) << 32 | UInt64(UInt32(bitPattern: face))] ?? normals[Int(face)]
    }

    /// Points that are nearly at one place become one: that is what closes hairline gaps and takes the crumbs off the eaves.
    private mutating func join(_ given: [Point], _ foot: [Bool], scratch: BuildingFacesScratch) {
        let size = Self.near + 1
        let nearSq = Self.near * Self.near
        let nGiven = given.count
        scratch.joinTable.reset(minCapacity: nGiven)
        scratch.joinNext.removeAll(keepingCapacity: true)
        scratch.joinNext.reserveCapacity(nGiven)
        scratch.joinMap.removeAll(keepingCapacity: true)
        scratch.joinMap.reserveCapacity(nGiven)
        scratch.joinBloom.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, 64 * 8) }

        @inline(__always) func hashCell(_ cx: Int32, _ cy: Int32, _ cz: Int32) -> UInt64 {
            UInt64(UInt32(bitPattern: cx)) << 42 | UInt64(UInt32(bitPattern: cy)) << 21 | UInt64(UInt32(bitPattern: cz))
        }

        given.withUnsafeBufferPointer { gP in
            foot.withUnsafeBufferPointer { fP in
                scratch.joinBloom.withUnsafeMutableBufferPointer { bloomP in
                    let bloom = bloomP.baseAddress!
                    for i in 0..<nGiven {
                        let p = gP[i], fi = fP[i]
                        let cx = (p.x &+ 40_000) / size
                        let cy = (p.y &+ 40_000) / size
                        let cz = (p.z &+ 80_000) / size
                        var matched: Int32 = -1
                        // Same-cell fast path: check (cx, cy, cz) first before scanning 26 neighbors!
                        let hSelf = hashCell(cx, cy, cz)
                        let bitSelf = Int((hSelf &* 0x9E37_79B9_7F4A_7C15) &>> 52)
                        if (bloom[bitSelf >> 6] & (1 &<< UInt64(bitSelf & 63))) != 0, var j = scratch.joinTable.get(hSelf) {
                            while j >= 0 {
                                let ji = Int(j)
                                if isFoot[ji] == fi {
                                    let d = points[ji] &- p
                                    if d.x &* d.x &+ d.y &* d.y &+ d.z &* d.z <= nearSq {
                                        matched = j
                                        break
                                    }
                                }
                                j = scratch.joinNext[ji]
                            }
                        }
                        if matched < 0 {
                            outer: for dx: Int32 in -1...1 {
                                let nx = cx &+ dx
                                for dy: Int32 in -1...1 {
                                    let ny = cy &+ dy
                                    for dz: Int32 in -1...1 {
                                        if dx == 0 && dy == 0 && dz == 0 { continue }
                                        let h = hashCell(nx, ny, cz &+ dz)
                                        let bit = Int((h &* 0x9E37_79B9_7F4A_7C15) &>> 52)
                                        if (bloom[bit >> 6] & (1 &<< UInt64(bit & 63))) == 0 { continue }
                                        guard var j = scratch.joinTable.get(h) else { continue }
                                        while j >= 0 {
                                            let ji = Int(j)
                                            if isFoot[ji] == fi {
                                                let d = points[ji] &- p
                                                if d.x &* d.x &+ d.y &* d.y &+ d.z &* d.z <= nearSq {
                                                    matched = j
                                                    break outer
                                                }
                                            }
                                            j = scratch.joinNext[ji]
                                        }
                                    }
                                }
                            }
                        }
                        if matched >= 0 {
                            scratch.joinMap.append(matched)
                        } else {
                            let idx = Int32(points.count)
                            bloom[bitSelf >> 6] |= (1 &<< UInt64(bitSelf & 63))
                            let prev = scratch.joinTable.get(hSelf) ?? -1
                            points.append(p)
                            isFoot.append(fi)
                            scratch.joinNext.append(prev)
                            scratch.joinTable.set(hSelf, idx)
                            scratch.joinMap.append(idx)
                        }
                    }
                }
            }
        }
    }

    private mutating func group(scratch: BuildingFacesScratch) {
        let count = triangles.count
        let numPts = points.count

        scratch.cross.removeAll(keepingCapacity: true); scratch.cross.reserveCapacity(count)
        scratch.area.removeAll(keepingCapacity: true); scratch.area.reserveCapacity(count)
        scratch.longest.removeAll(keepingCapacity: true); scratch.longest.reserveCapacity(count)
        if scratch.edgeStarts.count < numPts + 1 {
            scratch.edgeStarts = [Int32](repeating: 0, count: numPts + 1)
        } else {
            scratch.edgeStarts.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, (numPts + 1) * 4) }
        }

        // Pass 1: compute triangle geometry + count edges per low vertex for O(E) counting sort.
        points.withUnsafeBufferPointer { ptsP in
            triangles.withUnsafeBufferPointer { trisP in
                scratch.edgeStarts.withUnsafeMutableBufferPointer { esP in
                    for i in 0..<count {
                        let t = trisP[i]
                        let a = SIMD3<Float>(ptsP[Int(t.x)]), b = SIMD3<Float>(ptsP[Int(t.y)]), c = SIMD3<Float>(ptsP[Int(t.z)])
                        let n = simd_cross(b - a, c - a)
                        scratch.cross.append(n)
                        scratch.area.append(simd_length(n) * 0.5)
                        scratch.longest.append(max(simd_distance(a, b), max(simd_distance(b, c), simd_distance(c, a))))
                        esP[Int(t.x < t.y ? t.x : t.y) + 1] &+= 1
                        esP[Int(t.y < t.z ? t.y : t.z) + 1] &+= 1
                        esP[Int(t.z < t.x ? t.z : t.x) + 1] &+= 1
                    }
                }
            }
        }

        // Prefix sum for counting sort buckets
        var sumEdges: Int32 = 0
        scratch.edgeStarts.withUnsafeMutableBufferPointer { esP in
            for i in 0...numPts {
                sumEdges &+= esP[i]
                esP[i] = sumEdges
            }
        }
        let totalEdges = count * 3
        if scratch.edgeFill.count < numPts { scratch.edgeFill = [Int32](repeating: 0, count: numPts) }
        scratch.edgeFill.withUnsafeMutableBufferPointer { efP in
            scratch.edgeStarts.withUnsafeBufferPointer { esP in
                if numPts > 0 { efP.baseAddress!.update(from: esP.baseAddress!, count: numPts) }
            }
        }
        if scratch.edgePacked.count < totalEdges { scratch.edgePacked = [UInt64](repeating: 0, count: totalEdges) }

        // Pass 2: scatter edges into buckets by vLo; each entry packs (vHi << 32) | triIdx
        triangles.withUnsafeBufferPointer { trisP in
            scratch.edgeFill.withUnsafeMutableBufferPointer { efP in
                scratch.edgePacked.withUnsafeMutableBufferPointer { epP in
                    @inline(__always) func putEdge(_ p: Int32, _ q: Int32, _ tri: UInt64) {
                        let lo = p < q ? Int(p) : Int(q)
                        let hi = p < q ? UInt64(UInt32(bitPattern: q)) : UInt64(UInt32(bitPattern: p))
                        let slot = Int(efP[lo])
                        efP[lo] = Int32(slot + 1)
                        epP[slot] = (hi << 32) | tri
                    }
                    for i in 0..<count {
                        let t = trisP[i], ti = UInt64(UInt32(i))
                        putEdge(t.x, t.y, ti)
                        putEdge(t.y, t.z, ti)
                        putEdge(t.z, t.x, ti)
                    }
                }
            }
        }

        // Pass 3: insertion-sort each small vertex bucket (avg ~3 edges!) and emit `beside` & `upright` in exact sorted order
        scratch.besideA.removeAll(keepingCapacity: true); scratch.besideA.reserveCapacity(count * 2)
        scratch.besideB.removeAll(keepingCapacity: true); scratch.besideB.reserveCapacity(count * 2)
        scratch.besideLong.removeAll(keepingCapacity: true); scratch.besideLong.reserveCapacity(count * 2)
        scratch.upright.removeAll(keepingCapacity: true)

        points.withUnsafeBufferPointer { ptsP in
            scratch.edgeStarts.withUnsafeBufferPointer { esP in
                scratch.edgePacked.withUnsafeMutableBufferPointer { epP in
                    for vLo in 0..<numPts {
                        let start = Int(esP[vLo]), end = Int(esP[vLo + 1])
                        guard start < end else { continue }
                        // Insertion sort within bucket
                        var i = start + 1
                        while i < end {
                            let val = epP[i]
                            var j = i - 1
                            while j >= start && epP[j] > val {
                                epP[j + 1] = epP[j]
                                j -= 1
                            }
                            epP[j + 1] = val
                            i += 1
                        }
                        let pLo = ptsP[vLo]
                        var from = start
                        while from < end {
                            let hi = epP[from] >> 32
                            var to = from + 1
                            while to < end && (epP[to] >> 32) == hi { to += 1 }
                            let vHi = Int(hi)
                            if to - from > 1 {
                                let long = simd_distance(SIMD3<Float>(pLo), SIMD3<Float>(ptsP[vHi]))
                                let lim = min(to, from + 4)
                                var a = from
                                while a < lim {
                                    let triA = Int32(truncatingIfNeeded: epP[a])
                                    var b = a + 1
                                    while b < lim {
                                        scratch.besideA.append(triA)
                                        scratch.besideB.append(Int32(truncatingIfNeeded: epP[b]))
                                        scratch.besideLong.append(long)
                                        b += 1
                                    }
                                    a += 1
                                }
                            } else {
                                let q = ptsP[vHi]
                                if abs(pLo.x - q.x) < 3 && abs(pLo.y - q.y) < 3 && abs(pLo.z - q.z) > 5 {
                                    scratch.upright.append((Int32(truncatingIfNeeded: epP[from]), pLo.x, pLo.y, min(pLo.z, q.z), max(pLo.z, q.z)))
                                }
                            }
                            from = to
                        }
                    }
                }
            }
        }

        // Build CSR adjacency graph
        let besideCount = scratch.besideA.count
        if scratch.adjStarts.count < count + 1 {
            scratch.adjStarts = [Int](repeating: 0, count: count + 1)
        } else {
            scratch.adjStarts.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, (count + 1) * MemoryLayout<Int>.stride) }
        }
        scratch.besideA.withUnsafeBufferPointer { baP in
            scratch.besideB.withUnsafeBufferPointer { bbP in
                scratch.adjStarts.withUnsafeMutableBufferPointer { asP in
                    for i in 0..<besideCount {
                        asP[Int(baP[i]) + 1] += 1
                        asP[Int(bbP[i]) + 1] += 1
                    }
                    for i in 0..<count { asP[i + 1] += asP[i] }
                }
            }
        }
        if scratch.adjFill.count < count { scratch.adjFill = [Int](repeating: 0, count: count) }
        scratch.adjFill.withUnsafeMutableBufferPointer { afP in
            scratch.adjStarts.withUnsafeBufferPointer { asP in
                afP.baseAddress!.update(from: asP.baseAddress!, count: count)
            }
        }
        if scratch.adjNext.count < besideCount * 2 { scratch.adjNext = [Int32](repeating: 0, count: besideCount * 2) }
        scratch.besideA.withUnsafeBufferPointer { baP in
            scratch.besideB.withUnsafeBufferPointer { bbP in
                scratch.adjFill.withUnsafeMutableBufferPointer { afP in
                    scratch.adjNext.withUnsafeMutableBufferPointer { anP in
                        for i in 0..<besideCount {
                            let a = Int(baP[i]), b = Int(bbP[i])
                            let pa = afP[a]; afP[a] = pa + 1; anP[pa] = Int32(b)
                            let pb = afP[b]; afP[b] = pb + 1; anP[pb] = Int32(a)
                        }
                    }
                }
            }
        }

        // Sort seeds by (area descending, index ascending) using packed UInt64 keys
        scratch.seeds.removeAll(keepingCapacity: true); scratch.seeds.reserveCapacity(count)
        scratch.area.withUnsafeBufferPointer { areaP in
            for i in 0..<count {
                // IEEE-754 non-negative float bits preserve order; invert index so descending sort breaks ties by smaller index
                let key = (UInt64(areaP[i].bitPattern) << 32) | UInt64(0xFFFF_FFFF &- UInt32(i))
                scratch.seeds.append(key)
            }
        }
        scratch.seeds.sort(by: >)

        // One face: from its largest triangle on, all beside it that look the same way. A sliver has no direction of its own.
        faces = [Int32](repeating: -1, count: count)
        scratch.sums.removeAll(keepingCapacity: true)
        scratch.areas.removeAll(keepingCapacity: true)
        scratch.long.removeAll(keepingCapacity: true)
        scratch.bfsStack.removeAll(keepingCapacity: true)

        faces.withUnsafeMutableBufferPointer { facesP in
            scratch.cross.withUnsafeBufferPointer { crossP in
                scratch.area.withUnsafeBufferPointer { areaP in
                    scratch.longest.withUnsafeBufferPointer { longP in
                        scratch.adjStarts.withUnsafeBufferPointer { asP in
                            scratch.adjNext.withUnsafeBufferPointer { anP in
                                for key in scratch.seeds {
                                    let seed = Int(0xFFFF_FFFF &- UInt32(truncatingIfNeeded: key))
                                    if facesP[seed] >= 0 { continue }
                                    let f = Int32(scratch.sums.count)
                                    var sum = crossP[seed], all = areaP[seed], far = longP[seed]
                                    var sumLen = simd_length(sum)
                                    facesP[seed] = f
                                    scratch.bfsStack.append(Int32(seed))
                                    while let popped = scratch.bfsStack.popLast() {
                                        let i = Int(popped)
                                        let st = asP[i], en = asP[i + 1]
                                        var idx = st
                                        while idx < en {
                                            let j = anP[idx]
                                            idx += 1
                                            let g = Int(j)
                                            if facesP[g] >= 0 { continue }
                                            let ag = areaP[g], lg = longP[g]
                                            let thin = ag < lg
                                            let cg = crossP[g]
                                            let d = simd_dot(sum, cg)
                                            if !thin && abs(d) < Self.same * sumLen * ag * 2 { continue }
                                            facesP[g] = f
                                            all += ag
                                            if lg > far { far = lg }
                                            if !thin {
                                                sum += d < 0 ? -cg : cg
                                                sumLen = simd_length(sum)
                                                scratch.bfsStack.append(j)
                                            }
                                        }
                                    }
                                    scratch.sums.append(sum)
                                    scratch.areas.append(all)
                                    scratch.long.append(far)
                                }
                            }
                        }
                    }
                }
            }
        }

        let n = scratch.sums.count
        normals = [SIMD3<Float>](unsafeUninitializedCapacity: n) { dst, used in
            scratch.sums.withUnsafeBufferPointer { sp in
                for i in 0..<n {
                    let v = sp[i], l = simd_length(v)
                    let u = l > 0 ? v / l : SIMD3<Float>(0, 0, 1)
                    dst[i] = u.z < 0 ? -u : u
                }
            }
            used = n
        }

        scratch.lowZ.removeAll(keepingCapacity: true); scratch.lowZ.append(contentsOf: repeatElement(Float.infinity, count: n))
        scratch.highZ.removeAll(keepingCapacity: true); scratch.highZ.append(contentsOf: repeatElement(-Float.infinity, count: n))
        points.withUnsafeBufferPointer { ptsP in
            triangles.withUnsafeBufferPointer { trisP in
                faces.withUnsafeBufferPointer { facesP in
                    scratch.lowZ.withUnsafeMutableBufferPointer { loP in
                        scratch.highZ.withUnsafeMutableBufferPointer { hiP in
                            for i in 0..<count {
                                let t = trisP[i], f = Int(facesP[i])
                                let z0 = Float(ptsP[Int(t.x)].z), z1 = Float(ptsP[Int(t.y)].z), z2 = Float(ptsP[Int(t.z)].z)
                                let lo = min(z0, min(z1, z2)), hi = max(z0, max(z1, z2))
                                if lo < loP[f] { loP[f] = lo }
                                if hi > hiP[f] { hiP[f] = hi }
                            }
                        }
                    }
                }
            }
        }

        scratch.isWall.removeAll(keepingCapacity: true); scratch.isWall.reserveCapacity(n)
        for f in 0..<n {
            scratch.isWall.append(abs(normals[f].z) < 0.25 && scratch.highZ[f] - scratch.lowZ[f] > Self.step)
        }

        // The borders between faces.
        scratch.borders.reset(minCapacity: max(16, besideCount / 2 + scratch.upright.count))
        if scratch.upright.count > 1 {
            scratch.upright.sort { ($0.x, $0.y, $0.of, $0.low) < ($1.x, $1.y, $1.of, $1.low) }
            let uCount = scratch.upright.count
            for i in 0..<uCount {
                let a = scratch.upright[i], fa = faces[Int(a.of)]
                var j = i + 1
                while j < uCount {
                    let b = scratch.upright[j]
                    if b.x > a.x + 3 { break }
                    let ov = min(a.high, b.high) - max(a.low, b.low)
                    if abs(b.y - a.y) <= 3 && ov > 0 {
                        let fb = faces[Int(b.of)]
                        if fa != fb { scratch.borders.addFloat(Self.pair(fa, fb), Float(ov)) }
                    }
                    j += 1
                }
            }
        }
        faces.withUnsafeBufferPointer { facesP in
            scratch.besideA.withUnsafeBufferPointer { baP in
                scratch.besideB.withUnsafeBufferPointer { bbP in
                    scratch.besideLong.withUnsafeBufferPointer { blP in
                        for i in 0..<besideCount {
                            let fa = facesP[Int(baP[i])], fb = facesP[Int(bbP[i])]
                            if fa != fb { scratch.borders.addFloat(Self.pair(fa, fb), blP[i]) }
                        }
                    }
                }
            }
        }

        @inline(__always) func wide(_ f: Int) -> Float { scratch.areas[f] / max(scratch.long[f], 1) }

        // Walls and roofs that look nearly the same way have one tone, wherever on the building they are.
        scratch.tones.removeAll(keepingCapacity: true)
        for f in 0..<n {
            let nf = normals[f]
            var matched = -1
            for t in scratch.tones {
                if abs(simd_dot(normals[t], nf)) > Self.alike { matched = t; break }
            }
            if matched >= 0 { normals[f] = normals[matched] }
            else if scratch.tones.count < 48 { scratch.tones.append(f) }
        }

        // What is too small to be a face of its own has the tone of the one it has the longest border with.
        scratch.givenAreas.removeAll(keepingCapacity: true); scratch.givenAreas.append(contentsOf: scratch.areas)
        scratch.isStrip.removeAll(keepingCapacity: true); scratch.isStrip.reserveCapacity(n)
        scratch.isSmall.removeAll(keepingCapacity: true); scratch.isSmall.reserveCapacity(n)
        var anySmallOrStrip = false
        for f in 0..<n {
            let w = wide(f)
            let strip = w < Self.strip.wide
            let small = scratch.areas[f] < Self.small.area || w < Self.small.wide
            scratch.isStrip.append(strip)
            scratch.isSmall.append(small)
            if strip || small { anySmallOrStrip = true }
        }

        scratch.borderList.removeAll(keepingCapacity: true)
        scratch.borderList.reserveCapacity(scratch.borders.count)
        scratch.borders.forEach { k, l in scratch.borderList.append((k, l)) }
        scratch.borderList.sort { $0.key < $1.key }

        if anySmallOrStrip && !scratch.borderList.isEmpty {
            if scratch.bestFrom.count < n {
                scratch.bestRoof = [Int8](repeating: 0, count: n)
                scratch.bestLong = [Float](repeating: 0, count: n)
                scratch.bestArea = [Float](repeating: 0, count: n)
                scratch.bestFrom = [Int32](repeating: -1, count: n)
            }
            for _ in 0..<3 {
                var hasAny = false
                for f in 0..<n where scratch.isSmall[f] || scratch.isStrip[f] { hasAny = true; break }
                if !hasAny { break }
                scratch.bestTouched.removeAll(keepingCapacity: true)

                @inline(__always) func consider(_ s: Int, _ g: Int, _ l: Float) {
                    guard scratch.areas[s] > 0 && !scratch.isSmall[g] else { return }
                    guard scratch.isSmall[s] || (scratch.isStrip[s] && scratch.givenAreas[s] * Self.strip.of < scratch.areas[g]) else { return }
                    guard !scratch.isWall[s] || scratch.isWall[g] else { return }
                    let isRoof: Int8 = (!scratch.isWall[s] && normals[g].z > 0.25) ? 1 : 0
                    let ga = scratch.areas[g]
                    if scratch.bestFrom[s] >= 0 {
                        let or = scratch.bestRoof[s]
                        if or > isRoof { return }
                        if or == isRoof {
                            let ol = scratch.bestLong[s]
                            if ol > l { return }
                            if ol == l && scratch.bestArea[s] >= ga { return }
                        }
                    } else {
                        scratch.bestTouched.append(Int32(s))
                    }
                    scratch.bestRoof[s] = isRoof
                    scratch.bestLong[s] = l
                    scratch.bestArea[s] = ga
                    scratch.bestFrom[s] = Int32(g)
                }

                for (k, l) in scratch.borderList {
                    let a = Int(k >> 32), b = Int(k & 0xffff_ffff)
                    consider(a, b, l)
                    consider(b, a, l)
                }
                if scratch.bestTouched.isEmpty { break }
                for s32 in scratch.bestTouched {
                    let s = Int(s32), from = Int(scratch.bestFrom[s])
                    scratch.bestFrom[s] = -1
                    normals[s] = normals[from]
                    scratch.isSmall[s] = false
                    scratch.areas[s] = 0
                }
            }
        }

        // (a low step that touches nothing: the tone of the building's largest roof)
        var largestRoof = -1, largestRoofArea: Float = 0
        for f in 0..<n where scratch.areas[f] > 0 && normals[f].z > 0.25 {
            if largestRoof < 0 || scratch.areas[f] > largestRoofArea {
                largestRoof = f
                largestRoofArea = scratch.areas[f]
            }
        }
        if largestRoof >= 0 {
            let rn = normals[largestRoof]
            for f in 0..<n where scratch.areas[f] > 0 && !scratch.isWall[f] && normals[f].z < 0.25 {
                normals[f] = rn
                scratch.areas[f] = 0
            }
        }

        // Bends: the light goes over from one face to the next.
        var hasSoft = false
        scratch.softHead.removeAll(keepingCapacity: true)
        scratch.softNext.removeAll(keepingCapacity: true)
        scratch.softTo.removeAll(keepingCapacity: true)

        for (k, _) in scratch.borderList {
            let a = Int(k >> 32), b = Int(k & 0xffff_ffff)
            let d = abs(simd_dot(normals[a], normals[b]))
            let across = d > Self.slight.cosine ? Self.slight.wide : Self.bend.wide
            guard d > Self.bend.cosine && d < 0.9999 && scratch.areas[a] > 0 && scratch.areas[b] > 0 && wide(a) < across && wide(b) < across else { continue }
            if !hasSoft {
                hasSoft = true
                scratch.softHead = [Int32](repeating: -1, count: n)
            }
            scratch.softTo.append(Int32(b)); scratch.softNext.append(scratch.softHead[a]); scratch.softHead[a] = Int32(scratch.softTo.count - 1)
            scratch.softTo.append(Int32(a)); scratch.softNext.append(scratch.softHead[b]); scratch.softHead[b] = Int32(scratch.softTo.count - 1)
        }
        guard hasSoft else { return }

        var touching: [Int32: [Int32]] = [:]
        @inline(__always) func addTouch(_ pt: Int32, _ f: Int32) {
            if var list = touching[pt] {
                if !list.contains(f) { list.append(f); touching[pt] = list }
            } else {
                touching[pt] = [f]
            }
        }
        for i in 0..<count {
            let f = faces[i]
            if scratch.softHead[Int(f)] >= 0 {
                let t = triangles[i]
                addTouch(t.x, f); addTouch(t.y, f); addTouch(t.z, f)
            }
        }
        for (p, all) in touching where all.count > 1 {
            for f in all {
                let own = normals[Int(f)]
                var sum = own
                var e = scratch.softHead[Int(f)]
                while e >= 0 {
                    let g = scratch.softTo[Int(e)]
                    if all.contains(g) {
                        let o = normals[Int(g)]
                        sum += simd_dot(o, own) < 0 ? -o : o
                    }
                    e = scratch.softNext[Int(e)]
                }
                bent[UInt64(UInt32(bitPattern: p)) << 32 | UInt64(UInt32(bitPattern: f))] = simd_normalize(sum)
            }
        }
    }

    /// Where a face ends: the way out of it at its points, by `of`.
    /// Each face is drawn a hair wider than it is, so that nothing shines through where houses, or parts of one, only nearly meet.
    func ways(_ list: [(corners: SIMD3<Int32>, face: Int32)]) -> [UInt64: SIMD3<Float>] {
        let scratch = BuildingFacesScratch()
        computeWaySums(list, onlyRoofs: false, indoors: nil, scratch: scratch)
        var out: [UInt64: SIMD3<Float>] = [:]
        out.reserveCapacity(scratch.waySumKeys.count)
        for i in 0..<scratch.waySumKeys.count {
            out[scratch.waySumKeys[i]] = scratch.waySumVals[i]
        }
        return out
    }

    /// Fast path for `BuildingMesh`: computes `way` bytes ONLY for non-indoors roof faces and ONLY for unique `(point, face)` keys.
    func waysRoofBytes(_ list: [(corners: SIMD3<Int32>, face: Int32)], indoors: [Bool], bent: Bool, scratch: BuildingFacesScratch) {
        let useBent = bent && !self.bent.isEmpty
        computeWaySums(list, onlyRoofs: !useBent, indoors: indoors, scratch: scratch)
        let n = scratch.waySumKeys.count
        scratch.wayByteMap.reset(minCapacity: max(16, n))
        guard n > 0 else { return }
        if !useBent {
            let nFaces = normals.count
            if scratch.wayFaceGen.count < nFaces {
                scratch.wayFaceU = [SIMD3<Float>](repeating: .zero, count: nFaces)
                scratch.wayFaceV = [SIMD3<Float>](repeating: .zero, count: nFaces)
                scratch.wayFaceGen = [UInt32](repeating: 0, count: nFaces)
                scratch.wayFaceCurGen = 1
            } else {
                scratch.wayFaceCurGen &+= 1
                if scratch.wayFaceCurGen == 0 {
                    scratch.wayFaceGen.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, $0.count * 4) }
                    scratch.wayFaceCurGen = 1
                }
            }
            let curG = scratch.wayFaceCurGen
            normals.withUnsafeBufferPointer { normP in
                scratch.waySumKeys.withUnsafeBufferPointer { kP in
                    scratch.waySumVals.withUnsafeBufferPointer { vP in
                        scratch.wayFaceU.withUnsafeMutableBufferPointer { uP in
                            scratch.wayFaceV.withUnsafeMutableBufferPointer { fvP in
                                scratch.wayFaceGen.withUnsafeMutableBufferPointer { gP in
                                    for i in 0..<n {
                                        let key = kP[i]
                                        let f = Int(key & 0xffff_ffff)
                                        if gP[f] != curG {
                                            let nn = simd_normalize((normP[f] * 127).rounded(.toNearestOrAwayFromZero))
                                            let u = simd_normalize(abs(nn.z) < 0.9 ? SIMD3(-nn.y, nn.x, 0) : SIMD3(0, -nn.z, nn.y))
                                            uP[f] = u
                                            fvP[f] = simd_cross(nn, u)
                                            gP[f] = curG
                                        }
                                        let out = vP[i]
                                        let x = simd_dot(out, uP[f]), y = simd_dot(out, fvP[f])
                                        let b: UInt8 = x * x + y * y > 0.1
                                            ? UInt8(clamping: Int((atan2(y, x) * (254.0 / (2 * .pi)) + 254.0).rounded()) % 254)
                                            : 255
                                        scratch.wayByteMap.set(key, b)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            for i in 0..<n {
                let key = scratch.waySumKeys[i]
                let pt = Int32(bitPattern: UInt32(key >> 32))
                let f = Int32(bitPattern: UInt32(key & 0xffff_ffff))
                let norm = normal(f, at: pt)
                if norm.z > 0.25 { scratch.wayByteMap.set(key, Self.way(scratch.waySumVals[i], norm)) }
            }
        }
    }

    private func computeWaySums(_ list: [(corners: SIMD3<Int32>, face: Int32)], onlyRoofs: Bool, indoors: [Bool]?, scratch: BuildingFacesScratch) {
        scratch.wayEdges.removeAll(keepingCapacity: true)
        scratch.waySumKeys.removeAll(keepingCapacity: true)
        scratch.waySumVals.removeAll(keepingCapacity: true)
        guard !list.isEmpty else { return }

        let canPack = points.count < 65_536 && normals.count < 65_536
        if canPack {
            scratch.wayEdgeMap.reset(minCapacity: list.count * 2)
            points.withUnsafeBufferPointer { ptsP in
                normals.withUnsafeBufferPointer { normP in
                    @inline(__always) func addEdge(_ a: Int32, _ b: Int32, _ c: Int32, _ f: Int32) {
                        if ptsP[Int(a)] == ptsP[Int(b)] { return }
                        let lo = a < b ? UInt64(UInt32(bitPattern: a)) : UInt64(UInt32(bitPattern: b))
                        let hi = a < b ? UInt64(UInt32(bitPattern: b)) : UInt64(UInt32(bitPattern: a))
                        let k = (lo << 32) | (hi << 16) | UInt64(UInt32(bitPattern: f))
                        let (ins, idx) = scratch.wayEdgeMap.getOrInsertVal(k, Int32(scratch.wayEdges.count))
                        if ins {
                            scratch.wayEdges.append(BuildingFacesScratch.WayEdge(a: a, b: b, c: c, face: f, times: 1))
                        } else {
                            scratch.wayEdges[Int(idx)].times &+= 1
                        }
                    }
                    if onlyRoofs, let ind = indoors {
                        ind.withUnsafeBufferPointer { indP in
                            for (t, f) in list {
                                let fi = Int(f)
                                if indP[fi] || normP[fi].z <= 0.25 { continue }
                                addEdge(t.x, t.y, t.z, f)
                                addEdge(t.y, t.z, t.x, f)
                                addEdge(t.z, t.x, t.y, f)
                            }
                        }
                    } else {
                        for (t, f) in list {
                            addEdge(t.x, t.y, t.z, f)
                            addEdge(t.y, t.z, t.x, f)
                            addEdge(t.z, t.x, t.y, f)
                        }
                    }
                }
            }
        } else {
            // Rare fallback for huge vertex counts >= 65536
            struct EdgeKey: Hashable { var pair: UInt64, face: Int32 }
            var map: [EdgeKey: Int] = [:]
            map.reserveCapacity(list.count * 2)
            for (t, f) in list {
                if onlyRoofs, let ind = indoors, ind[Int(f)] || normals[Int(f)].z <= 0.25 { continue }
                @inline(__always) func addEdge(_ a: Int32, _ b: Int32, _ c: Int32) {
                    if points[Int(a)] == points[Int(b)] { return }
                    let ek = EdgeKey(pair: Self.pair(a, b), face: f)
                    if let idx = map[ek] {
                        scratch.wayEdges[idx].times &+= 1
                    } else {
                        map[ek] = scratch.wayEdges.count
                        scratch.wayEdges.append(BuildingFacesScratch.WayEdge(a: a, b: b, c: c, face: f, times: 1))
                    }
                }
                addEdge(t.x, t.y, t.z); addEdge(t.y, t.z, t.x); addEdge(t.z, t.x, t.y)
            }
        }

        // Compute outward vector ONLY for boundary edges (`times == 1`), skipping all interior edges!
        let edgeCount = scratch.wayEdges.count
        scratch.waySumMap.reset(minCapacity: max(16, edgeCount))
        points.withUnsafeBufferPointer { ptsP in
            scratch.wayEdges.withUnsafeBufferPointer { eP in
                for i in 0..<edgeCount {
                    let s = eP[i]
                    if s.times != 1 { continue }
                    let p = SIMD3<Float>(ptsP[Int(s.a)]), d = SIMD3<Float>(ptsP[Int(s.b)]) - p, v = SIMD3<Float>(ptsP[Int(s.c)]) - p
                    let l = simd_length_squared(d)
                    let outVec: SIMD3<Float>
                    if l > 0 {
                        let away = v - d * (simd_dot(v, d) / l), long = simd_length(away)
                        outVec = long > 0.5 ? -away / long : .zero
                    } else {
                        outVec = .zero
                    }
                    let ka = Self.of(s.a, s.face)
                    let (insA, idxA) = scratch.waySumMap.getOrInsertVal(ka, Int32(scratch.waySumKeys.count))
                    if insA {
                        scratch.waySumKeys.append(ka)
                        scratch.waySumVals.append(outVec)
                    } else {
                        scratch.waySumVals[Int(idxA)] += outVec
                    }
                    let kb = Self.of(s.b, s.face)
                    let (insB, idxB) = scratch.waySumMap.getOrInsertVal(kb, Int32(scratch.waySumKeys.count))
                    if insB {
                        scratch.waySumKeys.append(kb)
                        scratch.waySumVals.append(outVec)
                    } else {
                        scratch.waySumVals[Int(idxB)] += outVec
                    }
                }
            }
        }
    }

    /// The way out as the shader wants it: in 254 steps round the direction the corner has; 255: none.
    @inline(__always) static func way(_ out: SIMD3<Float>?, _ normal: SIMD3<Float>) -> UInt8 {
        guard let out else { return 255 }
        let n = simd_normalize((normal * 127).rounded(.toNearestOrAwayFromZero))
        let u = simd_normalize(abs(n.z) < 0.9 ? SIMD3(-n.y, n.x, 0) : SIMD3(0, -n.z, n.y)), v = simd_cross(n, u), x = simd_dot(out, u), y = simd_dot(out, v)
        // (a small face has another one's direction: what lies across that is no way out)
        guard x * x + y * y > 0.1 else { return 255 }
        return UInt8(clamping: Int((atan2(y, x) / (2 * .pi) * 254 + 254).rounded()) % 254)
    }

    /// A point as a face has it.
    @inline(__always) static func of(_ point: Int32, _ face: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: point)) << 32 | UInt64(UInt32(bitPattern: face))
    }

    /// The same building with the points in one small cube made one: triangles that collapse go. - Returns: them, and each one's face
    func coarser(_ grid: Int32) -> [(corners: SIMD3<Int32>, face: Int32)] {
        let scratch = BuildingFacesScratch()
        if coarserInto(grid, scratch: scratch) {
            return (0..<triangles.count).map { (triangles[$0], faces[$0]) }
        }
        return scratch.coarserOut
    }

    /// Zero-allocation coarser pass writing directly into `scratch.coarserOut`.
    /// Returns `true` when zero points collapsed in the grid (meaning the output is identical to `triangles`/`faces`).
    @discardableResult
    func coarserInto(_ grid: Int32, scratch: BuildingFacesScratch) -> Bool {
        let nPts = points.count
        let nTris = triangles.count
        scratch.coarserHash.removeAll(keepingCapacity: true); scratch.coarserHash.reserveCapacity(nPts)
        scratch.coarserStand.reset(minCapacity: nPts)

        points.withUnsafeBufferPointer { ptsP in
            let ptsBase = ptsP.baseAddress!
            isFoot.withUnsafeBufferPointer { footP in
                for i in 0..<nPts {
                    let p = ptsBase[i]
                    let z: Int32 = footP[i] ? 0 : (p.z &+ 80_000) / grid &+ 1
                    let h = UInt64(UInt32(bitPattern: (p.x &+ 40_000) / grid)) << 42
                        | UInt64(UInt32(bitPattern: (p.y &+ 40_000) / grid)) << 21
                        | UInt64(UInt32(bitPattern: z))
                    scratch.coarserHash.append(h)
                    scratch.coarserStand.updateIfHigherZ(h, Int32(i), p.z, ptsBase)
                }
            }
        }
        if scratch.coarserStand.count == nPts { return true }

        scratch.coarserInstead.removeAll(keepingCapacity: true); scratch.coarserInstead.reserveCapacity(nPts)
        scratch.coarserSeen.reset(minCapacity: nTris)
        scratch.coarserOut.removeAll(keepingCapacity: true); scratch.coarserOut.reserveCapacity(nTris)
        scratch.coarserHash.withUnsafeBufferPointer { hP in
            for i in 0..<nPts {
                scratch.coarserInstead.append(scratch.coarserStand.get(hP[i]) ?? Int32(i))
            }
        }
        scratch.coarserInstead.withUnsafeBufferPointer { insP in
            triangles.withUnsafeBufferPointer { trisP in
                faces.withUnsafeBufferPointer { facesP in
                    for i in 0..<nTris {
                        let t = trisP[i]
                        let a = insP[Int(t.x)], b = insP[Int(t.y)], c = insP[Int(t.z)]
                        if a != b && b != c && a != c && scratch.coarserSeen.insert(Self.key(a, b, c)) {
                            scratch.coarserOut.append((SIMD3(a, b, c), facesP[i]))
                        }
                    }
                }
            }
        }
        return false
    }
}
