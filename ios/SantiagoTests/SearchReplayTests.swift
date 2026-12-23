// LOGIC_TEST
import XCTest
@testable import Santiago

/// The search against the web app's own: recorded answers of the engine, swisstopo and Photon for queries people typed
/// (tools/search-eval), and the rows the web made of them. The rows of the app must be the same, in the same order.
///
/// `Fixtures/search-replay.json` has a few of the cases (recorded once from the web app's tools/search-eval, December 2026); with
/// SEARCH_REPLAY=<file> another recording is run.
final class SearchReplayTests: XCTestCase {
    struct Recording: Decodable {
        /// The engine's answers as messages (base64): `GetMeta`, and `Search` by its request.
        var meta: String
        var engine: [String: String]
        /// The public services' answers, by address.
        var web: [String: JSON]
        var cases: [Case]
        /// The kinds of place and the bundled places the cases find; nil: the tiles of `map-places/`.
        var cats: [MapPlaceCategory]?
        /// The stops whose platforms are asked for; nil: those of `platforms.js`.
        var stops: [String: Stop]?

        struct Case: Decodable {
            var id: String, q: String, at: [Double], km: Double, category: String?
            var rows: [Row]
            var local: [Place]?
        }
        /// `[name, mode, [[lng, lat, sign, …], …]]`, in hundred-thousandths of a degree.
        struct Stop: Decodable {
            var name: String, mode: String, edges: [(ref: String, at: LatLon)] = []
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                name = try c.decode(String.self); mode = try c.decode(String.self)
                for e in try c.decode([[JSON]].self) {
                    guard e.count > 1, case .number(let x) = e[0], case .number(let y) = e[1] else { continue }
                    var ref = ""
                    if e.count > 2, case .string(let r) = e[2] { ref = r }
                    edges.append((ref, LatLon(lat: y / 1e5, lon: x / 1e5)))
                }
            }
        }
        struct Place: Decodable {
            var row: PlaceRow
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                row = PlaceRow(lon: try c.decode(Double.self), lat: try c.decode(Double.self), cat: try c.decode(Int.self))
                row.name = try? c.decode(String.self)
                if row.name == nil { _ = try? c.decode(Int.self) }
                if !c.isAtEnd, let d = try? c.decode([String: PlaceTileFile.Value].self) {
                    var x = MapPlaceDetails()
                    for (k, v) in d { x.set(k, v) }
                    row.details = x
                }
            }
        }
        /// `[title, subtitle, kind, origin, lng, lat]`
        struct Row: Decodable {
            var title: String, subtitle: String, kind: String, origin: String, at: LatLon
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                title = try c.decode(String.self); subtitle = try c.decode(String.self); kind = try c.decode(String.self); origin = try c.decode(String.self)
                let lon = try c.decode(Double.self)
                at = LatLon(lat: try c.decode(Double.self), lon: lon)
            }
        }
    }

    /// Any JSON, kept to be given out as it was.
    enum JSON: Codable {
        case object([String: JSON]), array([JSON]), string(String), number(Double), bool(Bool), null
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let n = try? c.decode(Double.self) { self = .number(n) }
            else if let s = try? c.decode(String.self) { self = .string(s) }
            else if let a = try? c.decode([JSON].self) { self = .array(a) }
            else { self = .object(try c.decode([String: JSON].self)) }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .object(let o): try c.encode(o)
            case .array(let a): try c.encode(a)
            case .string(let s): try c.encode(s)
            case .number(let n): if let i = Int64(exactly: n) { try c.encode(i) } else { try c.encode(n) }
            case .bool(let b): try c.encode(b)
            case .null: try c.encodeNil()
            }
        }
    }

    nonisolated final class Engine: SearchEngine, @unchecked Sendable {
        let knownMeta: Kante_V1_Meta?
        let answers: [String: String]
        init(_ r: Recording) throws {
            knownMeta = try Kante_V1_Meta(serializedBytes: Data(base64Encoded: r.meta) ?? Data())
            answers = r.engine
        }
        var isAvailable: Bool { true }
        func ready() async -> Kante_V1_Meta? { knownMeta }
        static func key(_ r: Kante_V1_SearchRequest) -> String {
            [r.q, r.hasNear ? "\(r.near.lonE7),\(r.near.latE7)" : "", r.hasLimit ? "\(r.limit)" : "", r.tags.joined(separator: ","), r.hasWithin ? "within" : "",
             r.hasRadiusM ? "\(r.radiusM)" : "", r.hasNamed ? "\(r.named)" : ""].joined(separator: "|")
        }
        func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse {
            guard let a = answers[Self.key(r)], let data = Data(base64Encoded: a) else { throw KanteError(reason: .down, message: Self.key(r)) }
            return try Kante_V1_SearchResponse(serializedBytes: data)
        }
        func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place { throw KanteError(reason: .down) }
    }

    final class Tiles: SearchTiles {
        let kinds: [MapPlaceCategory]
        var tiles: [BundledPlaces.Tile] = []
        private let index: PlaceIndex?, folder: URL?
        private var loaded: Set<String> = []
        init(kinds: [MapPlaceCategory]) { self.kinds = kinds; index = nil; folder = nil }
        init(folder: URL) throws {
            let index = try PlaceParsing.index(try Data(contentsOf: folder.appendingPathComponent("index.json")))
            (kinds, self.index, self.folder) = (index.cats, index, folder)
        }
        func load(_ box: GeoBox) async {
            guard let index, let folder else { return }
            for t in index.tiles where t.touches(box) && loaded.insert(t.key).inserted {
                if let data = try? Data(contentsOf: folder.appendingPathComponent(PlaceParsing.fileName(tile: t.key))),
                   let places = try? PlaceParsing.places(tile: t.key, data: data, index: index) { tiles.append(.init(places)) }
            }
        }
        func searchIndex() async -> BundledPlaces.Index { .init(kinds: kinds, tiles: tiles) }
    }

    nonisolated private static func webKey(_ url: URL) -> String {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return "\(url.host() ?? "")\(url.path())|" + (c?.queryItems ?? []).filter { $0.name != "lang" }.map { "\($0.name)=\($0.name == "radius" ? String(format: "%.2f", Double($0.value ?? "") ?? 0) : $0.value ?? "")" }.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }.joined(separator: "|")
    }

    /// The platforms by station and sign, as the map finds them.
    nonisolated private static func finder(_ stops: [String: Recording.Stop]) -> KanteSearch.PlatformFinder {
        @Sendable func key(_ ref: String) -> String {
            let s = ref.uppercased(), number = s.prefix { $0.isNumber }
            return number.isEmpty ? s.filter { $0.isLetter } : String(number)
        }
        let modes = ["t": "train", "m": "tram", "b": "bus", "s": "boat", "c": "cable"]
        let flat = stops.mapValues { s in KanteSearchStop(name: s.name, mode: modes[s.mode] ?? "", edges: s.edges.map { (key($0.ref), $0.ref, $0.at) }) }
        return { station, ref in
            guard let n = station.components(separatedBy: "sloid:").last.flatMap(Int.init), let s = flat[String(8500000 + n)],
                  let e = s.edges.first(where: { $0.key == key(ref) }) else { return nil }
            return .init(stop: s.name, ref: e.ref, mode: s.mode, position: e.at)
        }
    }
    nonisolated private struct KanteSearchStop: Sendable { var name: String, mode: String, edges: [(key: String, ref: String, at: LatLon)] }

    private static let folder = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()

    func testTheRowsOfTheWeb() async throws {
        StoppedClock().stop(for: self) // (every source has its say, however long it takes)
        let other = ProcessInfo.processInfo.environment["SEARCH_REPLAY"].map { URL(fileURLWithPath: $0) }
        let r = try JSONDecoder().decode(Recording.self, from: try Data(contentsOf: other ?? Self.folder.appendingPathComponent("Fixtures/search-replay.json")))
        let engine = try Engine(r), answers = try r.web.mapValues { try JSONEncoder().encode($0) }
        let web = SearchWeb { url, _ in
            guard let a = answers[Self.webKey(url)] else { throw SearchHTTP.Failure(status: 599) }
            return a
        }
        let all = r.cats == nil ? try Tiles(folder: Self.folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("map-places")) : nil
        XCTAssertFalse(r.cases.isEmpty)
        struct Pack: Decodable { var stops: [String: Recording.Stop] }
        let stops = try r.stops ?? {
            let js = try String(contentsOf: Self.folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("platforms.js"), encoding: .utf8)
            let line = try XCTUnwrap(js.split(separator: "\n").first { $0.hasPrefix("window.PLATFORM_DATA = ") })
            return try JSONDecoder().decode(Pack.self, from: Data(line.dropFirst("window.PLATFORM_DATA = ".count).reversed().drop { $0 == ";" }.reversed().map(String.init).joined().utf8)).stops
        }()
        let platforms = Self.finder(stops)
        let tiles = r.cases.map { _ in all ?? Tiles(kinds: r.cats ?? []) }
        // (eight side by side: a search waits a little for its slower sources)
        var differences: [String?] = Array(repeating: nil, count: r.cases.count)
        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            func add() {
                guard next < r.cases.count else { return }
                let i = next
                next += 1
                group.addTask { (i, await Self.difference(r.cases[i], tiles: tiles[i], engine: engine, web: web, platforms: platforms)) }
            }
            for _ in 0..<8 { add() }
            for await (i, d) in group { differences[i] = d; add() }
        }
        let wrong = differences.compactMap { $0 }
        for d in wrong.prefix(60) { XCTFail(d) }
        if other != nil { print("REPLAY \(r.cases.count - wrong.count) of \(r.cases.count) the same") }
    }

    /// The first row that is not the web's; nil when all are.
    private static func difference(_ c: Recording.Case, tiles: Tiles, engine: Engine, web: SearchWeb, platforms: @escaping KanteSearch.PlatformFinder) async -> String? {
        let at = LatLon(lat: c.at[1], lon: c.at[0]), dLat = c.km / 2.0.squareRoot() / 111.195, dLon = dLat / cos(at.lat * .pi / 180)
        if let local = c.local { tiles.tiles = [.init(local.enumerated().map { MapPlace(tile: "t", index: $0, row: $1.row, category: tiles.kinds[$1.row.cat]) })] }
        let context = SearchContext(gps: nil, center: at, view: .init(west: at.lon - dLon, south: at.lat - dLat, east: at.lon + dLon, north: at.lat + dLat))
        let session = SearchSession(env: .init(places: PlaceSearch(engine: engine, web: web, memory: AnswerMemory(), pictures: WikidataMemory()), tiles: tiles, platforms: { platforms }, context: { context }))
        session.type(c.q)
        await session.searchNow { false } // (every source)
        // (whether a place is open depends on the time)
        func plain(_ s: String) -> String { s.components(separatedBy: " · ").filter { !$0.hasPrefix("Open") && !$0.hasPrefix("Clos") && !$0.hasPrefix("Public holiday") }.joined(separator: " · ") }
        let want = c.rows.map { "\($0.title) | \(plain($0.subtitle))" }, got = session.results.map { "\($0.title) | \(plain($0.subtitle))" }
        if want == got, session.placeCategory == c.category { return nil }
        let i = zip(want, got).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(want.count, got.count)
        return "“\(c.q)” (\(c.id)), \(session.placeCategory ?? "–") / \(c.category ?? "–"), \(got.count) / \(want.count) rows, row \(i): “\(i < got.count ? got[i] : "–")” instead of “\(i < want.count ? want[i] : "–")”"
    }
}
