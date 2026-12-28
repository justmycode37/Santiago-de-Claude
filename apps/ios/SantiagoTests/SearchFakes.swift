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

    init(_ features: [String]? = []) {
        self.features = features
    }

    /// nil: it has not said what it can do.
    var features: [String]? {
        get { lock.withLock { _meta?.features } }
        set { lock.withLock { _meta = newValue.map { f in var m = Kante_V1_Meta(); m.features = f; return m } } }
    }
    var isDown: Bool { get { lock.withLock { _down } } set { lock.withLock { _down = newValue } } }
    var asked: [Kante_V1_SearchRequest] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
    var quietAsks: Int { lock.withLock { _quiet } }
    func answers(_ a: @escaping @Sendable (Kante_V1_SearchRequest) async throws -> [Kante_V1_Place]) {
        lock.withLock { _answer = a }
    }
    func reverses(_ a: @escaping @Sendable (Kante_V1_ReverseRequest) -> Kante_V1_Place?) {
        lock.withLock { _reverse = a }
    }

    var isAvailable: Bool { !isDown }
    var knownMeta: Kante_V1_Meta? { lock.withLock { _meta } }
    func ready() async -> Kante_V1_Meta? {
        knownMeta
    }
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
    init(_ answers: [(String, String)] = []) {
        _answers = answers
    }
    var asked: [String] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
    var answers: [(String, String)] { get { lock.withLock { _answers } } set { lock.withLock { _answers = newValue } } }
    func has(_ part: String) -> Bool {
        asked.contains { $0.contains(part) }
    }
    var web: SearchWeb {
        SearchWeb { url, _ in
            let s = url.absoluteString
            let a = self.lock
                .withLock { () -> String? in self._asked.append(s); return self._answers.first { s.contains($0.0) }?.1 }
            guard let a else { throw SearchHTTP.Failure(status: 503) }
            return Data(a.utf8)
        }
    }
}

/// Time that stands still: the search's pauses and limits end when a test says so, however slow the machine is.
nonisolated final class StoppedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var sleepers: [(id: UUID, seconds: Double, go: CheckedContinuation<Void, Error>)] = []

    /// Stops the time until the test is over.
    @MainActor func stop(for test: XCTestCase) {
        let real = Within.sleep
        Within.sleep = { [self] in try await sleep($0) }
        test.addTeardownBlock { [self] in
            Within.sleep = real
            take { _ in true }.forEach { $0.resume() }
        }
    }

    private func sleep(_ s: Double) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let isOver = lock
                    .withLock {
                        if !Task.isCancelled { sleepers.append((id, s, c)) }; return Task.isCancelled && !sleepers
                            .contains { $0.id == id }
                    }
                if isOver { c.resume(throwing: CancellationError()) }
            }
        } onCancel: { take { $0 == id }.forEach { $0.resume(throwing: CancellationError()) } }
    }

    private func take(_ which: (UUID) -> Bool) -> [CheckedContinuation<Void, Error>] {
        lock.withLock {
            let out = sleepers.filter { which($0.id) }
            sleepers.removeAll { which($0.id) }
            return out.map(\.go)
        }
    }

    /// Returns once somebody waits for that long.
    @MainActor func isAwaited(_ s: Double) async {
        await eventually { self.isWaited(s) }
    }
    /// Whether somebody waits for that long now.
    func isWaited(_ s: Double) -> Bool {
        lock.withLock { sleepers.contains { $0.seconds == s } }
    }

    /// Lets that long pass, for whoever waits for it.
    @MainActor func pass(_ s: Double) async {
        await isAwaited(s)
        let ids = Set(lock.withLock { sleepers.filter { $0.seconds == s }.map(\.id) })
        take(ids.contains).forEach { $0.resume() }
    }
}

/// Waits for a state that comes by itself. The half minute only ends a test in which it never does.
@MainActor func eventually(
    _ what: String = "what was waited for never came",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ isSo: () -> Bool
) async {
    let end = ContinuousClock.now + .seconds(30)
    while !isSo() {
        if ContinuousClock.now > end { return XCTFail(what, file: file, line: line) }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// The processor time `work` took, in seconds: the same on a busy machine.
nonisolated func cpuSeconds(_ work: () -> Void) -> Double {
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    work()
    return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
}

/// Holds answers back until it is opened.
actor Gate {
    private var isOpen = false, waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }
    func open() {
        isOpen = true; waiting.forEach { $0.resume() }; waiting = []
    }
}

final class FakeTiles: SearchTiles {
    var kinds: [MapPlaceCategory] = []
    var places: [MapPlace] = []
    var loads = 0
    func load(_ box: GeoBox) async {
        loads += 1
    }
    func searchIndex() async -> BundledPlaces.Index {
        .init(kinds: kinds, tiles: [.init(places)])
    }

    func add(_ name: String?, _ kind: Int, _ at: LatLon, _ details: MapPlaceDetails? = nil) {
        places.append(MapPlace(
            tile: "t",
            index: places.count,
            row: PlaceRow(lon: at.lon, lat: at.lat, cat: kind, name: name, details: details),
            category: kinds[kind]
        ))
    }
}

nonisolated func enginePlace(
    _ id: String,
    _ name: String,
    _ detail: String = "",
    lon: Double,
    lat: Double = 46.948,
    kind: Kante_V1_PlaceKind = .poi,
    _ more: (inout Kante_V1_Place) -> Void = { _ in }
) -> Kante_V1_Place {
    var p = Kante_V1_Place()
    (p.id, p.name, p.detail, p.kind) = (id, name, detail, kind)
    p.pos = Kante_V1_Coord(LatLon(lat: lat, lon: lon).coordinate)
    more(&p)
    return p
}
