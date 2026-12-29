import CoreLocation
import XCTest
@testable import Santiago

/// What the ski add-on puts on a place's card.
@MainActor
final class OutdoorsPlaceActionsTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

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

    private func place(_ name: String, _ p: SportPoint, _ kind: AppPlace.Kind = .poi) -> AppPlace {
        AppPlace(
            id: name,
            name: name,
            coordinate: p.coordinate,
            kind: kind
        )
    }

    func testTheActionsOfAPlaceInASkiArea() async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), defaults = try XCTUnwrap(UserDefaults(suiteName: suite)),
            files = Self.files
        var here: SportPoint? = SportPoint(8, 46.0178)
        let store = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { files[$0].map { Data($0.utf8) } },
            you: { here }
        )
        let ski = SportPlaceActions(app: app, store: store), addons = PlaceAddons()
        addons.add(ski)
        addons.add(ski)
        let hut = place("Hut", SportPoint(8.012, 46.009)), pin = place(
            SearchStore.pinName,
            SportPoint(8.012, 46.009),
            .pin
        )
        func ids(_ p: AppPlace) -> [String] {
            addons.actions(for: p).map(\.id)
        }

        XCTAssertEqual(ids(hut), [], "the add-on is off")
        store.setOn(true)
        await store.ready()
        XCTAssertEqual(ids(hut), ["ski-route"])
        XCTAssertEqual(ids(place("Bern", SportPoint(7.44, 46.95))), [], "no area there")
        XCTAssertEqual(ids(pin), ["ski-route"], "its runs are not known yet")
        _ = await store.load("test")
        XCTAssertEqual(ids(pin), ["ski-here", "ski-from"])
        here = SportPoint(7.44, 46.95)
        XCTAssertEqual(ids(pin), ["ski-route"], "from outside the area it is the route alone")

        here = SportPoint(8, 46.0178)
        addons.actions(for: hut).first?.run()
        XCTAssertEqual(store.way?.to.title, "Hut")
        XCTAssertEqual(app.path.last, .outdoor(.way(.ski)))
        addons.remove(ski)
        XCTAssertEqual(ids(hut), [])
    }

    /// While a journey is followed, its start lies behind you: Ski day of another area does not start there.
    func testWhereSkiDayStarts() throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), outdoors = Outdoors(app: app)
        app.from = place("Weglosen", SportPoint(8.79, 47.02))
        let planned = try XCTUnwrap(outdoors.skiDay("hoch-ybrig"))
        XCTAssertEqual(planned.from?.title, "Weglosen")
        XCTAssertTrue(outdoors.skiDay("hoch-ybrig") === planned)
        app.journeys.followedID = "home"
        XCTAssertNil(try XCTUnwrap(outdoors.skiDay("flumserberg")).from)
        app.journeys.followedID = nil
        XCTAssertEqual(outdoors.skiDay("zermatt")?.from?.title, "Weglosen")
    }

    /// Typed into the search: the ski areas open on the page on show, to choose one.
    func testSkiDayFromTheSearch() throws {
        let suite = "ski-day-search", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(kante: KanteClient(baseURL: nil)),
            search = SearchStore(history: SearchHistory(defaults: defaults))
        search.attach(app)
        app.page = .now
        search.setQuery("Skitag")
        XCTAssertNotEqual(search.typedCategory?.key, "skiday", "Skiing is off")
        search.offersSkiDay = true
        search.setQuery("Skitag")
        XCTAssertEqual(search.typedCategory?.key, "skiday")
        search.open(try XCTUnwrap(search.typedCategory))
        XCTAssertEqual(app.path, [.explore(.skiDay)])
        XCTAssertEqual(app.page, .now)
        // (from the history, with the add-on off by then)
        search.offersSkiDay = false
        search.open(SearchCategories.skiDay)
        XCTAssertEqual(app.path.last, .addons)
    }

    /// The roads are there while a card of their area is open.
    func testWhoseCardIsOpen() {
        XCTAssertEqual(OutdoorRoute.area(.mtb, "wengen").area(of: .mtb), "wengen")
        XCTAssertEqual(OutdoorRoute.lift(.mtb, "wengen", 2).area(of: .mtb), "wengen")
        XCTAssertEqual(OutdoorRoute.place(.mtb, "wengen", 2).area(of: .mtb), "wengen")
        XCTAssertNil(OutdoorRoute.area(.ski, "wengen").area(of: .mtb))
        XCTAssertNil(OutdoorRoute.way(.mtb).area(of: .mtb))
    }
}
