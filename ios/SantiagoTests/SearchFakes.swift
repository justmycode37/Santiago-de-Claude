// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// Stand-ins for the engine, the public services and the map's tiles.
nonisolated final class FakeEngine: SearchEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var _meta: Kante_V1_Meta?, _down = false, _asked: [Kante_V1_SearchRequest] = [], _quiet = 0
    private var _answer: @Sendable (Kante_V1_SearchRequest) async throws -> [Kante_V1_Place] = { _ in [] }
    private var _reverse: @Sendable (Kante_V1_ReverseRequest) -> Kante_V1_Place? = { _ in nil }

    init(_ features: [String]? = []) { self.features = features }

    /// nil: it has not said what it can do.
    var features: [String]? {
        get { lock.withLock { _meta?.features } }
        set { lock.withLock { _meta = newValue.map { f in var m = Kante_V1_Meta(); m.features = f; return m } } }
    }
    var isDown: Bool { get { lock.withLock { _down } } set { lock.withLock { _down = newValue } } }
    var asked: [Kante_V1_SearchRequest] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
    var quietAsks: Int { lock.withLock { _quiet } }
    func answers(_ a: @escaping @Sendable (Kante_V1_SearchRequest) async throws -> [Kante_V1_Place]) { lock.withLock { _answer = a } }
    func reverses(_ a: @escaping @Sendable (Kante_V1_ReverseRequest) -> Kante_V1_Place?) { lock.withLock { _reverse = a } }

    var isAvailable: Bool { !isDown }
    var knownMeta: Kante_V1_Meta? { lock.withLock { _meta } }
    func ready() async -> Kante_V1_Meta? { knownMeta }
    func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse {
        let a = lock.withLock { _asked.append(r); if quiet { _quiet += 1 }; return _answer }
        if isDown { throw KanteError(reason: .down) }
        var out = Kante_V1_SearchResponse()
        out.results = try await a(r)
        return out
    }
    func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
        guard !isDown, let p = lock.withLock({ _reverse })(r) else { throw KanteError(reason: .down) }
        return p
    }
}

/// The public services by a part of their address; what is not there fails. Remembers what was asked.
nonisolated final class FakeWeb: @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [String] = [], _answers: [(String, String)]
    init(_ answers: [(String, String)] = []) { _answers = answers }
    var asked: [String] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
    var answers: [(String, String)] { get { lock.withLock { _answers } } set { lock.withLock { _answers = newValue } } }
    func has(_ part: String) -> Bool { asked.contains { $0.contains(part) } }
    var web: SearchWeb {
        SearchWeb { url, _ in
            let s = url.absoluteString
            let a = self.lock.withLock { () -> String? in self._asked.append(s); return self._answers.first { s.contains($0.0) }?.1 }
            guard let a else { throw SearchHTTP.Failure(status: 503) }
            return Data(a.utf8)
        }
    }
}

/// Holds answers back until it is opened.
actor Gate {
    private var isOpen = false, waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
}

final class FakeTiles: SearchTiles {
    var kinds: [MapPlaceCategory] = []
    var places: [MapPlace] = []
    var loads = 0
    func load(_ box: GeoBox) async { loads += 1 }
    func searchIndex() async -> BundledPlaces.Index { .init(kinds: kinds, tiles: [.init(places)]) }

    func add(_ name: String?, _ kind: Int, _ at: LatLon, _ details: MapPlaceDetails? = nil) {
        places.append(MapPlace(tile: "t", index: places.count, row: PlaceRow(lon: at.lon, lat: at.lat, cat: kind, name: name, details: details), category: kinds[kind]))
    }
}

nonisolated func enginePlace(_ id: String, _ name: String, _ detail: String = "", lon: Double, lat: Double = 46.948, kind: Kante_V1_PlaceKind = .poi,
                             _ more: (inout Kante_V1_Place) -> Void = { _ in }) -> Kante_V1_Place {
    var p = Kante_V1_Place()
    (p.id, p.name, p.detail, p.kind) = (id, name, detail, kind)
    p.pos = Kante_V1_Coord(LatLon(lat: lat, lon: lon).coordinate)
    more(&p)
    return p
}
