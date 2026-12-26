import CoreLocation
import XCTest
@testable import Santiago

/// What lies over the map, and the way back out of it (docs/back.md).
final class ShellTests: XCTestCase {
    private let app = AppModel()
    private let place = SheetRoute.place(AppPlace(name: "Zytglogge", coordinate: .init(latitude: 46.948, longitude: 7.4478), kind: .pin))

    /// Its cards have the font the map library gives all that stands on the web's map; CSS takes the next heavier one for its 600.
    func testTheCardsOfTheMapAreInHelveticaNeue() {
        XCTAssertEqual([400, 500, 600, 700].map { UIFont.web(13, $0, .map).fontName }, ["HelveticaNeue", "HelveticaNeue-Medium", "HelveticaNeue-Bold", "HelveticaNeue-Bold"])
        XCTAssertNotEqual(UIFont.web(13).familyName, "Helvetica Neue")
    }

    func testPagesLieOverTheSheet() {
        app.open(place)
        app.open(.stations3D)
        app.open(.event("a"))
        XCTAssertEqual(app.pages, [.stations3D, .event("a")])
        XCTAssertEqual(app.inSheet, place, "still there under them")
        app.open(.line)
        XCTAssertEqual(app.path, [place, .line], "what opens in the sheet is seen")
        XCTAssertFalse(app.hasPage)
        app.open(.line)
        XCTAssertEqual(app.path.count, 2, "nothing is laid over itself")
    }

    /// One journey, all the way up, covers the trip's card and the menu; the list and the search do not.
    func testAJourneyPulledUpLiesOverTheCard() {
        app.path = [.journeys]
        app.detent = .full
        XCTAssertFalse(app.isJourneyOnTop)
        app.path.append(.journeyDetail("a"))
        XCTAssertTrue(app.isJourneyOnTop)
        app.searching = true
        XCTAssertFalse(app.isJourneyOnTop)
        (app.searching, app.detent) = (false, .mid)
        XCTAssertFalse(app.isJourneyOnTop)
    }

    /// Directions to a place, a journey, another destination: the way back goes to the place, not to a journey of the trip before.
    func testThePlannerIsOpenOnce() {
        app.path = [place, .journeys, .journeyDetail("a")]
        app.open(.journeys)
        XCTAssertEqual(app.path, [place, .journeys])
        app.path = [.journeys, .journeyDetail("a"), place]
        app.open(.journeys)
        XCTAssertEqual(app.path, [place, .journeys], "asked from a place of the journey")
        app.path = [.journeys, .journeyDetail("a"), .tracking("a")]
        app.open(.journeys)
        XCTAssertEqual(app.path, [.tracking("a"), .journeys], "the guide waits under it")
    }

    /// The one journey of a trip opens by itself, but not over the list they have gone back to.
    func testTheListThatIsWantedStays() {
        XCTAssertTrue(app.journeys.opensAlone)
        app.path = [.journeys, .journeyDetail("a")]
        XCTAssertTrue(app.journeys.opensAlone)
        app.showJourneyList()
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertFalse(app.journeys.opensAlone, "\"Other journeys\"")
        app.journeys.clear()
        XCTAssertTrue(app.journeys.opensAlone, "another trip")
        app.path = [.journeyDetail("b")]
        app.showJourneyList()
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertFalse(app.journeys.opensAlone)
    }

    func testWhatOpensInTheSheetIsSeen() {
        app.showSettings = true
        app.searching = true
        app.menu = .views
        app.detent = .full
        app.open(place)
        XCTAssertFalse(app.showSettings || app.searching)
        XCTAssertEqual(app.menu, .closed)
        XCTAssertEqual(app.detent, .mid)
        app.detent = .full
        app.open(.line)
        XCTAssertEqual(app.detent, .full, "as high as it was")
        app.detent = .low
        app.open(place)
        XCTAssertEqual(app.detent, .mid)
    }

    func testACardOnTheMapStandsOverWhatIsOpen() {
        let at = SportPoint(7.7, 46), lift = SheetRoute.outdoor(.lift(.ski, "a", 0, at: at)), hut = SheetRoute.outdoor(.place(.ski, "a", 0, at: at))
        app.path = [.journeys]
        app.detent = .low
        app.open(lift)
        XCTAssertEqual(app.mapCard, lift)
        XCTAssertEqual(app.mapCard?.mapCard?.latitude, 46)
        XCTAssertEqual(app.inSheet, .journeys, "the sheet stays")
        XCTAssertEqual(app.detent, .low)
        XCTAssertTrue(app.showsTrip)
        app.open(hut)
        XCTAssertEqual(app.path, [.journeys, hut], "one at a time")
        app.back()
        XCTAssertEqual(app.path, [.journeys])
        app.open(hut)
        app.open(place)
        XCTAssertNil(app.mapCard, "what opens in the sheet closes it")
    }

    func testAPanelLiesOverTheSheet() {
        let way = SheetRoute.outdoor(.way(.ski))
        app.open(place)
        app.detent = .full
        app.open(way)
        XCTAssertEqual(app.panel, way)
        XCTAssertEqual(app.inSheet, place, "it waits")
        app.back()
        XCTAssertNil(app.panel)
        XCTAssertEqual(app.path, [place])
        app.open(way)
        app.open(.line)
        XCTAssertNil(app.panel, "the sheet is over it again")
    }

    func testBackClosesOneAtATime() {
        app.leaveSearch = { [app] in app.searching = false }
        (app.path, app.detent) = ([.journeys, .journeyDetail("a"), .event("e")], .full)
        app.menu = .views
        app.showSettings = true
        app.back()
        XCTAssertFalse(app.showSettings)
        app.back()
        XCTAssertEqual(app.menu, .open)
        app.back()
        XCTAssertEqual(app.menu, .closed)
        app.back()
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("a")])
        app.back()
        XCTAssertEqual(app.detent, .mid, "first down from its full height")
        app.back()
        XCTAssertEqual(app.path, [.journeys])
        app.searching = true
        app.back()
        XCTAssertFalse(app.searching)
        app.back()
        XCTAssertTrue(app.path.isEmpty)
        app.homeDetent = .full
        XCTAssertTrue(app.back())
        XCTAssertEqual(app.homeDetent, .low)
        XCTAssertFalse(app.back(), "nothing is left")
    }

    func testOneStationIn3DIsNoRouteOfThePath() {
        app.open(.station3D("bern"))
        XCTAssertEqual(app.station3D?.stationID, "bern")
        XCTAssertTrue(app.path.isEmpty)
    }

    func testAJourneyGoesBackToItsList() {
        app.path = [.journeyDetail("a")]
        app.showJourneyList()
        XCTAssertEqual(app.path, [.journeys])
    }
}
