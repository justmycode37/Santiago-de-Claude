// LOGIC_TEST
import XCTest
@testable import Santiago

/// Replay the web recording with its local engine messages and bundled map tiles.
/// The original recording stays intact. Third-party lookups are forbidden even on a miss.
final class SearchReplayTests: XCTestCase {
    struct Recording: Decodable {
        /// The engine’s recorded Search responses, keyed by request.
        var engine: [String: String]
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
                var all = try c.nestedUnkeyedContainer()
                while !all.isAtEnd {
                    var e = try all.nestedUnkeyedContainer()
                    let x = try e.decode(Double.self), y = try e.decode(Double.self)
                    edges.append((
                        e.isAtEnd ? "" : (try? e.decode(String.self)) ?? "",
                        LatLon(lat: y / 1e5, lon: x / 1e5)
                    ))
                }
            }
        }
        struct Place: Decodable {
            var row: PlaceRow
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                row = PlaceRow(
                    lon: try c.decode(Double.self),
                    lat: try c.decode(Double.self),
                    cat: try c.decode(Int.self)
                )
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
                title = try c.decode(String.self); subtitle = try c.decode(String.self); kind = try c
                    .decode(String.self); origin = try c.decode(String.self)
                let lon = try c.decode(Double.self)
                at = LatLon(lat: try c.decode(Double.self), lon: lon)
            }
        }
    }

    nonisolated final class Engine: SearchEngine, @unchecked Sendable {
        let answers: [String: String]
        init(_ r: Recording) {
            // Older recordings keyed even name queries by their location. Only the recording knows that point.
            answers = Dictionary(r.engine.map { key, value in
                var fields = key.components(separatedBy: "|")
                if fields.count == 7, fields[3].isEmpty { fields[1] = "" }
                return (fields.joined(separator: "|"), value)
            }, uniquingKeysWith: { first, _ in first })
        }
        var isAvailable: Bool { true }
        static func key(_ r: Kante_V1_SearchRequest) -> String {
            [
                r.q,
                r.hasNear ? "\(r.near.lonE7),\(r.near.latE7)" : "",
                r.hasLimit ? "\(r.limit)" : "",
                r.tags.joined(separator: ","),
                r.hasWithin ? "within" : "",
                r.hasRadiusM ? "\(r.radiusM)" : "",
                r.hasNamed ? "\(r.named)" : ""
            ].joined(separator: "|")
        }
        func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse {
            // Early recordings have only the main search, with no separate category index.
            if !r.tags.isEmpty, answers[Self.key(r)] == nil { return .init() }
            guard let a = answers[Self.key(r)], let data = Data(base64Encoded: a) else { throw KanteError(
                reason: .down,
                message: Self.key(r)
            ) }
            return try Kante_V1_SearchResponse(serializedBytes: data)
        }
        func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
            throw KanteError(reason: .down)
        }
    }

    final class Tiles: SearchTiles {
        let kinds: [MapPlaceCategory]
        var tiles: [BundledPlaces.Tile] = []
        private let index: PlaceIndex?, folder: URL?
        private var loaded: Set<String> = []
        init(kinds: [MapPlaceCategory]) {
            self.kinds = kinds; index = nil; folder = nil
        }
        init(folder: URL) throws {
            let index = try PlaceParsing.index(try Data(contentsOf: folder.appendingPathComponent("index.json")))
            (kinds, self.index, self.folder) = (index.cats, index, folder)
        }
        let setState = PlaceSet.State.whole
        func has(_ box: GeoBox) -> Bool {
            true
        }
        func load(_ box: GeoBox) async {
            guard let index, let folder else { return }
            for t in index.tiles where t.touches(box) && loaded.insert(t.key).inserted {
                if let data = try? Data(contentsOf: folder.appendingPathComponent(PlaceParsing.fileName(tile: t.key))),
                   let places = try? PlaceParsing
                       .places(tile: t.key, data: data, index: index) { tiles.append(.init(places)) }
            }
        }
        func searchIndex() async -> BundledPlaces.Index {
            .init(kinds: kinds, tiles: tiles)
        }
    }

    /// The platforms by station and sign, as the map finds them.
    nonisolated private static func finder(_ stops: [String: Recording.Stop]) -> KanteSearch.PlatformFinder {
        @Sendable func key(_ ref: String) -> String {
            let s = ref.uppercased(), number = s.prefix { $0.isNumber }
            return number.isEmpty ? s.filter { $0.isLetter } : String(number)
        }
        let modes = ["t": "train", "m": "tram", "b": "bus", "s": "boat", "c": "cable"]
        let flat = stops.mapValues { s in KanteSearchStop(
            name: s.name,
            mode: modes[s.mode] ?? "",
            edges: s.edges.map { (key($0.ref), $0.ref, $0.at) }
        ) }
        return { station, ref in
            guard let n = station.components(separatedBy: "sloid:").last.flatMap(Int.init),
                  let s = flat[String(8500000 + n)],
                  let e = s.edges.first(where: { $0.key == key(ref) }) else { return nil }
            return .init(stop: s.name, ref: e.ref, mode: s.mode, position: e.at)
        }
    }
    nonisolated private struct KanteSearchStop: Sendable { var name: String, mode: String, edges: [(
        key: String,
        ref: String,
        at: LatLon
    )] }

    private static let folder = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()

    func testTheRowsOfTheWeb() async throws {
        try RulesDoor.open()
        StoppedClock().stop(for: self) // (every source has its say, however long it takes)
        let other = ProcessInfo.processInfo.environment["SEARCH_REPLAY"].map { URL(fileURLWithPath: $0) }
        let file = try Data(contentsOf: other ?? Self.folder.appendingPathComponent("Fixtures/search-replay.json"))
        let r = try JSONDecoder().decode(Recording.self, from: file), engine = Engine(r)
        // In the original recording map tiles have kind "place". Geocoder results have
        // origin "place" with a different kind, such as "health". Compare every local row.
        let cases = r.cases.map { item in
            var item = item
            if other == nil { item.rows.removeAll { $0.origin == "place" && $0.kind != "place" } }
            return item
        }
        let all = r
            .cats == nil ?
            try Tiles(folder: Self.folder.appendingPathComponent("../../../data/map-places").standardizedFileURL) : nil
        XCTAssertFalse(r.cases.isEmpty)
        struct Pack: Decodable { var stops: [String: Recording.Stop] }
        let stops = try r.stops ?? {
            let js = try String(
                contentsOf: Self.folder.appendingPathComponent("../../../data/stops/platforms.js").standardizedFileURL,
                encoding: .utf8
            )
            let line = try XCTUnwrap(js.split(separator: "\n").first { $0.hasPrefix("window.PLATFORM_DATA = ") })
            return try JSONDecoder().decode(
                Pack.self,
                from: Data(line.dropFirst("window.PLATFORM_DATA = ".count).reversed().drop { $0 == ";" }.reversed()
                    .map(String.init).joined().utf8)
            ).stops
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
                group.addTask { (
                    i,
                    await Self.difference(cases[i], tiles: tiles[i], engine: engine, platforms: platforms)
                ) }
            }
            for _ in 0 ..< 8 { add() }
            for await (i, d) in group { differences[i] = d; add() }
        }
        let wrong = differences.compactMap { $0 }
        for d in wrong.prefix(60) { XCTFail(d) }
        if other != nil { print("REPLAY \(r.cases.count - wrong.count) of \(r.cases.count) the same") }
    }

    /// The first difference in order or labels among the locally available results.
    private static func difference(
        _ c: Recording.Case,
        tiles: Tiles,
        engine: Engine,
        platforms: @escaping KanteSearch.PlatformFinder
    ) async -> String? {
        let at = LatLon(lat: c.at[1], lon: c.at[0]), dLat = c.km / 2.0.squareRoot() / 111.195,
            dLon = dLat / cos(at.lat * .pi / 180)
        if let local = c.local { tiles.tiles = [.init(local.enumerated().map { MapPlace(
            tile: "t",
            index: $0,
            row: $1.row,
            category: tiles.kinds[$1.row.cat]
        ) })] }
        let context = SearchContext(
            gps: nil,
            center: at,
            view: .init(west: at.lon - dLon, south: at.lat - dLat, east: at.lon + dLon, north: at.lat + dLat)
        )
        let session = SearchSession(env: .init(
            places: PlaceSearch(engine: engine, memory: AnswerMemory()),
            tiles: tiles,
            platforms: { platforms },
            context: { context }
        ))
        session.type(c.q)
        await session.searchNow { false } // (every source)
        // (whether a place is open depends on the time)
        func plain(_ s: String) -> String {
            s.components(separatedBy: " · ")
                .filter { !$0.hasPrefix("Open") && !$0.hasPrefix("Clos") && !$0.hasPrefix("Public holiday") }
                .joined(separator: " · ")
        }
        // (the web says "platform" at every stop; here one with nothing but buses and trams has bays, one with nothing but boats piers)
        func title(_ row: SearchResult) -> String {
            guard case .platform(let stop, let ref, let kind) = row.ownName, kind != .platform, (kind == .bay ? [
                "Bus",
                "Tram"
            ] : ["Boat"]).contains(row.subtitle.components(separatedBy: " · ")[0]) else { return row.title }
            return OwnName.platform(stop: stop, ref: ref, of: .platform).english
        }
        let want = c.rows.map { "\($0.title) | \(plain($0.subtitle))" },
            got = session.results.map { "\(title($0)) | \(plain($0.subtitle))" }
        if want == got, session.placeCategory == c.category { return nil }
        let i = zip(want, got).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(want.count, got.count)
        return "“\(c.q)” (\(c.id)), \(session.placeCategory ?? "–") / \(c.category ?? "–"), \(got.count) / \(want.count) rows, row \(i): “\(i < got.count ? got[i] : "–")” instead of “\(i < want.count ? want[i] : "–")”"
    }
}
