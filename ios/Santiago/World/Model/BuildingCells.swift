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

    /// What the list at `root` names: the sets and where each says more.
    static func lists(_ json: Data, at address: String = root) -> [(name: String, url: String)] {
        guard let tree = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any], let top = tree["root"] as? [String: Any], let from = URL(string: address) else { return [] }
        return (top["children"] as? [[String: Any]] ?? []).compactMap { child in
            guard let uri = (child["content"] as? [String: Any])?["uri"] as? String, uri.hasSuffix("/tileset.json"), let url = URL(string: uri, relativeTo: from) else { return nil }
            return (url.deletingLastPathComponent().lastPathComponent, url.absoluteString)
        }
    }

    /// The set as its own list describes it; nil for one the app does not know.
    init?(name: String, url: String, list: Data) {
        guard let level = Self.levels[name], url.hasSuffix("tileset.json"), let tree = (try? JSONSerialization.jsonObject(with: list)) as? [String: Any],
              let volume = (tree["root"] as? [String: Any])?["boundingVolume"] as? [String: Any],
              let r = (volume["region"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), r.count >= 4, r[2] > r[0], r[3] > r[1]
        else { return nil }
        self.init(base: String(url.dropLast("tileset.json".count)), name: name, west: r[0] * 180 / .pi, south: r[1] * 180 / .pi, east: r[2] * 180 / .pi, north: r[3] * 180 / .pi, level: level)
    }

    init(base: String, name: String, west: Double, south: Double, east: Double, north: Double, level: Int) {
        (self.base, self.name, self.west, self.south, self.east, self.north, self.level) = (base, name, west, south, east, north, level)
    }

    var count: Int { 1 << level }
    var width: Double { (east - west) / Double(count) }
    var height: Double { (north - south) / Double(count) }

    func cell(at p: CLLocationCoordinate2D) -> BuildingCell? {
        let x = Int(((p.longitude - west) / width).rounded(.down)), y = Int(((p.latitude - south) / height).rounded(.down))
        return (0..<count).contains(x) && (0..<count).contains(y) ? BuildingCell(self, x, y) : nil
    }

    /// The cells within `radius` metres of a place.
    func cells(round p: CLLocationCoordinate2D, radius: Double) -> [BuildingCell] {
        let north = radius / BuildingCell.degree, east = north / cos(p.latitude * .pi / 180), last = Double(count - 1)
        func index(_ v: Double) -> Int { Int(min(last, max(0, v.rounded(.down)))) }
        guard p.longitude + east > west, p.longitude - east < self.east, p.latitude + north > south, p.latitude - north < self.north else { return [] }
        var out: [BuildingCell] = []
        for x in index((p.longitude - east - west) / width)...index((p.longitude + east - west) / width) {
            for y in index((p.latitude - north - south) / height)...index((p.latitude + north - south) / height) {
                let c = BuildingCell(self, x, y)
                if c.distance(to: p) <= radius { out.append(c) }
            }
        }
        return out
    }
}

/// One cell of a set: a file with the buildings that stand in it, or nothing.
nonisolated struct BuildingCell: Hashable, Sendable {
    struct Key: Hashable, Sendable, Codable {
        var set: String, x: Int32, y: Int32
        var name: String { "\(set)-\(x)-\(y)" }
    }

    static let degree = 6_378_137 * Double.pi / 180
    let key: Key, url: String, level: Int
    let west: Double, south: Double, east: Double, north: Double
    /// Metres.
    let size: Double

    init(_ set: BuildingSet, _ x: Int, _ y: Int) {
        key = Key(set: set.name, x: Int32(x), y: Int32(y))
        url = "\(set.base)\(set.level)/\(x)/\(y).b3dm"
        level = set.level
        west = set.west + Double(x) * set.width
        east = west + set.width
        south = set.south + Double(y) * set.height
        north = south + set.height
        size = max(set.width * Self.degree * cos((south + north) / 2 * .pi / 180), set.height * Self.degree)
    }

    static func == (a: BuildingCell, b: BuildingCell) -> Bool { a.key == b.key }
    func hash(into h: inout Hasher) { h.combine(key) }

    var middle: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2) }

    /// Metres from a place to the nearest point of the cell.
    func distance(to p: CLLocationCoordinate2D) -> Double {
        let x = max(west - p.longitude, 0, p.longitude - east) * cos(p.latitude * .pi / 180), y = max(south - p.latitude, 0, p.latitude - north)
        return (x * x + y * y).squareRoot() * Self.degree
    }
}

/// Which cells the picture needs.
nonisolated enum BuildingChoice {
    /// The buildings begin half a level before this zoom, and stand once the map tilts by `risen` degrees.
    static let zoom = 15.0, flat = 3.0, risen = 16.0

    static func ramp(_ v: Double, _ from: Double, _ to: Double) -> Double { min(1, max(0, (v - from) / (to - from))) }
    static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// How far the buildings stand up with this camera, 0…1.
    static func lift(pitch: Double, zoom z: Double) -> Double { ramp(pitch, flat, risen) * ramp(z, zoom - 0.5, zoom + 0.5) }

    /// How far round the middle of the map there are buildings, metres.
    static func radius(zoom z: Double, lean: Bool) -> Double { lean ? 300 : min(1700, max(450, 1300 * pow(2, 16 - z))) }

    /// How much of its height a cell has at the edge of that: it goes down into the ground there.
    static func edge(_ distance: Double, radius: Double) -> Double { 1 - ramp(distance, radius * 0.85, radius * 1.1) }

    struct Limits: Sendable {
        /// The smallest a cell may look, points, and the most cells.
        var smallest = 30.0, most = 140
        static let lean = Limits(smallest: 30, most: 12)
    }

    struct Picked: Sendable { var cell: BuildingCell, away: Double }

    /// The cells to show of `cells`, nearest to the camera first.
    /// - Parameter height: the land in a cell, metres above the sea
    static func pick(_ cells: [BuildingCell], in frame: WorldFrame, limits: Limits, lean: Bool = false, height: (BuildingCell) -> Double) -> [Picked] {
        var out: [(rank: Double, picked: Picked)] = []
        for c in cells {
            let low = frame.anchor.metres(CLLocationCoordinate2D(latitude: c.south, longitude: c.west))
            let high = frame.anchor.metres(CLLocationCoordinate2D(latitude: c.north, longitude: c.east))
            let near = simd_clamp(SIMD2(frame.eye.x, frame.eye.y), low, high), ground = frame.up(height(c))
            let away = simd_length(SIMD3(near.x, near.y, ground) - frame.eye)
            guard c.size * frame.focal / max(1, away) >= limits.smallest else { continue }
            guard frame.sees(low: SIMD3(low.x - 20, low.y - 20, ground - 40), high: SIMD3(high.x + 20, high.y + 20, ground + 80)) else { continue }
            out.append((lean ? c.distance(to: frame.middle) : away, Picked(cell: c, away: away)))
        }
        return out.sorted { $0.rank < $1.rank }.prefix(limits.most).map(\.picked)
    }
}

/// The cells there is nothing in (the service says so with an error), and those another set has the buildings of.
nonisolated struct EmptyCells: Codable, Sendable {
    private(set) var keys: Set<BuildingCell.Key> = []
    private var order: [BuildingCell.Key] = []
    var limit = 20_000

    init() {}
    func contains(_ k: BuildingCell.Key) -> Bool { keys.contains(k) }
    /// - Returns: whether it is new
    mutating func insert(_ k: BuildingCell.Key) -> Bool {
        guard keys.insert(k).inserted else { return false }
        order.append(k)
        if order.count > limit {
            order.prefix(limit / 10).forEach { keys.remove($0) }
            order.removeFirst(limit / 10)
        }
        return true
    }
}
