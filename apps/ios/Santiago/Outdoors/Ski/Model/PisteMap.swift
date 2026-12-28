import CoreLocation
import Foundation

/// A lift company's own piste map: a picture on its site with places marked on it, or only a link.
nonisolated struct PisteMap: Hashable, Sendable {
    /// A place and where it is in the picture (pixels).
    struct Mark: Hashable, Sendable { var at: SportPoint, x: Double, y: Double }
    var url: URL
    var width = 0.0
    var height = 0.0
    /// Empty: a page to open, not a picture.
    var marks: [Mark] { didSet { fit = Self.fit(marks) } }
    /// What the marks bend the picture by, worked out once for the map: `pixel` asks at every fix.
    private var fit: Fit?

    init(url: URL, width: Double = 0, height: Double = 0, marks: [Mark] = []) {
        (self.url, self.width, self.height, self.marks) = (url, width, height, marks)
        fit = Self.fit(marks)
    }

    var isPicture: Bool { !marks.isEmpty }

    /// Where a place is in the picture. A piste map is painted, not measured: the marks are kept where they are, and what is
    /// between them bends along (a thin-plate-like fit: a sum of the distances to the marks, plus a flat part).
    func pixel(_ p: SportPoint) -> CGPoint? {
        guard let fit else { return nil }
        let b = Self.basis(p, marks)
        func value(_ weights: [Double]) -> Double {
            zip(b, weights).reduce(0) { $0 + $1.0 * $1.1 }
        }
        let x = value(fit.x), y = value(fit.y)
        return x.isFinite && y.isFinite ? CGPoint(x: x, y: y) : nil
    }

    /// The weight of each mark, and of the flat part.
    private struct Fit: Hashable, Sendable { var x: [Double], y: [Double] }

    /// How far a place is from each mark, and the flat part.
    private static func basis(_ q: SportPoint, _ marks: [Mark]) -> [Double] {
        let at = marks[0].at, k = SportGeo.cosLat(at.lat), u = (q.lon - at.lon) * k, v = q.lat - at.lat
        return marks.map { hypot(u - ($0.at.lon - at.lon) * k, v - ($0.at.lat - at.lat)) } + [1, u, v]
    }

    /// nil: there are no marks, or they lie in one line.
    private static func fit(_ marks: [Mark]) -> Fit? {
        guard !marks.isEmpty else { return nil }
        let n = marks.count, N = n + 3
        var a = marks.map { basis($0.at, marks) + [$0.x, $0.y] }
        for j in n ..< N { a.append((0 ..< n).map { a[$0][j] } + [0, 0, 0, 0, 0]) }
        for c in 0 ..< N {
            var r = c
            for i in c + 1 ..< max(N, c + 1) where abs(a[i][c]) > abs(a[r][c]) { r = i }
            a.swapAt(c, r)
            guard abs(a[c][c]) > 1e-10 else { return nil }
            for i in 0 ..< N where i != c {
                let f = a[i][c] / a[c][c]
                if f == 0 { continue }
                for j in c ..< N + 2 { a[i][j] -= f * a[c][j] }
            }
        }
        return Fit(x: (0 ..< N).map { a[$0][N] / a[$0][$0] }, y: (0 ..< N).map { a[$0][N + 1] / a[$0][$0] })
    }

    /// The same, where the map shows the place: within 1.5 km of a mark, and inside the picture.
    func spot(_ p: SportPoint) -> CGPoint? {
        let k = SportGeo.cosLat(p.lat)
        guard marks.contains(where: { hypot(($0.at.lon - p.lon) * k, $0.at.lat - p.lat) <= 1500 / SportGeo.mPerDeg }),
              let c = pixel(p) else { return nil }
        return c.x >= 0 && c.x <= width && c.y >= 0 && c.y <= height ? c : nil
    }

    /// The map to show at p, of the areas there (nearest first): of the first area with a picture that shows p, the one with a mark nearest
    /// to it (the marks say where a picture is exact), else the first map of the nearest area. None where the nearest area has no map: a
    /// practice lift is not on its big neighbour's painting.
    static func pick(_ maps: [String: [PisteMap]], areas: [String],
                     at p: SportPoint) -> (area: String, map: PisteMap)?
    {
        guard let own = areas.first, let first = maps[own]?.first else { return nil }
        let k = SportGeo.cosLat(p.lat)
        func nearest(_ m: PisteMap) -> Double {
            m.marks.map { hypot(($0.at.lon - p.lon) * k, $0.at.lat - p.lat) }
                .min() ?? .infinity
        }
        for id in areas {
            let there = (maps[id] ?? []).filter { $0.isPicture && $0.spot(p) != nil }.map { (map: $0, d: nearest($0)) }
            if let best = there.min(by: { $0.d < $1.d }) { return (id, best.map) }
        }
        return (own, first)
    }

    // MARK: ski/maps.json

    static func parse(_ data: Data) throws -> [String: [PisteMap]] {
        guard data.count <= SportParsing.maxBytes else { throw SportParsing.Bad() }
        return try JSONDecoder().decode([String: Entry].self, from: data).mapValues { $0.maps.compactMap(\.map) }
            .filter { !$0.value.isEmpty }
    }

    /// One map, or several.
    private struct Entry: Decodable {
        var maps: [File]
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let list = try? c.decode([File].self) { maps = list } else { maps = [try c.decode(File.self)] }
        }
    }

    private struct File: Decodable {
        var url: String, w: Double?, h: Double?, p: [[Double]]?

        var map: PisteMap? {
            guard let url = URL(string: url), url.scheme == "https", url.host() != nil else { return nil }
            guard let p else { return PisteMap(url: url) }
            let marks = p.compactMap { q -> Mark? in
                guard q.count == 4, q.allSatisfy(\.isFinite), SportPoint(q[0], q[1]).isValid else { return nil }
                return Mark(at: SportPoint(q[0], q[1]), x: q[2], y: q[3])
            }
            guard let w, let h, w > 0, h > 0, w <= 30_000, h <= 30_000,
                  (4 ... 200).contains(marks.count) else { return PisteMap(url: url) }
            return PisteMap(url: url, width: w, height: h, marks: marks)
        }
    }
}
