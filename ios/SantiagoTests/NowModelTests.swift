// LOGIC_TEST
import XCTest
@testable import Santiago

/// Which places the Now page has a card for, and which connection a card shows.
final class NowModelTests: XCTestCase {
    private let bern = LatLon(lat: 46.9490, lon: 7.4390), now = 1_766_484_000_000.0
    private static func place(_ name: String, _ lat: Double, _ lon: Double) -> HistoryPlace {
        HistoryPlace(title: name, sub: "", kind: "station", origin: "kante", lat: lat, lon: lon, kanteID: "st:\(name)")
    }
    private let home = place("Home street", 46.9527, 7.4325), work = place("Work street", 46.9466, 7.4641)
    private let zurich = place("Zürich HB", 47.3779, 8.5403), thun = place("Thun", 46.7549, 7.6295), here = place("Bern", 46.9488, 7.4391)
    private lazy var saved = [SavedPlace(id: "h", role: .home, p: home, name: nil, t: 1), SavedPlace(id: "w", role: .work, p: work, name: nil, t: 1),
                              SavedPlace(id: "f", role: .fav, p: thun, name: nil, t: 1)]
    private func entry(_ id: String, _ item: HistoryItem, uses: Double, hoursAgo: Double = 1) -> HistoryEntry { HistoryEntry(item: item, id: id, t: now - hoursAgo * 3_600_000, s: uses) }

    private func targets(saved: [SavedPlace]? = nil, journeys: [NowTargets.Route] = [], history: [HistoryEntry] = [], at: LatLon? = nil, hour: Int = 9) -> [NowTarget] {
        NowTargets.targets(saved: saved ?? self.saved, journeys: journeys, history: history, here: at ?? bern, hour: hour, now: now) { [now] t in ((9 - Int((now - t) / 3_600_000)) % 24 + 24) % 24 }
    }

    // MARK: Places

    func testWorkFirstInTheMorningHomeFirstLater() {
        XCTAssertEqual(targets(hour: 8).map(\.kind), [.work, .home])
        XCTAssertEqual(targets(hour: 17).map(\.kind), [.home, .work])
        XCTAssertEqual(targets(hour: 1).map(\.kind), [.home, .work], "late at night it is home")
    }

    func testNoCardForWhereYouAre() {
        XCTAssertEqual(targets(at: work.position).map(\.kind), [.home])
        // Work is where you are: it does not come back as a route either
        XCTAssertEqual(targets(history: [entry("1", .place(work), uses: 9)], at: work.position).map(\.kind), [.home])
    }

    func testSavedJourneysThenWhatIsSearchedMost() {
        let t = targets(journeys: [.init(id: "s", from: here, to: zurich)], history: [entry("1", .place(thun), uses: 5), entry("2", .place(zurich), uses: 9)])
        XCTAssertEqual(t.map(\.id), ["work", "home", "route:st:Zürich HB", "route:st:Thun"])
        XCTAssertEqual(t[2].source, .savedJourney("s"))
        XCTAssertEqual(t[3].source, .history("1"))
    }

    func testAtTheEndOfARouteItIsTheWayBack() {
        let t = targets(saved: [], journeys: [.init(id: "s", from: here, to: zurich)], at: zurich.position)
        XCTAssertEqual(t.map(\.to.title), ["Bern"])
    }

    func testOnceIsNotUsualAndACategoryIsNoPlace() {
        let restaurants = HistoryItem.category(.init(key: "restaurants", label: "Restaurants", query: nil))
        XCTAssertEqual(targets(saved: [], history: [entry("1", .place(thun), uses: 1), entry("2", restaurants, uses: 9)]).count, 0)
    }

    func testARouteOfThisTimeOfDayGoesFirst() {
        let t = targets(saved: [], history: [entry("1", .place(zurich), uses: 5, hoursAgo: 7), entry("2", .trip(from: here, to: thun), uses: 3, hoursAgo: 24)])
        XCTAssertEqual(t.map(\.to.title), ["Thun", "Zürich HB"])
    }

    func testAtMostFourAndEachPlaceOnce() {
        let more = (0..<6).map { entry("\($0)", .place(Self.place("P\($0)", 47, 8 + Double($0) / 10)), uses: 4) }
        let t = targets(history: more + [entry("z", .place(home), uses: 9)])
        XCTAssertEqual(t.count, 4)
        XCTAssertEqual(Set(t.map(\.id)).count, 4)
        XCTAssertEqual(targets(saved: [], history: more, at: nil).count, 4)
    }

    func testTheCardsKeepTheirPlacesWhileLookedAt() {
        let morning = targets(hour: 11), later = targets(history: [entry("1", .place(thun), uses: 5)], hour: 12)
        XCTAssertEqual(later.map(\.id), ["home", "work", "route:st:Thun"])
        XCTAssertEqual(NowTargets.keepingOrder(morning, later).map(\.id), ["work", "home", "route:st:Thun"])
        XCTAssertEqual(NowTargets.keepingOrder(later, targets(saved: [saved[0]])).map(\.id), ["home"])
    }

    // MARK: Connections

    private func option(_ leave: Double, _ arrive: Double) -> NowOption { NowOption(leave: leave, arrive: arrive) }

    func testTheFirstToArriveOfThoseThatCanBeReached() {
        let all = [option(100, 900), option(200, 800), option(300, 800), option(600, 1500)]
        XCTAssertEqual(NowOption.next(all, now: 0)?.leave, 300, "together there: the later start")
        XCTAssertEqual(NowOption.next(all, now: 320)?.leave, 300, "half a minute late still makes it")
        XCTAssertEqual(NowOption.next(all, now: 340)?.leave, 600)
        XCTAssertNil(NowOption.next(all, now: 700))
    }

    func testMinutesAreRoundedDown() {
        XCTAssertEqual(NowOption.minutes(119, now: 0), 1)
        XCTAssertEqual(NowOption.minutes(59, now: 0), 0)
        XCTAssertEqual(NowOption.minutes(-20, now: 0), 0)
        XCTAssertNil(NowOption.minutes(3600, now: 0), "the time of day says more")
    }

    func testWhenItIsAskedAgain() {
        let all = [option(100, 900)]
        XCTAssertTrue(NowOption.isDue([], asked: nil, now: 0))
        XCTAssertFalse(NowOption.isDue(all, asked: 0, now: 60))
        XCTAssertTrue(NowOption.isDue(all, asked: 0, now: 90))
        XCTAssertTrue(NowOption.isDue([option(10, 900)], asked: 0, now: 50), "gone")
        XCTAssertFalse(NowOption.isDue([], asked: 0, now: 50), "no way there: not at every look")
        XCTAssertTrue(NowOption.isDue(all, asked: 500, now: 100), "the clock was set back")
    }
}
