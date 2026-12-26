import CoreLocation
import XCTest
@testable import Santiago

/// The boards of the stops near you: what is there while a new one is asked for, and when none comes.
@MainActor final class NearbyDeparturesTests: XCTestCase {
    private final class Stops: StopDirectory {
        var names = ["a"]
        func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop] { names.map { NearbyStop(id: $0, name: $0, coordinate: c, distance: 10) } }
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

    /// Lifts and small stops: there is nothing to try again.
    func testAStopTheEngineDoesNotKnowHasNoDepartures() async {
        let unknown = DepartureBoardLoader { _ in throw KanteError(reason: .refused, code: 5) }, down = DepartureBoardLoader { _ in throw KanteError(reason: .down) }
        for (boards, says) in [(unknown, "none"), (down, "unavailable")] {
            let m = NearbyDepartures(now: { [unowned self] in time }, ask: NearbyDepartures.asking(boards))
            await m.refresh(near: bern, directory: stops)
            XCTAssertEqual(shown(m), says)
            XCTAssertEqual(m.stops.first?.failed, says == "unavailable")
        }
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
        let again = Task { await m.again(near: nil, directory: stops) }
        while await boards.count == 0 { await Task.yield() }
        XCTAssertEqual(shown(m), "loading")
        await boards.answer()
        await again.value
        XCTAssertEqual(shown(m), "live")
        await boards.hold(false)
        await boards.fail(true)
        time += 3600 * 5
        await m.refresh(near: nil, directory: stops, force: true)
        await m.again(near: nil, directory: stops)
        XCTAssertEqual(shown(m), "unavailable", "no answer again")
    }

    func testLeftWhileStopsAreLookedUpNothingStaysGrey() async {
        let m = NearbyDepartures(now: { [unowned self] in time }, ask: { [boards] _ in try await boards.ask() })
        await boards.fail(true)
        await m.refresh(near: bern, directory: stops)
        XCTAssertEqual(shown(m), "unavailable")
        let left = Task { withUnsafeCurrentTask { $0?.cancel() }; await m.refresh(near: away, directory: stops) }
        await left.value
        XCTAssertEqual(shown(m), "unavailable")
        XCTAssertEqual(m.anchor?.latitude, bern.latitude, "the stops are still those of before")
        await boards.fail(false)
        await m.refresh(near: away, directory: stops)
        XCTAssertEqual(shown(m), "live")
        XCTAssertEqual(m.anchor?.latitude, away.latitude)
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
