// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// A stop's board: which boarding point each departure is at, what is kept of it, and what is asked for
/// (apps/web/src/engine-departures.ts, apps/web/tests/test_engine_journeys.mts).
final class DepartureBoardTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let a = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), b = CLLocationCoordinate2D(
        latitude: 46.95,
        longitude: 7.4404
    )
    private var stop: BoardStop { BoardStop(edges: [.init(key: "A", coordinate: a), .init(key: "B", coordinate: b)]) }

    private func quay(
        _ id: String,
        _ label: String,
        _ at: CLLocationCoordinate2D,
        _ precision: Kante_V1_QuayPrecision = .edge
    ) -> Kante_V1_Quay {
        .with { $0.id = id; $0.label = label; $0.precision = precision; $0.pos = Kante_V1_Coord(at) }
    }
    private func departure(_ quay: String, _ seq: UInt32, _ inMin: Int, cancelled: Bool = false,
                           planned: String? = nil) -> Kante_V1_Departure
    {
        .with {
            $0.quayID = quay; $0.tripID = "t\(seq)"; $0.serviceDate = "2026-12-08"; $0.seq = seq; $0.dep = Fx
                .at(inMin); $0.cancelled = cancelled
            $0.headsign = "There"; $0.line = Fx.line("\(seq)", category: "B", mode: .bus)
            if let planned { $0.plannedLabel = planned }
        }
    }
    private func trips(_ b: [BoardDeparture]?) -> String? {
        b?.map { $0.api.tripID }.joined(separator: " ")
    }

    private actor Engine {
        var asked: [Kante_V1_DeparturesRequest] = [], error: KanteError?, cancelled = false
        let answer: @Sendable (Kante_V1_DeparturesRequest, Bool) -> Kante_V1_DeparturesResponse
        init(_ answer: @escaping @Sendable (Kante_V1_DeparturesRequest, Bool) -> Kante_V1_DeparturesResponse) {
            self.answer = answer
        }
        func get(_ r: Kante_V1_DeparturesRequest) throws -> Kante_V1_DeparturesResponse {
            asked
                .append(r); if let error { throw error }; return answer(
                r,
                cancelled
            )
        }
        func set(error: KanteError?) {
            self.error = error; asked = []
        }
        func clear(cancelled: Bool = false) {
            asked = []; self.cancelled = cancelled
        }
    }
    private nonisolated final class Clock: @unchecked Sendable { var t: Date; init(_ t: Date) {
        self.t = t
    } }

    /// Bern, Zytglogge: a tram 9 added on the day came as a bus of nobody's and was petrol next to the yellow ones.
    func testAnAddedRideIsOfTheOperatorOfItsLine() {
        func line(_ name: String, _ op: String, _ mode: Kante_V1_Mode, _ category: String = "") -> Kante_V1_Line {
            .with { $0.name = name; $0.operator = op; $0.mode = mode; $0.category = category }
        }
        func added(_ l: Kante_V1_Line, to others: [Kante_V1_Line]) -> String {
            let board = DepartureBoard
                .board(.with { $0.departures = ([l] + others).enumerated().map { i, l in
                    .with { $0.line = l; $0.dep = Fx.at(i) }
                } })
            return board[0].line.operator
        }
        let tram = line("9", "SVB", .tram, "T"), extra = line("9", "", .bus)
        XCTAssertEqual(added(extra, to: [tram, tram]), "SVB")
        XCTAssertEqual(added(extra, to: [tram, line("9", "RBS", .bus, "B")]), "RBS", "the same mode counts first")
        XCTAssertEqual(added(extra, to: [tram, line("9", "RBS", .tram, "T")]), "", "two operators: not known which")
        XCTAssertEqual(
            added(extra, to: [line("19", "SVB", .bus, "B"), line("9", "BLS", .rail, "R")]),
            "",
            "another line"
        )
        XCTAssertEqual(added(line("9", "RBS", .bus, "B"), to: [tram]), "RBS", "its own stays")
    }

    /// A stop left open on a page that is not looked at asks for nothing; back in front it is a new turn, which asks at once.
    func testABoardAsksOnlyWhileItIsLookedAt() {
        let open = BoardTurn(stop: "st:8507000")
        var away = open, back = open
        away.isLookedAt = false
        XCTAssertTrue(open.asks)
        XCTAssertFalse(away.asks)
        XCTAssertNotEqual(open, away)
        back.isInBackground = true
        XCTAssertFalse(back.asks)
        XCTAssertNotEqual(open, back)
        XCTAssertNotEqual(open, BoardTurn(stop: "st:8507000", isOnline: false), "back online it asks at once")
    }

    /// The asking itself: at once, again after every pause, and no more once its task is cancelled, as SwiftUI does with a turn that is over.
    func testATurnAsksUntilItIsOver() async {
        var asked = 0, pauses: [Double] = []
        await BoardTurn(stop: "b", isLookedAt: false).run(pause: { _ in }) { asked += 1 }
        XCTAssertEqual(asked, 0, "nobody looks")
        await BoardTurn(stop: "b", isInBackground: true).run(pause: { _ in }) { asked += 1 }
        XCTAssertEqual(asked, 0)
        for turn in 1 ... 2 {
            (asked, pauses) = (0, [])
            let task = Task {
                await BoardTurn(stop: "b").run(pause: { s in
                    XCTAssertEqual(asked, pauses.count + 1, "asked before it waits")
                    pauses.append(s)
                    if pauses.count == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                    precondition(pauses.count < 4, "a turn that is over goes on asking")
                }) { asked += 1 }
            }
            await task.value
            XCTAssertEqual(asked, 3, "turn \(turn)")
            XCTAssertEqual(pauses, [30, 30, 30])
        }
    }

    func testTheLastMinuteIsKeptAndABoardingPointToppedUp() async throws {
        let quays = [quay("qA", "A", a), quay("qB", "B", b)], stop = stop, clock = Clock(Date(kante: Fx.noon))
        let first = [departure("qA", 1, 5), departure("qB", 2, 7)], more = departure("qA", 3, 30), off = departure(
            "qB",
            4,
            9,
            cancelled: true,
            planned: "A"
        )
        let e = Engine { r, cancelled in
            .with {
                $0.quays = quays
                $0.departures = first + (cancelled ? [off] : [])
                if r.hasTopUp { $0.topUps = [
                    .with { $0.quayID = "qA"; $0.departures = [more] },
                    .with { $0.quayID = "qB" }
                ] }
            }
        }
        let boards = DepartureBoardLoader(now: { clock.t }) { try await e.get($0) }
        let none = await boards.recent("st:1", at: stop, edges: [0])
        XCTAssertNil(none)
        let one = try await boards.load("st:1", at: stop, edges: [0]), n = await e.asked.count
        XCTAssertEqual([trips(one), "\(n)"], ["t1 t2 t3", "1"])
        await e.clear()
        let kept = await boards.recent("st:1", at: stop, edges: [0]), other = await boards.recent(
            "st:1",
            at: stop,
            edges: [1]
        ), all = await boards.recent("st:1", at: stop)
        XCTAssertEqual([trips(kept), trips(other), trips(all)], ["t1 t2 t3", "t1 t2", "t1 t2"])
        XCTAssertEqual(other?.map(\.edges), [[0], [1]])
        clock.t += 61
        let old = await boards.recent("st:1", at: stop, edges: [0])
        XCTAssertNil(old)
        await e.clear(cancelled: true)
        let c = try await boards.load("st:3", at: stop)
        XCTAssertEqual(trips(c), "t1 t2 t4")
        XCTAssertEqual(c.map(\.cancelled), [false, false, true])
        XCTAssertEqual(c.map(\.platform), ["A", "B", "B"])
        XCTAssertEqual(c.map(\.plannedPlatform), [nil, nil, "A"])
    }

    /// Live data goes and comes again: the timetable alone does not know what is cancelled.
    func testWhatIsCancelledStaysSoWithoutLiveData() async throws {
        nonisolated final class Said: @unchecked Sendable { var r = Kante_V1_DeparturesResponse() }
        let clock = Clock(Date(kante: Fx.noon)), said = Said(), boards = DepartureBoardLoader(now: { clock.t }) { _ in
            said.r
        }
        let planned = [departure("qA", 1, 5), departure("qA", 2, 7)]
        func off(_ isLive: Bool, _ list: [Kante_V1_Departure]) async throws -> [Bool] {
            said.r = .with { $0.realtime = isLive; $0.departures = list }
            return try await boards.load("st:1").map(\.cancelled)
        }
        var now = try await off(true, [departure("qA", 1, 5, cancelled: true), planned[1]])
        XCTAssertEqual(now, [true, false])
        now = try await off(false, planned)
        XCTAssertEqual(now, [true, false])
        let kept = await boards.answer("st:1"), other = try XCTUnwrap(planned.first)
        XCTAssertEqual(kept?.departures.map(\.cancelled), [true, false], "so it is kept, too")
        // another day, and another stop of the same trip
        var tomorrow = other, next = other
        tomorrow.serviceDate = "2026-12-09"
        next.seq = 9
        now = try await off(false, [other, tomorrow, next])
        XCTAssertEqual(now.filter { $0 }.count, 1)
        // asked for elsewhere, and in the departures of one platform
        let marked = await boards.marked(.with { $0.topUps = [.with { $0.departures = planned }] })
        XCTAssertEqual(marked.topUps.first?.departures.map(\.cancelled), [true, false])
        now = try await off(true, planned)
        XCTAssertEqual(now, [false, false], "it runs after all")
        now = try await off(false, planned)
        XCTAssertEqual(now, [false, false])
        // over: nothing is known of it any more
        _ = try await off(true, [departure("qA", 1, 5, cancelled: true)])
        clock.t += 5 * 60 + 61
        now = try await off(false, planned)
        XCTAssertEqual(now, [false, false])
    }

    func testWhatHasLeftIsNotShownAgain() async throws {
        let clock = Clock(Date(kante: Fx.noon)), quays = [quay("qA", "A", a)], one = departure("qA", 1, 0)
        let boards = DepartureBoardLoader(now: { clock.t }) { _ in .with { $0.quays = quays; $0.departures = [one] } }
        _ = try await boards.load("st:1")
        clock.t += 30
        let left = await boards.recent("st:1")
        XCTAssertNil(left)
    }

    func testOnlyAnUnknownStationIsRememberedAsOne() async throws {
        let e = Engine { _, _ in .init() }, boards = DepartureBoardLoader { try await e.get($0) }
        await e.set(error: KanteError(reason: .refused, code: 3, message: "time out of range"))
        let thrown = try? await boards.load("st:Parent1")
        XCTAssertNil(thrown, "the time refused: said")
        await e.set(error: nil)
        _ = try await boards.load("st:Parent1")
        let again = await e.asked.map(\.station)
        XCTAssertEqual(again, ["st:Parent1"], "then asked again")
        for (i, error) in [
            KanteError(reason: .refused, code: 3, message: "unknown station"),
            KanteError(reason: .refused, code: 5)
        ].enumerated() {
            await e.set(error: error)
            let id = "st:Parent\(i + 2)", first = try await boards.load(id), second = try await boards.load(id),
                asked = await e.asked.map(\.station)
            XCTAssertEqual([first.count, second.count], [0, 0])
            XCTAssertEqual(asked, [id, "st:\(i + 2)"], "with and without the parent, once")
        }
    }

    // MARK: Boarding points

    func testABoardingPointByItsLetterElseByItsPlace() {
        let near = CLLocationCoordinate2D(latitude: 46.95005, longitude: 7.442)
        var s = stop
        s.edges.append(.init(key: "", coordinate: CLLocationCoordinate2D(latitude: 46.95, longitude: 7.442)))
        let at = DepartureBoard.edges(
            of: [quay("a", "a", b), quay("n", "", near), quay("far", "", a), quay("c", "C", near), quay(
                "st",
                "A",
                a,
                .station
            )],
            at: s
        )
        XCTAssertEqual(at, ["a": [0], "n": [2], "far": [], "c": [2], "st": []])
    }

    func testTwoOfOneLetterByWhereTheyAre() {
        let s = BoardStop(edges: [.init(key: "A", coordinate: a), .init(key: "A", coordinate: b)])
        XCTAssertEqual(DepartureBoard.edges(of: [quay("1", "A", a), quay("2", "A", b)], at: s), ["1": [0], "2": [1]])
        XCTAssertEqual(
            DepartureBoard.edges(of: [quay("1", "A", a)], at: s),
            ["1": [0, 1]],
            "one served: the other is its too"
        )
        XCTAssertEqual(
            DepartureBoard.edges(of: [quay("1", "A", a), quay("2", "A", b, .edgeAtStation)], at: s),
            ["1": [0, 1], "2": [0, 1]]
        )
    }

    /// (the home sheet's rows too)
    func testTwoDirectionsWithoutHeadsignsAreTwoServices() {
        var res = Kante_V1_DeparturesResponse(), there = departure("q", 1, 5), back = departure("q", 1, 6)
        (there.headsign, there.towards, back.headsign, back.towards) = ("", "Wabern", "", "Wankdorf")
        res.departures = [there, back]
        XCTAssertEqual(
            DepartureBoard.services(DepartureBoard.board(res), now: Date(kante: Fx.noon)).map(\.towards),
            ["Wabern", "Wankdorf"]
        )
    }

    func testTheServicesOfAStopOnceEach() {
        var res = Kante_V1_DeparturesResponse()
        res.departures = [
            departure("q", 1, -2),
            departure("q", 1, 5),
            departure("q", 1, 15),
            departure("q", 2, 6),
            departure("q", 1, 25, cancelled: true)
        ]
        let s = DepartureBoard.services(DepartureBoard.board(res), now: Date(kante: Fx.noon))
        XCTAssertEqual(s.map { "\($0.line.number) \($0.cancelled)" }, ["1 false", "2 false", "1 true"])
    }
}
