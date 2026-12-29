import CoreLocation
import Foundation
import simd

/// One of swisstopo's two sets of buildings (one is newer and does not cover the whole country yet), cut into equal cells.
nonisolated struct BuildingSet: Codable, Equatable, Sendable {
    /// Where its files are, with a slash at the end.
    var base: String
    var name: String
    /// Degrees.
    var west: Double, south: Double, east: Double, north: Double
    /// The level of the cells with the buildings in them: the set has 2^level of them each way.
    var level: Int

    static let root = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json"
    private static let levels = ["sb3_0": 11, "sb2_0": 9]
    /// The smallest a cell may be, degrees each way: those of a set one degree wide and high at the finer level. Of smaller ones a view would hold far too many.
    private static let leastCell = 1.0 / 2048
    /// A set lies within these, degrees: three and more round the country.
    private static let land = (west: 3.0, south: 43.0, east: 14.0, north: 51.0)

    /// Whether an address is on swisstopo's server: nothing of the sets is anywhere else.
    static func isTheirs(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "3d.geo.admin.ch"
    }

    /// What the list at `root` names: the sets and where each says more. One it says to be elsewhere than on their server is none, and is not asked for.
    static func lists(_ json: Data, at address: String = root) -> [(name: String, url: String)] {
        guard let tree = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let top = tree["root"] as? [String: Any], let from = URL(string: address) else { return [] }
        return (top["children"] as? [[String: Any]] ?? []).compactMap { child in
            guard let uri = (child["content"] as? [String: Any])?["uri"] as? String, uri.hasSuffix("/tileset.json"),
                  let url = URL(
                      string: uri,
                      relativeTo: from
                  )?.absoluteURL, isTheirs(url) else { return nil }
            return (url.deletingLastPathComponent().lastPathComponent, url.absoluteString)
        }
    }

    /// The set as its own list describes it; nil for one the app does not know.
    init?(name: String, url: String, list: Data) {
        guard let level = Self.levels[name], url.hasSuffix("tileset.json"),
              let tree = (try? JSONSerialization.jsonObject(with: list)) as? [String: Any],
              let volume = (tree["root"] as? [String: Any])?["boundingVolume"] as? [String: Any],
              let r = (volume["region"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), r.count >= 4,
              r[2] > r[0], r[3] > r[1]
        else { return nil }
        self.init(
            base: String(url.dropLast("tileset.json".count)),
            name: name,
            west: r[0] * 180 / .pi,
            south: r[1] * 180 / .pi,
            east: r[2] * 180 / .pi,
            north: r[3] * 180 / .pi,
            level: level
        )
        guard isPlausible else { return nil }
    }

    init(base: String, name: String, west: Double, south: Double, east: Double, north: Double, level: Int) {
        (self.base, self.name, self.west, self.south, self.east, self.north, self.level) = (
            base,
            name,
            west,
            south,
            east,
            north,
            level
        )
    }

    /// Whether it can be the set of its name: on swisstopo's server, its cells of the level the app knows and no smaller than `leastCell`, and all of it round the country.
    /// (Not where it was when the app was built: the older set shrinks as the newer one grows. A comparison with a number that is none is never true.)
    var isPlausible: Bool {
        guard level == Self.levels[name], base.hasSuffix("/"), let url = URL(string: base),
              Self.isTheirs(url) else { return false }
        return width >= Self.leastCell && height >= Self.leastCell && west >= Self.land.west && south >= Self.land
            .south && east <= Self.land.east && north <= Self.land.north
    }

    var count: Int { 1 << level }
    var width: Double { (east - west) / Double(count) }
    var height: Double { (north - south) / Double(count) }
    /// The 8-digit release date in `base`, e.g. 20261116.
    var day: Int { base.split(separator: "/").compactMap { $0.count == 8 ? Int($0) : nil }.last ?? 0 }

    func cell(at p: CLLocationCoordinate2D) -> BuildingCell? {
        let x = Int(((p.longitude - west) / width).rounded(.down)),
            y = Int(((p.latitude - south) / height).rounded(.down))
        return (0 ..< count).contains(x) && (0 ..< count).contains(y) ? BuildingCell(self, x, y) : nil
    }

    /// The cells within `radius` metres of a place.
    func cells(round p: CLLocationCoordinate2D, radius: Double) -> [BuildingCell] {
        var out: [BuildingCell] = []
        each(round: p, radius: radius) {
            let c = BuildingCell(self, $0, $1); if c.distance(to: p) <= radius { out.append(c) }
        }
        return out
    }

    /// The same for one who knows most of them and need not have them made: the columns and rows of the square round that circle.
    func each(round p: CLLocationCoordinate2D, radius: Double, _ found: (_ x: Int, _ y: Int) -> Void) {
        let north = radius / BuildingCell.degree, east = north / cos(p.latitude * .pi / 180), last = Double(count - 1)
        func index(_ v: Double) -> Int {
            Int(min(last, max(0, v.rounded(.down))))
        }
        guard p.longitude + east > west, p.longitude - east < self.east, p.latitude + north > south,
              p.latitude - north < self.north else { return }
        for x in index((p.longitude - east - west) / width) ... index((p.longitude + east - west) / width) {
            for y in index((p.latitude - north - south) / height) ... index((p.latitude + north - south) / height) {
                found(x, y)
            }
        }
    }

    /// The cells an area with straight edges and no dents touches, given by its corners in turn: row by row, from the area's edge to its edge.
    func cells(in corners: [CLLocationCoordinate2D]) -> [BuildingCell] {
        var out: [BuildingCell] = []
        each(in: corners) { out.append(BuildingCell(self, $0, $1)) }
        return out
    }

    /// The same, only their columns and rows.
    func each(in corners: [CLLocationCoordinate2D], _ found: (_ x: Int, _ y: Int) -> Void) {
        let n = corners.count
        guard n > 2 else { return }
        let invW = 1.0 / width, invH = 1.0 / height, w0 = west, s0 = south, last = Double(count)
        // Fast stack path for the common 4-corner frustum quadrilateral (zero heap allocation).
        var low = Double.infinity, high = -Double.infinity
        if n == 4 {
            let p0 = SIMD2((corners[0].longitude - w0) * invW, (corners[0].latitude - s0) * invH)
            let p1 = SIMD2((corners[1].longitude - w0) * invW, (corners[1].latitude - s0) * invH)
            let p2 = SIMD2((corners[2].longitude - w0) * invW, (corners[2].latitude - s0) * invH)
            let p3 = SIMD2((corners[3].longitude - w0) * invW, (corners[3].latitude - s0) * invH)
            low = min(min(p0.y, p1.y), min(p2.y, p3.y))
            high = max(max(p0.y, p1.y), max(p2.y, p3.y))
            guard high > 0, low < last else { return }
            let yStart = Int(max(0, low)), yEnd = Int(min(last - 1, high))
            @inline(__always) func edge(
                _ a: SIMD2<Double>,
                _ b: SIMD2<Double>,
                _ y0: Double,
                _ y1: Double,
                _ from: inout Double,
                _ to: inout Double
            ) {
                if a.y >= y0 && a.y <= y1 {
                    if a.x < from { from = a.x }
                    if a.x > to { to = a.x }
                }
                let dy = b.y - a.y
                if (a.y - y0) * (b.y - y0) < 0 {
                    let x = a.x + (b.x - a.x) * (y0 - a.y) / dy
                    if x < from { from = x }
                    if x > to { to = x }
                }
                if (a.y - y1) * (b.y - y1) < 0 {
                    let x = a.x + (b.x - a.x) * (y1 - a.y) / dy
                    if x < from { from = x }
                    if x > to { to = x }
                }
            }
            for y in yStart ... yEnd {
                let y0 = Double(y), y1 = Double(y + 1)
                var from = Double.infinity, to = -Double.infinity
                edge(p0, p1, y0, y1, &from, &to)
                edge(p1, p2, y0, y1, &from, &to)
                edge(p2, p3, y0, y1, &from, &to)
                edge(p3, p0, y0, y1, &from, &to)
                guard to >= 0, from < last, from <= to else { continue }
                for x in Int(max(0, from)) ... Int(min(last - 1, to)) { found(x, y) }
            }
            return
        }
        var p = [SIMD2<Double>]()
        p.reserveCapacity(n)
        for c in corners {
            let v = SIMD2((c.longitude - w0) * invW, (c.latitude - s0) * invH)
            if v.y < low { low = v.y }
            if v.y > high { high = v.y }
            p.append(v)
        }
        guard high > 0, low < last else { return }
        for y in Int(max(0, low)) ... Int(min(last - 1, high)) {
            let y0 = Double(y), y1 = Double(y + 1)
            var from = Double.infinity, to = -Double.infinity
            for i in 0 ..< n {
                let a = p[i], b = p[i + 1 < n ? i + 1 : 0]
                if a.y >= y0 && a.y <= y1 {
                    if a.x < from { from = a.x }
                    if a.x > to { to = a.x }
                }
                let dy = b.y - a.y
                if (a.y - y0) * (b.y - y0) < 0 {
                    let x = a.x + (b.x - a.x) * (y0 - a.y) / dy
                    if x < from { from = x }
                    if x > to { to = x }
                }
                if (a.y - y1) * (b.y - y1) < 0 {
                    let x = a.x + (b.x - a.x) * (y1 - a.y) / dy
                    if x < from { from = x }
                    if x > to { to = x }
                }
            }
            guard to >= 0, from < last, from <= to else { continue }
            for x in Int(max(0, from)) ... Int(min(last - 1, to)) { found(x, y) }
        }
    }
}

/// One cell of a set: a file with the buildings that stand in it, or nothing.
nonisolated struct BuildingCell: Hashable, Sendable {
    struct Key: Hashable, Sendable, Codable {
        var set: String, x: Int32, y: Int32
        var name: String { "\(set)-\(x)-\(y)" }
    }

    static let degree = 6_378_137 * Double.pi / 180
    let key: Key, level: Int
    private let base: String
    var url: String { "\(base)\(level)/\(key.x)/\(key.y).b3dm" }
    let west: Double, south: Double, east: Double, north: Double
    /// Metres.
    let size: Double

    init(_ set: BuildingSet, _ x: Int, _ y: Int) {
        key = Key(set: set.name, x: Int32(x), y: Int32(y))
        base = set.base
        level = set.level
        west = set.west + Double(x) * set.width
        east = west + set.width
        south = set.south + Double(y) * set.height
        north = south + set.height
        size = max(set.width * Self.degree * cos((south + north) / 2 * .pi / 180), set.height * Self.degree)
    }

    static func == (a: BuildingCell, b: BuildingCell) -> Bool {
        a.key == b.key
    }
    func hash(into h: inout Hasher) {
        h.combine(key)
    }

    var middle: CLLocationCoordinate2D { CLLocationCoordinate2D(
        latitude: (south + north) / 2,
        longitude: (west + east) / 2
    ) }
    /// Its place that is nearest to another: of a cell that is only partly in the picture its middle may lie outside, where nobody asks for fine land.
    func nearest(to p: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: min(north, max(south, p.latitude)),
            longitude: min(east, max(west, p.longitude))
        )
    }

    /// Metres from a place to the nearest point of the cell.
    func distance(to p: CLLocationCoordinate2D) -> Double {
        let x = max(west - p.longitude, 0, p.longitude - east) * cos(p.latitude * .pi / 180), y = max(
            south - p.latitude,
            0,
            p.latitude - north
        )
        return (x * x + y * y).squareRoot() * Self.degree
    }
}

/// Which cells the picture needs: every one that is seen, so a town has no holes and no edge.
nonisolated enum BuildingChoice {
    /// The buildings begin at this zoom.
    static let zoom = 13.7
    /// Metres from the eye there are buildings at most: beyond, a house is two points wide.
    static let reach = 7600.0
    /// Cells round the middle that are loaded although they are not seen, metres: the map may turn.
    static let round = 500.0
    /// Horizontal cell-box padding (metres) for buildings assigned to a cell whose walls extend past its border
    /// (covers buildings up to 80 m wide on a cell edge; empirical sb3_0 p95 is 36 m, zero missed on-screen cells).
    static let overhang = 40.0
    /// So far the houses of 99 cells in 100 reach (counted: 1,287 cells round 18 towns; half of them 13 m). Those are asked for after everything that is seen.
    static let farOverhang = 100.0
    /// Vertical headroom above terrain (metres) covering the tallest buildings in Switzerland (Roche Tower 2: 205 m).
    static let headroom = 220.0
    /// Rank offset applied to visible building cells beyond `BuildingPart`'s `near` (`isReady`) cutoff so near buildings
    /// and the terrain beneath them always finish ahead of distant 2.5–7.6 km silhouettes (while staying strictly ahead of `offscreenRank`).
    static let farRankOffset: Float = 2_000

    struct Limits: Sendable {
        /// `most`: asked for at once. The next ones are asked for as these come.
        var reach = BuildingChoice.reach, most = 300
        /// Little data: a town round the middle, not all the way to the horizon.
        static let lean = Limits(reach: 2500, most: 60)
    }

    /// A set's cells as a frame sees them, without a projection for each: over a few kilometres degrees are metres.
    struct Ground {
        private let corner: SIMD2<Double>, step: SIMD2<Double>, eye: SIMD2<Double>, middle: SIMD2<Double>, down: Double,
                    groundZ: Double

        /// - Parameter land: the height of the land, metres above the sea: one for all, as it only says what comes first
        init(_ s: BuildingSet, _ f: WorldFrame, land: Double) {
            let p = f.middle, d = 0.01, a = f.anchor.metres(p), b = f.anchor.metres(CLLocationCoordinate2D(
                latitude: p.latitude + d,
                longitude: p.longitude + d
            )), degree = (b - a) / d
            step = SIMD2(s.width, s.height) * degree
            corner = a + SIMD2(s.west - p.longitude, s.south - p.latitude) * degree
            let z = (land - f.shift) * max(f.rise, WorldFrame.rise(pitch: f.pitch))
            (eye, middle, down, groundZ) = (SIMD2(f.eye.x, f.eye.y), a, f.eye.z - z, z)
        }

        /// Horizontal bounds `(low, high)` of cell `(x, y)` in frame metres.
        @inline(__always) func bounds(_ x: Int, _ y: Int) -> (low: SIMD2<Double>, high: SIMD2<Double>) {
            let low = corner + step * SIMD2(Double(x), Double(y))
            return (low, low + step)
        }

        /// Metres to the nearest point of a cell: from the eye, and over the ground from the middle of the map.
        func away(_ x: Int, _ y: Int) -> (eye: Double, middle: Double) {
            let (low, high) = bounds(x, y)
            return (
                (simd_length_squared(simd_clamp(eye, low, high) - eye) + down * down).squareRoot(),
                simd_length(simd_clamp(middle, low, high) - middle)
            )
        }

        /// Cell midpoint in frame metres (east, north, groundZ).
        func midpoint(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let m = corner + step * SIMD2(Double(x) + 0.5, Double(y) + 0.5)
            return SIMD3(m.x, m.y, groundZ)
        }
    }

    /// What to ask for, the nearest and most central first: every cell that exists, whose 3D box intersects the frustum,
    /// and is not known yet; off-screen cells in `round` follow behind all visible work (`>= TileQueue.offscreenRank`).
    static func wishes(
        _ f: WorldFrame,
        _ sets: [BuildingSet],
        _ limits: Limits,
        reach: Double,
        land: Double,
        isKnown: (TileKey) -> Bool
    ) -> [TileQueue.Wish] {
        wishes(f, sets, limits, reach: reach, land: land, heights: { _, _, _, _ in (land, land) }, isKnown: isKnown)
    }

    /// Same as `wishes(...)`, using `heights` for per-cell terrain elevation bounds `[low, high]` (metres above sea level)
    /// so tilted views cull off-screen cells tightly on flat ground while keeping cliffs and valleys inside the frustum.
    static func wishes(
        _ f: WorldFrame,
        _ sets: [BuildingSet],
        _ limits: Limits,
        reach: Double,
        land: Double,
        heights: (_ west: Double, _ south: Double, _ east: Double, _ north: Double) -> (low: Double, high: Double)?,
        lookAhead: CLLocationCoordinate2D? = nil,
        maxVisible: Int? = nil,
        knownVisibleDistances: [Double] = [],
        nearRank: Float? = nil,
        isKnown: (TileKey) -> Bool
    ) -> [TileQueue.Wish] {
        wishes(
            f, sets, limits, reach: reach, land: land,
            cellHeights: { w, s, e, n in heights(w, s, e, n).map { ($0.low, $0.high, false) } },
            lookAhead: lookAhead, maxVisible: maxVisible, knownVisibleDistances: knownVisibleDistances,
            nearRank: nearRank, isKnown: isKnown
        )
    }

    /// Same as `wishes(...)`, distinguishing coarse overview terrain (`isCoarse == true`, `<= z9`) from real local terrain (`>= z10`).
    /// While a cell's height only comes from a coarse overview box, it is only wished if its lower bound is already inside the view;
    /// any remaining cells settle once real `z10+` heights arrive, preventing coarse box overshoot and warm cache misses.
    /// - Parameter isLandComing: finer land for the picture is on its way. Without it nothing will settle any more: beside the picture the land stays coarse, and a cell at its edge lies on both.
    ///   Then every cell that may be in view is asked for, those that are not sure behind everything that is seen.
    static func wishes(
        _ f: WorldFrame,
        _ sets: [BuildingSet],
        _ limits: Limits,
        reach: Double,
        land: Double,
        cellHeights: (_ west: Double, _ south: Double, _ east: Double, _ north: Double) -> (
            low: Double,
            high: Double,
            isCoarse: Bool
        )?,
        lookAhead: CLLocationCoordinate2D? = nil,
        maxVisible: Int? = nil,
        knownVisibleDistances: [Double] = [],
        nearRank: Float? = nil,
        isLandComing: Bool = true,
        isKnown: (TileKey) -> Bool
    ) -> [TileQueue.Wish] {
        guard reach > 0, f.size.width > 0, f.size.height > 0 else { return [] }
        // Project cell elevation at the settled rise for this pitch (ignoring transient 0.7 s grow-in animation `anchor.grown`)
        // so flattened hill cells never slide into the frustum during grow-in and cause warm cache misses or extra cold downloads.
        let targetRise = max(f.rise, WorldFrame.rise(pitch: f.pitch))
        @inline(__always) func up(_ h: Double) -> Double {
            (h - f.shift) * targetRise
        }
        let pad = Self.overhang, wide = isLandComing ? pad : Self.farOverhang
        let globalLowZ = up(min(150.0, land - 150.0))
        let globalHighZ = up(max(4700.0 + Self.headroom, land + Self.headroom))
        let corners = frustumHull(f, reach: reach, lowZ: globalLowZ, pad: wide)
        let index = WorldIndex.app
        let eye2 = SIMD2(f.eye.x, f.eye.y)
        let maxR2 = reach * reach
        var visibleMap: [TileKey: (away: Double, rank: Float)] = [:]
        visibleMap.reserveCapacity(min(limits.most, 512))
        var offscreenMap: [TileKey: Float] = [:]
        for s in sets {
            let day = s.day
            let ground = Ground(s, f, land: land)
            s.each(in: corners) { x, y in
                if let index, index.hasBuilding(set: s.name, day: day, x: x, y: y) == false { return }
                let key = TileKey(s.level, x, y)
                guard !isKnown(key) else { return }
                let (lo2, hi2) = ground.bounds(x, y)
                let padLo2 = lo2 - pad, padHi2 = hi2 + pad
                if simd_length_squared(simd_clamp(eye2, padLo2, padHi2) - eye2) > maxR2 { return }
                // Reject cells outside the frustum for every possible Swiss elevation before querying terrain.
                guard f.sees(
                    low: SIMD3(lo2.x - wide, lo2.y - wide, globalLowZ),
                    high: SIMD3(hi2.x + wide, hi2.y + wide, globalHighZ)
                ) else { return }

                let cWest = s.west + Double(x) * s.width
                let cSouth = s.south + Double(y) * s.height
                let (terrainLow, terrainHigh, isCoarse) = cellHeights(
                    cWest,
                    cSouth,
                    cWest + s.width,
                    cSouth + s.height
                ) ?? (land - 150.0, land, true)
                let lowZ = up(terrainLow - BuildingMesh.below)
                let highZ = up(terrainHigh + Self.headroom)
                let boxLow = SIMD3(padLo2.x, padLo2.y, lowZ)
                let boxHigh = SIMD3(padHi2.x, padHi2.y, highZ)
                var isSure = f.sees(low: boxLow, high: boxHigh)
                guard isSure || !isLandComing && f.sees(
                    low: SIMD3(lo2.x - wide, lo2.y - wide, lowZ),
                    high: SIMD3(hi2.x + wide, hi2.y + wide, highZ)
                ) else { return }
                if isSure, isCoarse {
                    // While terrain only comes from a coarse <= z10 box, require BOTH lower and upper bounds to lie in view
                    // (by frustum convexity, every real height in [terrainLow, terrainHigh] is then guaranteed visible — zero bottom- or top-edge overshoot;
                    // edge/horizon cells settle cleanly once real z11+ terrain arrives).
                    let coarseLowZ = up(terrainLow), coarseHighZ = up(terrainHigh)
                    isSure = f.sees(
                        low: SIMD3(padLo2.x, padLo2.y, coarseLowZ),
                        high: SIMD3(padHi2.x, padHi2.y, coarseLowZ)
                    )
                        && f.sees(
                            low: SIMD3(padLo2.x, padLo2.y, coarseHighZ),
                            high: SIMD3(padHi2.x, padHi2.y, coarseHighZ)
                        )
                    guard isSure || !isLandComing else { return }
                }
                let nearest = simd_distance(simd_clamp(f.eye, boxLow, boxHigh), f.eye)
                guard nearest <= reach else { return }
                guard isSure else { offscreenMap[key] = min(
                    offscreenMap[key] ?? .infinity,
                    TileQueue.offscreenRank + Float(nearest)
                ); return }

                let midZ = isCoarse ? up(terrainLow) : up((terrainLow + terrainHigh) * 0.5)
                let cl2 = simd_clamp(eye2, lo2, hi2)
                let dz = f.eye.z - midZ
                let away = (simd_length_squared(cl2 - eye2) + dz * dz).squareRoot()
                let mid = SIMD3((lo2.x + hi2.x) * 0.5, (lo2.y + hi2.y) * 0.5, midZ)
                let side: Double
                if let p = f.point(mid) {
                    let nx = abs(Double(p.x) / Double(f.size.width) * 2 - 1)
                    let ny = abs(Double(p.y) / Double(f.size.height) * 2 - 1)
                    side = min(1, max(nx, ny))
                } else { side = 1 }
                let rawRank = TileQueue.rank(away: away, side: side)
                let r = (nearRank.map { rawRank >= $0 } ?? false) ? rawRank + Self.farRankOffset : rawRank
                if let old = visibleMap[key], old.rank <= r { return }
                visibleMap[key] = (away, r)
            }
            s.each(round: f.middle, radius: round) { x, y in
                if let index, index.hasBuilding(set: s.name, day: day, x: x, y: y) == false { return }
                let key = TileKey(s.level, x, y)
                guard visibleMap[key] == nil, offscreenMap[key] == nil, !isKnown(key) else { return }
                let away = ground.away(x, y)
                if away.middle <= round,
                   away.eye <= reach { offscreenMap[key] = TileQueue.offscreenRank + Float(away.eye) }
            }
            if let ahead = lookAhead {
                s.each(round: ahead, radius: WorldPrefetch.lookAheadBuildingRadius) { x, y in
                    if let index, index.hasBuilding(set: s.name, day: day, x: x, y: y) == false { return }
                    let key = TileKey(s.level, x, y)
                    guard visibleMap[key] == nil, offscreenMap[key] == nil, !isKnown(key) else { return }
                    let away = ground.away(x, y)
                    if away.eye <= reach { offscreenMap[key] = TileQueue.offscreenRank + 10_000 + Float(away.eye) }
                }
            }
        }
        // Apply the same draw-call ceiling (`BuildingDetail.within`) before downloading so Frame 1 never overshoots into unseen far cells.
        var out: [TileQueue.Wish] = []
        out.reserveCapacity(visibleMap.count + offscreenMap.count)
        if let maxVisible, maxVisible > 0, knownVisibleDistances.count + visibleMap.count > maxVisible {
            var allAway = knownVisibleDistances
            allAway.reserveCapacity(knownVisibleDistances.count + visibleMap.count)
            for v in visibleMap.values { allAway.append(v.away) }
            allAway.sort()
            let cutoff = allAway[maxVisible - 1]
            for (k, v) in visibleMap where v.away <= cutoff { out.append(TileQueue.Wish(key: k, rank: v.rank)) }
        } else {
            for (k, v) in visibleMap { out.append(TileQueue.Wish(key: k, rank: v.rank)) }
        }
        for (k, r) in offscreenMap where visibleMap[k] == nil { out.append(TileQueue.Wish(key: k, rank: r)) }
        guard out.count > limits.most else { return out }
        out.sort { $0.rank < $1.rank }
        return Array(out.prefix(limits.most))
    }

    /// 2D horizontal convex hull guaranteed to cover every cell whose padded 3D box `[lo - pad, hi + pad] x [lowZ, +inf)`
    /// intersects the camera frustum within `reach` metres of the eye, across all pitches and Alpine elevation spans.
    private static func frustumHull(_ f: WorldFrame, reach: Double, lowZ: Double,
                                    pad: Double) -> [CLLocationCoordinate2D]
    {
        let w = Double(f.size.width), h = Double(f.size.height)
        let eye2 = SIMD2(f.eye.x, f.eye.y)
        var pts: [SIMD2<Double>] = []
        pts.reserveCapacity(65)
        pts.append(eye2)
        let steps = 16
        let down = max(0.0, f.eye.z - lowZ)
        let maxR = reach + pad
        @inline(__always) func addEdge(_ cx: Double, _ cy: Double) {
            let d = f.ray(CGPoint(x: cx * w, y: cy * h))
            let flat = SIMD2(d.x, d.y)
            let most = maxR / max(simd_length(flat), 1e-6)
            let t = d.z < 0 ? min(down / -d.z, most) : most
            pts.append(eye2 + flat * t)
        }
        // Sample all four frustum edges in sixteenths so wide landscape/iPad horizontal arcs never bow outside the chord at max reach.
        for i in 0 ..< steps {
            let u = Double(i) / Double(steps)
            addEdge(u, 0)
            addEdge(1, u)
            addEdge(1 - u, 1)
            addEdge(0, 1 - u)
        }
        let base = convexHull(pts)
        // Exact Minkowski sum with an axis-aligned square of half-width `pad + 80 m` (perimeter discretization slack).
        let margin = pad + 80.0
        var expanded: [SIMD2<Double>] = []
        expanded.reserveCapacity(base.count * 4)
        for p in base {
            expanded.append(p + SIMD2(-margin, -margin))
            expanded.append(p + SIMD2(margin, -margin))
            expanded.append(p + SIMD2(margin, margin))
            expanded.append(p + SIMD2(-margin, margin))
        }
        return convexHull(expanded).map { f.anchor.place($0) }
    }

    private static func convexHull(_ input: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let sorted = input.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        var pts: [SIMD2<Double>] = []
        pts.reserveCapacity(sorted.count)
        for p in sorted where pts.last != p { pts.append(p) }
        guard pts.count > 2 else { return pts }
        @inline(__always) func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lo: [SIMD2<Double>] = [], hi: [SIMD2<Double>] = []
        lo.reserveCapacity(pts.count)
        hi.reserveCapacity(pts.count)
        for p in pts {
            while lo.count >= 2, cross(lo[lo.count - 2], lo[lo.count - 1], p) <= 0 { lo.removeLast() }
            lo.append(p)
        }
        for p in pts.reversed() {
            while hi.count >= 2, cross(hi[hi.count - 2], hi[hi.count - 1], p) <= 0 { hi.removeLast() }
            hi.append(p)
        }
        lo.removeLast()
        hi.removeLast()
        lo.append(contentsOf: hi)
        return lo
    }

    /// The ground that is seen, up to `reach` from the eye: its corners in turn, a little wider than the screen.
    /// - Parameter low: how far below the map's plane the lowest ground is, metres: down there more of it is seen
    static func seen(_ f: WorldFrame, reach: Double, low: Double = 0) -> [CLLocationCoordinate2D] {
        let w = Double(f.size.width), h = Double(f.size.height)
        return [(-0.08, 1.04), (1.08, 1.04), (1.08, -0.02), (-0.08, -0.02)].map { x, y in
            let d = f.ray(CGPoint(x: x * w, y: y * h)), down = f.eye.z + low
            // (above the horizon, or beyond the reach: as far as that over the ground)
            let flat = SIMD2(d.x, d.y), most = reach / max(simd_length(flat), 1e-6)
            let t = d.z < 0 ? min(down / -d.z, most) : most
            return f.anchor.place(SIMD2(f.eye.x, f.eye.y) + flat * t)
        }
    }
}
