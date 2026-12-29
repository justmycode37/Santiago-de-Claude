import CoreLocation
import Foundation

/// swisstopo's signed hiking routes and heights (api3.geo.admin.ch): what to ask, and how to read the answers.
nonisolated enum Wanderland {
    static let layer = "ch.astra.wanderland"
    static var attribution: String { String(localized: "Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo") }
    static var ownNote: String { String(localized: "From your GPX file. Heights © swisstopo where the file has none.") }
    /// Further out, the routes in view are not listed.
    static let minZoom = 9.0
    /// The network of all signed routes, as map tiles (`MapTiles`).
    static let tilesMaxZoom = 16, tilesOpacity = 0.6, tilesAttribution = "© swisstopo, SchweizMobil"

    private static let api = URL(string: "https://api3.geo.admin.ch/rest/services")!

    // MARK: Questions

    static func inView(_ box: SportBox, width: Int, height: Int) -> URL {
        let b = [box.west, box.south, box.east, box.north].map { String(format: "%.5f", $0) }.joined(separator: ",")
        return api.appending(path: "api/MapServer/identify").appending(queryItems: items([
            ("geometry", b), ("geometryType", "esriGeometryEnvelope"), ("layers", "all:\(layer)"), ("mapExtent", b), (
                "imageDisplay",
                "\(width),\(height),96"
            ),
            ("tolerance", "0"), ("sr", "4326"), ("returnGeometry", "false"), ("limit", "50"), ("lang", "en"),
        ]))
    }

    static func search(_ text: String) -> URL {
        api.appending(path: "api/SearchServer").appending(queryItems: items([
            ("type", "featuresearch"),
            ("features", layer),
            ("searchText", text),
            ("sr", "4326"),
            ("limit", "30")
        ]))
    }

    static func route(_ featureID: String) -> URL {
        api.appending(path: "api/MapServer/\(layer)").appending(component: featureID).appending(queryItems: items([
            ("geometryFormat", "geojson"),
            ("sr", "4326"),
            ("lang", "en")
        ]))
    }

    /// The heights along a hike's outline.
    static func heights(_ hike: Hike) -> URLRequest {
        var r = URLRequest(url: api.appending(path: "profile.json"))
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let line = hike.outline.map { lv95(hike.points[$0].at) }.map { "[\($0.e),\($0.n)]" }.joined(separator: ",")
        let geometry = "{\"type\":\"LineString\",\"coordinates\":[\(line)]}"
        r
            .httpBody = Data("geom=\(geometry.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")&sr=2056&nb_points=\(HikeProfile.maxSamples)"
                .utf8)
        return r
    }

    private static func items(_ q: [(String, String)]) -> [URLQueryItem] {
        q
            .map { URLQueryItem(name: $0.0, value: $0.1) }
    }

    /// Swiss coordinates (swisstopo's approximation, within a metre).
    static func lv95(_ p: SportPoint) -> (e: Double, n: Double) {
        let f = (p.lat * 3600 - 169028.66) / 10000, l = (p.lon * 3600 - 26782.5) / 10000
        let e0 = 2600072.37 + 211455.93 * l - 10938.51 * l * f, e = e0 - 0.36 * l * f * f - 44.54 * l * l * l
        let n0 = 1200147.07 + 308807.95 * f + 3745.25 * l * l,
            n = n0 + 76.63 * f * f - 194.56 * l * l * f + 119.79 * f * f * f
        return ((e * 10).rounded() / 10, (n * 10).rounded() / 10)
    }

    // MARK: Answers

    /// "Trans Swiss Trail <b>…</b>" → a row; its id is a number and a stretch ("38.01").
    private static func row(_ id: String, _ label: String) -> HikeRow {
        let t = HikeRow.split(label.replacing(#/<[^>]*>/#, with: ""))
        return HikeRow(id: "s:" + id, name: t.name, stretch: t.stretch)
    }

    /// Each route once.
    private static func once(_ rows: [HikeRow]) -> [HikeRow] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    /// swisstopo's ids are strings in one answer and numbers in another.
    private struct FeatureID: Decodable {
        var text: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { text = s }
            else if let i = try? c.decode(Int.self) { text = String(i) }
            else { text = String(try c.decode(Double.self)) }
        }
    }

    static func rowsInView(_ data: Data) throws -> [HikeRow] {
        struct Answer: Decodable {
            struct R: Decodable { var featureId: FeatureID, attributes: A }
            struct A: Decodable { var label: String }
            var results: [R]
        }
        return once(try JSONDecoder().decode(Answer.self, from: data).results.map { row(
            $0.featureId.text,
            $0.attributes.label
        ) })
    }

    static func rowsFound(_ data: Data) throws -> [HikeRow] {
        struct Answer: Decodable {
            struct R: Decodable { var attrs: A }
            struct A: Decodable { var featureId: FeatureID, label: String }
            var results: [R]
        }
        return once(try JSONDecoder().decode(Answer.self, from: data).results.map { row(
            $0.attrs.featureId.text,
            $0.attrs.label
        ) })
    }

    static func hike(_ data: Data, featureID: String) throws -> Hike {
        struct Answer: Decodable {
            struct F: Decodable { var geometry: G, properties: P }
            struct P: Decodable { var label: String }
            struct G: Decodable {
                var lines: [[[Double]]]
                private enum Key: CodingKey { case type, coordinates }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: Key.self)
                    lines = try c.decode(String.self, forKey: .type) == "LineString" ? [c.decode(
                        [[Double]].self,
                        forKey: .coordinates
                    )] : c.decode([[[Double]]].self, forKey: .coordinates)
                }
            }
            var feature: F
        }
        let f = try JSONDecoder().decode(Answer.self, from: data).feature
        let line = Hike
            .join(f.geometry.lines.map { $0.compactMap { $0.count >= 2 && SportPoint($0[0], $0[1]).isValid ? SportPoint(
                $0[0],
                $0[1]
            ) : nil } })
        guard line.count > 1 else { throw SportParsing.Bad() }
        let r = row(featureID, f.properties.label)
        return Hike(id: r.id, name: r.name, stretch: r.stretch, points: line.map { HikePoint($0.lon, $0.lat) })
    }

    /// The heights, each with its share of the way.
    static func heights(_ data: Data) throws -> [(share: Double, height: Double)] {
        struct P: Decodable {
            struct A: Decodable { var COMB: Double?, DTM2: Double?, DTM25: Double? }
            var alts: A, dist: Double?
        }
        let points = try JSONDecoder().decode([P].self, from: data), all = points.last?.dist ?? 0
        return points.enumerated().compactMap { i, p in
            guard let h = HikePoint.height(p.alts.COMB ?? p.alts.DTM2 ?? p.alts.DTM25) else { return nil }
            let share = all > 0 ? (p.dist ?? 0) / all : Double(i) / Double(max(1, points.count - 1))
            return (min(1, max(0, share)), h)
        }
    }
}
