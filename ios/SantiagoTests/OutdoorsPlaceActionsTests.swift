import CoreLocation
import XCTest
@testable import Santiago

/// What the ski add-on puts on a place's card.
@MainActor
final class OutdoorsPlaceActionsTests: XCTestCase {
    private static let files = [
        "ski/areas.json": #"[{"id":"test","n":"Test","b":[7.99,46,8.02,46.02]}]"#,
        "ski/maps.json": "{}",
        "ski/test.json": """
        {"n":"Test","b":[7.99,46,8.02,46.02],"places":[],"lifts":[{"n":"Furi","k":"gondola","c":[[8,46],[8,46.0178]]}],
         "pistes":[{"n":"Red","d":"intermediate","c":[[8.0003,46.018],[8.012,46.009],[8.0003,46.0001]]}]}
        """,
    ]
    private let suite = "outdoors-place-tests"
    private let folder = FileManager.default.temporaryDirectory.appending(path: "outdoors-place-tests")

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func place(_ name: String, _ p: SportPoint, _ kind: AppPlace.Kind = .poi) -> AppPlace { AppPlace(id: name, name: name, coordinate: p.coordinate, kind: kind) }

    func testTheActionsOfAPlaceInASkiArea() async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), defaults = try XCTUnwrap(UserDefaults(suiteName: suite)), files = Self.files
        var here: SportPoint? = SportPoint(8, 46.0178)
        let store = SportStore(.ski, recorder: SportRecorder(.ski, defaults: defaults, folder: folder), lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
                               files: SiteFiles { files[$0].map { Data($0.utf8) } }, you: { here })
        let ski = SportPlaceActions(app: app, store: store), addons = PlaceAddons()
        addons.add(ski)
        addons.add(ski)
        let hut = place("Hut", SportPoint(8.012, 46.009)), pin = place(SearchStore.pinName, SportPoint(8.012, 46.009), .pin)
        func ids(_ p: AppPlace) -> [String] { addons.actions(for: p).map(\.id) }
        func pressed() -> [String] { addons.actions(pressedAt: pin).map(\.id) }

        XCTAssertEqual(ids(hut), [], "the add-on is off")
        store.setOn(true)
        await store.ready()
        XCTAssertEqual(ids(hut), ["ski-route"])
        XCTAssertEqual(ids(place("Bern", SportPoint(7.44, 46.95))), [], "no area there")
        XCTAssertEqual(pressed(), [], "its runs are not known yet")
        _ = await store.load("test")
        XCTAssertEqual(pressed(), ["ski-from", "ski-here"])
        here = SportPoint(7.44, 46.95)
        XCTAssertEqual(pressed(), [], "not from outside the area")

        here = SportPoint(8, 46.0178)
        addons.actions(for: hut).first?.run()
        XCTAssertEqual(store.way?.to.title, "Hut")
        XCTAssertEqual(app.path.last, .outdoor(.way(.ski)))
        addons.remove(ski)
        XCTAssertEqual(ids(hut), [])
    }

    /// It starts where the trip was to; while a journey is followed, that lies behind you.
    func testWhereSkiDayStarts() throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), outdoors = Outdoors(app: app), days = outdoors.skiDays
        outdoors.openSkiDay(from: place("Weglosen", SportPoint(8.79, 47.02)))
        XCTAssertEqual(app.path, [.outdoor(.skiDay(nil))])
        let first = try XCTUnwrap(days.day("hoch-ybrig"))
        XCTAssertEqual(first.from?.title, "Weglosen")
        XCTAssertTrue(days.day("hoch-ybrig") === first)
        // where from and when go along to the next area
        let other = first.at.addingTimeInterval(86400 + 1800)
        first.start(from: JourneyEnd(title: "Bern", latitude: 46.95, longitude: 7.44))
        first.be(at: other)
        let next = try XCTUnwrap(days.day("flumserberg"))
        XCTAssertEqual(next.from?.title, "Bern")
        XCTAssertEqual(next.at, other)
        // opened anew: the start is the trip's, the time stays
        app.journeys.followedID = "home"
        outdoors.openSkiDay(from: place("Weglosen", SportPoint(8.79, 47.02)))
        let last = try XCTUnwrap(days.day("flumserberg"))
        XCTAssertFalse(last === next)
        XCTAssertNil(last.from)
        XCTAssertEqual(last.at, other)
        app.journeys.followedID = nil
        outdoors.openSkiDay(from: .currentLocation(SportPoint(8, 47).coordinate))
        XCTAssertNil(days.day("flumserberg")?.from, "where you are, not where you were")
        for day in [first, next, last] { day.close() }
    }

    /// Typed into the search: the ski areas open, to choose one.
    func testSkiDayFromTheSearch() throws {
        let suite = "ski-day-search", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), search = SearchStore(history: SearchHistory(defaults: defaults)), outdoors = Outdoors(app: app)
        search.attach(app)
        search.setQuery("Skitag")
        XCTAssertNotEqual(search.typedCategory?.key, "skiday", "Skiing is off")
        search.openSkiDay = { outdoors.openSkiDay(from: $0) }
        search.setQuery("Skitag")
        XCTAssertEqual(search.typedCategory?.key, "skiday")
        search.open(try XCTUnwrap(search.typedCategory))
        XCTAssertEqual(app.path, [.outdoor(.skiDay(nil))])
        // (from the history, with the add-on off by then)
        search.openSkiDay = nil
        search.open(SearchCategories.skiDay)
        XCTAssertEqual(app.settingsPlace, .addons)
    }

    /// The roads are there while a card of their area is open.
    func testWhoseCardIsOpen() {
        XCTAssertEqual(OutdoorRoute.area(.mtb, "wengen").area(of: .mtb), "wengen")
        XCTAssertEqual(OutdoorRoute.lift(.mtb, "wengen", 2, at: SportPoint(8, 46.6)).area(of: .mtb), "wengen")
        XCTAssertEqual(OutdoorRoute.place(.mtb, "wengen", 2, at: SportPoint(8, 46.6)).area(of: .mtb), "wengen")
        XCTAssertNil(OutdoorRoute.area(.ski, "wengen").area(of: .mtb))
        XCTAssertNil(OutdoorRoute.way(.mtb).area(of: .mtb))
    }

    /// All of an area is on the map with its card and with a day on skis there.
    func testWhichAreaIsShownWhole() {
        XCTAssertEqual(OutdoorRoute.skiDay("wengen").whole(of: .ski), "wengen")
        XCTAssertEqual(OutdoorRoute.area(.mtb, "wengen").whole(of: .mtb), "wengen")
        XCTAssertNil(OutdoorRoute.skiDay("wengen").whole(of: .mtb))
        XCTAssertNil(OutdoorRoute.skiDay(nil).whole(of: .ski))
        XCTAssertNil(OutdoorRoute.lift(.ski, "wengen", 2, at: SportPoint(8, 46.6)).whole(of: .ski))
    }
}
