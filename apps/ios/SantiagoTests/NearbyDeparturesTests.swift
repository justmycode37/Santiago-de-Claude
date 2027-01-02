import CoreLocation
import SwiftUI
import Synchronization
import XCTest
@testable import Santiago

/// The boards of the stops near you: what is there while a new one is asked for, and when none comes.
@MainActor final class NearbyDeparturesTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private final class Stops: StopDirectory {
        var names = ["a"], metres: [String: Double] = [:]
        func nearestStops(to c: CLLocationCoordinate2D, count: Int, within: Double) async -> [NearbyStop] {
            names.map { NearbyStop(id: $0, name: $0, coordinate: c, distance: metres[$0] ?? 10) }
                .filter { $0.distance <= within }
        }
    }
    /// Answers when it is told to.
    private actor Boards {
        private var waiting: [CheckedContinuation<[BoardDeparture], any Error>] = []
        var isHeld = false, fails = false
        func hold(_ on: Bool) {
            isHeld = on
        }
        func fail(_ on: Bool) {
            fails = on
        }
        var count: Int { waiting.count }
        func ask() async throws -> [BoardDeparture] {
            if fails { throw URLError(.timedOut) }
            if isHeld { return try await withCheckedThrowingContinuation { waiting.append($0) } }
            return NearbyDeparturesTests.departures
        }
        func answer() {
            waiting.forEach { $0.resume(returning: NearbyDeparturesTests.departures) }; waiting = []
        }
    }
    /// The same with the engine's own answers, which are kept for the next start; the stops in `silent` have none, and those in `unknown` it does not know.
    private actor Answers {
        private var waiting: [CheckedContinuation<Void, Never>] = [], isHeld = false, silent: Set<String> = [],
                    unknown: Set<String> = []
        func hold(_ on: Bool) {
            isHeld = on
        }
        func silence(_ ids: Set<String>) {
            silent = ids
        }
        func forget(_ ids: Set<String>) {
            unknown = ids
        }
        var count: Int { waiting.count }
        func ask(_ id: String) async throws -> Kante_V1_DeparturesResponse {
            if silent.contains(id) { throw URLError(.timedOut) }
            if unknown.contains(id) { throw KanteError(reason: .refused, code: 5) }
            if isHeld { await withCheckedContinuation { waiting.append($0) } }
            return NearbyDeparturesTests.response
        }
        func answer() {
            waiting.forEach { $0.resume() }; waiting = []
        }
    }
    private nonisolated static let response: Kante_V1_DeparturesResponse = {
        var d = Kante_V1_Departure(), res = Kante_V1_DeparturesResponse()
        (d.tripID, d.headsign, d.live, d.dep) = ("t", "Thun", true, UInt32(Fx.at(20)))
        d.line = Fx.s3
        res.departures = [d]
        res.realtime = true
        return res
    }()
    private nonisolated static let departures = DepartureBoard.board(response)

    private var time = Date(kante: Fx.noon)
    private let stops = Stops(), boards = Boards()
    private let bern = CLLocationCoordinate2D(latitude: 46.949, longitude: 7.439), away = CLLocationCoordinate2D(
        latitude: 46.959,
        longitude: 7.439
    )

    /// "live", or "old": what the first stop's rows are shown as.
    private func shown(_ m: NearbyDepartures) -> String? {
        guard let s = m.stops.first else { return nil }
        switch NearbyBoard.shown(m.board(s), failed: s.failed, now: time) {
        case .loading: return "loading"
        case .unavailable: return "unavailable"
        case .none: return "none"
        case .departures(_, let asOf): return asOf == nil ? "live" : "old"
        }
    }

    func testAKeptBoardIsShownAsOldWhileANewOneIsOnItsWay() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "live")
        stops.names = ["b"]
        await m.refresh(near: away, directory: stops)
        // back at the first stop five minutes later, and the answer takes its time
        time += 300
        stops.names = ["a"]
        await boards.hold(true)
        let refresh = Task { await m.refresh(near: bern, directory: stops) }
        while await boards.count == 0 { await Task.yield() }
        XCTAssertEqual(m.stops.first?.id, "a")
        XCTAssertEqual(shown(m), "old")
        await boards.answer()
        await refresh.value
        XCTAssertEqual(shown(m), "live")
    }

    func testWithoutLiveDataTheBoardSaysSo() async {
        // (with the last known live times in it, the feed has only paused)
        var paused = Self.response
        paused.realtime = false
        var timetable = paused
        for i in timetable.departures.indices { timetable.departures[i].live = false }
        for (answer, isTimetable, isPaused) in [
            (timetable, true, false),
            (paused, false, true),
            (Self.response, false, false)
        ] {
            let m = NearbyDepartures(now: { [unowned self] in time }, boards: DepartureBoardLoader { _ in answer })
            await m.refresh(near: bern, directory: stops)
            let board = m.stops.first.flatMap(m.board)
            XCTAssertEqual(board?.isTimetable, isTimetable)
            XCTAssertEqual(board?.isPaused, isPaused)
        }
    }

    /// Notes what is asked for over the wire, which is down.
    private nonisolated final class Wire: URLProtocol {
        static let asked = Mutex<[String]>([])
        override class func canInit(with request: URLRequest) -> Bool {
            true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }
        override func startLoading() {
            Self.asked.withLock { $0.append(request.url!.lastPathComponent) }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }
    func testATappedStopOpensTheSameBoardAsTheList() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        let kante = KanteClient(
            baseURL: URL(string: "https://engine.test")!,
            session: URLSession(configuration: config)
        )
        let stop = NearbyStop(id: "8507000", name: "Bern", coordinate: bern, distance: 80)
        guard case .departures(let place) = stop.board else { return XCTFail("its board") }
        XCTAssertEqual(place.kanteID, Station.id(uic: "8507000"))
        let listed = DeparturesModel(kante: kante)
        await listed.open(place, stops: nil)
        for _ in 0 ..< 2 { await listed.load(place) }
        XCTAssertEqual(Wire.asked.withLock { $0 }, [])
        XCTAssertNil(OutsideStop(opened: stop.board), "nor do the widgets ask for it later")
        // one that somebody looked for
        XCTAssertNotNil(OutsideStop(opened: .departures(stop.place)))
        await DeparturesModel(kante: kante).load(stop.place)
        XCTAssertEqual(Wire.asked.withLock { $0 }, [])
    }

    /// Without live data, and after the next start of the app too.
    func testWhatIsCancelledStaysSoWithoutLiveData() async throws {
        nonisolated final class Said: @unchecked Sendable { var r = NearbyDeparturesTests.response }
        let said = Said(), d = try emptyDefaults(), at = time
        said.r.departures[0].cancelled = true
        func start() -> NearbyDepartures {
            let m = NearbyDepartures(
                now: { [unowned self] in time },
                defaults: d,
                boards: DepartureBoardLoader(now: { at }) { _ in said.r }
            )
            m.mayKeep = { true }
            return m
        }
        func isOff(_ m: NearbyDepartures) -> Bool? {
            m.stops.first.flatMap(m.board)?.departures.first?.cancelled
        }
        var m = start()
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(isOff(m), true)
        (said.r.realtime, said.r.departures[0].cancelled) = (false, false)
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(isOff(m), true)
        m.keep()
        await m.saving?.value
        m = start()
        m.showKept()
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(isOff(m), true, "after the next start")
        said.r.realtime = true
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(isOff(m), false, "live data takes it back")
    }

    /// Lifts and small stops: there is nothing to try again.
    func testAStopTheEngineDoesNotKnowHasNoDepartures() async {
        let unknown = DepartureBoardLoader { _ in throw KanteError(reason: .refused, code: 5) },
            down = DepartureBoardLoader { _ in throw KanteError(reason: .down) }
        for (boards, says) in [(unknown, "none"), (down, "unavailable")] {
            let m = NearbyDepartures(now: { [unowned self] in time }, boards: boards)
            for _ in 0 ..< 2 { await m.refresh(near: bern, directory: stops, force: true) }
            XCTAssertEqual(shown(m), says)
            XCTAssertEqual(m.stops.first?.failed, says == "unavailable")
        }
    }

    func testWithoutAnAnswerTheLastBoardStaysWithItsTime() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await m.refresh(near: bern, directory: stops)
        await boards.fail(true)
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(shown(m), "live", "one answer is easily lost")
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(shown(m), "old")
        await boards.fail(false)
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(shown(m), "live")
    }

    /// The timetable has been loaded: the stops fill by themselves, and none says until then that it has no departures.
    func testWhenTheEngineOpensTheStopsAreAskedAgain() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.fail(true)
        for _ in 0 ..< 2 { await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertEqual(shown(m), "unavailable")
        await boards.fail(false)
        m.engineOpened()
        XCTAssertEqual(shown(m), "loading")
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "live", "at once, however short ago the last try was")
    }

    /// One of two boards is lost: it alone is asked for again after 2 s and 6 s, and only the second time it is said.
    func testALostBoardIsAskedForAgainByItself() async {
        nonisolated final class Asked: @unchecked Sendable { var ids: [String] = []; var isDown = true }
        let asked = Asked()
        var secs = 0.0
        stops.names = ["a", "b"]
        let m = NearbyDepartures(now: { [unowned self] in time }, secs: { secs }, ask: { s in
            try await MainActor
                .run { asked.ids.append(s.id); if s.id == "a", asked.isDown { throw URLError(.timedOut) } }
            return Self.departures
        })
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "loading")
        XCTAssertEqual(m.backAfter, 0)
        asked.ids = []
        secs = 1.9
        await m.askMissing()
        XCTAssertEqual(asked.ids, [])
        secs = 2
        await m.askMissing()
        XCTAssertEqual(asked.ids, ["a"])
        XCTAssertEqual(shown(m), "unavailable")
        asked.isDown = false
        secs = 8
        await m.askMissing()
        XCTAssertEqual(asked.ids, ["a", "a"])
        XCTAssertEqual(shown(m), "live")
        secs = 100
        await m.askMissing()
        XCTAssertEqual(asked.ids, ["a", "a"])
    }

    /// While the page is on show it rests only until then.
    func testThePageLooksAgainAfterTwoSeconds() async {
        let m = NearbyDepartures(
            now: { [unowned self] in time },
            secs: { 0 },
            ask: { [boards] _ in try await boards.ask() }
        ), l = location(), finder = HereFinder()
        fix(l, accuracy: 10)
        await boards.fail(true)
        var rests: [Double] = []
        let page = Task {
            await m
                .run(finder, l, directory: { self.stops }) { rests.append($0); withUnsafeCurrentTask { $0?.cancel() } }
        }
        await page.value
        XCTAssertEqual(rests, [2])
    }

    func testLeavingThePageIsNoFailure() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.hold(true)
        let refresh = Task { await m.refresh(near: bern, directory: stops) }
        while await boards.count == 0 { await Task.yield() }
        refresh.cancel()
        await boards.answer()
        await refresh.value
        XCTAssertEqual(shown(m), "loading")
        await boards.hold(false)
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "live", "asked again at once")
    }

    func testBeforeTheFirstFixItLoads() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await m.refresh(near: nil, directory: stops)
        XCTAssertEqual(m.phase, .loading)
        XCTAssertFalse(m.isStarted)
        await m.refresh(near: bern, directory: stops)
        await m.refresh(near: nil, directory: stops, force: true)
        XCTAssertEqual(shown(m), "live", "without one later: the stops of before")
    }

    // MARK: Where the traveller is

    private func location(isPrecise: Bool = true) -> LocationService {
        let l = LocationService()
        l.pretend(CLLocation(
            coordinate: bern,
            altitude: 0,
            horizontalAccuracy: -1,
            verticalAccuracy: -1,
            timestamp: .now
        )) // (the simulator's own is left aside)
        l.changed(.authorizedWhenInUse, isPrecise: isPrecise)
        return l
    }
    private func fix(
        _ l: LocationService,
        accuracy: Double,
        at: Double = Date().timeIntervalSince1970,
        in place: CLLocationCoordinate2D? = nil
    ) {
        l.pretend(CLLocation(
            coordinate: place ?? bern,
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: -1,
            timestamp: Date(timeIntervalSince1970: at)
        ))
    }

    /// "Precise Location" is off: the stops of the circle are there at once, and it is said that it is no more than that.
    func testARoughPlaceShowsTheStopsInItsCircle() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() }),
            l = location(isPrecise: false), finder = HereFinder()
        (stops.names, stops.metres) = (["a", "b", "c"], ["a": 900, "b": 3500, "c": 4500])
        fix(l, accuracy: 4000)
        var rests: [Double] = []
        let page = Task {
            await m
                .run(finder, l, directory: { self.stops }) {
                    rests.append($0); if rests.count == 5 { withUnsafeCurrentTask { $0?.cancel() } }
                }
        }
        await page.value
        XCTAssertEqual(m.stops.map(\.id), ["a", "b"], "c lies outside of it")
        XCTAssertEqual(shown(m), "live")
        XCTAssertTrue(m.isRough)
        XCTAssertEqual(rests.count, 5)
        for r in rests { XCTAssertEqual(r, NearbyDepartures.every, accuracy: 1, "nobody looks every second") }
        // and exactly, once that is allowed
        l.changed(.authorizedWhenInUse, isPrecise: true)
        fix(l, accuracy: 10)
        await m.refresh(finder, l, directory: stops)
        XCTAssertEqual(m.stops.map(\.id), ["a"], "within a kilometre")
        XCTAssertFalse(m.isRough)
        // (a circle as wide as a canton: not all the stops of it)
        l.changed(.authorizedWhenInUse, isPrecise: false)
        stops.metres = ["a": 4900, "b": 5100, "c": 9000]
        fix(l, accuracy: 20_000)
        await m.refresh(finder, l, directory: stops)
        XCTAssertEqual(m.stops.map(\.id), ["a"])
    }

    /// Opened again inside a building in another town, where only a rough place comes: the stops are that town's, not those of before.
    func testTheStopsOfAnotherTownGo() async {
        var clock = Date().timeIntervalSince1970
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() }),
            l = location(), finder = HereFinder(now: { clock })
        fix(l, accuracy: 10)
        await m.refresh(finder, l, directory: stops)
        XCTAssertEqual(m.stops.map(\.id), ["a"])
        stops.names = ["z"]
        fix(l, accuracy: 800, in: CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403))
        finder.begin(l)
        clock += 31
        await m.refresh(finder, l, directory: stops)
        XCTAssertEqual(m.stops.map(\.id), ["z"])
        XCTAssertTrue(m.isRough)
    }

    /// The page was left while the stops of a new place were looked up: "Try again" at a stop of before works all the same, and nothing stays grey.
    func testLeftWhileStopsAreLookedUpNothingStaysGrey() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.fail(true)
        for _ in 0 ..< 2 { await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertEqual(shown(m), "unavailable")
        let left = Task { withUnsafeCurrentTask { $0?.cancel() }; await m.refresh(
            near: away,
            within: 800,
            directory: stops
        ) }
        await left.value
        XCTAssertTrue(m.isStarted)
        XCTAssertEqual(shown(m), "unavailable")
        await boards.fail(false)
        await m.again(m.stops[0], directory: nil)
        XCTAssertEqual(shown(m), "unavailable", "nobody can look, so it does not say that somebody does")
        await m.again(m.stops[0], directory: stops)
        XCTAssertEqual(shown(m), "live")
        XCTAssertFalse(m.isRough, "around the exact place of before")
    }

    /// A good place that comes just before the next question ends the rest: the next one is only as long as what was left, so no board gets twice as old.
    func testTheRestIsWhatIsLeftSinceTheLastAnswers() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() }),
            l = location(), finder = HereFinder()
        fix(l, accuracy: 10)
        var rests: [Double] = []
        let page = Task {
            await m.run(finder, l, directory: { self.stops }) {
                rests.append($0)
                if rests.count == 1 { try? await Task.sleep(for: .seconds(2)) }
                else { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await page.value
        XCTAssertEqual(rests.count, 2)
        XCTAssertEqual(rests[0], NearbyDepartures.every, accuracy: 0.5)
        XCTAssertEqual(rests[1], NearbyDepartures.every - 2, accuracy: 0.9)
    }

    /// In a cellar: every second for half a minute, then it is said and looked for less often. A good place is taken at once.
    func testWithoutAnyPlaceItSaysSoAfterHalfAMinute() async {
        let start = Date().timeIntervalSince1970
        var clock = start, rests: [Double] = [], said: Double?
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() }),
            l = location(), finder = HereFinder(now: { clock })
        let page = Task {
            await m.run(finder, l, directory: { self.stops }) {
                rests.append($0)
                clock += $0
                if finder.place == .missing, said == nil { said = clock - $0 - start }
                if clock > start + 100 { self.fix(l, accuracy: 10, at: clock) }
                if m.isStarted { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await page.value
        XCTAssertEqual(said ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(rests.prefix { $0 == 1 }.count, 30)
        XCTAssertEqual(rests.dropFirst(30).prefix { $0 == 15 }.count, 5)
        XCTAssertEqual(finder.place, .exact)
        XCTAssertEqual(shown(m), "live")
        // lost again on the way, with a rough one after a while: the stops of before are nearer than that
        fix(l, accuracy: 4000, at: clock)
        finder.update(l)
        clock += 35
        await m.refresh(finder, l, directory: stops, force: true)
        XCTAssertTrue(finder.place.isRough)
        XCTAssertFalse(m.isRough)
    }

    /// VoiceOver: heading, then that the place is only approximate and what to do about it, then the stops; with small and the largest text.
    func testThatThePlaceIsRoughIsSaidBeforeTheStops() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), m = NearbyDepartures(ask: { _ in [] })
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        app.location.pretend(CLLocation(
            coordinate: bern,
            altitude: 0,
            horizontalAccuracy: 3000,
            verticalAccuracy: -1,
            timestamp: .now
        ))
        app.location.changed(.authorizedWhenInUse, isPrecise: false)
        window.rootViewController = UIHostingController(rootView: ScrollView { NearbyDeparturesView(
            model: m,
            finder: HereFinder(),
            isOnShow: true
        ) }
        .environment(app).environment(app.journeys).environment(SearchStore()))
        window.isHidden = false
        defer { window.isHidden = true }
        let rough = "Your location is only approximate"
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            window.traitOverrides.preferredContentSizeCategory = size
            var said: [String] = [], stop: String?
            for _ in 0 ..< 50 where stop == nil || said.count < 3 {
                try await Task.sleep(for: .milliseconds(100))
                said = VoiceOverTree.labels(in: window)
                stop = m.stops.first.flatMap { s in said.first { $0.hasPrefix(s.stop.name) } }
            }
            let first = try XCTUnwrap(stop, "\(size.rawValue): \(said)")
            XCTAssertEqual(Array(said.prefix(3)), ["From here", rough, first], size.rawValue)
            let line = try XCTUnwrap(VoiceOverTree.frame(of: [rough], in: window)),
                below = try XCTUnwrap(VoiceOverTree.frame(
                    of: [first],
                    in: window
                ))
            XCTAssertGreaterThan(line.height, 43.9, "large enough to tap")
            XCTAssertLessThanOrEqual(line.maxY, below.minY + 1)
            XCTAssertLessThanOrEqual(line.maxX, window.bounds.maxX + 1)
        }
        // (allowed since: nothing left to say or to tap)
        app.location.changed(.authorizedWhenInUse, isPrecise: true)
        fix(app.location, accuracy: 10)
        func showsPreciseStops() -> Bool {
            guard !m.isRough, let first = m.stops.first else { return false }
            let labels = VoiceOverTree.labels(in: window)
            return labels.contains { $0.hasPrefix(first.stop.name) }
                && !labels.contains { $0.hasPrefix("Your location is only") }
        }
        for _ in 0 ..< 50 where !showsPreciseStops() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(showsPreciseStops(), "\(VoiceOverTree.labels(in: window))")
    }

    func testAfterAFailureItIsAskedAtOnce() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.fail(true)
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "loading")
        await boards.fail(false)
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "loading", "it was asked only just now")
        await m.refresh(near: bern, directory: stops, after: m.backAfter)
        XCTAssertEqual(shown(m), "live")
        XCTAssertEqual(m.backAfter, NearbyDepartures.justS, "an answer that has only just come is not asked for again")
    }

    func testTryAgainLooksForItUntilTheAnswerIsThere() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.fail(true)
        await m.refresh(near: bern, directory: stops)
        await boards.fail(false)
        await boards.hold(true)
        let again = Task { await m.again(m.stops[0], near: nil, directory: stops) }
        while await boards.count == 0 { await Task.yield() }
        XCTAssertEqual(shown(m), "loading")
        await boards.answer()
        await again.value
        XCTAssertEqual(shown(m), "live")
        await boards.hold(false)
        await boards.fail(true)
        time += 3600 * 5
        await m.refresh(near: nil, directory: stops, force: true)
        await m.again(m.stops[0], near: nil, directory: stops)
        XCTAssertEqual(shown(m), "loading", "it is asked again by itself first")
        await m.refresh(near: nil, directory: stops, force: true)
        XCTAssertEqual(shown(m), "unavailable", "no answer again")
    }

    /// Whether the page is drawn again while `body` runs.
    private func isDrawnAgain(_ m: NearbyDepartures, _ body: () async -> Void) async -> Bool {
        nonisolated final class Flag: @unchecked Sendable { var on = false }
        let flag = Flag()
        withObservationTracking { _ = (m.phase, m.stops.map { (m.board($0)?.departures.count, $0.failed) })
        } onChange: {
            flag.on = true
        }
        await body()
        return flag.on
    }

    func testAnAnswerThatSaysTheSameDrawsNothing() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await m.refresh(near: bern, directory: stops)
        time += 30
        let same = await isDrawnAgain(m) { await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertFalse(same)
        time += 50
        XCTAssertEqual(shown(m), "live", "it is as young as the last answer all the same")
        let failed = await isDrawnAgain(m) { await boards.fail(true); for _ in 0 ..< 2 { await m.refresh(
            near: bern,
            directory: stops,
            force: true
        ) } }
        XCTAssertTrue(failed)
        let back = await isDrawnAgain(m) { await boards.fail(false); await m.refresh(
            near: bern,
            directory: stops,
            force: true
        ) }
        XCTAssertTrue(back)
        time += 300
        let old = await isDrawnAgain(m) { await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertTrue(old, "it was shown with its age")
    }

    private func keeping(_ d: UserDefaults, _ answers: Answers) -> NearbyDepartures {
        let m = NearbyDepartures(
            now: { [unowned self] in time },
            defaults: d,
            boards: DepartureBoardLoader { [answers] in try await answers.ask($0.station) }
        )
        m.mayKeep = { true }
        return m
    }
    private func emptyDefaults() throws -> UserDefaults {
        let name = "nearby-kept-\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    /// The history is cleared while an answer is on its way, and the page takes note of it at once: what the answer says of where you are is not kept all the same.
    func testWhatIsDeletedDuringARefreshStaysDeleted() async throws {
        let d = try emptyDefaults(), answers = Answers(), before = keeping(d, answers),
            app = AppModel(kante: KanteClient(baseURL: nil))
        await before.refresh(near: bern, directory: stops)
        await before.saving?.value
        XCTAssertEqual(NearbyKept.read(d)?.entries.map(\.id), ["a"])
        // the next start: those of the last time are there while the new ones are asked for
        let m = keeping(d, answers)
        m.showKept()
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.rootViewController = UIHostingController(rootView: ScrollView { NearbyDeparturesView(
            model: m,
            finder: HereFinder(),
            isOnShow: false
        ) }
        .environment(app).environment(app.journeys).environment(SearchStore()))
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        await answers.hold(true)
        let refresh = Task { await m.refresh(near: bern, directory: stops, force: true) }
        while await answers.count == 0 { await Task.yield() }
        XCTAssertNotNil(m.board(m.stops[0]))
        NearbyKept.forget(d)
        for _ in 0 ..< 250 where m.board(m.stops[0]) != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(m.board(m.stops[0]), "the page has let go of it")
        await answers.answer()
        await refresh.value
        m.keep()
        await m.saving?.value
        XCTAssertEqual(shown(m), "live")
        XCTAssertNil(NearbyKept.read(d), "it was asked for before")
        await answers.hold(false)
        await m.refresh(near: bern, directory: stops, force: true)
        m.keep()
        await m.saving?.value
        XCTAssertNotNil(NearbyKept.read(d), "what is asked for from then on is kept again")
    }

    /// One time stands for all that is kept: a stop that did not answer any more is not kept as if it had.
    func testAStopWithoutAnAnswerIsNotKeptAsNew() async throws {
        let d = try emptyDefaults(), answers = Answers(), m = keeping(d, answers), first = time.timeIntervalSince1970
        stops.names = ["a", "b"]
        await m.refresh(near: bern, directory: stops)
        await m.saving?.value
        XCTAssertEqual(NearbyKept.read(d)?.entries.map(\.id), ["a", "b"])
        // the second time without the first stop, the third without any: what there was stays, with its time
        for silent in [Set(["a"]), ["a", "b"]] {
            await answers.silence(silent)
            time += 60
            await m.refresh(near: bern, directory: stops, force: true)
            m.keep()
            await m.saving?.value
            XCTAssertEqual(NearbyKept.read(d)?.entries.map(\.id), ["b"])
            XCTAssertEqual(NearbyKept.read(d)?.at, first + 60)
        }
    }

    /// It had departures the last time, and the engine does not know it any more: they go from the page, and do not come back with the next start.
    func testWhatWasKeptOfAStopTheEngineDoesNotKnowDoesNotComeBack() async throws {
        for (names, left) in [(["a"], []), (["a", "b"], ["b"])] {
            let d = try emptyDefaults(), answers = Answers(), before = keeping(d, answers)
            stops.names = names
            await before.refresh(near: bern, directory: stops)
            await before.saving?.value
            XCTAssertEqual(NearbyKept.read(d)?.entries.map(\.id), names)
            await answers.forget(["a"])
            let m = keeping(d, answers)
            m.showKept()
            XCTAssertEqual(shown(m), "old")
            await m.refresh(near: bern, directory: stops)
            XCTAssertEqual(shown(m), "none")
            XCTAssertEqual(m.stops.first?.failed, false)
            await m.saving?.value
            XCTAssertEqual(NearbyKept.read(d)?.entries.map(\.id) ?? [], left)
            let next = keeping(d, answers)
            next.showKept()
            XCTAssertEqual(next.stops.map(\.id), left)
        }
    }

    /// Not at every answer, twice a minute: the first, and the last as the page is left.
    func testItIsKeptAsThePageIsLeft() async throws {
        let d = try emptyDefaults(), answers = Answers(), m = keeping(d, answers), first = time.timeIntervalSince1970,
            l = location()
        await m.refresh(near: bern, directory: stops)
        await m.saving?.value
        XCTAssertEqual(NearbyKept.read(d)?.at, first)
        time += 30
        await m.refresh(near: bern, directory: stops, force: true)
        await m.saving?.value
        XCTAssertEqual(NearbyKept.read(d)?.at, first, "it is on show")
        let page = Task { await m.run(HereFinder(), l, directory: { [stops] in stops }) }
        page.cancel()
        await page.value
        await m.saving?.value
        XCTAssertEqual(NearbyKept.read(d)?.at, first + 30)
    }

    func testWhatWasKeptIsNeverSaidToBeFromHereAndGoesWithThePlace() throws {
        let name = "nearby-kept-\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let base = time.timeIntervalSince1970
        var q = Kante_V1_Quay()
        (q.id, q.label, q.sectors, q.precision) = ("q7", "7", "A", .edge)
        var dep = Kante_V1_Departure()
        (dep.tripID, dep.headsign, dep.live, dep.dep, dep.quayID) = ("t1", "Thun", true, UInt32(base + 300), "q7")
        dep.line = Fx.s3
        var res = Kante_V1_DeparturesResponse()
        (res.quays, res.departures) = ([q], [dep])
        let packed = try XCTUnwrap(NearbyKept.pack(res, now: base))
        let snap = NearbyKept(isRough: false, at: base, entries: [
            .init(id: "8507000", name: "Bern", lat: bern.latitude, lon: bern.longitude, board: packed)
        ])
        d.set(try JSONEncoder().encode(snap), forKey: NearbyKept.key)

        // 1) Reject when a known fix is further than NowShown.farM (e.g. Zürich).
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403)
        let distant = NearbyDepartures(now: { [unowned self] in time }, defaults: d, ask: { _ in [] })
        distant.showKept(here: LatLon(zurich))
        XCTAssertTrue(distant.stops.isEmpty && distant.phase == .loading)

        // 2) Without a fix: keeps platform "7A", hides stale distance and "From here" heading.
        let m = NearbyDepartures(now: { [unowned self] in time }, defaults: d, ask: { _ in [] })
        m.showKept()
        XCTAssertEqual(m.phase, .shown)
        XCTAssertTrue(m.isShowingKept)
        XCTAssertFalse(m.showsDistance, "must not show old distance without a live fix")
        XCTAssertFalse(m.showsHereHeading(hasFix: false), "must not say 'From here' without a live fix")
        XCTAssertEqual(m.board(m.stops[0])?.departures.first?.platform, "7A")

        // 3) Clear kept stops when place becomes missing.
        m.validateKept(place: .missing, goodFix: nil)
        XCTAssertTrue(m.stops.isEmpty && m.phase == .loading && !m.isShowingKept)

        // 4) Clear kept stops when a distant fix arrives.
        m.showKept()
        XCTAssertEqual(m.stops.count, 1)
        m.validateKept(place: .exact, goodFix: CLLocation(latitude: zurich.latitude, longitude: zurich.longitude))
        XCTAssertTrue(m.stops.isEmpty && m.phase == .loading)

        // 5) Clear kept stops immediately when NearbyKept.forget runs.
        m.showKept()
        XCTAssertEqual(m.stops.count, 1)
        NearbyKept.forget(d)
        XCTAssertEqual(m.timesDeleted, 1)
        m.dropKept()
        XCTAssertTrue(m.stops.isEmpty && m.phase == .loading && !m.isShowingKept)
    }
}
