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
        XCTAssertLessThan(TourReel.end, 30, "all of the tour takes less than a minute")
        for s in TourShot.allCases { XCTAssertTrue((0..<s.seconds).contains(s.best)) }
    }

    func testTheGuideSaysOneThingAfterTheOther() {
        var said: [TourCard] = []
        for t in stride(from: 0, through: TourReel.end + 1, by: 1.0 / 30) where said.last != TourReel.card(at: t) { said.append(TourReel.card(at: t)) }
        XCTAssertEqual(said, TourCard.allCases)
        XCTAssertEqual(TourReel.card(at: TourReel.start(of: .chur)), .getOff, "with the first picture of Chur")
        XCTAssertEqual(TourReel.shot(at: TourReel.start(of: .landwasser)), .landwasser)
        XCTAssertEqual(TourReel.shot(at: TourReel.end + 5), .stmoritz)
        XCTAssertEqual(TourReel.end(of: .stmoritz), TourReel.end)
    }

    // MARK: Which pages, and when

    func testWhatIsAnsweredIsNotAskedAgain() {
        XCTAssertEqual(TourPlan.pages(asksLocation: true, hasHome: false, hasWork: false), TourPage.allCases)
        XCTAssertEqual(TourPlan.pages(asksLocation: false, hasHome: true, hasWork: true), [.hello, .search, .guide, .explore, .travel])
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

    func testTheJourneysAreNeverInThePast() {
        for now in ["2026-12-28T00:10:00+01:00", "2026-12-28T06:50:00+01:00", "2026-12-28T11:58:00+01:00", "2026-12-28T18:58:00+01:00", "2027-03-28T01:30:00+01:00", "2027-07-01T23:59:00+02:00"].map(at) {
            let found = TourTrips.departures(after: now)
            XCTAssertEqual(found.count, 3)
            XCTAssertEqual(found, found.sorted())
            for d in found {
                XCTAssertGreaterThanOrEqual(d.timeIntervalSince(now), 600)
                let c = SwissDate.calendar.dateComponents([.hour, .minute], from: d)
                XCTAssertEqual(c.minute, 38)
                XCTAssertTrue(TourTrips.hours.contains(c.hour!))
            }
        }
        // (in the evening: tomorrow's first ones)
        XCTAssertEqual(TourTrips.departures(after: at("2026-12-28T17:40:00+01:00")).first, at("2026-12-29T07:38:00+01:00"))
        XCTAssertEqual(TourTrips.chillon(after: at("2026-12-28T10:00:00+01:00")).leaves, "11:04")
        XCTAssertEqual(TourTrips.chillon(after: at("2026-12-28T10:00:00+01:00")).arrives, "13:02")
    }

    func testAJourneyIsWhole() throws {
        let j = try XCTUnwrap(TourTrips.journeys(now: at("2026-12-28T09:41:00+01:00")).first)
        XCTAssertEqual(j.api.legs.count, 2)
        let first = j.api.legs[0].ride, second = j.api.legs[1].ride
        XCTAssertEqual([first.line.name, second.line.name], ["IC3", "IR38"])
        XCTAssertEqual([first.from, first.to, second.from, second.to].map(\.quay.stationName), ["Zürich HB", "Chur", "Chur", "St. Moritz"])
        XCTAssertEqual(second.from.dep - first.to.arr, 6 * 60, "as long as the guide says")
        XCTAssertEqual(first.from.quay.label, "14", "10:38")
        XCTAssertEqual(j.api.arr - j.api.dep, 197 * 60)
        let film = TourTrips.filmed(on: at("2026-12-28T21:41:00+01:00"))
        XCTAssertEqual([film.change, film.arrives].map { SwissTime.clock(Date(timeIntervalSince1970: $0)) }, ["09:52", "11:55"], "as the film's clocks")
        XCTAssertEqual(film.platform, "12")
        XCTAssertEqual([7, 8, 11, 17].map { TourTrips.platform(leaving: at("2026-12-28T\($0 < 10 ? "0" : "")\($0):38:00+01:00")) }, ["9", "12", "10", "12"])
    }
}
