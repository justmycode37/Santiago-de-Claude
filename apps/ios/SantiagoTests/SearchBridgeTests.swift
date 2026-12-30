// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The categories, the conversions between a result, an `AppPlace` and a kept place, and a card's details.
@MainActor
final class SearchBridgeTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testCategoriesByTimeOfDay() {
        func keys(_ hour: Int) -> [String] {
            SearchCategories.order(hour: hour)
        }
        XCTAssertEqual(keys(7).first, "cafes")
        XCTAssertEqual(keys(12).first, "restaurants")
        XCTAssertEqual(keys(18)[2], "bars")
        XCTAssertEqual(keys(23).first, "bars")
        XCTAssertEqual(
            [keys(2).first, keys(4)[2], keys(5).first, keys(10).first, keys(15)[1]],
            ["bars", "hotels", "cafes", "restaurants", "supermarkets"]
        )
        XCTAssertTrue(SearchCategories.order(hour: 7).allSatisfy { SearchCategories.byKey($0) != nil })
        XCTAssertTrue(SearchCategories.order(hour: 23).allSatisfy { SearchCategories.byKey($0) != nil })
    }

    func testNewcomerCategoriesComeFirstWhenSwitchedOn() {
        XCTAssertEqual(SearchCategories.forYou(newcomer: false).newcomer.count, 0)
        let on = SearchCategories.forYou(newcomer: true)
        XCTAssertEqual(on.newcomer.map(\.key), ["language", "offices"])
        XCTAssertTrue(on.newcomer.first!.opensEvents)
        XCTAssertEqual(on.newcomer.last?.query, "immigration office")
    }

    /// apps/web/src/extensions/events/index.ts: "Language courses" is there while the add-on is on.
    func testLanguageCoursesNeedTheEventsAddOn() {
        XCTAssertEqual(SearchCategories.forYou(newcomer: true, events: false).newcomer.map(\.key), ["offices"])
        XCTAssertNil(SearchCategories.forText("sprachkurs", events: false))
        XCTAssertNil(SearchCategories.fromHistory(.init(key: "language", label: "Language courses"), events: false))
        XCTAssertEqual(SearchCategories.fromHistory(.init(key: "language", label: "Language courses"))?.key, "language")
    }

    func testTypedTextNamesACategory() {
        XCTAssertEqual(SearchCategories.forText("Restaurants")?.key, "restaurants")
        XCTAssertEqual(SearchCategories.forText("restaurant near me")?.key, "restaurants")
        XCTAssertEqual(SearchCategories.forText("Apotheke")?.key, "pharmacies")
        XCTAssertEqual(SearchCategories.forText("sprachkurs")?.key, "language")
        XCTAssertEqual(SearchCategories.forText("Randonnées", hiking: true)?.key, "hikes")
        XCTAssertEqual(SearchCategories.forText("Giornata sugli sci", skiing: true)?.key, "skiday")
        XCTAssertNotEqual(SearchCategories.forText("Giornata sugli sci", skiing: false)?.key, "skiday")
        let dentist = SearchCategories.forText("dentist")
        XCTAssertEqual(dentist?.key, "q:dentists")
        XCTAssertEqual(dentist?.query, "dentist")
        XCTAssertNil(SearchCategories.forText("Migros"))
        XCTAssertNil(SearchCategories.forText("ab"))
    }

    func testHistoryCategoriesComeBack() {
        XCTAssertEqual(SearchCategories.fromHistory(.init(key: "bars", label: "Bars"))?.label, "Bars")
        XCTAssertEqual(
            SearchCategories.fromHistory(.init(key: "q:dentists", label: "Dentists", query: "dentist"))?.query,
            "dentist"
        )
        XCTAssertNil(SearchCategories.fromHistory(.init(key: "gone", label: "Gone")))
    }

    func testRankingACategory() {
        var known = SearchResult(title: "A", kind: .food, origin: .place, position: LatLon(lat: 46.95, lon: 7.44))
        known.score = 7
        let plain = SearchResult(title: "B", kind: .food, origin: .place, position: LatLon(lat: 46.95, lon: 7.44))
        // well known wins over a little nearer; out of view counts against it
        let bars = SearchCategories.byKey("bars")!, here = LatLon(lat: 46.95, lon: 7.44)
        let wide = SearchArea(west: 7, south: 46, east: 8, north: 47), away = SearchArea(
            west: 8,
            south: 46,
            east: 9,
            north: 47
        )
        XCTAssertEqual(SearchCategories.best([plain, known], of: bars, from: here, view: wide).map(\.title), ["A", "B"])
        var far = known
        (far.title, far.position) = ("Far", LatLon(lat: 46.95, lon: 7.6))
        XCTAssertEqual(SearchCategories.best([far, plain], of: bars, from: here, view: wide).map(\.title), ["B", "Far"])
        XCTAssertEqual(SearchCategories.best([plain, known], of: bars, from: here, view: away, 1).map(\.title), ["A"])
        XCTAssertEqual(SearchCategories.cuisineOr("Restaurant, italian"), "Italian")
        XCTAssertEqual(SearchCategories.cuisineOr("Supermarket"), "Supermarket")
    }

    func testAResultAsAnAppPlaceAndBack() {
        var r = SearchResult(
            title: "Trattoria",
            subtitle: "Restaurant · 120 m",
            kind: .food,
            origin: .kante,
            position: LatLon(lat: 46.9488, lon: 7.4391),
            kanteID: "poi:12"
        )
        r.category = "Restaurant, Italian"
        r.address = "Spitalgasse 4, Bern"
        r.photo = "https://example.org/a.jpg"
        r.info = [PlaceInfo.openingHours: "Mo-Su 08:00-22:00", PlaceInfo.phone: "+41 31 000 00 00"]
        let p = r.appPlace
        XCTAssertEqual(p.kind, .poi)
        XCTAssertEqual(p.kanteID, "poi:12")
        XCTAssertEqual(p.category, "Restaurant, Italian")
        XCTAssertEqual(p.info?[PlaceInfo.phone], "+41 31 000 00 00")
        XCTAssertEqual(p.photoURL?.absoluteString, "https://example.org/a.jpg")
        XCTAssertEqual(p.searchIcon.symbol, "fork.knife")
        let back = SearchResult(place: p)
        XCTAssertEqual(back.kind, .food)
        XCTAssertEqual(back.origin, .kante)
        XCTAssertEqual(back.address, "Spitalgasse 4, Bern")
        XCTAssertEqual(back.photo, "https://example.org/a.jpg")
        XCTAssertEqual(back.info[PlaceInfo.openingHours], "Mo-Su 08:00-22:00")
        XCTAssertNil(back.info[PlaceInfo.kind])
        XCTAssertEqual(back.id, r.id)
    }

    /// The pin of an open card has the symbol the card shows, not the one of the place's broad kind.
    func testAPlaceKeepsItsOwnSymbol() {
        var sight = SearchResult(
            title: "Zytglogge",
            kind: .building,
            origin: .kante,
            position: LatLon(lat: 46.9480, lon: 7.4478),
            kanteID: "poi:13"
        )
        sight.iconOverride = SearchIcon(symbol: "binoculars")
        XCTAssertEqual(SearchResult(place: sight.appPlace).icon.symbol, sight.appPlace.searchIcon.symbol)
        XCTAssertEqual(SearchResult(place: sight.appPlace).icon.symbol, "binoculars")
        let plain = AppPlace(
            id: "poi:14",
            name: "Kornhaus",
            coordinate: sight.coordinate,
            kind: .poi,
            info: [PlaceInfo.kind: SearchKind.building.rawValue]
        )
        XCTAssertEqual(SearchResult(place: plain).icon.symbol, SearchKind.building.icon.symbol)
    }

    func testAStopIsAStopAndAPinIsAPin() {
        var s = SearchResult(
            title: "Bern",
            kind: .station,
            origin: .kante,
            position: LatLon(lat: 46.9488, lon: 7.4391),
            kanteID: "st:Parentch:1"
        )
        s.subtitle = "Train, Bus"
        XCTAssertEqual(s.appPlace.kind, .stop)
        var pin = SearchResult(
            title: "Kramgasse 12",
            kind: .address,
            origin: .pin,
            position: LatLon(lat: 46.9480, lon: 7.4515)
        )
        pin.iconOverride = SearchIcon(symbol: "mappin")
        XCTAssertEqual(pin.appPlace.kind, .pin)
        XCTAssertEqual(pin.appPlace.historyPlace?.origin, "pin")
        XCTAssertEqual(SearchResult(place: pin.appPlace).iconOverride?.symbol, "mappin")
        XCTAssertNil(AppPlace.currentLocation(CLLocationCoordinate2D(latitude: 46.9, longitude: 7.4)).historyPlace)
        XCTAssertEqual(
            SearchResult(title: "Bern", kind: .city, origin: .gg25, position: LatLon(lat: 46.9, lon: 7.4)).appPlace
                .kind,
            .address
        )
    }

    func testAKeptPlaceOpensAgain() {
        let h = HistoryPlace(
            title: "Zürich HB",
            sub: "Train, Bus",
            kind: "station",
            origin: "kante",
            lat: 47.3782,
            lon: 8.5402,
            kanteID: "st:8503000"
        )
        let r = h.searchResult
        XCTAssertEqual(r.kind, .station)
        XCTAssertEqual(r.kanteID, "st:8503000")
        XCTAssertEqual(r.appPlace.kind, .stop)
        XCTAssertEqual(r.historyPlace.kanteID, "st:8503000")
        let unknown = HistoryPlace(title: "Odd", sub: "", kind: "zzz", origin: "gazetteer", lat: 46, lon: 7)
        XCTAssertEqual(unknown.searchResult.kind, .other)
        XCTAssertEqual(unknown.searchResult.icon.symbol, "mappin")
    }

    func testPlaceDetailsFromWhatTheRowKnows() {
        let now = OpeningHours.WallClock(year: 2026, month: 11, day: 25, hour: 10, minute: 0)
        let d = PlaceDetails.from(
            info: [
                PlaceInfo.openingHours: "Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su off",
                PlaceInfo.website: "example.org",
                PlaceInfo.phone: "+41 31 000 00 00",
                PlaceInfo.cuisine: "italian",
                PlaceInfo.wheelchair: "limited",
                PlaceInfo.image: "https://example.org/a.jpg"
            ],
            now: now
        )
        XCTAssertEqual(d.open?.text, "Open · Closes 18:30")
        XCTAssertEqual(d.weekLines.count, 7)
        XCTAssertEqual(d.hoursText, "")
        XCTAssertEqual(d.website, "https://example.org")
        XCTAssertEqual(d.summary, "Italian")
        XCTAssertEqual(d.wheelchair, "Partly wheelchair accessible")
        XCTAssertEqual(d.photo, "https://example.org/a.jpg")
        let odd = PlaceDetails.from(info: [PlaceInfo.openingHours: "sunrise-sunset"], now: now)
        XCTAssertNil(odd.open)
        XCTAssertEqual(odd.hoursText, "sunrise-sunset", "hours that are not understood are shown as mapped")
        XCTAssertEqual(PlaceDetails.from(info: [:], now: now), PlaceDetails())
    }

    func testDroppedPinsOnlyInSwitzerland() {
        XCTAssertTrue(LatLon(lat: 46.9488, lon: 7.4391).inSwitzerland)
        XCTAssertTrue(LatLon(lat: 47.14, lon: 9.52).inSwitzerland) // Liechtenstein
        XCTAssertFalse(LatLon(lat: 48.85, lon: 2.35).inSwitzerland)
    }

    func testDistanceWords() {
        XCTAssertEqual(Distance.place(4), "10 m")
        XCTAssertEqual(Distance.place(123), "120 m")
        XCTAssertEqual(Distance.place(1400), "1.4 km")
        XCTAssertEqual(Distance.place(12_300), "12 km")
        XCTAssertEqual(Distance.engine(850), "850 m")
        XCTAssertEqual(Distance.engine(1200), "1.2 km")
        XCTAssertEqual(Folding.fold("Zürich Strasse ß"), "zurich strasse ss")
        XCTAssertEqual(Folding.stem("pharmacies"), "pharmacy")
        XCTAssertEqual(Folding.stem("toilets"), "toilet")
        XCTAssertEqual(Folding.stem("glass"), "glass")
    }
}
