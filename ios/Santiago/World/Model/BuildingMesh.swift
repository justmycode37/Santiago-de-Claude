import CoreLocation
import Foundation
import simd

/// A corner of a building as the graphics chip gets it: 8 bytes.
nonisolated struct BuildingVertex: BitwiseCopyable, Equatable, Sendable {
    /// Tenths of a metre: east and north of the cell's middle, up from its `level`.
    var x: Int16, y: Int16, z: Int16
    /// Which building of the part it is of; `foot`: it stands on the ground.
    var building: UInt16
    static let foot: UInt16 = 1 << 15
}

/// What is the same for a whole building: 16 bytes.
nonisolated struct BuildingInfo: BitwiseCopyable, Equatable, Sendable {
    /// Its foot and its highest point, metres above the cell's `level`.
    var foot: Float, top: Float
    /// The first 32 bits of its number in swisstopo's data.
    var key: UInt32
    /// 1: a station's. 2: under the land or a roof on posts, no shade at its foot. 4: left out, a landmark stands there.
    var flags: UInt32

    static let station: UInt32 = 1, floats: UInt32 = 2, hidden: UInt32 = 4
}

/// The foot of a wall: where the shade at a building's foot goes. Tenths of a metre, 12 bytes.
nonisolated struct BuildingFoot: BitwiseCopyable, Equatable, Sendable { var ax: Int16, ay: Int16, az: Int16, bx: Int16, by: Int16, bz: Int16 }

/// The buildings of one cell, ready to be drawn.
nonisolated struct BuildingMesh: Sendable {
    /// What fits 16-bit numbers together; most cells have one. All ranges are of the mesh's own arrays.
    struct Part: BitwiseCopyable, Sendable {
        var vertices = Span(), infos = Span(), edges = Span(), feet = Span()
        /// The triangles: every wall and roof; without what is smaller than about 1 m; without what is smaller than 3 m, and without sheds;
        /// and each building in its simplest form, small ones as boxes.
        var near = Span(), middle = Span(), far = Span(), block = Span()
    }
    struct Span: BitwiseCopyable, Sendable {
        var start: UInt32 = 0, count: UInt32 = 0
        var range: Range<Int> { Int(start)..<Int(start + count) }
        init() {}
        init(_ r: Range<Int>) { (start, count) = (UInt32(r.lowerBound), UInt32(r.count)) }
    }
    struct Head: BitwiseCopyable, Sendable {
        /// Metres above the sea of the height 0; the lowest and the highest point above it.
        var level: Double, low: Float, high: Float
        /// The furthest corner from the cell's middle, metres: some buildings reach out of their cell.
        var reach: SIMD2<Float>
    }

    var head: Head
    var parts: [Part] = [], vertices: [BuildingVertex] = [], indices: [UInt16] = [], edges: [UInt16] = [], infos: [BuildingInfo] = [], feet: [BuildingFoot] = []
    /// The number of each building (48 bits) and its middle, in the order of `infos`.
    var keys: [UInt64] = [], middles: [SIMD2<Float>] = []

    /// A new number makes the phone decode its tiles again.
    static let version = 2
    static let foot = 0.3
    /// Walls go on this far under the ground, metres: the land is drawn a little higher or lower than it is.
    static let below = 12.0
    private static let earth = 6_378_137.0
    private static let most = 2000

    // MARK: Made from a file

    /// - Parameter origin: the middle of the cell
    init?(_ file: BuildingFile, origin: CLLocationCoordinate2D) {
        // Every corner in metres round the cell's middle, its height above the sea.
        let frame = EarthFrame(origin), middle = file.middle
        var xyz: [SIMD3<Double>] = [], corners: [Int32] = [], owners: [Int32] = []
        for m in file.meshes {
            let base = Int32(xyz.count), t = m.matrix
            for i in stride(from: 0, to: m.mesh.positions.count, by: 3) {
                let x = Double(m.mesh.positions[i]), y = Double(m.mesh.positions[i + 1]), z = Double(m.mesh.positions[i + 2])
                // (glTF has y up: back to the earth's own axes)
                var p = frame.local(SIMD3(t[0] * x + t[4] * y + t[8] * z + t[12], -(t[2] * x + t[6] * y + t[10] * z + t[14]), t[1] * x + t[5] * y + t[9] * z + t[13]) + middle)
                p.z += (p.x * p.x + p.y * p.y) / (2 * Self.earth)
                xyz.append(p)
            }
            for c in stride(from: 0, to: m.mesh.corners.count, by: 3) {
                corners.append(m.mesh.corners[c] + base); corners.append(m.mesh.corners[c + 1] + base); corners.append(m.mesh.corners[c + 2] + base)
                owners.append(m.mesh.batches.isEmpty ? 0 : m.mesh.batches[c])
            }
        }
        // The triangles of each building together.
        let count = Int(owners.max() ?? -1) + 1
        guard count > 0, count <= 65_536, (owners.min() ?? -1) >= 0 else { return nil }
        var starts = [Int](repeating: 0, count: count + 1)
        for o in owners { starts[Int(o) + 1] += 1 }
        for i in 0..<count { starts[i + 1] += starts[i] }
        var sorted = [Int32](repeating: 0, count: owners.count), at = starts
        for (t, o) in owners.enumerated() { sorted[at[Int(o)]] = Int32(t); at[Int(o)] += 1 }

        var lowest = Double.infinity
        for c in corners { lowest = min(lowest, xyz[Int(c)].z) }
        // (some files have a building far under the land by mistake)
        lowest = max(-100, lowest)
        head = Head(level: (lowest - Self.below).rounded(.down), low: .infinity, high: -.infinity, reach: .zero)

        let grounds = Self.grounds(file.table, count, starts, sorted, corners, xyz)
        var build = Builder(level: head.level)
        for b in 0..<count where starts[b] < starts[b + 1] {
            let tris = sorted[starts[b]..<starts[b + 1]]
            guard tris.count * 3 < 60_000 else { continue }
            func known<T>(_ v: [T?]) -> T? { v.indices.contains(b) ? v[b] : nil }
            build.add(tris.map { (xyz[Int(corners[Int($0) * 3])], xyz[Int(corners[Int($0) * 3 + 1])], xyz[Int(corners[Int($0) * 3 + 2])]) },
                      key: Self.key(known(file.table.name)), stands: !Self.onPosts.contains(known(file.table.kind) ?? ""), top: known(file.table.top), ground: grounds(b), into: &self)
        }
        build.close(&self)
        guard !parts.isEmpty else { return nil }
        for v in vertices {
            head.reach = simd_max(head.reach, SIMD2(abs(Float(v.x)), abs(Float(v.y))) / 10)
            head.low = min(head.low, Float(v.z) / 10)
            head.high = max(head.high, Float(v.z) / 10)
        }
    }

    /// Roofs on posts, covered bridges: they do not reach the ground.
    private static let onPosts: Set<String> = ["Offenes Gebaeude", "Flugdach", "Verbindungsbrücke", "Verbindungsbruecke", "Bruecke gedeckt", "Brücke gedeckt"]

    /// The first 48 bits of "ID_XXXXXXXX-XXXX-…"; 0: none.
    static func key(_ name: String?) -> UInt64 {
        guard var s = name.map({ Substring($0) }) else { return 0 }
        if s.hasPrefix("ID_") { s = s.dropFirst(3) }
        if s.hasPrefix("{") { s = s.dropFirst() }
        let p = s.split(separator: "-", maxSplits: 2)
        guard p.count >= 2, p[0].count == 8, p[1].count >= 4, let a = UInt64(p[0], radix: 16), let b = UInt64(p[1].prefix(4), radix: 16) else { return 0 }
        return a << 16 | b
    }

    /// The ground at each building as the table has it: its own, or the nearest known.
    private static func grounds(_ table: BuildingFile.Table, _ count: Int, _ starts: [Int], _ sorted: [Int32], _ corners: [Int32], _ xyz: [SIMD3<Double>]) -> (Int) -> Double? {
        func middle(_ b: Int) -> SIMD2<Double>? {
            guard starts[b] < starts[b + 1] else { return nil }
            let p = xyz[Int(corners[Int(sorted[starts[b]]) * 3])]
            return SIMD2(p.x, p.y)
        }
        let known = (0..<count).compactMap { b in table.ground.indices.contains(b) ? table.ground[b].flatMap { g in middle(b).map { (at: $0, ground: g) } } : nil }
        return { b in
            if table.ground.indices.contains(b), let g = table.ground[b] { return g }
            guard let m = middle(b) else { return nil }
            return known.min { simd_length_squared($0.at - m) < simd_length_squared($1.at - m) }?.ground
        }
    }

    // MARK: On the disk

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add(value: head); w.add(parts); w.add(vertices); w.add(indices); w.add(edges); w.add(infos); w.add(feet); w.add(keys); w.add(middles)
        return try w.blob()
    }
    /// The blocks of the blob.
    enum Block: Int { case head, parts, vertices, indices, edges, infos, feet, keys, middles }
}

/// From the earth's own coordinates to metres round a place, x and y as the map has them there, z above the ellipsoid.
nonisolated struct EarthFrame: Sendable {
    private let origin: SIMD3<Double>, east: SIMD3<Double>, north: SIMD3<Double>, up: SIMD3<Double>
    private static let a = 6_378_137.0, e2 = (1 / 298.257223563) * (2 - 1 / 298.257223563)

    init(_ p: CLLocationCoordinate2D) {
        let l = p.longitude * .pi / 180, b = p.latitude * .pi / 180, s = sin(b), w = 1 - Self.e2 * s * s, n = Self.a / w.squareRoot()
        origin = SIMD3(n * cos(b) * cos(l), n * cos(b) * sin(l), n * (1 - Self.e2) * s)
        // (the map takes the earth for a ball: a metre is a little more or less of it here)
        east = SIMD3(-sin(l), cos(l), 0) * w.squareRoot()
        north = SIMD3(-s * cos(l), -s * sin(l), cos(b)) * (w * w.squareRoot() / (1 - Self.e2))
        up = SIMD3(cos(b) * cos(l), cos(b) * sin(l), s)
    }

    func local(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let d = p - origin
        return SIMD3(simd_dot(east, d), simd_dot(north, d), simd_dot(up, d))
    }
}

/// Puts the buildings of a cell together, one after the other.
private nonisolated struct Builder {
    let level: Double
    private var part = BuildingMesh.Part(), near: [UInt16] = [], middle: [UInt16] = [], far: [UInt16] = [], block: [UInt16] = [], edges: [UInt16] = [], open = false
    private var start = (vertices: 0, infos: 0, feet: 0)

    init(level: Double) { self.level = level }

    typealias Triangle = (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
    private typealias Corner = SIMD3<Int32>

    private static func whole(_ v: Double) -> Int32 { Int32(max(-32_767, min(32_767, (v * 10).rounded()))) }
    private static func key(_ c: Corner) -> UInt64 { UInt64(UInt16(bitPattern: Int16(c.x))) << 32 | UInt64(UInt16(bitPattern: Int16(c.y))) << 16 | UInt64(UInt16(bitPattern: Int16(c.z))) }

    mutating func add(_ all: [Triangle], key: UInt64, stands: Bool, top: Double?, ground: Double?, into m: inout BuildingMesh) {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for t in all { for p in [t.0, t.1, t.2] { low = simd_min(low, p); high = simd_max(high, p) } }
        // It begins above the ground where its highest point, less its own height, is above that: a roof on posts, an upper storey.
        let gap = top.flatMap { t in ground.map { t - (high.z - low.z) - $0 } } ?? 0
        let floats = gap > BuildingMesh.foot, foot = floats ? low.z - min(gap, 40) : low.z
        if (m.vertices.count - start.vertices) + all.count * 3 + 8 >= 65_536 || m.infos.count - start.infos >= 1024 { close(&m) }
        open = true

        func corner(_ p: SIMD3<Double>) -> Corner { Corner(Self.whole(p.x), Self.whole(p.y), Self.whole(p.z - level)) }
        let tris = all.map { (corner($0.0), corner($0.1), corner($0.2)) }
        let footZ = Self.whole(foot + BuildingMesh.foot - level), feet = stands && !floats ? Self.wallFeet(tris) : []
        let down = Int32(BuildingMesh.below * 10), index = UInt16(m.infos.count - start.infos), base = m.vertices.count
        m.infos.append(BuildingInfo(foot: Float(foot - level), top: Float(high.z - level), key: UInt32(truncatingIfNeeded: key >> 16), flags: floats || !stands ? BuildingInfo.floats : 0))
        m.keys.append(key)
        m.middles.append(SIMD2(Float((low.x + high.x) / 2), Float((low.y + high.y) / 2)))

        // Corners at the same place are one, faces that come twice (each wall has a back) are one.
        var places: [UInt64: UInt16] = [:], seen: Set<UInt64> = []
        places.reserveCapacity(all.count); seen.reserveCapacity(all.count)
        var own: [(UInt16, UInt16, UInt16)] = []
        func vertex(_ c: Corner) -> UInt16 {
            let k = Self.key(c)
            if let v = places[k] { return v }
            let v = UInt16(m.vertices.count - start.vertices), stands = !floats && (c.z <= footZ || feet.contains(k))
            m.vertices.append(BuildingVertex(x: Int16(c.x), y: Int16(c.y), z: Int16(max(-32_767, stands ? c.z - down : c.z)), building: index | (stands ? BuildingVertex.foot : 0)))
            places[k] = v
            return v
        }
        for t in tris {
            let a = vertex(t.0), b = vertex(t.1), c = vertex(t.2)
            guard a != b, b != c, a != c, seen.insert(Self.triple(a, b, c)).inserted else { continue }
            own.append((a, b, c))
        }
        guard !own.isEmpty else { return }
        for t in own { near.append(t.0); near.append(t.1); near.append(t.2) }
        let v = m.vertices, first = start.vertices
        func at(_ i: UInt16) -> SIMD3<Float> { let p = v[first + Int(i)]; return SIMD3(Float(p.x), Float(p.y), Float(p.z)) }
        lines(own, at, isFoot: { v[first + Int($0)].building & BuildingVertex.foot != 0 }, down: Int16(down), v, first, &m.feet)
        let size = high - low
        middle += Self.coarser(own, base - first, m.vertices.count - first, v, first, grid: 12)
        // (a shed is not seen from afar)
        if size.z > 5 || max(size.x, size.y) > 14 { far += Self.coarser(own, base - first, m.vertices.count - first, v, first, grid: 35) }

        // The simplest form: big ones by their outline, small ones as a box along their longest wall.
        let from = base - first, wide = max(size.x, size.y)
        guard wide > 6 else { return }
        let rough = Self.coarser(own, from, m.vertices.count - first, v, first, grid: 65)
        if rough.count >= 30, wide > 26 { block += rough; return }
        guard let box = Self.box(own, at) else { block += rough; return }
        let corners = box.map { p -> UInt16 in
            let c = Corner(Int32(p.x.rounded()), Int32(p.y.rounded()), Int32(p.z.rounded()))
            let i = UInt16(m.vertices.count - start.vertices), isFoot = p.w < 0.5
            m.vertices.append(BuildingVertex(x: Int16(clamping: c.x), y: Int16(clamping: c.y), z: Int16(clamping: c.z), building: index | (isFoot && !floats ? BuildingVertex.foot : 0)))
            return i
        }
        // (0…3 the foot, 4…7 the roof; nobody sees the floor)
        for i in 0..<4 { let j = (i + 1) % 4; block += [corners[i], corners[j], corners[4 + j], corners[i], corners[4 + j], corners[4 + i]] }
        block += [corners[4], corners[5], corners[6], corners[4], corners[6], corners[7]]
    }

    /// The box round a building that lies along its longest edge: four corners at its foot (w 0) and four above (w 1), tenths of a metre.
    /// Its roof is where the middle of the building's own roofs is, so that it fills as much of the sky.
    private static func box(_ own: [(UInt16, UInt16, UInt16)], _ at: (UInt16) -> SIMD3<Float>) -> [SIMD4<Float>]? {
        var along = SIMD2<Float>(1, 0), longest: Float = 0, low = Float.infinity, area: Float = 0, height: Float = 0
        for t in own {
            let (a, b, c) = (at(t.0), at(t.1), at(t.2))
            for (p, q) in [(a, b), (b, c), (c, a)] {
                let d = SIMD2(q.x - p.x, q.y - p.y), l = simd_length_squared(d)
                if abs(q.z - p.z) < 3, l > longest { (longest, along) = (l, d) }
            }
            low = min(low, a.z, b.z, c.z)
            let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
            (area, height) = (area + flat, height + flat * (a.z + b.z + c.z) / 3)
        }
        guard longest > 0, area > 0 else { return nil }
        // (the floor counts in that as well where there is one: a mean between it and the roof is put right by its share)
        let e = along / longest.squareRoot(), n = SIMD2(-e.y, e.x)
        var from = SIMD2<Float>(repeating: .infinity), to = -from, roof: Float = 0, over: Float = 0
        for t in own {
            let (a, b, c) = (at(t.0), at(t.1), at(t.2)), z = (a.z + b.z + c.z) / 3
            for p in [a, b, c] {
                let q = SIMD2(simd_dot(e, SIMD2(p.x, p.y)), simd_dot(n, SIMD2(p.x, p.y)))
                (from, to) = (simd_min(from, q), simd_max(to, q))
            }
            let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
            if z > height / area { (roof, over) = (roof + flat * z, over + flat) }
        }
        let top = over > 0 ? roof / over : height / area
        guard top - low > 5 else { return nil }
        let around = [SIMD2(from.x, from.y), SIMD2(to.x, from.y), SIMD2(to.x, to.y), SIMD2(from.x, to.y)].map { e * $0.x + n * $0.y }
        return around.map { SIMD4($0.x, $0.y, low, 0) } + around.map { SIMD4($0.x, $0.y, top, 1) }
    }

    private static func triple(_ a: UInt16, _ b: UInt16, _ c: UInt16) -> UInt64 {
        let low = min(a, b, c), high = max(a, b, c), mid = a ^ b ^ c ^ low ^ high
        return UInt64(low) << 32 | UInt64(mid) << 16 | UInt64(high)
    }

    /// The edges to draw: where two faces meet at an angle and one of them is a roof, and the corners of the walls. And the walls' feet.
    private mutating func lines(_ own: [(UInt16, UInt16, UInt16)], _ at: (UInt16) -> SIMD3<Float>, isFoot: (UInt16) -> Bool, down: Int16, _ v: [BuildingVertex], _ first: Int, _ feet: inout [BuildingFoot]) {
        struct Side { var normal: SIMD3<Float>, sharp = false, roof: Bool, wall: Bool, count = 1 }
        var sides: [UInt32: Side] = [:]
        sides.reserveCapacity(own.count * 2)
        for t in own {
            let (a, b, c) = (at(t.0), at(t.1), at(t.2)), n = simd_cross(b - a, c - a), l = simd_length(n)
            guard l > 0.5 else { continue }
            let normal = n / l, upright = abs(normal.z) < 0.25
            for (p, q) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] {
                let k = UInt32(min(p, q)) << 16 | UInt32(max(p, q))
                if var s = sides[k] {
                    if abs(simd_dot(s.normal, normal)) < 0.93 { s.sharp = true }
                    (s.roof, s.wall, s.count) = (s.roof || !upright, s.wall || upright, s.count + 1)
                    sides[k] = s
                } else { sides[k] = Side(normal: normal, roof: !upright, wall: upright) }
            }
        }
        for (k, s) in sides.sorted(by: { $0.key < $1.key }) {
            let p = UInt16(k >> 16), q = UInt16(k & 0xffff)
            if isFoot(p), isFoot(q) {
                guard s.wall else { continue }
                let a = v[first + Int(p)], b = v[first + Int(q)]
                if a.x != b.x || a.y != b.y { feet.append(BuildingFoot(ax: a.x, ay: a.y, az: a.z + down, bx: b.x, by: b.y, bz: b.z + down)) }
            } else if s.sharp || (s.count == 1 && s.roof) {
                edges.append(p); edges.append(q)
            }
        }
    }

    /// The same building with corners of one small cube made one: triangles that collapse go.
    private static func coarser(_ own: [(UInt16, UInt16, UInt16)], _ from: Int, _ to: Int, _ v: [BuildingVertex], _ first: Int, grid: Int32) -> [UInt16] {
        var stand: [UInt64: UInt16] = [:], instead = [UInt16](repeating: 0, count: to - from)
        for i in from..<to {
            let p = v[first + i]
            func cell(_ x: Int16) -> Int32 { Int32((Double(x) / Double(grid)).rounded(.down)) }
            // (a foot stays a foot)
            let k = key(Corner(cell(p.x), cell(p.y), p.building & BuildingVertex.foot != 0 ? -30_000 : cell(p.z)))
            if let s = stand[k] {
                // The highest and outermost corner stands for all: roofs keep their height.
                if v[first + Int(s)].z < p.z { stand[k] = UInt16(i) }
            } else { stand[k] = UInt16(i) }
        }
        for i in from..<to {
            let p = v[first + i]
            func cell(_ x: Int16) -> Int32 { Int32((Double(x) / Double(grid)).rounded(.down)) }
            instead[i - from] = stand[key(Corner(cell(p.x), cell(p.y), p.building & BuildingVertex.foot != 0 ? -30_000 : cell(p.z)))] ?? UInt16(i)
        }
        var out: [UInt16] = [], seen: Set<UInt64> = []
        for t in own {
            let a = instead[Int(t.0) - from], b = instead[Int(t.1) - from], c = instead[Int(t.2) - from]
            if a != b, b != c, a != c, seen.insert(triple(a, b, c)).inserted { out += [a, b, c] }
        }
        return out
    }

    mutating func close(_ m: inout BuildingMesh) {
        guard open else { return }
        part = BuildingMesh.Part()
        part.vertices = .init(start.vertices..<m.vertices.count)
        part.infos = .init(start.infos..<m.infos.count)
        part.feet = .init(start.feet..<m.feet.count)
        func put(_ list: [UInt16]) -> BuildingMesh.Span { let at = m.indices.count; m.indices += list; return .init(at..<m.indices.count) }
        (part.near, part.middle, part.far, part.block) = (put(near), put(middle), put(far), put(block))
        part.edges = .init(m.edges.count..<m.edges.count + edges.count)
        m.edges += edges
        if part.near.count > 0 { m.parts.append(part) }
        (near, middle, far, block, edges, open) = ([], [], [], [], [], false)
        start = (m.vertices.count, m.infos.count, m.feet.count)
    }

    /// The lowest corners of walls that end above the building's lowest point: on a slope the uphill side stands on the ground higher
    /// up. A corner is one when a wall of 2.5 m or more goes up from it and no roof or terrace is there.
    private static func wallFeet(_ tris: [(Corner, Corner, Corner)]) -> Set<UInt64> {
        struct Column { var low: Int32, high: Int32 }
        let over: Int32 = 25
        func column(_ c: Corner) -> UInt64 { key(Corner(c.x, c.y, 0)) }
        var columns: [UInt64: Column] = [:], flat: [Int] = [], across: [Int] = []
        columns.reserveCapacity(tris.count)
        for (i, t) in tris.enumerated() {
            let a = SIMD3<Double>(t.0), n = simd_cross(SIMD3<Double>(t.1) - a, SIMD3<Double>(t.2) - a), l = simd_length(n)
            guard l > 1e-6 else { continue }
            for c in [t.0, t.1, t.2] {
                let k = column(c)
                if let r = columns[k] { columns[k] = Column(low: min(r.low, c.z), high: max(r.high, c.z)) } else { columns[k] = Column(low: c.z, high: c.z) }
            }
            if abs(n.z) / l >= 0.2 { flat.append(i) }
            if abs(n.z) / l > 0.01 { across.append(i) }
        }
        func isFoot(_ c: Corner) -> Bool { columns[column(c)].map { $0.low == c.z && $0.high - c.z >= over } ?? false }
        /// Something of the building is over the face: it is a floor, not a terrace.
        func covered(_ i: Int) -> Bool {
            let t = tris[i], p = SIMD3<Double>(t.0) * 0.3141 + SIMD3<Double>(t.1) * 0.3359 + SIMD3<Double>(t.2) * 0.35
            return across.contains { j in
                let (a, b, c) = (SIMD3<Double>(tris[j].0), SIMD3<Double>(tris[j].1), SIMD3<Double>(tris[j].2))
                guard p.x >= min(a.x, b.x, c.x), p.x <= max(a.x, b.x, c.x), p.y >= min(a.y, b.y, c.y), p.y <= max(a.y, b.y, c.y) else { return false }
                let d = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
                guard abs(d) > 1e-9 else { return false }
                let l1 = ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / d, l2 = ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / d
                return l1 >= 0 && l2 >= 0 && l1 + l2 <= 1 && l1 * a.z + l2 * b.z + (1 - l1 - l2) * c.z > p.z + 0.5
            }
        }
        var roofed: Set<UInt64> = [], out: Set<UInt64> = []
        for i in flat {
            let t = tris[i]
            if isFoot(t.0), isFoot(t.1), isFoot(t.2), covered(i) { continue }
            for c in [t.0, t.1, t.2] { roofed.insert(key(c)) }
        }
        for t in tris { for c in [t.0, t.1, t.2] where isFoot(c) && !roofed.contains(key(c)) { out.insert(key(c)) } }
        return out
    }
}
