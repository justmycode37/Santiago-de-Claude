import CoreLocation
import SwiftUI
import XCTest
@testable import Santiago

/// The boards of the stops near you: what is there while a new one is asked for, and when none comes.
@MainActor final class NearbyDeparturesTests: XCTestCase {
    private final class Stops: StopDirectory {
        var names = ["a"], metres: [String: Double] = [:]
        func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop] { names.map { NearbyStop(id: $0, name: $0, coordinate: c, distance: metres[$0] ?? 10) } }
    }
    /// Answers when it is told to.
    private actor Boards {
        private var waiting: [CheckedContinuation<[BoardDeparture], any Error>] = []
        var isHeld = false, fails = false
        func hold(_ on: Bool) { isHeld = on }
        func fail(_ on: Bool) { fails = on }
        var count: Int { waiting.count }
        func ask() async throws -> [BoardDeparture] {
            if fails { throw URLError(.timedOut) }
            if isHeld { return try await withCheckedThrowingContinuation { waiting.append($0) } }
            return NearbyDeparturesTests.departures
        }
        func answer() { waiting.forEach { $0.resume(returning: NearbyDeparturesTests.departures) }; waiting = [] }
    }
    private nonisolated static let departures: [BoardDeparture] = {
        var d = Kante_V1_Departure(), res = Kante_V1_DeparturesResponse()
        (d.tripID, d.headsign, d.live, d.dep) = ("t", "Thun", true, UInt32(Fx.at(20)))
        d.line = Fx.s3
        res.departures = [d]
        return DepartureBoard.board(res)
    }()

    private var time = Date(kante: Fx.noon)
    private let stops = Stops(), boards = Boards()
    private let bern = CLLocationCoordinate2D(latitude: 46.949, longitude: 7.439), away = CLLocationCoordinate2D(latitude: 46.959, longitude: 7.439)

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

    func testWithoutAnAnswerTheLastBoardStaysWithItsTime() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await m.refresh(near: bern, directory: stops)
        await boards.fail(true)
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(shown(m), "old")
        await boards.fail(false)
        await m.refresh(near: bern, directory: stops, force: true)
        XCTAssertEqual(shown(m), "live")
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
        l.pretend(CLLocation(coordinate: bern, altitude: 0, horizontalAccuracy: -1, verticalAccuracy: -1, timestamp: .now)) // (the simulator's own is left aside)
        l.changed(.authorizedWhenInUse, isPrecise: isPrecise)
        return l
    }
    private func fix(_ l: LocationService, accuracy: Double) {
        l.pretend(CLLocation(coordinate: bern, altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: .now))
    }

    /// "Precise Location" is off: the stops of the circle are there at once, and it is said that it is no more than that.
    func testARoughPlaceShowsTheStopsInItsCircle() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() }), l = location(isPrecise: false), finder = HereFinder()
        (stops.names, stops.metres) = (["a", "b"], ["a": 900, "b": 5000])
        fix(l, accuracy: 4000)
        var rests: [Double] = []
        let page = Task { await m.run(finder, l, directory: { self.stops }) { rests.append($0); if rests.count == 5 { withUnsafeCurrentTask { $0?.cancel() } } } }
        await page.value
        XCTAssertEqual(m.stops.map(\.id), ["a"], "b lies outside of it")
        XCTAssertEqual(shown(m), "live")
        XCTAssertTrue(m.isRough)
        XCTAssertEqual(rests, Array(repeating: NearbyDepartures.every, count: 5), "nobody looks every second")
        // and exactly, once that is allowed
        l.changed(.authorizedWhenInUse, isPrecise: true)
        fix(l, accuracy: 10)
        await m.refresh(finder, l, directory: stops)
        XCTAssertEqual(m.stops.map(\.id), ["a", "b"])
        XCTAssertFalse(m.isRough)
    }

    /// In a cellar: every second for half a minute, then it is said and looked for less often. A good place is taken at once.
    func testWithoutAnyPlaceItSaysSoAfterHalfAMinute() async {
        var clock = 1000.0, rests: [Double] = [], said: Double?
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() }), l = location(), finder = HereFinder(now: { clock })
        let page = Task {
            await m.run(finder, l, directory: { self.stops }) {
                rests.append($0)
                clock += $0
                if finder.place == .missing, said == nil { said = clock - $0 - 1000 }
                if clock > 1100 { self.fix(l, accuracy: 10) }
                if m.isStarted { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await page.value
        XCTAssertEqual(said, 30)
        XCTAssertEqual(rests.prefix { $0 == 1 }.count, 30)
        XCTAssertEqual(rests.dropFirst(30).prefix { $0 == 15 }.count, 5)
        XCTAssertEqual(finder.place, .exact)
        XCTAssertEqual(shown(m), "live")
        // lost again on the way, with a rough one after a while: the stops of before are nearer than that
        fix(l, accuracy: 4000)
        clock += 100
        finder.update(l)
        clock += 100
        await m.refresh(finder, l, directory: stops, force: true)
        XCTAssertTrue(finder.place.isRough)
        XCTAssertFalse(m.isRough)
    }

    /// VoiceOver: heading, then that the place is only approximate and what to do about it, then the stops; with small and the largest text.
    func testThatThePlaceIsRoughIsSaidBeforeTheStops() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), m = NearbyDepartures(ask: { _ in [] })
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        app.location.pretend(CLLocation(coordinate: bern, altitude: 0, horizontalAccuracy: 3000, verticalAccuracy: -1, timestamp: .now))
        app.location.changed(.authorizedWhenInUse, isPrecise: false)
        window.rootViewController = UIHostingController(rootView: ScrollView { NearbyDeparturesView(model: m, finder: HereFinder(), isOnShow: true) }
            .environment(app).environment(app.journeys).environment(SearchStore()))
        window.isHidden = false
        defer { window.isHidden = true }
        let rough = "Your location is only approximate"
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            window.traitOverrides.preferredContentSizeCategory = size
            var said: [String] = [], stop: String?
            for _ in 0..<50 where stop == nil || said.count < 3 {
                try await Task.sleep(for: .milliseconds(100))
                said = VoiceOverTree.labels(in: window)
                stop = m.stops.first.flatMap { s in said.first { $0.hasPrefix(s.stop.name) } }
            }
            let first = try XCTUnwrap(stop, "\(size.rawValue): \(said)")
            XCTAssertEqual(Array(said.prefix(3)), ["From here", rough, first], size.rawValue)
            let line = try XCTUnwrap(VoiceOverTree.frame(of: [rough], in: window)), below = try XCTUnwrap(VoiceOverTree.frame(of: [first], in: window))
            XCTAssertGreaterThan(line.height, 43.9, "large enough to tap")
            XCTAssertLessThanOrEqual(line.maxY, below.minY + 1)
            XCTAssertLessThanOrEqual(line.maxX, window.bounds.maxX + 1)
        }
        // (allowed since: nothing left to say or to tap)
        app.location.changed(.authorizedWhenInUse, isPrecise: true)
        fix(app.location, accuracy: 10)
        for _ in 0..<50 where m.isRough { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(VoiceOverTree.labels(in: window).contains { $0.hasPrefix("Your location is only") })
    }

    func testAfterAFailureItIsAskedAtOnce() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.fail(true)
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "unavailable")
        await boards.fail(false)
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "unavailable", "it was asked only just now")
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
        XCTAssertEqual(shown(m), "unavailable", "no answer again")
    }

    /// Whether the page is drawn again while `body` runs.
    private func isDrawnAgain(_ m: NearbyDepartures, _ body: () async -> Void) async -> Bool {
        nonisolated final class Flag: @unchecked Sendable { var on = false }
        let flag = Flag()
        withObservationTracking { _ = (m.phase, m.stops.map { (m.board($0)?.departures.count, $0.failed) }) } onChange: { flag.on = true }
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
        let failed = await isDrawnAgain(m) { await boards.fail(true); await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertTrue(failed)
        let back = await isDrawnAgain(m) { await boards.fail(false); await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertTrue(back)
        time += 300
        let old = await isDrawnAgain(m) { await m.refresh(near: bern, directory: stops, force: true) }
        XCTAssertTrue(old, "it was shown with its age")
    }
}
