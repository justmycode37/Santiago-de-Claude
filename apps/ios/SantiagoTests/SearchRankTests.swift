// LOGIC_TEST
import XCTest
@testable import Santiago

/// tools/test_search_rank.mts and the combining of the sources (apps/web/src/app/search-places.ts).
final class SearchRankTests: XCTestCase {
    let bern = LatLon(lat: 46.9488, lon: 7.4391), zurich = LatLon(lat: 47.3782, lon: 8.5402), geneva = LatLon(
        lat: 46.2102,
        lon: 6.1424
    )
    func near(_ km: Double) -> LatLon {
        LatLon(lat: bern.lat + km / 111.2, lon: bern.lon)
    }
    func r(_ title: String, _ p: LatLon, kind: SearchKind = .address, origin: SearchOrigin = .address) -> SearchResult {
        SearchResult(title: title, kind: kind, origin: origin, position: p)
    }
    func order(_ l: [SearchResult]) -> String {
        l.map(\.title).joined(separator: ", ")
    }

    func testThePull() {
        XCTAssertEqual(SearchRank.pull(km: 0), 0)
        XCTAssertLessThan(SearchRank.pull(km: 1), 0.25)
        XCTAssertLessThan(SearchRank.pull(km: 10), 0.75)
        XCTAssertGreaterThan(SearchRank.pull(km: 10), SearchRank.pull(km: 1))
        XCTAssertEqual(SearchRank.pull(km: 500), SearchRank.nearPull)
        XCTAssertLessThan(SearchRank.pull(km: 25), 1)
    }

    func testTheOrder() {
        let list = [
            r("Coop Zürich", zurich),
            r("Coop Bern", near(0.5)),
            r("Coop Genève", geneva),
            r("Coop Wankdorf", near(1))
        ]
        XCTAssertEqual(
            order(SearchRank.nudgeNearYou(text: "coop", list: list, nearestFirst: false, here: nil)),
            order(list)
        )
        XCTAssertEqual(
            order(SearchRank.nudgeNearYou(text: "coop", list: list, nearestFirst: true, here: bern)),
            order(list)
        )
        let got = SearchRank.nudgeNearYou(text: "coop", list: list, nearestFirst: false, here: bern)
        XCTAssertEqual(order(got), "Coop Bern, Coop Zürich, Coop Wankdorf, Coop Genève")
        for (i, x) in got.enumerated() { XCTAssertLessThanOrEqual(abs(list.firstIndex(of: x)! - i), 1) }
        let exact = [r("Zürich HB", zurich), r("Zürich HB Sihlquai", near(0.2))]
        XCTAssertEqual(
            order(SearchRank.nudgeNearYou(text: "zürich hb", list: exact, nearestFirst: false, here: bern)),
            "Zürich HB, Zürich HB Sihlquai"
        )
        let far3 = [r("A", geneva), r("B", zurich), r("C", near(1))]
        XCTAssertEqual(
            order(SearchRank.nudgeNearYou(text: "x", list: far3, nearestFirst: false, here: bern)),
            "A, C, B"
        )
    }

    // MARK: Combining

    func place(_ title: String, _ p: LatLon, metres: Double) -> SearchResult {
        var x = r(title, p, kind: .shop, origin: .place)
        x.distance = metres
        x.fromOSM = true
        return x
    }

    func testPlacesLeadForANameThatIsAPlace() {
        let swiss = [r("Migros Strasse", near(3), kind: .address, origin: .address)]
        let online = PlaceAnswer(category: nil, openNow: false, results: [place("Migros", near(0.2), metres: 200)])
        let list = SearchRank.combine(text: "Migros", .init(swisstopo: swiss, online: online, kante: nil)).results
        XCTAssertEqual(order(list), "Migros, Migros Strasse")
    }

    func testSwisstopoLeadsForAnAddress() {
        let swiss = [r("Kramgasse 12", near(1), kind: .address, origin: .address)]
        let online = PlaceAnswer(category: nil, openNow: false, results: [place("Kram Shop", near(0.2), metres: 200)])
        XCTAssertEqual(
            order(SearchRank.combine(text: "Kramgasse 12", .init(swisstopo: swiss, online: online, kante: nil))
                .results),
            "Kramgasse 12, Kram Shop"
        )
    }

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
