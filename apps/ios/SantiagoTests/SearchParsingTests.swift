// LOGIC_TEST
import XCTest
@testable import Santiago

/// swisstopo's, Photon's and the engine's answers as rows, and what the search recognises in the text.
final class SearchParsingTests: XCTestCase {
    private func swiss(_ json: String) throws -> [SearchResult] {
        SwisstopoSearch.results(try JSONDecoder().decode(SwisstopoSearch.Answer.self, from: Data(json.utf8)))
    }

    // MARK: swisstopo

    func testSwisstopoLabels() throws {
        let rows = try swiss("""
        {"results":[
         {"attrs":{"label":"Kramgasse 12 <b>3011 Bern</b>","origin":"address","lon":7.4515,"lat":46.9480,"objectclass":""}},
         {"attrs":{"label":"<b>Thunersee (BE)</b>","origin":"gg25","lon":7.7,"lat":46.7,"objectclass":""}},
         {"attrs":{"label":"<i>Lake</i> <b>Thunersee</b> (BE) - Därligen,Sigriswil,Thun","origin":"gazetteer","lon":7.7,"lat":46.7,"objectclass":"TLM_STEHENDES_GEWAESSER"}},
         {"attrs":{"label":"<b>3011 - Bern</b>","origin":"zipcode","lon":7.44,"lat":46.95,"objectclass":""}},
         {"attrs":{"label":"<i>Settlement</i> <b>Bern</b> (BE) - Bremgarten bei Bern,Bern,Köniz","origin":"gazetteer","lon":7.44,"lat":46.95,"objectclass":"TLM_SIEDLUNGSNAME"}}
        ]}
        """)
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows[0].title, "Kramgasse 12")
        XCTAssertEqual(rows[0].subtitle, "3011 Bern")
        XCTAssertEqual(rows[0].kind, .address)
        XCTAssertEqual(rows[0].origin, .address)
        XCTAssertEqual(rows[1].title, "Thunersee")
        XCTAssertEqual(rows[1].subtitle, "Municipality · Bern")
        XCTAssertEqual(rows[1].kind, .city)
        XCTAssertEqual(rows[2].title, "Thunersee")
        XCTAssertEqual(rows[2].kind, .water)
        XCTAssertEqual(rows[2].subtitle, "Lake · Därligen +2, Bern")
        XCTAssertEqual(rows[3].title, "Bern")
        XCTAssertEqual(rows[3].subtitle, "Postcode 3011")
        XCTAssertEqual(rows[3].kind, .postcode)
        XCTAssertEqual(rows[4].kind, .city)
        XCTAssertEqual(rows[4].subtitle, "Place · Bremgarten bei Bern +2, Bern")
        XCTAssertEqual(rows[0].position.lat, 46.9480, accuracy: 1e-9)
    }

    func testSwisstopoDropsEmptyAndRepeatedRows() throws {
        let rows = try swiss("""
        {"results":[
         {"attrs":{"label":"<b>Bern\\n</b> (BE) - Bern","origin":"gazetteer","lon":7.4,"lat":46.9,"objectclass":"TLM_SIEDLUNGSNAME"}},
         {"attrs":{"label":"<b>Bern (BE)</b>","origin":"gg25","lon":7.4,"lat":46.9}},
         {"attrs":{"label":"<b>Bern (BE)</b>","origin":"gg25","lon":7.5,"lat":46.9}}
        ]}
        """)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].origin, .gg25)
    }

    func testSwisstopoDropsRowsNowhereOnEarth() throws {
        let rows = try swiss("""
        {"results":[
         {"attrs":{"label":"<b>Bern (BE)</b>","origin":"gg25","lon":999,"lat":999}},
         {"attrs":{"label":"<b>Thun (BE)</b>","origin":"gg25","lon":7.6,"lat":-1e300}},
         {"attrs":{"label":"<b>Bern (BE)</b>","origin":"gg25","lon":7.4,"lat":46.9}}
        ]}
        """)
        XCTAssertEqual(rows.map(\.title), ["Bern"])
        XCTAssertEqual(rows.first?.position, LatLon(lat: 46.9, lon: 7.4))
    }

    func testGazetteerKinds() {
        func kind(_ t: String,
                  _ oc: String = "") -> SearchKind
        {
            SwisstopoSearch.gazetteerKind(type: t, objectclass: oc).kind
        }
        XCTAssertEqual(kind("Local name"), .nature)
        XCTAssertEqual(kind("", "TLM_SIEDLUNGSNAME"), .city)
        XCTAssertEqual(kind("River"), .water)
        XCTAssertEqual(kind("Peak"), .mountain)
        XCTAssertEqual(kind("Forest"), .nature)
        XCTAssertEqual(kind("Building"), .building)
        XCTAssertEqual(kind("Something else"), .other)
    }

    // MARK: Photon

    private let photon = """
    {"features":[
     {"geometry":{"coordinates":[7.4401916,46.9493144]},"properties":{"osm_type":"N","osm_id":5195631034,"osm_key":"shop","osm_value":"supermarket","name":"Migros","street":"Neuengassunterführung","city":"Bern","countrycode":"CH"}},
     {"geometry":{"coordinates":[7.4401,46.9493]},"properties":{"osm_type":"W","osm_id":99,"osm_key":"building","osm_value":"yes","name":"Migros","city":"Bern","countrycode":"CH"}},
     {"geometry":{"coordinates":[8.0,47.0]},"properties":{"osm_type":"N","osm_id":1,"osm_key":"highway","osm_value":"bus_stop","name":"Skipped","countrycode":"CH"}},
     {"geometry":{"coordinates":[2.35,48.85]},"properties":{"osm_type":"N","osm_id":2,"osm_key":"shop","osm_value":"bakery","name":"Paris","countrycode":"FR"}},
     {"geometry":{"coordinates":[7.45,46.95]},"properties":{"osm_type":"N","osm_id":3,"osm_key":"amenity","osm_value":"fast_food","name":"Kebab","street":"Marktgasse","housenumber":"5","town":"Bern","countrycode":"CH"}}
    ]}
    """

    func testPhotonPlaces() throws {
        let answer = try JSONDecoder().decode(PhotonSearch.Answer.self, from: Data(photon.utf8))
        let origin = LatLon(lat: 46.9488, lon: 7.4391)
        let found = (answer.features ?? []).compactMap { PhotonSearch.place($0, origin: origin) }
        XCTAssertEqual(found.map(\.title), ["Migros", "Migros", "Kebab"]) // a path and a place abroad are left out
        XCTAssertEqual(found[0].kind, .shop)
        XCTAssertEqual(found[0].osmID, "osm:N5195631034")
        XCTAssertEqual(found[0].category, "Supermarket")
        XCTAssertEqual(found[0].address, "Neuengassunterführung, Bern")
        XCTAssertEqual(found[2].category, "Fast food")
        XCTAssertEqual(found[2].kind, .food)
        XCTAssertEqual(found[2].address, "Marktgasse 5, Bern")
        XCTAssertNotNil(found[0].distance)
        // the shop and its building are one place: the shop stays
        let deduped = PlaceSearch.dedupe(found)
        XCTAssertEqual(deduped.count, 2)
        XCTAssertFalse(deduped[0].building)
        XCTAssertEqual(PlaceSearch.subtitle(found[2]).hasPrefix("Fast food · "), true)
    }

    func testPhotonDropsPlacesNowhereOnEarth() throws {
        func found(_ at: String) throws -> [String] {
            let json = #"{"features":[{"geometry":{"coordinates":\#(at)},"properties":{"osm_key":"shop","osm_value":"bakery","name":"Bread","countrycode":"CH"}}]}"#
            return (try JSONDecoder().decode(PhotonSearch.Answer.self, from: Data(json.utf8)).features ?? [])
                .compactMap { PhotonSearch.place(
                    $0,
                    origin: nil
                )?.title }
        }
        for at in ["[999,999]", "[7.4,1e300]", "[180.1,47]", "[7.4]"] { XCTAssertEqual(try found(at), [], at) }
        XCTAssertEqual(try found("[7.4,46.9]"), ["Bread"])
    }

    func testPhotonReverseTitle() throws {
        func title(_ json: String, _ at: LatLon) throws -> String? {
            PhotonSearch.reverseTitle(try JSONDecoder().decode(PhotonSearch.Answer.self, from: Data(json.utf8)), at: at)
        }
        let at = LatLon(lat: 46.9480, lon: 7.4515)
        XCTAssertEqual(try title("""
        {"features":[{"geometry":{"coordinates":[7.4515,46.9480]},"properties":{"osm_key":"building","osm_value":"yes","name":"Zytglogge","street":"Kramgasse","housenumber":"49","city":"Bern"}}]}
        """, at), "Zytglogge")
        XCTAssertEqual(try title("""
        {"features":[{"geometry":{"coordinates":[7.4515,46.9480]},"properties":{"osm_key":"highway","osm_value":"residential","name":"Kramgasse","street":"Kramgasse","housenumber":"12","city":"Bern"}}]}
        """, at), "Kramgasse 12")
        // some way off: "Near …"
        XCTAssertEqual(try title("""
        {"features":[{"geometry":{"coordinates":[7.4515,46.9490]},"properties":{"osm_key":"building","osm_value":"yes","street":"Gerechtigkeitsgasse","housenumber":"3","city":"Bern"}}]}
        """, at), "Near Gerechtigkeitsgasse 3")
        XCTAssertNil(try title("{\"features\":[]}", at))
    }

    func testPhotonRankingPrefersNearerNames() {
        let from = LatLon(lat: 46.9488, lon: 7.4391)
        func r(_ t: String, _ lat: Double, _ lon: Double) -> SearchResult {
            SearchResult(
                title: t,
                kind: .shop,
                origin: .place,
                position: LatLon(lat: lat, lon: lon)
            )
        }
        // the first of Photon's list is 20 km away, the second one 300 m: 300 m ≈ one place
        let ranked = PhotonSearch.rank([r("Far", 47.1, 7.6), r("Near", 46.951, 7.4391)], from: from)
        XCTAssertEqual(ranked.map(\.title), ["Near", "Far"])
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

    func testPhotonURLs() {
        let cat = PlaceCategory.match("hotel")!
        let url = PhotonSearch.nearbyURL(cat, center: LatLon(lat: 46.9480, lon: 7.4474), radiusKm: 1.5, language: "en")
            .absoluteString
        XCTAssertTrue(url.contains("photon.komoot.io/reverse"))
        XCTAssertTrue(url.contains("osm_tag=tourism:hotel") || url.contains("osm_tag=tourism%3Ahotel"))
        XCTAssertTrue(url.contains("lat=46.948"))
        XCTAssertTrue(url.contains("radius=1.5"))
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

    // MARK: Wikidata and OpenStreetMap

    func testOSMTagsMakeAPlaceRicher() {
        var r = SearchResult(
            title: "Trattoria",
            kind: .food,
            origin: .place,
            position: LatLon(lat: 46.9, lon: 7.4),
            osmID: "osm:N1"
        )
        r.category = "Restaurant"
        let e = PlaceEnrichment.apply(
            ["opening_hours": "24/7", "website": "example.org", "phone": "+41 31 000 00 00", "cuisine": "italian;pizza",
             "wikimedia_commons": "File:Trattoria.jpg", "wikidata": "Q42"],
            to: r
        )
        XCTAssertEqual(e.info[PlaceInfo.website], "https://example.org")
        XCTAssertEqual(e.info[PlaceInfo.openingHours], "24/7")
        XCTAssertEqual(e.openNow, true)
        XCTAssertEqual(e.category, "Restaurant, italian")
        XCTAssertEqual(e.photo, "https://commons.wikimedia.org/wiki/Special:FilePath/Trattoria.jpg?width=400")
        XCTAssertTrue(e.enriched)
        XCTAssertGreaterThan(e.score ?? 0, 7)
        XCTAssertEqual(PlaceEnrichment.osmParts("osm:W123")?.number, "123")
        XCTAssertNil(PlaceEnrichment.osmParts("poi:1"))
    }

    func testWikidataClaimsDecode() throws {
        let json = """
        {"entities":{"Q42":{"claims":{"P18":[{"mainsnak":{"datavalue":{"value":"Douglas Adams.jpg"}}}]}},"Q43":{"claims":{"P18":[{"mainsnak":{"datavalue":{"value":{"id":"x"}}}}]}}}}
        """
        let c = try JSONDecoder().decode(PlaceEnrichment.Claims.self, from: Data(json.utf8))
        XCTAssertEqual(c.entities?["Q42"]?.claims?.P18?.first?.mainsnak?.datavalue?.value, "Douglas Adams.jpg")
        XCTAssertNil(c.entities?["Q43"]?.claims?.P18?.first?.mainsnak?.datavalue?.value)
        XCTAssertTrue(PlaceEnrichment.commonsFile("File:Douglas Adams.jpg").hasSuffix("Douglas%20Adams.jpg?width=400"))
    }
}
