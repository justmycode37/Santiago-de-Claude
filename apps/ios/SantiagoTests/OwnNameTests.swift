// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Names made of the app's own words: kept as what they are, and shown in the language the app is in.
@MainActor
final class OwnNameTests: XCTestCase {
    private var before: AppText.Table!
    private var folder: URL!

    override func setUp() async throws {
        try RulesDoor.open()
        before = AppText.shared.table
        folder = URL.temporaryDirectory.appending(path: "own-names-\(UUID().uuidString)")
        let german = folder.appending(path: "de.lproj"), english = folder.appending(path: "en.lproj")
        for f in [german, english] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        let words = [
            "Public toilet": "Öffentliches WC",
            "Pharmacy": "Apotheke",
            "Dropped pin": "Gesetzte Nadel",
            "%@, platform %@": "%1$@, Gleis %2$@",
            "%@, bay %@": "%1$@, Kante %2$@",
            "%@, pier %@": "%1$@, Steg %2$@",
            "Start of hike": "Start der Wanderung",
            "Start of %@": "Start von %@",
            "Supermarkets": "Supermärkte",
            "Memorial": "Denkmal",
            "Monument": "Denkmal"
        ]
        try words.map { "\"\($0)\" = \"\($1)\";" }.joined(separator: "\n").write(
            to: german.appending(path: "Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
        try "".write(to: english.appending(path: "Localizable.strings"), atomically: true, encoding: .utf8)
        use("en")
    }

    override func tearDown() async throws {
        AppText.shared.table = before
        try? FileManager.default.removeItem(at: folder)
    }

    private func use(_ code: String) {
        AppText.shared.table = .init(
            language: AppLanguage.of(code)!,
            bundle: Bundle(url: folder.appending(path: "\(code).lproj"))!
        )
    }

    private let toilet = MapPlace(tile: "t", index: 0, row: PlaceRow(lon: 7.44, lat: 46.95, cat: 0),
                                  category: MapPlaceCategory(
                                      group: "toilets",
                                      glyph: "wc",
                                      rank: 2,
                                      label: "Public toilet"
                                  ))

    func testEachNameInBothLanguages() {
        let names: [(OwnName, String, String)] = [
            (.kind(word: "Public toilet"), "Public toilet", "Öffentliches WC"), (
                .kindOf(word: "Pharmacy", name: "Amavita"),
                "Pharmacy (Amavita)",
                "Apotheke (Amavita)"
            ),
            (.platform(stop: "Bern", ref: "7", of: .platform), "Bern, platform 7", "Bern, Gleis 7"),
            (.platform(stop: "Zytglogge", ref: "B", of: .bay), "Zytglogge, bay B", "Zytglogge, Kante B"), (
                .platform(stop: "Thun", ref: "2", of: .pier),
                "Thun, pier 2",
                "Thun, Steg 2"
            ), (.pin, "Dropped pin", "Gesetzte Nadel"),
            (.start(hike: nil), "Start of hike", "Start der Wanderung"), (
                .start(hike: "Aletsch"),
                "Start of Aletsch",
                "Start von Aletsch"
            ),
        ]
        for (name, english, german) in names {
            use("en")
            XCTAssertEqual([name.shown, name.english], [english, english])
            use("de")
            XCTAssertEqual([name.shown, name.english], [german, english])
        }
    }

    func testTheEnginesNames() {
        XCTAssertEqual(OwnName(engine: "Pharmacy", category: "Pharmacy"), .kind(word: "Pharmacy"))
        XCTAssertEqual(
            OwnName(engine: "Pharmacy (Amavita)", category: "Pharmacy"),
            .kindOf(word: "Pharmacy", name: "Amavita")
        )
        XCTAssertNil(OwnName(engine: "Pharmacy Bubenberg", category: "Pharmacy"))
        XCTAssertNil(OwnName(engine: "Bern", category: ""))
    }

    /// Saved in English, then the app is changed to German: the card, the saved place and the recent search say it in German, also after a new start.
    func testASavedPlaceChangesWithTheLanguage() throws {
        let store = UserDefaults(suiteName: "santiago.tests.own-names")!
        store.removePersistentDomain(forName: "santiago.tests.own-names")
        let card = toilet.appPlace(sources: []), kept = try XCTUnwrap(card.historyPlace)
        XCTAssertEqual([card.name, kept.title], ["Public toilet", "Public toilet"])
        let saved = SavedPlaces(defaults: store)
        XCTAssertTrue(saved.addFav(kept))
        var log = HistoryLog()
        log.record(.place(kept), now: 1_795_000_000_000)

        use("de")
        XCTAssertEqual(
            [card.name, saved.favs[0].label, log.recent(1)[0].item.title],
            Array(repeating: "Öffentliches WC", count: 3)
        )
        let again = SavedPlaces(defaults: store)
        XCTAssertEqual(again.favs.map(\.label), ["Öffentliches WC"])
        XCTAssertEqual(again.favs[0].p.searchResult.appPlace.name, "Öffentliches WC")
        XCTAssertNotNil(
            again.find(try XCTUnwrap(toilet.appPlace(sources: []).historyPlace)),
            "it is the same place in either language"
        )
        XCTAssertEqual(again.matching("wc", 3).count, 1)
        XCTAssertEqual(again.matching("toilet", 3).count, 0)

        // a name you gave it stays
        XCTAssertTrue(again.rename(again.favs[0].id, "By the lake"))
        use("en")
        XCTAssertEqual(again.favs[0].label, "By the lake")
        XCTAssertTrue(again.rename(again.favs[0].id, ""))
        XCTAssertEqual(again.favs[0].label, "Public toilet")
    }

    /// "Memorial" and "Monument" are both "Denkmal" in German, and a third place beside them has that for its own name: a change of language, and what is
    /// done with the places in it, takes none away.
    func testALanguageThatCallsTwoPlacesTheSameTakesNoneAway() throws {
        let store = UserDefaults(suiteName: "santiago.tests.own-names-two")!
        store.removePersistentDomain(forName: "santiago.tests.own-names-two")
        func place(_ name: OwnName?, _ title: String = "", at lat: Double) -> HistoryPlace {
            HistoryPlace(title: title, ownName: name, sub: "", kind: "other", origin: "place", lat: lat, lon: 7.44)
        }
        let memorial = place(.kind(word: "Memorial"), at: 46.95), monument = place(
            .kind(word: "Monument"),
            at: 46.9505
        ),
            named = place(
                nil,
                "Denkmal",
                at: 46.9502
            )
        let zoo = place(nil, "Zoo", at: 46.96), saved = SavedPlaces(defaults: store)
        for p in [memorial, monument, named] { XCTAssertTrue(saved.addFav(p)) }
        let ids = saved.favs.map(\.id)
        XCTAssertEqual(ids.count, 3)

        use("de")
        XCTAssertEqual(saved.favs.map(\.label), ["Denkmal", "Denkmal", "Denkmal"])
        XCTAssertEqual([memorial, monument, named].map { saved.find($0)?.id }, ids)
        XCTAssertTrue(saved.addFav(zoo), "a change keeps the whole list")
        let again = SavedPlaces(defaults: store)
        XCTAssertEqual(again.favs.map(\.id).prefix(3), ids[...])
        XCTAssertTrue(again.setRole(.home, named))
        XCTAssertEqual(again.get(.home)?.p.keptName, "Denkmal")
        XCTAssertEqual(again.favs.map(\.p.keptName), ["Memorial", "Monument", "Zoo"])
        let gone = again.favs[1]
        again.remove(gone.id)
        XCTAssertTrue(again.restore(gone))

        use("en")
        XCTAssertEqual(SavedPlaces(defaults: store).favs.map(\.label), ["Memorial", "Monument", "Zoo"])
        XCTAssertEqual(SavedPlaces(defaults: store).get(.home)?.p.title, "Denkmal")

        var log = HistoryLog()
        use("de")
        for p in [memorial, monument] { log.record(.place(p), now: 1_795_000_000_000) }
        XCTAssertEqual(log.list.count, 2)
    }

    func testAPlacesOwnNameStays() throws {
        let place = AppPlace(id: "a", name: "Pharmacy", coordinate: .init(latitude: 46.95, longitude: 7.44), kind: .poi)
        use("de")
        XCTAssertEqual(place.name, "Pharmacy")
        let data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(place)) as? [String: Any]
        XCTAssertEqual(data?["name"] as? String, "Pharmacy")
        XCTAssertNil(data?["ownName"])
    }

    /// A pin that is called what stands there is no longer called a pin.
    func testANewNameTakesTheWordsPlace() throws {
        var pin = SearchResult(ownName: .pin, kind: .address, origin: .pin, position: LatLon(lat: 46.95, lon: 7.44))
        let id = pin.id
        use("de")
        XCTAssertEqual(pin.title, "Gesetzte Nadel")
        XCTAssertEqual(
            SearchResult(ownName: .pin, kind: .address, origin: .pin, position: pin.position).id,
            id,
            "the same in every language"
        )
        XCTAssertEqual(
            try JSONDecoder().decode(AppPlace.self, from: JSONEncoder().encode(pin.appPlace)).name,
            "Gesetzte Nadel"
        )
        pin.title = "Kramgasse 12"
        XCTAssertNil(pin.appPlace.ownName)
        use("en")
        XCTAssertEqual([pin.title, pin.appPlace.name], ["Kramgasse 12", "Kramgasse 12"])
    }

    func testARecentCategoryIsFoundInTheAppsLanguage() {
        var log = HistoryLog()
        log.record(.category(.init(key: "supermarkets", label: "Supermarkets")), now: 1_795_000_000_000)
        use("de")
        XCTAssertEqual(log.matching("supermä", 3, now: 1_795_000_000_000).count, 1)
    }

    /// The distance in a kept line: as it is in the app's own languages, with the language's unit and digits in the others.
    func testDistancesInALine() {
        XCTAssertNil(Distance.shown(kept: "120 m"))
        let english = AppText.shared.table
        AppText.shared.table = .init(language: AppLanguage.of("iw")!, bundle: english.bundle)
        XCTAssertEqual(Distance.shown(kept: "120 m"), Distance.shown(120))
        XCTAssertEqual(Distance.shown(kept: "1.2 km"), Distance.shown(1200))
        XCTAssertNotEqual(Distance.shown(kept: "120 m"), "120 m")
        for other in ["120", "m", "1.2.3 km", "nan m", "120 ft", ""] { XCTAssertNil(Distance.shown(kept: other), other)
        }
    }
}
