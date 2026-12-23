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
    /// 8: a roof without walls, drawn as a thin sheet one sees a little through.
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
    var parts: [Part] = [], vertices: [BuildingVertex] = [], indices: [UInt16] = [], infos: [BuildingInfo] = []
    /// The number of each building (48 bits) and its middle, in the order of `infos`.
    var keys: [UInt64] = [], middles: [SIMD2<Float>] = []

    /// A new number makes the phone decode its tiles again.
    static let version = 13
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
    init?(_ file: BuildingFile, origin: CLLocationCoordinate2D) throws {
        // Every corner in metres round the cell's middle, its height above the sea.
        let frame = EarthFrame(origin), middle = file.middle
        var xyz: [SIMD3<Double>] = [], corners: [Int32] = [], owners: [Int32] = []
        for m in file.meshes {
            let base = Int32(xyz.count), t = m.matrix
            for i in stride(from: 0, to: m.mesh.positions.count, by: 3) {
                let x = Double(m.mesh.positions[i]), y = Double(m.mesh.positions[i + 1]), z = Double(m.mesh.positions[i + 2])
                // (glTF has y up: back to the earth's own axes)
                var p = frame.local(SIMD3(t[0] * x + t[4] * y + t[8] * z + t[12], -(t[2] * x + t[6] * y + t[10] * z + t[14]), t[1] * x + t[5] * y + t[9] * z + t[13]) + middle)
                guard abs(p.x) < Self.furthest, abs(p.y) < Self.furthest, abs(p.z) < Self.furthest else { throw BuildingFile.Failure.damaged }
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
        func triangle(_ t: Int32) -> Builder.Triangle { (xyz[Int(corners[Int(t) * 3])], xyz[Int(corners[Int(t) * 3 + 1])], xyz[Int(corners[Int(t) * 3 + 2])]) }
        let roofs = BuildingRoofs(sorted.map(triangle))
        for b in 0..<count where starts[b] < starts[b + 1] {
            let tris = sorted[starts[b]..<starts[b + 1]]
            func known<T>(_ v: [T?]) -> T? { v.indices.contains(b) ? v[b] : nil }
            // (one that is too large to be looked at closely is a block)
            build.add(tris.map(triangle), under: tris.count * 3 < 60_000 ? roofs : nil, key: Self.key(known(file.table.name)), stands: !Self.onPosts.contains(known(file.table.kind) ?? ""), isCanopy: Self.canopies.contains(known(file.table.kind) ?? ""), top: known(file.table.top), ground: grounds(b), into: &self)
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
    private static let canopies: Set<String> = ["Offenes Gebaeude", "Flugdach"]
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
    private var near: [UInt16] = [], middle: [UInt16] = [], far: [UInt16] = [], block: [UInt16] = [], open = false
    private var start = (vertices: 0, infos: 0)

    init(level: Double) { self.level = level }

    typealias Triangle = (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
    private typealias Corner = SIMD3<Int32>

    private static func whole(_ v: Double) -> Int32 { Int32(max(-32_767, min(32_767, (v * 10).rounded()))) }
    private static func key(_ c: Corner) -> UInt64 { UInt64(UInt16(bitPattern: Int16(c.x))) << 32 | UInt64(UInt16(bitPattern: Int16(c.y))) << 16 | UInt64(UInt16(bitPattern: Int16(c.z))) }

    /// The corners of one building: one for each place and each direction a face looks from there.
    private struct Corners {
        private(set) var building: UInt16
        let down: Int32
        private(set) var list: [BuildingVertex] = []
        private var there: [SIMD4<Int32>: UInt32] = [:]

        init(_ building: UInt16, down: Int32) { (self.building, self.down) = (building, down) }

        mutating func at(_ p: SIMD3<Int32>, isFoot: Bool, _ normal: SIMD3<Float>, way: UInt8 = 255) -> UInt32 {
            let n = SIMD3<Int32>((normal * 127).rounded(.toNearestOrAwayFromZero))
            let k = SIMD4(p.x, p.y, p.z * 2 + (isFoot ? 1 : 0), Int32(bitPattern: UInt32(way) << 24 | UInt32(n.x + 128) << 16 | UInt32(n.y + 128) << 8 | UInt32(n.z + 128)))
            if let v = there[k] { return v }
            let v = UInt32(list.count)
            list.append(BuildingVertex(x: Int16(clamping: p.x), y: Int16(clamping: p.y), z: Int16(clamping: isFoot ? p.z - down : p.z), building: building | (isFoot ? BuildingVertex.foot : 0),
                                       nx: Int8(clamping: n.x), ny: Int8(clamping: n.y), nz: Int8(clamping: n.z), way: way))
            there[k] = v
            return v
        }

        /// It is another one of its part.
        mutating func renumber(_ n: UInt16) {
            building = n
            for i in list.indices { list[i].building = list[i].building & BuildingVertex.foot | n }
        }
    }

    /// - Parameter roofs: nil: only the box round it
    mutating func add(_ given: [Triangle], under roofs: BuildingRoofs?, key: UInt64, stands: Bool, isCanopy: Bool, top: Double?, ground: Double?, into m: inout BuildingMesh) {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for t in given { for p in [t.0, t.1, t.2] { low = simd_min(low, p); high = simd_max(high, p) } }
        // It begins above the ground where its highest point, less its own height, is above that: a roof on posts, an upper storey.
        let gap = top.flatMap { t in ground.map { t - (high.z - low.z) - $0 } } ?? 0
        let floats = gap > BuildingMesh.foot, foot = floats ? low.z - min(gap, 40) : low.z

        func corner(_ p: SIMD3<Double>) -> Corner { Corner(Self.whole(p.x), Self.whole(p.y), Self.whole(p.z - level)) }
        let tris = given.map { (corner($0.0), corner($0.1), corner($0.2)) }
        let info = BuildingInfo(foot: Float(foot - level), top: Float(high.z - level), key: UInt32(truncatingIfNeeded: key >> 16), flags: (floats || !stands ? BuildingInfo.floats : 0) | (isCanopy ? BuildingInfo.canopy : 0))
        let middle = SIMD2(Float((low.x + high.x) / 2), Float((low.y + high.y) / 2))
        guard let roofs else { boxed(tris, info, key, middle, into: &m); return }
        let footZ = Self.whole(foot + BuildingMesh.foot - level), feet = stands && !floats ? Self.wallFeet(tris) : []

        // Corners at the same place are one.
        var places: [UInt64: Int32] = [:], points: [Corner] = [], isFoot: [Bool] = []
        places.reserveCapacity(given.count)
        func point(_ c: Corner) -> Int32 {
            let k = Self.key(c)
            if let v = places[k] { return v }
            let v = Int32(points.count)
            points.append(c)
            isFoot.append(!floats && (c.z <= footZ || feet.contains(k)))
            places[k] = v
            return v
        }
        // Walls that nobody can see go, and those of which one sees a part stand back a little.
        let sights = given.map { roofs.sight($0.0, $0.1, $0.2) }
        let list = zip(tris, sights).filter { $0.1 != .hidden }.map { SIMD3(point($0.0.0), point($0.0.1), point($0.0.2)) }
        let own = BuildingFaces(points, isFoot: isFoot, list)
        guard !own.triangles.isEmpty else { return }
        var indoors = [Bool](repeating: false, count: own.normals.count)
        if sights.contains(.partly) {
            var areas = [SIMD2<Float>](repeating: .zero, count: own.normals.count)
            func back(_ i: Int32) -> SIMD3<Double> { SIMD3<Double>(own.points[Int(i)]) / 10 + SIMD3(0, 0, level) }
            for (t, f) in zip(own.triangles, own.faces) {
                let a = simd_length(simd_cross(own.at(t.y) - own.at(t.x), own.at(t.z) - own.at(t.x)))
                areas[Int(f)] += SIMD2(roofs.sight(back(t.x), back(t.y), back(t.z)) == .open ? 0 : a, a)
            }
            indoors = areas.map { $0.x > 0.3 * $0.y }
        }

        if m.infos.count - start.infos >= 1024 { close(&m) }
        var corners = Corners(UInt16(m.infos.count - start.infos), down: Int32(BuildingMesh.below * 10)), levels = [[UInt32]](repeating: [], count: 4)
        func put(_ l: Int, _ list: [(corners: SIMD3<Int32>, face: Int32)], bent: Bool = false) {
            let ways = own.ways(list)
            for (t, f) in list {
                for p in [t.x, t.y, t.z] {
                    let n = bent ? own.normal(f, at: p) : own.normals[Int(f)]
                    // (walls are not widened: they would come through the roof)
                    let way = indoors[Int(f)] ? BuildingVertex.indoors : n.z > 0.25 ? BuildingFaces.way(ways[BuildingFaces.of(p, f)], n) : 255
                    levels[l].append(corners.at(own.points[Int(p)], isFoot: own.isFoot[Int(p)], n, way: way))
                }
            }
        }
        let all = zip(own.triangles, own.faces).map { (corners: $0, face: $1) }
        put(0, all, bent: true)
        guard corners.list.count <= 65_535 else { boxed(tris, info, key, middle, into: &m); return }
        let size = high - low, wide = max(size.x, size.y)
        put(1, own.coarser(12))
        // (a shed is not seen from afar)
        if size.z > 5 || wide > 14 { put(2, own.coarser(35)) }
        // The simplest form: big ones by their outline, small ones as a box along their longest wall.
        if wide > 6 {
            let rough = own.coarser(65)
            if !isCanopy, rough.count < 10 || wide <= 26, let box = Self.box(own.triangles.map { (own.at($0.x), own.at($0.y), own.at($0.z)) }) {
                levels[3] = Self.sides(box, &corners, stands: !floats)
            } else {
                put(3, rough)
            }
        }
        // (a palace that would need too many numbers is drawn as it is from afar too)
        if corners.list.count > 65_535 {
            corners = Corners(corners.building, down: corners.down)
            levels = [[], [], [], []]
            put(0, all, bent: true)
            for l in 1...3 { levels[l] = levels[0] }
        }

        close(corners, levels, info, key, middle, into: &m)
    }

    /// A building of too many corners: only the box round it, from near as well.
    private mutating func boxed(_ tris: [(Corner, Corner, Corner)], _ info: BuildingInfo, _ key: UInt64, _ middle: SIMD2<Float>, into m: inout BuildingMesh) {
        guard let box = Self.box(tris.map { (SIMD3<Float>($0.0), SIMD3<Float>($0.1), SIMD3<Float>($0.2)) }) else { return }
        if m.infos.count - start.infos >= 1024 { close(&m) }
        var corners = Corners(UInt16(m.infos.count - start.infos), down: Int32(BuildingMesh.below * 10))
        let sides = Self.sides(box, &corners, stands: info.flags & BuildingInfo.floats == 0)
        close(corners, [sides, sides, sides, sides], info, key, middle, into: &m)
    }

    /// The building is whole: it joins the others of its part, or begins a new one.
    private mutating func close(_ given: Corners, _ levels: [[UInt32]], _ info: BuildingInfo, _ key: UInt64, _ middle: SIMD2<Float>, into m: inout BuildingMesh) {
        var corners = given
        if m.vertices.count - start.vertices + corners.list.count > 65_535 {
            close(&m)
            corners.renumber(0)
        }
        open = true
        m.infos.append(info)
        m.keys.append(key)
        m.middles.append(middle)
        let base = UInt32(m.vertices.count - start.vertices)
        m.vertices += corners.list
        near += levels[0].map { UInt16($0 + base) }
        self.middle += levels[1].map { UInt16($0 + base) }
        far += levels[2].map { UInt16($0 + base) }
        block += levels[3].map { UInt16($0 + base) }
    }

    /// The box round a building that lies along its longest edge: four corners at its foot and four above, tenths of a metre.
    /// Its roof is where the middle of the building's own roofs is, so that it fills as much of the sky.
    private static func box(_ tris: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) -> [SIMD3<Float>]? {
        var along = SIMD2<Float>(1, 0), longest: Float = 0, low = Float.infinity, area: Float = 0, height: Float = 0
        for (a, b, c) in tris {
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
        for (a, b, c) in tris {
            let z = (a.z + b.z + c.z) / 3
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
        return around.map { SIMD3($0.x, $0.y, low) } + around.map { SIMD3($0.x, $0.y, top) }
    }

    /// The box's walls and roof (0…3 the foot, 4…7 the roof; nobody sees the floor).
    private static func sides(_ box: [SIMD3<Float>], _ corners: inout Corners, stands: Bool) -> [UInt32] {
        var out: [UInt32] = []
        func side(_ i: [Int], _ n: SIMD3<Float>) {
            let c = i.map { corners.at(Corner(Int32(box[$0].x.rounded()), Int32(box[$0].y.rounded()), Int32(box[$0].z.rounded())), isFoot: $0 < 4 && stands, n) }
            out += [c[0], c[1], c[2], c[0], c[2], c[3]]
        }
        for i in 0..<4 {
            let j = (i + 1) % 4, d = box[j] - box[i], l = max(simd_length(SIMD2(d.x, d.y)), 1)
            side([i, j, 4 + j, 4 + i], SIMD3(d.y / l, -d.x / l, 0))
        }
        side([4, 5, 6, 7], SIMD3(0, 0, 1))
        return out
    }

    mutating func close(_ m: inout BuildingMesh) {
        guard open else { return }
        var part = BuildingMesh.Part()
        part.vertices = .init(start.vertices..<m.vertices.count)
        part.infos = .init(start.infos..<m.infos.count)
        func put(_ list: [UInt16]) -> BuildingMesh.Span { let at = m.indices.count; m.indices += list; return .init(at..<m.indices.count) }
        (part.near, part.middle, part.far, part.block) = (put(near), put(middle), put(far), put(block))
        if part.near.count > 0 { m.parts.append(part) }
        (near, middle, far, block, open) = ([], [], [], [], false)
        start = (m.vertices.count, m.infos.count)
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
