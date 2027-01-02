// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyTimeTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testOvernightWindowUsesTheSameStartAndEndInBothDirections() throws {
        let start = try XCTUnwrap(SwissTime.moment(date: "2027-01-05", time: "23:40"))
        let end = try XCTUnwrap(SwissTime.moment(date: "2027-01-06", time: "00:25"))
        let leave = JourneyTimeQuery(date: start, windowS: 2700)
        let arrive = JourneyTimeQuery(arriveBy: true, date: end, windowS: 2700)
        XCTAssertEqual(leave.start, arrive.start)
        for q in [leave, arrive] {
            XCTAssertTrue(q.title.contains("23:40–00:25 +1"))
            XCTAssertEqual(try JSONDecoder().decode(JourneyTimeQuery.self, from: JSONEncoder().encode(q)), q)
        }
    }

    func testDurations() {
        XCTAssertEqual(SwissTime.shortDuration(0), "0 min")
        XCTAssertEqual(SwissTime.shortDuration(20), "< 1 min", "never 0 min for a time that is not zero")
        XCTAssertEqual(SwissTime.shortDuration(60), "1 min")
        XCTAssertEqual(SwissTime.shortDuration(23 * 60 + 20), "23 min")
        XCTAssertEqual(SwissTime.shortDuration(65 * 60), "1 h 05 min")
        XCTAssertEqual(SwissTime.shortDuration(120 * 60), "2 h")
        XCTAssertEqual(SwissTime.exactDuration(45), "45 s")
        XCTAssertEqual(SwissTime.exactDuration(75), "1 min 15 s")
        XCTAssertEqual(SwissTime.exactDuration(150), "2 min")
        XCTAssertEqual(SwissTime.exactDuration(65 * 60 + 40), "1 h 05 min")
    }

    /// In the language of the app, whatever the phone's: the system's short units where the app has no words of its own.
    func testLengthsOfTimeInOtherLanguages() throws {
        let before = AppText.shared.table
        defer { AppText.shared.table = before }
        for code in ["ar", "ja", "ru"] {
            let language = try XCTUnwrap(AppLanguage.of(code))
            AppText.shared.table = .init(language: language, bundle: before.bundle)
            let all = [
                SwissTime.minutes(23),
                SwissTime.shortDuration(20),
                SwissTime.shortDuration(65 * 60),
                SwissTime.shortDuration(7200),
                SwissTime.exactDuration(75)
            ]
            for s in all { XCTAssertNil(s.firstMatch(of: #/[a-z]/#), "\(code): \(s)"); XCTAssertLessThan(
                s.count,
                13,
                "\(code): short enough for a row: \(s)"
            ) }
            XCTAssertTrue(all[2].contains("05"), all[2])
        }
    }

    func testTheClockIsSwiss() {
        // 11:00 UTC is 12:00 in winter, 13:00 in summer
        XCTAssertEqual(SwissTime.clock(Fx.noon), "12:00")
        XCTAssertEqual(SwissTime.clock(1_783_504_800), "12:00")
        XCTAssertEqual(SwissTime.clock(optional: nil), "--:--")
        XCTAssertEqual(SwissTime.clock(optional: Fx.at(5)), "12:05")
    }

    /// Without a locale of its own a formatter writes the phone's digits, and "2:05 PM" on a phone set to 12 hours: the time picked
    /// was then read as none.
    func testTheClockIsTheSameOnEveryPhone() async {
        for f in ["HH:mm", "yyyy-MM-dd"].map(SwissTime.posix) {
            XCTAssertEqual(f.locale.identifier, "en_US_POSIX")
            XCTAssertEqual(f.timeZone, SwissTime.zone)
        }
        // 25 October 2026, 02:45 comes twice: the second is known by how the moment reads
        let second = Date(timeIntervalSince1970: 1_792_892_700)
        XCTAssertEqual(SwissTime.moment(date: "2026-10-25", time: "02:45", hint: second), second)
        // asked for by many at once
        let read = await withTaskGroup(of: String.self) { g in
            for i in 0 ..<
                200 { g.addTask { SwissTime.clock(Fx.at(i % 60)) + " " + SwissTime.date(Date(kante: Fx.at(i % 60))) } }
            return await g.reduce(into: Set<String>()) { $0.insert($1) }
        }
        XCTAssertEqual(read, Set((0 ..< 60).map { String(format: "12:%02d 2026-12-08", $0) }))
    }

    func testDayLabels() {
        let now = Date(kante: Fx.noon)
        XCTAssertEqual(SwissTime.dayLabel(Date(kante: Fx.at(60)), now: now), "Today")
        XCTAssertEqual(SwissTime.dayLabel(Date(kante: Fx.noon + 86400), now: now), "Tomorrow")
        XCTAssertEqual(SwissTime.dayLabel(Date(kante: Fx.noon - 86400), now: now), "Yesterday")
        XCTAssertEqual(SwissTime.dayLabel(Date(kante: Fx.noon + 3 * 86400), now: now), "Fri 11 Dec")
        // 23:30 Swiss is still today, though UTC says 22:30
        XCTAssertEqual(SwissTime.dayLabel(Date(kante: Fx.noon + 11 * 3600 + 1800), now: now), "Today")
        XCTAssertEqual(SwissTime.date(Date(kante: Fx.noon)), "2026-12-08")
    }

    func testTheTimeQueryTitle() {
        XCTAssertEqual(JourneyTimeQuery().title, "Leave now")
        XCTAssertTrue(JourneyTimeQuery().isNow)
        let today = Date()
        let q = JourneyTimeQuery(arriveBy: true, date: today)
        XCTAssertTrue(q.title.hasPrefix("Arrive by \(SwissTime.clock(today.kanteSeconds))"), q.title)
    }

    func testLateMinutesNeedAForecastBesideTheTimetable() {
        let late = Fx.call(1, "A", label: "1", dep: Fx.at(5, 100), aimedDep: Fx.at(5), live: true)
        XCTAssertEqual(late.lateMinutes(arrival: false), 1, "9:05 and 1 minute is 9:06, which is shown")
        // the time and the minutes beside it are of the same minute: no "9:05 +1" beside a planned 9:05
        for s in stride(from: -200, through: 400, by: 7) {
            let c = Fx.call(1, "A", label: "1", dep: Fx.at(5, s), aimedDep: Fx.at(5), live: true)
            XCTAssertEqual(Int(c.dep / 60), Int(c.aimedDep / 60) + c.lateMinutes(arrival: false))
        }
        let onTime = Fx.call(1, "A", label: "1", dep: Fx.at(5), live: true)
        XCTAssertEqual(onTime.lateMinutes(arrival: false), 0)
        let timetable = Fx.call(1, "A", label: "1", dep: Fx.at(9), aimedDep: Fx.at(5), live: false)
        XCTAssertEqual(timetable.lateMinutes(arrival: false), 0, "no live data")
        var extra = Fx.call(1, "A", label: "1", dep: Fx.at(9), live: true)
        extra.clearAimedDep()
        XCTAssertEqual(
            extra.lateMinutes(arrival: false),
            0,
            "an extra journey has no timetable time to be late against"
        )
    }

    func testBoardingPointsInWords() {
        let train = ShownLine(Fx.ic, to: "")
        let c = Fx.call(1, "Bern", label: "7", sectors: "AB", dep: Fx.at(0))
        XCTAssertEqual(QuayText.title(c, line: train), "Platform 7 · sectors A–B")
        XCTAssertEqual(
            QuayText.title(Fx.call(1, "Bern", label: "7", sectors: "B", dep: Fx.at(0)), line: train),
            "Platform 7 · sector B"
        )
        XCTAssertEqual(QuayText.title(Fx.call(1, "Bern", label: "H", dep: Fx.at(0)), line: train), "Platform H")
        XCTAssertNil(
            QuayText.title(Fx.call(1, "Bern", label: "", dep: Fx.at(0)), line: train),
            "the engine only knows the stop"
        )
        XCTAssertEqual(
            QuayText.title(Fx.call(1, "X", label: "B", dep: Fx.at(0)), line: ShownLine(Fx.tram9, to: "")),
            "Bay B"
        )
        XCTAssertEqual(QuayText.noun(for: ShownLine(Fx.line("3", category: "BAT", mode: .boat), to: "")), "Pier")
        XCTAssertEqual(QuayText.split("7A-D").sectors, "A–D")
        XCTAssertEqual(QuayText.split("12AB").num, "12")
        XCTAssertEqual(QuayText.split("H").sectors, "")
        XCTAssertEqual(QuayText.level(-1), "−1")
        XCTAssertEqual(QuayText.level(2), "2")
        var floor = Fx.call(1, "Bern", label: "4", dep: Fx.at(0))
        floor.quay.level = -1
        XCTAssertEqual(QuayText.detail(floor), "floor −1")
    }

    func testDepartureBoard() {
        var res = Kante_V1_DeparturesResponse()
        var q = Kante_V1_Quay(); q.id = "q7"; q.label = "7"; q.sectors = "AB"; q.precision = .edge
        var qs = Kante_V1_Quay(); qs.id = "qs"; qs.label = ""; qs.precision = .station
        res.quays = [q, qs]
        func dep(
            _ id: String,
            _ line: Kante_V1_Line,
            to: String,
            at: UInt32,
            aimed: UInt32? = nil,
            live: Bool = false,
            quay: String = "q7",
            cancelled: Bool = false,
            number: String? = nil
        ) -> Kante_V1_Departure {
            var d = Kante_V1_Departure()
            d.tripID = id; d.line = line; d.headsign = to; d.dep = at; d.live = live; d.quayID = quay; d
                .cancelled = cancelled
            if let aimed { d.aimedDep = aimed }
            if let number { d.number = number }
            return d
        }
        res.departures = [
            dep(
                "b",
                Fx.line("IC1", category: "IC", mode: .rail),
                to: "Zürich HB",
                at: Fx.at(9, 10),
                aimed: Fx.at(5, 50),
                live: true
            ),
            dep("a", Fx.line("S3", category: "S", mode: .rail), to: "Belp", at: Fx.at(2), quay: "qs"),
            dep("c", Fx.line("", category: "IC", mode: .rail), to: "Basel", at: Fx.at(12), number: "1345"),
            dep("d", Fx.tram9, to: "Wabern", at: Fx.at(14), cancelled: true),
            dep(
                "e",
                Fx.line("10", category: "B", mode: .bus),
                to: "Ostermundigen",
                at: Fx.at(16),
                aimed: Fx.at(18),
                live: true
            ),
        ]
        let board = DepartureBoard.board(res)
        XCTAssertEqual(
            board.map(\.id.first),
            ["a", "b", "c", "d", "e"].map { Character($0) }.map { Optional($0) },
            "soonest first"
        )
        XCTAssertEqual(board[0].line.label, "S3")
        XCTAssertNil(board[0].platform, "the engine only knows the stop")
        XCTAssertEqual(board[1].line.label, "IC 1")
        XCTAssertEqual(board[1].platform, "7AB")
        XCTAssertEqual(board[1].lateMinutes, 4)
        XCTAssertEqual(board[2].line.label, "IC 1345", "a train without a line number goes by its train number")
        XCTAssertEqual(board[3].line.label, "9")
        XCTAssertEqual(board[3].noun, "Bay")
        XCTAssertTrue(board[3].cancelled)
        XCTAssertEqual(board[4].lateMinutes, -2)
        XCTAssertEqual(DepartureBoard.platforms(board), ["7AB"])
        let now = Date(kante: Fx.noon)
        XCTAssertEqual(DepartureBoard.countdown(Date(kante: Fx.at(0, 20)), now: now), "now")
        XCTAssertEqual(DepartureBoard.countdown(Date(kante: Fx.at(3)), now: now), "3 min")
        XCTAssertEqual(DepartureBoard.countdown(Date(kante: Fx.at(75)), now: now), "1 h 15 min")
        XCTAssertEqual(DepartureBoard.countdown(Date(kante: Fx.at(-5)), now: now), "left")
    }

    func testTheGeometryOfAJourneyAndTheRegionToFitIt() {
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(5), pos: .init(latitude: 46.95, longitude: 7.44))
        let z = Fx.call(2, "Z", label: "2", arr: Fx.at(30), pos: .init(latitude: 47.38, longitude: 8.54))
        var ride = Fx.ride("t", line: Fx.ic, headsign: "Z", from: a, to: z)
        // no path from the engine: straight through the stops
        var j = Journey(Fx.journey("j", [Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(4), approximate: true), ride]))
        var segs = JourneyGeometry.segments(of: j)
        XCTAssertEqual(segs.count, 2)
        XCTAssertTrue(segs[0].approximate, "a walk with no path is a straight line")
        XCTAssertEqual(segs[1].coordinates.count, 2)
        // with a path
        ride.ride.path = Polyline.encode([
            .init(latitude: 46.95, longitude: 7.44),
            .init(latitude: 47.1, longitude: 7.9),
            .init(latitude: 47.38, longitude: 8.54)
        ])
        j = Journey(Fx.journey("j", [ride]))
        segs = JourneyGeometry.segments(of: j)
        XCTAssertEqual(segs[0].coordinates.count, 3)
        XCTAssertEqual(segs[0].coordinates[1].latitude, 47.1, accuracy: 1e-6)
        // the region keeps the points in the upper part of the map
        let r = JourneyGeometry.region(JourneyGeometry.coordinates(of: j), bottom: 0.4)!
        XCTAssertGreaterThan(r.latSpan, 0.43)
        XCTAssertLessThan(
            r.center.latitude,
            (46.95 + 47.38) / 2,
            "the centre is lower than the points': they sit above the sheet"
        )
        XCTAssertNil(JourneyGeometry.region([]))
    }

    func testAPickedTimeIsToTheMinute() {
        let opened = Date(timeIntervalSince1970: 1_800_000_000 + 37.5) // 37.5 s into a minute
        let q = JourneyTimeQuery.picked(arriveBy: true, opened)
        XCTAssertTrue(q.arriveBy)
        XCTAssertEqual(q.date?.timeIntervalSince1970, 1_800_000_000)
        XCTAssertEqual(q.date?.kanteSeconds.isMultiple(of: 60), true)
    }
}
