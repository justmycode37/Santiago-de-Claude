// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the journey screens work out for themselves: rows in words, the scale of the meetings, the time asked for, a step's
/// place on the map, the calendar entry, crowding, and which departures a board lists.
final class JourneyScreensTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let bern = "st:Parentch:1:sloid:7000", olten = "st:Parentch:1:sloid:218", zurich = "st:Parentch:1:sloid:3000"
    private func north(_ metres: Double) -> CLLocationCoordinate2D {
        .init(
            latitude: 46.95 + metres / 111_195,
            longitude: 7.44
        )
    }

    /// Walk, IC 12:10 Bern–Olten 12:40, change, S3 12:50 Olten–Aarau 13:10, walk.
    private func timeline(_ change: (inout Kante_V1_Journey) -> Void = { _ in }) -> JourneyTimeline {
        var j = Fx.journey("two", [
            Fx.walk(.access, dep: Fx.at(4), arr: Fx.at(9), from: north(0), to: north(400)),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: bern, label: "7", dep: Fx.at(10), pos: north(400)),
                to: Fx.call(5, "Olten", id: olten, label: "4", arr: Fx.at(40), pos: north(5000))
            ),
            Fx.walk(.transfer, dep: Fx.at(40), arr: Fx.at(45), from: north(5000), to: north(5200)),
            Fx.ride(
                "s3",
                line: Fx.s3,
                headsign: "Aarau",
                from: Fx.call(2, "Olten", id: olten, label: "7", dep: Fx.at(50), pos: north(5200)),
                to: Fx.call(6, "Aarau", id: "st:Parentch:1:sloid:2113", label: "1", arr: Fx.at(70), pos: north(9000))
            ),
            Fx.walk(.egress, dep: Fx.at(70), arr: Fx.at(73), from: north(9000), to: north(9300)),
        ])
        change(&j)
        return JourneyTimeline(Journey(j), destination: "Home", via: nil, extraMin: 0)
    }
    private func context(_ minute: Int) -> SheetContext {
        SheetContext(now: Double(Fx.at(minute)))
    }

    // MARK: Rows

    func testARowInWords() {
        let row = timeline().row(context(0))
        XCTAssertEqual(
            row.spoken,
            "Leave in 4 min. Starts at 12:04. arrive 13:13. Walk 5 minutes, Train IC 8, Walk 5 minutes, Train S3. 1 h 09 min. 1 change. 10 min. Board 12:10, Platform 7"
        )
    }

    func testARowSaysThatItsNoticeIsTranslated() {
        var row = timeline().row(context(0))
        row.alert = ("Construction work", .warning)
        XCTAssertTrue(row.spoken.hasSuffix(". Construction work"), row.spoken)
        row.isAlertTranslated = true
        XCTAssertTrue(row.spoken.hasSuffix(". Construction work (Translated)"), row.spoken)
    }

    func testOnlyAFullTrainIsWorthAWordOnTheRow() {
        func crowd(_ a: Kante_V1_OccupancyLevel, _ b: Kante_V1_OccupancyLevel) -> Int? {
            timeline { $0.legs[1].ride.from.occupancy.second = a; $0.legs[3].ride.from.occupancy.second = b }
                .row(context(0)).crowd
        }
        XCTAssertNil(timeline().row(context(0)).crowd)
        XCTAssertNil(crowd(.low, .low))
        XCTAssertNil(crowd(.low, .medium))
        XCTAssertEqual(crowd(.high, .medium), 3)
        XCTAssertEqual(Crowding.word(3), "high")
        XCTAssertTrue(timeline { $0.legs[1].ride.from.occupancy.second = .high }.row(context(0)).spoken
            .contains("Crowding high"))
    }

    func testMeetingsShareOneScale() throws {
        func meeting(mine: Double, theirs: Double, at: Double, until: Double) -> Meeting {
            Meeting(
                stop: "Olten",
                at: at,
                until: until,
                tripID: "t",
                seq: 1,
                mineStart: mine,
                mineEnd: until,
                theirsStart: theirs,
                togetherS: until - at,
                extraS: 0,
                offered: true
            )
        }
        let a = meeting(mine: 100, theirs: 0, at: 500, until: 1000), b = meeting(
            mine: 200,
            theirs: 0,
            at: 600,
            until: 2000
        )
        let own = try XCTUnwrap(JoinScale(a, among: [a])), both = try XCTUnwrap(JoinScale(a, among: [a, b]))
        XCTAssertEqual([own.theirsStart, own.mineStart, own.meet, own.end], [0, 0.1, 0.5, 1])
        XCTAssertEqual([both.theirsStart, both.mineStart, both.meet, both.end], [0, 0.05, 0.25, 0.5])
        XCTAssertNil(JoinScale(meeting(mine: 5, theirs: 5, at: 5, until: 5), among: []))
    }

    // MARK: Time and via

    func testTheTimeSheetStartsWithTheJourneyOnShow() {
        let now = Date(kante: Fx.at(0)), asked = Date(kante: Fx.at(300)), start = Double(Fx.at(4)),
            end = Double(Fx.at(73))
        func open(_ arriveBy: Bool, _ q: JourneyTimeQuery) -> Date {
            JourneyTimeQuery.proposal(
                arriveBy: arriveBy,
                asked: q,
                start: start,
                end: end,
                now: now
            )
        }
        XCTAssertEqual(open(false, .init()), Date(kante: Fx.at(4)))
        XCTAssertEqual(open(true, .init()), Date(kante: Fx.at(73)))
        XCTAssertEqual(open(true, .picked(arriveBy: true, asked)), asked)
        XCTAssertEqual(open(false, .picked(arriveBy: true, asked)), Date(kante: Fx.at(4)))
        XCTAssertEqual(JourneyTimeQuery.proposal(arriveBy: false, asked: .init(), start: nil, end: nil, now: now), now)
    }

    func testTheDaysOfTheTimetableAreWhole() throws {
        let days = try XCTUnwrap(JourneyTimeQuery.covered(validFrom: "2026-12-13", validTo: "2027-12-11"))
        XCTAssertEqual(SwissTime.clock(days.lowerBound.kanteSeconds), "00:00")
        XCTAssertEqual(SwissTime.clock(days.upperBound.kanteSeconds), "23:59")
        XCTAssertNil(JourneyTimeQuery.covered(validFrom: "", validTo: "2027-12-11"))
        XCTAssertNil(JourneyTimeQuery.covered(validFrom: "2027-12-12", validTo: "2027-12-11"))
    }

    // MARK: Steps

    func testAStepsPlaceOnTheMap() {
        let t = timeline()
        XCTAssertEqual(t.steps.indices.map { t.part(ofStep: $0) }.prefix(5).map { $0 ?? -1 }, [0, 1, 2, 3, 4])
        XCTAssertNil(t.part(ofStep: 99))
        XCTAssertEqual(t.coordinates(ofStep: 1).first?.latitude ?? 0, north(400).latitude, accuracy: 1e-6)
        XCTAssertTrue(t.coordinates(ofStep: 99).isEmpty)
    }

    func testARidesVehicle() {
        let t = timeline(), now = Double(Fx.at(0))
        XCTAssertEqual(t.vehicle(ofRide: 0, now: now)?.hasPrefix("ic|"), true)
        XCTAssertNil(t.vehicle(ofRide: 5, now: now))
        XCTAssertNil(timeline { $0.legs[1].ride.tripID = "" }.vehicle(ofRide: 0, now: now))
    }

    func testTheCalendarEntry() {
        let e = timeline().event(from: "Your location")
        XCTAssertEqual(e.title, "Your location → Home")
        XCTAssertEqual([SwissTime.clock(e.start.kanteSeconds), SwissTime.clock(e.end.kanteSeconds)], ["12:04", "13:13"])
        XCTAssertEqual(e.location, "Bern")
        XCTAssertEqual(
            e.notes,
            "IC 8 → Zürich HB\n12:10 Bern, Platform 7\n12:40 Olten, Platform 4\n\nS3 → Aarau\n12:50 Olten, Platform 7\n13:10 Aarau, Platform 1"
        )
    }

    // MARK: Departures

    private func board(_ change: (inout Kante_V1_DeparturesResponse) -> Void = { _ in }) -> [BoardDeparture] {
        var res = Kante_V1_DeparturesResponse()
        res.quays = [("a", "7", 0.0), ("b", "8", 30)].map { id, label, m in
            .with { q in q.id = id; q.label = label; q.precision = .edge; q.pos = Kante_V1_Coord(north(m)) }
        }
        func dep(_ trip: String, _ minute: Int, _ quay: String) -> Kante_V1_Departure {
            .with { d in
                d.tripID = trip; d.serviceDate = "2026-12-08"; d.quayID = quay; d.line = Fx.s3; d.headsign = "Aarau"; d
                    .dep = Fx.at(minute); d.seq = 1
            }
        }
        res.departures = [dep("gone", -2, "a"), dep("one", 3, "a"), dep("two", 5, "b"), dep("three", 9, "a")]
        change(&res)
        return DepartureBoard.board(
            res,
            stop: BoardStop(edges: [.init(key: "7", coordinate: north(0)), .init(key: "8", coordinate: north(30))])
        )
    }
    private func list(_ b: [BoardDeparture], edge: DepartureList.Edge? = nil,
                      limit: Int = 6) -> DepartureList
    {
        DepartureList(
            b,
            edge: edge,
            now: Date(kante: Fx.at(0)),
            limit: limit
        )
    }

    func testAWholeStopSaysEachPlatform() {
        let all = list(board(), limit: 2)
        XCTAssertEqual(all.rows.map(\.platform), ["7", "8"])
        XCTAssertEqual(all.rows.map(\.vehicle), ["one|2026-12-08", "two|2026-12-08"])
        XCTAssertNil(all.note)
        XCTAssertTrue(all.hasMore)
        XCTAssertFalse(list(board()).hasMore)
        XCTAssertEqual(DepartureBoard.choices(board()), ["7", "8"])
    }

    func testAPlatformListsItsOwnAndThoseMovedAway() {
        let seven = list(board(), edge: .init(key: "7", points: [0]))
        XCTAssertEqual(seven.rows.map(\.departure.api.tripID), ["one", "three"])
        XCTAssertEqual(seven.rows.map(\.platform), [nil, nil])
        let moved = list(board { $0.departures[2].plannedLabel = "7" }, edge: .init(key: "7", points: [0]))
        XCTAssertEqual(moved.rows.map(\.departure.api.tripID), ["one", "two", "three"])
        XCTAssertEqual(moved.rows[1].platform, "8")
        XCTAssertEqual(moved.rows[1].insteadOf, "7")
    }

    func testTwoPointsOfOneName() {
        func edge(_ key: String, _ m: Double) -> PlatformEdge {
            PlatformEdge(
                ref: key,
                key: key,
                bearing: nil,
                recordedBearing: false,
                level: nil,
                longitude: north(m).longitude,
                latitude: north(m).latitude
            )
        }
        let all = [edge("A", 0), edge("B", 20), edge("A", 60)]
        // the chip means both, a point tapped on the map only that one
        XCTAssertEqual(DepartureList.Edge("A", of: all).points, [0, 2])
        XCTAssertEqual(DepartureList.Edge("A", of: all, near: north(55)).points, [2])
        XCTAssertEqual(DepartureList.Edge("Gleis 9", of: all), .init(key: "9", points: []))
        var two = board()
        for i in two.indices { two[i].edges = i % 2 == 0 ? [0] : [2] }
        XCTAssertEqual(list(two, edge: .init(key: "A", points: [0, 2])).rows.count, 3)
        XCTAssertEqual(list(two, edge: .init(key: "A", points: [2])).rows.map(\.departure.api.tripID), ["one", "three"])
    }

    func testAPlatformWithoutDeparturesShowsTheOthers() {
        let none = list(board { $0.departures.removeAll { $0.quayID == "a" } }, edge: .init(key: "7", points: [0]))
        XCTAssertEqual(none.note, "From other platforms:")
        XCTAssertEqual(none.rows.map(\.platform), ["8"])
        let empty = list([])
        XCTAssertEqual(empty.note, "No departures in the next hours.")
        XCTAssertTrue(empty.rows.isEmpty)
    }
}
