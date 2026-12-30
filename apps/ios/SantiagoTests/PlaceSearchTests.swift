// LOGIC_TEST
import XCTest
@testable import Santiago

/// Search stays local. Details are read from the result itself.
final class PlaceSearchTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    let center = LatLon(lat: 46.948, lon: 7.4474), origin = LatLon(lat: 46.95, lon: 7.44)
    let engine = FakeEngine()
    lazy var places = PlaceSearch(engine: engine, memory: AnswerMemory())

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
        engine.asked = []
        return try await places.search(
            q,
            center: at ?? center,
            origin: from ?? at ?? center,
            area: area,
            publicMap: true
        )
    }
    func place(_ title: String, _ info: [String: String]? = nil, lon: Double = 7.447, id: String? = nil) -> AppPlace {
        AppPlace(name: title, coordinate: LatLon(lat: 46.948, lon: lon).coordinate, kind: .poi, kanteID: id, info: info)
    }

    // MARK: Local search

    func testCategoryUsesLocalTiles() async throws {
        let a = try await search("apotheke", from: origin)
        XCTAssertFalse(engine.asked.isEmpty)
        XCTAssertTrue(a.results.contains { $0.id == "poi:8" })
    }

    func testMissingTilesNeverSendSearchTextOrCategoryCoordinatesToAnotherService() async {
        engine.answers { _ in throw KanteError(reason: .down) }
        for text in ["apotheke", "Zytglogge", "pharmacy open now"] {
            let answer = try? await search(text, from: origin)
            XCTAssertNil(answer)
        }
    }

    func testIdentifiersAloneDoNotFillMissingDetails() {
        let d = PlaceDetails.from(place: place("Apotheke Zytglogge", [
            PlaceInfo.osmID: "osm:N1", PlaceInfo.wikidata: "Q5"
        ]))
        XCTAssertEqual(d.phone, "")
        XCTAssertEqual(d.website, "")
        XCTAssertNil(d.photo)
        XCTAssertNil(d.open)
        XCTAssertTrue(d.weekLines.isEmpty)
    }

    func testDetailsUseTheLocalRecord() {
        let d = PlaceDetails.from(place: place("Apotheke Zytglogge", [
            PlaceInfo.osmID: "osm:N1", PlaceInfo.openingHours: "Mo-Su 08:00-20:00",
            PlaceInfo.phone: "+41 31 311 11 11", PlaceInfo.wheelchair: "yes"
        ]))
        XCTAssertEqual(d.phone, "+41 31 311 11 11")
        XCTAssertEqual(d.weekLines.first, "Monday: 08:00–20:00")
        XCTAssertEqual(d.wheelchair, "Wheelchair accessible")
        XCTAssertNotNil(d.open)
        let row = PlaceDetails.from(place: place(
            "Bar",
            [PlaceInfo.openingHours: "Mo-Su 17:00-sunset", PlaceInfo.website: "bar.ch"]
        ))
        XCTAssertTrue(row.weekLines.isEmpty)
        XCTAssertEqual(row.hoursText, "Mo-Su 17:00-sunset")
        XCTAssertNil(row.open)
        XCTAssertEqual(row.website, "https://bar.ch")
    }

    func testTheFirstOfSeveralPhonesAndWebsites() {
        let d = PlaceDetails.from(place: place("Café", [
            PlaceInfo.osmID: "osm:N2", PlaceInfo.phone: "+41 21 803 24 41;+41 78 632 13 89",
            PlaceInfo.website: "a.ch;b.ch"
        ]))
        XCTAssertEqual([d.phone, d.website], ["+41 21 803 24 41", "https://a.ch"])
    }

    // MARK: The engine

    func testTheEnginesPlacesOfAKind() async throws {
        let a = try await search("apotheke"), q = engine.asked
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
        XCTAssertEqual(best.openNow, true, "round the clock: open also on a public holiday")
    }

    func testAskedOnceWhenThereAreEnoughAndKept() async throws {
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
        let a = try await search("Zytglogge")
        XCTAssertEqual(engine.asked[0].q, "Zytglogge")
        XCTAssertEqual(engine.asked[0].limit, 30)
        XCTAssertNil(a.category)
        XCTAssertEqual(a.results.map(\.id), ["poi:20"], "stops are not places")
    }

    func testUnavailableAndRefusedSearchStayLocal() async {
        engine.isDown = true
        let missing = try? await search("apotheke")
        XCTAssertNil(missing)
        engine.isDown = false
        engine.answers { _ in throw KanteError(reason: .refused, code: 3) }
        let refused = try? await search("apotheke")
        XCTAssertNil(refused)
    }

    func testWhatStandsAtAPoint() async throws {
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
        // A missing address must not send a private pin to Photon.
        let abroad = try await title(9.175, 47.66)
        XCTAssertNil(abroad)
    }

    // MARK: Pictures

    func testPicturesUseOnlyTheLinksProvidedWithThePlace() {
        let logo = PlaceDetails.from(place: place(
            "Coop",
            [PlaceInfo.wikidata: "Q9", PlaceInfo.logo: "https://commons.wikimedia.org/coop.svg"],
            id: "poi:31"
        ))
        XCTAssertTrue(logo.photoIsLogo)
        let bare = PlaceDetails.from(place: place("Brunnen", [PlaceInfo.wikidata: "Q10"], id: "poi:32"))
        XCTAssertNil(bare.photo)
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
    func kept(_ p: AppPlace) -> [String] {
        engine.asked = []
        let d = PlaceDetails.from(place: p)
        return [d.address, d.phone, d.website, d.weekLines.isEmpty ? "" : "hours", d.photo == nil ? "" : "photo"]
    }

    func testStoredNamesAndPrivateOriginsStayOnDevice() async throws {
        let got = kept(place("Bijou, old name", id: "poi:50"))
        XCTAssertEqual(got, ["", "", "", "", ""])
        let local = try await places.search("pharmacy", center: center, origin: origin)
        XCTAssertEqual(local.category, "Pharmacies")
        XCTAssertTrue(engine.asked.isEmpty)
    }

    func testAPlaceOfTheMapIsNotLookedUpByItsName() {
        var toilet = SearchResult(
            title: "Café Bijou",
            subtitle: "Toilet",
            kind: .toilet,
            origin: .place,
            position: center
        )
        toilet.address = "Kramgasse 1"
        let got = kept(toilet.appPlace)
        XCTAssertEqual(got, ["Kramgasse 1", "", "", "", ""], "not what another one of its name nearby is")
        XCTAssertTrue(engine.asked.isEmpty)
        let recent = toilet.historyPlace.searchResult.appPlace
        XCTAssertEqual(recent.info?[PlaceInfo.kept], "1")
        XCTAssertTrue(PlaceDetails.from(place: recent).phone.isEmpty)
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
}
