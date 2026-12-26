import XCTest
@testable import Santiago
// LOGIC_TEST

final class OnboardingTests: XCTestCase {
    // MARK: The film

    func testTheShotsAreAsLongAsTheFilmIs() throws {
        struct Plan: Decodable { struct Shot: Decodable { var name: String, seconds: Double }; var shots: [Shot] }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: RepoFiles.root.appending(path: "ios/scripts/tour-film.json")))
        XCTAssertEqual(plan.shots.map(\.name), TourShot.allCases.map(\.rawValue))
        XCTAssertEqual(plan.shots.map(\.seconds), TourShot.allCases.map(\.seconds))
        XCTAssertLessThan(TourReel.end, 30, "the trip takes less than half a minute")
    }

    func testThePagesOfTheTripPlayAllOfTheFilm() {
        var end = 0.0
        for page in TourPage.allCases {
            guard let span = TourReel.span(of: page) else { continue }
            XCTAssertEqual(span.lowerBound, end, "\(page) goes on where the one before it was")
            XCTAssertEqual(TourReel.shot(at: span.upperBound - 0.05), TourReel.rest(of: page), "it stays on its last picture")
            end = span.upperBound
        }
        XCTAssertEqual(end, TourReel.end)
        XCTAssertEqual(TourReel.shot(at: TourReel.end + 5), .arrival)
        // (a page without a part of its own keeps the picture of the one before)
        for (before, page) in zip(TourPage.allCases, TourPage.allCases.dropFirst()) where TourReel.span(of: page) == nil {
            XCTAssertEqual(TourReel.rest(of: page), TourReel.rest(of: before), "\(page)")
        }
    }

    func testTheGuideCountsDownToThePlatform() {
        let walk = TourReel.span(of: .walk)!, times = Array(stride(from: walk.lowerBound, to: walk.upperBound, by: 1.0 / 30)), metres = times.map(TourReel.metres)
        XCTAssertEqual(metres.first, 170)
        XCTAssertEqual(metres.last, 0)
        XCTAssertEqual(metres, metres.sorted(by: >), "never back")
        XCTAssertTrue(metres.allSatisfy { $0.truncatingRemainder(dividingBy: 10) == 0 })
        XCTAssertEqual(times.filter { TourReel.card(at: $0) == .way }.map(TourReel.metres).min(), 30, "nearer than that one is there, as on a real way")
        XCTAssertEqual(times.map(TourReel.card).reduce(into: [TourCard]()) { if $0.last != $1 { $0.append($1) } }, TourCard.allCases)
    }

    // MARK: Which pages, and when

    func testWhatIsAnsweredIsNotAskedAgain() {
        XCTAssertEqual(TourPlan.pages(asksLocation: true, hasHome: false, hasWork: false), TourPage.allCases)
        XCTAssertEqual(TourPlan.pages(asksLocation: false, hasHome: true, hasWork: true), [.hello, .search, .leave, .walk, .ride, .arrived, .pace, .ticket, .look])
        XCTAssertTrue(TourPlan.pages(asksLocation: false, hasHome: true, hasWork: false).contains(.places), "work is still to be said")
        XCTAssertEqual(TourPlan.pages(asksLocation: true, hasHome: true, hasWork: true).last, .location, "the question comes last")
    }

    func testItComesByItselfOnTheVeryFirstStartOnly() {
        XCTAssertTrue(TourPlan.comesByItself(isUsed: false, asksLocation: true, isOpenedFor: false))
        XCTAssertFalse(TourPlan.comesByItself(isUsed: true, asksLocation: true, isOpenedFor: false), "who has the app already")
        XCTAssertFalse(TourPlan.comesByItself(isUsed: false, asksLocation: false, isOpenedFor: false), "the system's question has its answer")
        XCTAssertFalse(TourPlan.comesByItself(isUsed: false, asksLocation: true, isOpenedFor: true), "a link opened it")
    }

    // MARK: Its journeys

    private func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    private func clock(_ d: Date) -> String { SwissTime.clock(d) }

    func testTheTrainsAreNeverInThePast() {
        for now in ["2026-12-28T00:10:00+01:00", "2026-12-28T06:50:00+01:00", "2026-12-28T11:58:00+01:00", "2026-12-28T18:58:00+01:00", "2027-03-28T01:30:00+01:00", "2027-07-01T23:59:00+02:00"].map(at) {
            let found = TourTrips.next(after: now)
            XCTAssertEqual(found.count, 3)
            XCTAssertEqual(found.map(\.leaves), found.map(\.leaves).sorted())
            for t in found {
                for kmh in Settings.speedPresets.map(\.kmh) { XCTAssertGreaterThan(TourTrips.leave(for: t, kmh: kmh), now, "there is time to walk to it") }
                let c = SwissDate.calendar.dateComponents([.hour, .minute], from: t.leaves)
                XCTAssertTrue([2, 31].contains(c.minute!))
                XCTAssertTrue(TourTrips.hours.contains(c.hour!))
            }
        }
        // (in the evening: tomorrow's first ones)
        XCTAssertEqual(TourTrips.next(after: at("2026-12-28T19:40:00+01:00")).first?.leaves, at("2026-12-29T07:02:00+01:00"))
    }

    /// As the timetable has them (transport.opendata.ch, Monday 28 December 2026).
    func testTheTrainsAreTheTimetables() {
        let day = TourTrips.next(after: at("2026-12-28T04:00:00+01:00"), count: 26)
        XCTAssertEqual(day.prefix(4).map { "\(clock($0.leaves)) \($0.platform) \($0.line) \($0.toward) \(clock(TourTrips.arrives($0))) \($0.platformThere)" },
                       ["07:02 4 IC8 Romanshorn 07:58 34", "07:31 6 IC1 St. Gallen 08:28 33", "08:02 4 IC81 Romanshorn 08:58 34", "08:31 7 IC1 St. Gallen 09:28 33"])
        XCTAssertEqual(day.filter { $0.line == "IC1" }.map(\.platform), ["6", "7", "8", "8", "8", "8", "7", "8", "8", "8", "8", "8", "8"])
        XCTAssertEqual(day.last.map { clock($0.leaves) }, "19:31")
        let film = TourTrips.filmed(on: at("2026-12-28T21:41:00+01:00"))
        XCTAssertEqual([clock(film.leaves), film.platform, clock(TourTrips.arrives(film))], ["09:31", "8", "10:28"], "as the film's clocks")
    }

    func testTheWalkIsIncluded() throws {
        let now = at("2026-12-28T09:05:00+01:00"), j = try XCTUnwrap(TourTrips.journeys(now: now, kmh: 4.7).first)
        XCTAssertEqual(j.api.legs.count, 2)
        let walk = j.api.legs[0].walk, ride = j.api.legs[1].ride
        XCTAssertEqual([ride.from, ride.to].map(\.quay.stationName), ["Bern", "Zürich HB"])
        XCTAssertEqual(ride.from.dep - walk.arr, 60, "a minute on the platform")
        XCTAssertEqual([j.api.dep, walk.arr - walk.dep], [walk.dep, 8 * 60])
        XCTAssertEqual(j.api.arr - j.api.dep, UInt32(j.api.durationS))
        let row = JourneyTimeline(j, destination: TourTrips.there.name, via: nil, extraMin: 0).row(SheetContext(now: now.timeIntervalSince1970))
        XCTAssertEqual([row.leave, row.arrive, row.state, row.boards, row.board?.platform.label], ["09:22", "10:28", "Leave in 17 min", "09:31", "8"])
        // (who walks faster leaves later)
        XCTAssertEqual([3.0, 4.7, 6.5].map { TourTrips.walk(kmh: $0) }, [12, 8, 6])
    }

    func testTheSearchFindsTheStationFirst() {
        XCTAssertEqual(TourFinds.finds(for: ""), [])
        for n in 1...TourTrips.there.name.count { XCTAssertEqual(TourFinds.finds(for: String(TourTrips.there.name.prefix(n))).first?.name, TourTrips.there.name) }
    }
}
