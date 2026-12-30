// LOGIC_TEST
import XCTest
@testable import Santiago

/// The local engine's answers as rows, and what the search recognises in the text.
final class SearchParsingTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testLocalPlaceClassification() {
        XCTAssertEqual(PlaceTags.kind(for: ["pharmacy"]), .health)
        XCTAssertEqual(PlaceTags.kind(for: ["unknown", "bakery"]), .cafe)
        XCTAssertEqual(PlaceTags.humanize("drinking_water"), "Drinking water")
        XCTAssertTrue(PlaceTags.skipKeys.contains("highway"))
    }

    func testOpenNowIsSplitOff() {
        XCTAssertEqual(PlaceSearch.splitOpenNow("pharmacy open now").text, "pharmacy")
        XCTAssertTrue(PlaceSearch.splitOpenNow("pharmacy open now").openNow)
        XCTAssertEqual(PlaceSearch.splitOpenNow("Apotheke jetzt offen").text, "apotheke")
        XCTAssertTrue(PlaceSearch.splitOpenNow("Apotheke offen").openNow)
        XCTAssertFalse(PlaceSearch.splitOpenNow("Offen").openNow) // may be a name
        XCTAssertFalse(PlaceSearch.splitOpenNow("Migros").openNow)
        let open = SearchResult(title: "a", kind: .shop, origin: .place, position: LatLon(lat: 0, lon: 0))
        var closed = open; closed.openNow = false
        var yes = open; yes.openNow = true
        XCTAssertEqual(PlaceSearch.openFirst([closed, open, yes]).count, 2)
        XCTAssertEqual(PlaceSearch.openFirst([closed, open, yes]).first?.openNow, true)
    }

    // MARK: Categories

    func testCategoryWords() {
        XCTAssertEqual(PlaceCategory.match("restaurant")?.label, "Restaurants")
        XCTAssertEqual(PlaceCategory.match("Apotheke")?.label, "Pharmacies")
        XCTAssertEqual(PlaceCategory.match("closest toilet")?.label, "Toilets")
        XCTAssertEqual(PlaceCategory.match("toilet near me")?.label, "Toilets")
        XCTAssertEqual(PlaceCategory.match("nächste Apotheke")?.label, "Pharmacies")
        XCTAssertEqual(PlaceCategory.match("restau")?.label, "Restaurants") // while typing
        XCTAssertNil(PlaceCategory.match("res")) // too short to be a start of one
        XCTAssertNil(PlaceCategory.match("Migros"))
        XCTAssertEqual(PlaceCategory.withoutNearPhrase("closest pharmacy"), "pharmacy")
        XCTAssertEqual(PlaceCategory.withoutNearPhrase("pizza near me"), "pizza")
        XCTAssertEqual(PlaceCategory.withoutNearPhrase("nearby"), "nearby")
    }

    // MARK: The engine

    func testEngineStationRow() {
        var p = Kante_V1_Place()
        p.id = "st:Parentch:1:sloid:7000"
        p.kind = .station
        p.name = "Bern"
        p.pos = Kante_V1_Coord(LatLon(lat: 46.9488, lon: 7.4391).coordinate)
        p.modes = [.rail, .bus, .bus]
        p.distM = 1200
        let r = KanteSearch.result(p)
        XCTAssertEqual(r.kind, .station)
        XCTAssertEqual(r.subtitle, "Train, Bus · 1.2 km")
        XCTAssertEqual(r.kanteID, "st:Parentch:1:sloid:7000")
        XCTAssertFalse(r.isPlace)
        XCTAssertEqual(r.distance, 1200)
    }

    func testEnginePlaceRow() {
        var p = Kante_V1_Place()
        p.id = "poi:123"
        p.kind = .poi
        p.name = "Trattoria"
        p.detail = "Restaurant · Spitalgasse 4, Bern"
        p.icon = "restaurant"
        p.pos = Kante_V1_Coord(LatLon(lat: 46.9488, lon: 7.4391).coordinate)
        p.distM = 120
        p.info.cuisine = "Italian, Pizza"
        p.info.openingHours = "24/7"
        p.info.image = "https://example.org/a.jpg"
        let r = KanteSearch.result(p)
        XCTAssertEqual(r.kind, .food)
        XCTAssertTrue(r.isPlace)
        XCTAssertEqual(r.subtitle, "Restaurant · Italian · 120 m · Spitalgasse 4, Bern")
        XCTAssertEqual(r.category, "Restaurant, Italian")
        XCTAssertEqual(r.address, "Spitalgasse 4, Bern")
        XCTAssertEqual(r.openNow, true)
        XCTAssertEqual(r.photo, "https://example.org/a.jpg")
        XCTAssertEqual(r.info[PlaceInfo.cuisine], "Italian, Pizza")
        XCTAssertEqual(r.icon.symbol, "fork.knife")
    }

    func testEngineQueryWords() {
        XCTAssertEqual(KanteSearch.query(for: "Bern Gleis 7").asks[0], "Bern")
        XCTAssertEqual(KanteSearch.query(for: "bus stop Zytglogge").asks[0], "Zytglogge")
        XCTAssertTrue(KanteSearch.query(for: "bus stop Zytglogge").stopAsked)
        XCTAssertFalse(KanteSearch.query(for: "Zytglogge").stopAsked)
        XCTAssertEqual(KanteSearch.query(for: "Haltestelle Rössliplatz").asks[0], "Rössliplatz")
    }
}
