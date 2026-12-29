// LOGIC_TEST
import XCTest
@testable import Santiago

/// The shared ranking examples live in the Rust rules. Check the Swift rows on both sides of the bridge.
final class SearchRankTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    let bern = LatLon(lat: 46.9488, lon: 7.4391)
    func near(_ km: Double) -> LatLon {
        LatLon(lat: bern.lat + km / 111.2, lon: bern.lon)
    }
    func r(_ title: String, _ p: LatLon, kind: SearchKind = .address, origin: SearchOrigin = .address) -> SearchResult {
        SearchResult(title: title, kind: kind, origin: origin, position: p)
    }
    func order(_ l: [SearchResult]) -> String {
        l.map(\.title).joined(separator: ", ")
    }

    func testPersonalIndicesKeepTheOriginalRows() {
        let hit = r("Café", bern), other = r("Café Nord", near(2))
        let saved = SavedPlace(id: "s", role: .fav, p: other.historyPlace, name: "Café", t: 1, icon: "star")
        let recent = HistoryEntry(item: .place(hit.historyPlace), id: "r", t: 1, s: 2)
        let rows = SearchRank.suggestions(
            "cafe",
            results: [hit],
            saved: [saved],
            recent: [recent],
            now: 2
        )
        XCTAssertEqual(rows.saved, [saved])
        XCTAssertTrue(rows.recent.isEmpty)
    }

    func place(_ title: String, _ p: LatLon, metres: Double) -> SearchResult {
        var x = r(title, p, kind: .shop, origin: .place)
        x.distance = metres
        x.fromOSM = true
        return x
    }

    #if !os(iOS)
        func testWithoutRulesTheSourcesKeepTheirRows() {
            let far = place("Rose", near(1), metres: 1000), close = place("Rose", near(0.99), metres: 990)
            let online = PlaceAnswer(category: "Pharmacies", openNow: false, results: [close])
            let recent = HistoryEntry(item: .place(close.historyPlace), id: "r", t: 1, s: 2)
            Rules.$isShut.withValue(true) {
                let all = SearchRank.combine(text: "pharmacy", .init(online: online, kante: [far]))
                XCTAssertEqual(all.results.map(\.distance), [1000, 990])
                XCTAssertTrue(SearchRank.suggestions("rose", results: [], saved: [], recent: [recent], now: 2).recent
                    .isEmpty)
            }
        }
    #endif

    func testTheEngineLeadsAndTwinsAreLeftOut() {
        var kante = r("Bern", bern, kind: .station, origin: .kante)
        kante.kanteID = "st:1"
        let swiss = [
            r("Bern", near(0.05), kind: .city, origin: .gg25),
            r("Bernstrasse", near(5), kind: .address, origin: .address)
        ]
        let list = SearchRank.combine(text: "bern", .init(swisstopo: swiss, online: nil, kante: [kante])).results
        XCTAssertEqual(order(list), "Bern, Bernstrasse")
        XCTAssertEqual(list.first?.kanteID, "st:1")
    }

    func testAKindOfPlaceListsTheNearestFirst() {
        var k = r("Apotheke Rose", near(0.4), kind: .health, origin: .kante)
        k.kanteID = "poi:7"; k.distance = 400
        var station = r("Bern Bahnhof", bern, kind: .station, origin: .kante)
        station.kanteID = "st:1"
        let online = PlaceAnswer(
            category: "Pharmacies",
            openNow: false,
            results: [place("Amavita", near(0.1), metres: 100), place("Sun Store", near(0.9), metres: 900)]
        )
        let list = SearchRank.combine(text: "apotheke", .init(swisstopo: nil, online: online, kante: [station, k]))
            .results
        XCTAssertEqual(order(list), "Amavita, Apotheke Rose, Sun Store, Bern Bahnhof")
    }

    func testPlaceFoundTwiceKeepsTheEnginesRow() {
        var k = place("Trattoria", near(0.1), metres: 110)
        k.origin = .kante; k.kanteID = "poi:9"
        let online = PlaceAnswer(
            category: "Restaurants",
            openNow: false,
            results: [place("Trattoria", near(0.1), metres: 100)]
        )
        let list = SearchRank.combine(text: "restaurant", .init(swisstopo: nil, online: online, kante: [k])).results
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.kanteID, "poi:9")
    }
}
