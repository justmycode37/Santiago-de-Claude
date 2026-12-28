// LOGIC_TEST
import XCTest
@testable import Santiago

/// "PlaceSearch: Photon, OSM API, Kante engine, Wikidata photos …" of apps/web/tests/test_places_storage.mts.
final class PlaceSearchTests: XCTestCase {
    let center = LatLon(lat: 46.948, lon: 7.4474), origin = LatLon(lat: 46.95, lon: 7.44)
    let engine = FakeEngine(), web = FakeWeb([
        (
            "photon.komoot.io",
            #"{"features":[{"geometry":{"coordinates":[7.447,46.948]},"properties":{"osm_type":"N","osm_id":1,"osm_key":"amenity","osm_value":"pharmacy","name":"Apotheke Zytglogge","countrycode":"CH","street":"Kramgasse","housenumber":"1","city":"Bern"}}]}"#
        ),
        (
            "api.openstreetmap.org/api/0.6/nodes",
            #"{"elements":[{"type":"node","id":1,"tags":{"opening_hours":"Mo-Su 08:00-20:00","phone":"+41 31 311 11 11","wheelchair":"yes"}},{"type":"node","id":2,"tags":{"phone":"+41 21 803 24 41;+41 78 632 13 89","website":"a.ch;b.ch"}}]}"#
        ),
        (
            "wikidata.org",
            #"{"entities":{"Q5":{"claims":{"P18":[{"mainsnak":{"datavalue":{"value":"Apotheke Weit.jpg"}}}]}},"Q12":{"claims":{"P154":[{"mainsnak":{"datavalue":{"value":"Bijou.svg"}}}]}}}}"#
        ),
    ])
    lazy var places = PlaceSearch(engine: engine, web: web.web, memory: AnswerMemory(), pictures: WikidataMemory())

    nonisolated static func pharmacy(
        _ id: Int,
        _ name: String,
        _ lon: Double,
        _ prominence: UInt32 = 30,
        _ more: (inout Kante_V1_Place) -> Void = { _ in }
    ) -> Kante_V1_Place {
        enginePlace("poi:\(id)", name, "Pharmacy · Marktgasse 2, Bern", lon: lon) {
            ($0.icon, $0.category, $0.tag, $0.prominence) = ("pharmacy", "Pharmacy", "amenity:pharmacy", prominence)
            more(&$0)
        }
    }
    nonisolated static let byTag = [
        pharmacy(4, "Pharmacy", 7.4484, 2),
        pharmacy(8, "Apotheke Bubenberg", 7.4494, 54) {
            ($0.info.openingHours, $0.info.website, $0.info.image) = (
                "24/7",
                "bubenberg.ch",
                "https://commons.wikimedia.org/x.jpg"
            )
            ($0.info.phone, $0.info.wheelchair, $0.info.wikidata) = ("+41 31 000 00 00", "yes", "Q1")
        },
        pharmacy(12, "Pharmacy (Amavita)", 7.4479, 5), pharmacy(16, "Apotheke Weit", 7.4534),
    ]
    /// What the engine answers by name: a stop, the pharmacy and, asked for it, a café with `picture`.
    nonisolated static func byName(_ q: String, picture: (inout Kante_V1_PoiInfo) -> Void) -> [Kante_V1_Place] {
        var out = [enginePlace("st:1", "Bern", lon: 7.439, lat: 46.949, kind: .station),
                   pharmacy(20, "Apotheke Zytglogge", 7.447) { $0.detail = "Pharmacy · Kramgasse 1, Bern" }]
        if q.lowercased().contains("bijou") {
            out.append(pharmacy(50, "Café Bijou", 7.447) {
                ($0.detail, $0.category, $0.tag) = ("Café · Kramgasse 9, Bern", "Café", "amenity:cafe")
                ($0.info.openingHours, $0.info.phone, $0.info.website) = (
                    "Mo-Su 08:00-20:00",
                    "+41 31 222 22 22",
                    "bijou.ch"
                )
                picture(&$0.info)
            })
        }
        return out
    }

    private let clock = StoppedClock()

    override func setUp() {
        clock.stop(for: self)
        engine
            .answers { r in
                r.tags.isEmpty ? Self.byName(r.q) { $0.image = "https://commons.wikimedia.org/b.jpg" } : Self.byTag
            }
    }

    func search(_ q: String, from: LatLon? = nil, at: LatLon? = nil,
                area: SearchArea? = nil) async throws -> PlaceAnswer
    {
        (engine.asked, web.asked) = ([], [])
        return try await places.search(q, center: at ?? center, origin: from ?? at ?? center, area: area)
    }
    func place(_ title: String, _ info: [String: String]? = nil, lon: Double = 7.447, id: String? = nil) -> AppPlace {
        AppPlace(name: title, coordinate: LatLon(lat: 46.948, lon: lon).coordinate, kind: .poi, kanteID: id, info: info)
    }

    // MARK: Without the engine's places

    func testPhotonAnswersWhileTheEngineCannot() async throws {
        let a = try await search("apotheke", from: origin)
        XCTAssertTrue(engine.asked.isEmpty)
        XCTAssertTrue(web.asked.allSatisfy { $0.contains("photon.komoot.io/reverse") })
        XCTAssertEqual(web.asked.count, 2, "asked once more, further around")
        XCTAssertEqual(a.category, "Pharmacies")
        XCTAssertEqual(a.results.first?.osmID, "osm:N1")
        XCTAssertEqual(a.results.first?.kind, .health)
        XCTAssertEqual(a.results.first?.fromOSM, true)
        let b = try await search("Zytglogge", from: origin)
        XCTAssertTrue(web.asked[0].contains("photon.komoot.io/api/?"))
        XCTAssertNil(b.category)
        XCTAssertEqual(b.results.count, 1)
        let c = try await search("pharmacy open now", from: origin)
        XCTAssertTrue(c.openNow)
        XCTAssertEqual(c.category, "Pharmacies")
        XCTAssertEqual(PlaceSearch.attribution, "Places © OpenStreetMap contributors")
    }

    func testDetailsFromOpenStreetMap() async {
        let d = await places.details(of: place("Apotheke Zytglogge", [PlaceInfo.osmID: "osm:N1"]))
        XCTAssertTrue(web.has("api.openstreetmap.org"))
        XCTAssertFalse(web.has("overpass"))
        XCTAssertEqual(d.phone, "+41 31 311 11 11")
        XCTAssertEqual(d.weekLines.first, "Monday: 08:00–20:00")
        XCTAssertEqual(d.wheelchair, "Wheelchair accessible")
        XCTAssertNotNil(d.open)
        let row = await places.details(of: place(
            "Bar",
            [PlaceInfo.openingHours: "Mo-Su 17:00-sunset", PlaceInfo.website: "bar.ch"]
        ))
        XCTAssertTrue(row.weekLines.isEmpty)
        XCTAssertEqual(row.hoursText, "Mo-Su 17:00-sunset")
        XCTAssertNil(row.open)
        XCTAssertEqual(row.website, "https://bar.ch")
    }

    func testTheFirstOfSeveralPhonesAndWebsites() async {
        for p in [
            place("Café", [PlaceInfo.osmID: "osm:N2"]),
            place("Café", [PlaceInfo.phone: "+41 21 803 24 41;+41 78 632 13 89", PlaceInfo.website: "a.ch;b.ch"])
        ] {
            let d = await places.details(of: p)
            XCTAssertEqual([d.phone, d.website], ["+41 21 803 24 41", "https://a.ch"])
        }
        var r = SearchResult(title: "Café", kind: .other, origin: .place, position: center, osmID: "osm:N2")
        r.fromOSM = true
        let listed = await places.enrich([r])
        XCTAssertEqual(
            [listed[0].info[PlaceInfo.phone], listed[0].info[PlaceInfo.website]],
            ["+41 21 803 24 41", "https://a.ch"]
        )
        XCTAssertTrue(listed[0].enriched)
        // one that cannot be had stays as it is
        r.osmID = "osm:W5"
        let way = await places.enrich([r])
        XCTAssertNil(way[0].info[PlaceInfo.phone])
    }

    // MARK: The engine

    func testTheEnginesPlacesOfAKind() async throws {
        engine.features = ["search-tags", "reverse-poi"]
        let a = try await search("apotheke"), q = engine.asked
        XCTAssertTrue(web.asked.isEmpty)
        XCTAssertEqual(q.count, 2)
        XCTAssertEqual(q[0].tags, ["amenity:pharmacy", "shop:chemist"])
        XCTAssertEqual([q[0].radiusM, q[1].radiusM], [1500, 6000])
        XCTAssertEqual([q[0].limit, q[0].named], [40, 40])
        XCTAssertEqual(q[0].q, "")
        XCTAssertFalse(q[0].hasWithin)
        XCTAssertEqual(a.category, "Pharmacies")
        // one without a name of its own counts 250 m further
        XCTAssertEqual(a.results.map(\.id), ["poi:8", "poi:12", "poi:4", "poi:16"])
        XCTAssertEqual(a.results.map(\.unnamed), [false, true, true, false])
        let best = a.results[0]
        XCTAssertEqual(best.kind, .health)
        XCTAssertEqual(best.address, "Marktgasse 2, Bern")
        XCTAssertEqual(best.category, "Pharmacy")
        XCTAssertEqual(best.photo, "https://commons.wikimedia.org/x.jpg")
        XCTAssertEqual(best.info[PlaceInfo.phone], "+41 31 000 00 00")
        XCTAssertEqual(best.score, 5.4)
        XCTAssertTrue(best.enriched)
        XCTAssertEqual(best.openNow, true, "round the clock: open also on a public holiday")
    }

    func testAskedOnceWhenThereAreEnoughAndKept() async throws {
        engine.features = ["search-tags"]
        engine.answers { _ in Self.byTag + (30 ... 33).map { Self.pharmacy($0, "Apotheke \($0)", 7.45) } }
        _ = try await search("pharmacy", at: LatLon(lat: 46.95, lon: 7.48))
        XCTAssertEqual(engine.asked.count, 1)
        _ = try await search("apotheke", at: LatLon(lat: 46.95, lon: 7.48))
        XCTAssertEqual(engine.asked.count, 0, "the same question from memory")
        _ = try await search("apotheke", area: SearchArea(west: 7.44, south: 46.94, east: 7.46, north: 46.96))
        XCTAssertEqual(engine.asked.count, 1)
        XCTAssertTrue(engine.asked[0].hasWithin)
        XCTAssertFalse(engine.asked[0].hasRadiusM)
        XCTAssertEqual(engine.asked[0].within.southWest.lonE7, 74_400_000)
    }

    func testTheEnginesPlacesByName() async throws {
        engine.features = ["search-tags"]
        let a = try await search("Zytglogge")
        XCTAssertEqual(engine.asked[0].q, "Zytglogge")
        XCTAssertEqual(engine.asked[0].limit, 30)
        XCTAssertNil(a.category)
        XCTAssertEqual(a.results.map(\.id), ["poi:20"], "stops are not places")
    }

    func testPhotonWhenTheEngineIsDown() async throws {
        engine.features = ["search-tags"]
        engine.isDown = true
        let a = try await search("apotheke")
        XCTAssertEqual(a.results.first?.osmID, "osm:N1")
        XCTAssertTrue(web.has("photon.komoot.io"))
    }

    func testPhotonWhenTheEngineRefuses() async throws {
        engine.features = ["search-tags"]
        engine.answers { _ in throw KanteError(reason: .refused, code: 3) }
        let a = try await search("apotheke")
        XCTAssertEqual(a.results.first?.osmID, "osm:N1")
    }

    func testWhatStandsAtAPoint() async throws {
        engine.features = ["reverse-poi"]
        engine.reverses { r in
            switch r.pos.lonE7 {
            case 91_750_000: return enginePlace("coord:2", "Pinned location", lon: 9.175, kind: .coord)
            case 74_400_000: return enginePlace("coord:3", "Studio 2.1", lon: 7.44, kind: .coord) {
                    ($0.distM, $0.tag) = (
                        5,
                        "amenity:studio"
                    )
                }
            case 74_474_000: return enginePlace("coord:1", "Kramgasse 12.1", lon: 7.4474, kind: .coord) { $0.distM = 20
                }
            default: return enginePlace("poi:9", "Bärenpark", lon: 7.45) { $0.distM = 120 }
            }
        }
        func title(_ lon: Double, _ lat: Double) async throws -> String? {
            try await places.reverse(LatLon(
                lat: lat,
                lon: lon
            ))
        }
        let near = try await title(7.4474, 46.948), off = try await title(7.45, 46.95), studio = try await title(
            7.44,
            46.95
        )
        XCTAssertEqual([near, off, studio], ["Kramgasse 12", "Near Bärenpark", "Studio 2.1"])
        XCTAssertTrue(web.asked.isEmpty)
        // it knows nothing there: Photon is asked
        let abroad = try await title(9.175, 47.66)
        XCTAssertNotEqual(abroad, "Pinned location")
        XCTAssertTrue(web.has("photon"))
    }

    // MARK: Pictures

    func row(_ id: String, _ q: String, photo: String? = nil) -> SearchResult {
        var r = SearchResult(id: id, title: id, kind: .health, origin: .place, position: center, kanteID: id)
        (r.fromOSM, r.enriched, r.score, r.photo) = (true, true, 1, photo)
        r.info[PlaceInfo.wikidata] = q
        return r
    }

    func testPicturesFromWikidataWhileTheEngineHasNone() async {
        engine.features = ["search-tags"]
        let rows = [
            row("poi:40", "Q5"),
            row("poi:41", "Q6", photo: "https://commons.wikimedia.org/y.jpg"),
            row("poi:42", "Q7")
        ]
        XCTAssertTrue(places.wantsDetails(rows))
        let got = await places.enrich(rows)
        XCTAssertEqual(web.asked.count, 1)
        XCTAssertTrue(web.asked[0].hasSuffix("ids=Q5%7CQ7") || web.asked[0].hasSuffix("ids=Q5|Q7"), web.asked[0])
        XCTAssertEqual(got[0].photo?.contains("Apotheke%20Weit.jpg"), true)
        XCTAssertEqual(got[0].score, 3)
        XCTAssertEqual(got[1].photo, "https://commons.wikimedia.org/y.jpg")
        XCTAssertNil(got[2].photo)
        engine.features = ["search-tags", "search-pictures"]
        web.asked = []
        XCTAssertFalse(places.wantsDetails([row("poi:43", "Q8")]))
        let none = await places.enrich([row("poi:43", "Q8")])
        XCTAssertNil(none[0].photo)
        let logo = await places.details(of: place(
            "Coop",
            [PlaceInfo.wikidata: "Q9", PlaceInfo.logo: "https://commons.wikimedia.org/coop.svg"],
            id: "poi:31"
        ))
        XCTAssertTrue(logo.photoIsLogo)
        let bare = await places.details(of: place(
            "Brunnen",
            [PlaceInfo.wikidata: "Q10", PlaceInfo.brandWikidata: "Q11"],
            id: "poi:32"
        ))
        XCTAssertNil(bare.photo)
        XCTAssertTrue(web.asked.isEmpty)
    }

    func testTheNearestAndTheNearestNamed() {
        func r(_ id: String, _ lon: Double, _ unnamed: Bool) -> SearchResult {
            var x = SearchResult(
                id: id,
                title: id,
                kind: .other,
                origin: .place,
                position: LatLon(lat: 46.948, lon: lon)
            )
            x.unnamed = unnamed
            return x
        }
        let pool = (0 ..< 4).map { r("u\($0)", 7.4474 + 0.0001 * Double($0), true) } + [
            r("n1", 7.4527, false),
            r("n2", 7.4554, false)
        ]
        XCTAssertEqual(PlaceSearch.nearestPool(pool, from: center, 3).map(\.id), ["u0", "u1", "u2", "n1", "n2"])
        XCTAssertEqual(PlaceCategory.match("polizeiposten")?.label, "Police")
        XCTAssertEqual(PlaceCategory.match("gendarmerie")?.label, "Police")
    }

    // MARK: Places kept by their name

    /// Its address, phone, website, whether it has hours, whether it has a photo.
    func kept(_ p: AppPlace) async -> [String] {
        engine.asked = []
        let d = await places.details(of: p)
        return [d.address, d.phone, d.website, d.weekLines.isEmpty ? "" : "hours", d.photo == nil ? "" : "photo"]
    }

    func testAPlaceKeptByItsNameIsLookedUp() async {
        engine.features = ["search-tags"]
        let found = ["Kramgasse 9, Bern", "+41 31 222 22 22", "https://bijou.ch", "hours", "photo"], none = [
            "",
            "",
            "",
            "",
            ""
        ]
        var got = await kept(place("cafe bijou"))
        XCTAssertEqual(got, found)
        XCTAssertEqual(engine.asked.map(\.q), ["cafe bijou"])
        XCTAssertTrue(engine.asked[0].hasWithin)
        got = await kept(place("Bijou, old name", id: "poi:50"))
        XCTAssertEqual(got, found, "by its id under another name")
        got = await kept(place("Café Bijou", lon: 7.4495))
        XCTAssertEqual(got, none, "not one of its name 190 m away")
        got = await kept(place("Something else"))
        XCTAssertEqual(got, none)
        engine.isDown = true
        got = await kept(place("Café Bijou", lon: 7.4471))
        XCTAssertEqual(got, none, "offline: what is kept")
    }

    func testAPlaceOfTheMapIsNotLookedUpByItsName() async {
        engine.features = ["search-tags"]
        var toilet = SearchResult(
            title: "Café Bijou",
            subtitle: "Toilet",
            kind: .toilet,
            origin: .place,
            position: center
        )
        toilet.address = "Kramgasse 1"
        XCTAssertFalse(PlaceSearch.isKeptByName(toilet.appPlace))
        let got = await kept(toilet.appPlace)
        XCTAssertEqual(got, ["Kramgasse 1", "", "", "", ""], "not what another one of its name nearby is")
        XCTAssertTrue(engine.asked.isEmpty)
        // the same place once it is recent or saved
        XCTAssertTrue(PlaceSearch.isKeptByName(toilet.historyPlace.searchResult.appPlace))
        XCTAssertTrue(PlaceSearch.isKeptByName(SearchResult(place: toilet.historyPlace.searchResult.appPlace).appPlace))
    }

    func testItsPhotoElseItsBrandsLogo() async {
        engine.features = ["search-tags"]
        engine.answers { r in Self.byName(r.q) { $0.wikidata = "Q5" } }
        let own = await places.details(of: place("Café Bijou", lon: 7.4472))
        XCTAssertEqual(own.photo?.contains("Apotheke%20Weit.jpg"), true)
        XCTAssertFalse(own.photoIsLogo)
        engine.answers { r in Self.byName(r.q) { $0.brandWikidata = "Q12" } }
        let brand = await places.details(of: place("Café Bijou", lon: 7.4473))
        XCTAssertEqual(brand.photo?.contains("Bijou.svg"), true)
        XCTAssertTrue(brand.photoIsLogo)
    }

    func testAnswersAreKeptForTenMinutesAndAskedOnce() async throws {
        nonisolated final class Clock: @unchecked Sendable { var now = 0.0; var asks = 0 }
        let c = Clock(), memory = AnswerMemory(now: { c.now })
        @Sendable func ask() async throws -> Int {
            try await memory
                .kept("k") { c.asks += 1; try await Task.sleep(for: .milliseconds(5)); return c.asks }
        }
        async let a = ask(), b = ask()
        let both = try await [a, b]
        XCTAssertEqual(both, [1, 1], "two askers share one request")
        c.now = 599
        let again = try await ask()
        XCTAssertEqual(again, 1)
        XCTAssertTrue(memory.has("k"))
        c.now = 601
        XCTAssertFalse(memory.has("k"))
        let later = try await ask()
        XCTAssertEqual(later, 2)
        // a failure is forgotten
        do { _ = try await memory.kept("f") { () async throws -> Int in
            throw CocoaError(.fileNoSuchFile)
        }; XCTFail("no failure") } catch {}
        XCTAssertFalse(memory.has("f"))
    }

    func testThePicturesFoundAreNotKeptForEver() async {
        let memory = WikidataMemory(), most = WikidataMemory.most
        for i in 0 ..< most { await memory.set("Q\(i):P18", "\(i)") }
        await memory.set("Q0:P18", "again")
        let first = await memory.url(for: "Q0:P18")
        XCTAssertEqual(first, "again", "as many as fit are all there")
        await memory.set("Q\(most):P18", "new")
        let gone = await memory.url(for: "Q\(most / 4 - 1):P18"), stays = await memory.url(for: "Q\(most / 4):P18"),
            new = await memory.url(for: "Q\(most):P18")
        XCTAssertNil(gone)
        XCTAssertEqual(stays, "\(most / 4)")
        XCTAssertEqual(new, "new")
    }
}
