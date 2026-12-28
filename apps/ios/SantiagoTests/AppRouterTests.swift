import XCTest
@testable import Santiago

/// What a link opens: a ski day, a page of Settings.
final class AppRouterTests: XCTestCase {
    private let suite = "app-router-tests"
    private var defaults: UserDefaults!, app: AppModel!, search: SearchStore!, addons: Addons!, outdoors: Outdoors!,
                router: AppRouter!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        search = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                             places: PlaceSearch(
                                 engine: FakeEngine([]),
                                 web: FakeWeb().web,
                                 memory: AnswerMemory(),
                                 pictures: WikidataMemory()
                             ))
        search.attach(app)
        addons = Addons(defaults: defaults, existingDevice: false)
        outdoors = Outdoors(
            app: app,
            files: SiteFiles { path in
                path == "ski/areas.json" ? Data(#"[{"id":"test","n":"Test","b":[7.99,46,8.02,46.02]}]"#.utf8) : nil
            }
        )
        router = AppRouter()
        app.started(isOpenedFor: true)
    }
    override func tearDown() async throws {
        outdoors.closeSkiDay()
        outdoors.ski.setOn(false)
        defaults.removePersistentDomain(forName: suite)
    }

    private func open(_ hash: String, until done: () -> Bool) async throws {
        router.open(try XCTUnwrap(AppLink(try XCTUnwrap(URL(string: "santiago://open" + hash)))))
        router.go(app, search, addons, outdoors)
        for _ in 0 ..< 1000 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), hash)
    }
    private func shows(_ r: SheetRoute) -> Bool {
        app.path.last == r
    }

    func testALinkToASkiDay() async throws {
        addons.install(.ski)
        // (the app was started by it: the areas are read while it waits)
        Task { try? await Task.sleep(for: .milliseconds(100)); outdoors.ski.setOn(true) }
        let day = SwissTime.date(AppClock.now.addingTimeInterval(3 * 86400))
        try await open("#skiday/test/\(day)") { shows(.outdoor(.skiDay("test"))) }
        XCTAssertEqual(outdoors.skiDay("test").map { SwissTime.date($0.at) }, day)
        try await open("#skiday/nowhere") { shows(.explore(.skiDay)) }
        outdoors.closeSkiDay()
        try await open("#skiday/test/2020-01-16") { shows(.outdoor(.skiDay("test"))) }
        XCTAssertEqual(
            outdoors.skiDay("test").map { $0.at > AppClock.now.addingTimeInterval(-86400) },
            true,
            "a day that is over is none"
        )
    }

    func testWithoutTheAddonTheLinkWaitsForIt() async throws {
        outdoors.ski.setOn(true)
        try await open("#skiday/test") { shows(.addons) }
        XCTAssertEqual(router.forAddon, .skiDay("test", day: nil))
        addons.install(.ski)
        router.addonsChanged(app, addons)
        XCTAssertEqual(router.waiting?.link, .skiDay("test", day: nil))
    }

    func testALinkToSettingsLeavesThePageAsItIs() async throws {
        app.open(.journeys)
        let path = app.path
        for (hash, place) in [
            ("#settings/language", SettingsPlace.language),
            ("#settings/addons", .addons),
            ("#settings", nil),
            ("#settings/else", nil)
        ] as [(String, SettingsPlace?)] {
            app.settingsPlace = .about
            try await open(hash) { app.showSettings && app.settingsPlace == place }
        }
        XCTAssertEqual(app.path, path)
    }
}
