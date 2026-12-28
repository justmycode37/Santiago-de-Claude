// LOGIC_TEST
import XCTest
@testable import Santiago

/// The tables of apps/web/tests/test_places_storage.mts for the search's small rules.
final class SearchFillTests: XCTestCase {
    func testWhatTheArrowFillsIn() {
        let rows: [(String, String, String, SearchKind)] = [
            ("Kramgasse 12", "kramg", "Kramgasse ", .address), ("Kramgasse 12a", "kramg", "Kramgasse ", .address), (
                "Route de Berne 12bis",
                "route de b",
                "Route de Berne ",
                .address
            ),
            ("Via Cantonale 3/5", "via cant", "Via Cantonale ", .address), (
                "Bahnhofstrasse 7-9",
                "bahnhofs",
                "Bahnhofstrasse ",
                .address
            ), ("Bundesgasse 3.1", "bundesg", "Bundesgasse ", .address),
            ("Avenue du 24-Janvier 3", "avenue du", "Avenue du 24-Janvier ", .address), (
                "  Kramgasse   12 ",
                "k",
                "Kramgasse ",
                .address
            ), ("Seestrasse 12/14/16", "sees", "Seestrasse ", .address),
            ("Dammweg 29,31", "dammw", "Dammweg ", .address), (
                "Bahnhofstrasse 12a-c",
                "bahnh",
                "Bahnhofstrasse ",
                .address
            ), ("Seestrasse 12a/b", "sees", "Seestrasse ", .address),
            ("Rue de Lyon 12quater", "rue de l", "Rue de Lyon ", .address), (
                "Rue de Lyon 12 bis",
                "rue de l",
                "Rue de Lyon ",
                .address
            ), ("Via S. Gottardo 2b", "via s", "Via S. Gottardo ", .address),
            ("D4 5", "d4", "D4 ", .address), ("Rue du 31-Décembre 5", "rue du 31", "Rue du 31-Décembre ", .address), (
                "Rue du 31-Décembre 5",
                "rue du 3",
                "Rue du 31-Décembre ",
                .address
            ),
            ("Rue du 31-Décembre 5", "rue du 31-décembre 3", "Rue du 31-Décembre 5 ", .address), (
                "Kramgasse 12",
                "kramgasse 1",
                "Kramgasse 12 ",
                .address
            ), ("Kramgasse 12", "3011 kram", "Kramgasse 12 ", .address),
            ("Kramgasse", "kramg", "Kramgasse ", .address), ("Rue du 1 Mai", "rue du", "Rue du 1 Mai ", .address), (
                "Route 12 Sud",
                "route",
                "Route 12 Sud ",
                .address
            ),
            ("Avenue du 1er", "avenue", "Avenue du 1er ", .address), ("12", "", "12 ", .address), (
                "Bern Bahnhof",
                "bern b",
                "Bern Bahnhof ",
                .station
            ),
            ("Migros Marktgasse 3", "migros", "Migros Marktgasse 3 ", .shop), ("Tram 9", "t", "Tram 9 ", .other), (
                "",
                "kram",
                "kram",
                .address
            ),
        ]
        for (title, typed, want, kind) in rows { XCTAssertEqual(
            SearchFill.text(title: title, kind: kind, typed: typed),
            want,
            "\(title) for “\(typed)”"
        ) }
    }

    func testTheTownOfAFilledStreet() {
        let street = "Bahnhofstrasse "
        for (text, has) in [
            ("Bahnhofstrasse 10", true),
            ("bahnhofstrasse 10a", true),
            ("Bahnhofstrasse 10 b", true),
            (street, false),
            ("Bahnhofstrasse 10 Bern", false),
            ("Bahnhofplatz 1", false),
            ("Bahnhofstrasse10", true),
            ("Bahnhofstrassen 1", false)
        ] {
            XCTAssertEqual(
                SearchFill.with(place: "8001 Zürich", street: street, text: text),
                has ? "\(text) 8001 Zürich" : text
            )
        }
        XCTAssertEqual(SearchFill.place(kind: .address, subtitle: "8001 Zürich"), "8001 Zürich")
        XCTAssertEqual(SearchFill.place(kind: .address, subtitle: " 3011  Bern "), "3011 Bern")
        XCTAssertNil(SearchFill.place(kind: .station, subtitle: "8001 Zürich"))
        XCTAssertNil(SearchFill.place(kind: .address, subtitle: "Museum · Zürich"))
        XCTAssertNil(SearchFill.place(kind: .address, subtitle: nil))
        XCTAssertTrue(SearchFill.isOn("bahnhofstrasse 1", street: street))
        XCTAssertFalse(SearchFill.isOn("Bahnhofstr", street: street))
        XCTAssertFalse(SearchFill.isOn("", street: street))
    }

    func testOneOfTheNameNearYouPassesAFarOne() {
        let bern = LatLon(lat: 46.9488, lon: 7.4391), zurich = LatLon(lat: 47.3782, lon: 8.5402), geneva = LatLon(
            lat: 46.2102,
            lon: 6.1424
        )
        func inZurich(_ km: Double) -> LatLon {
            LatLon(lat: zurich.lat + km / 111.2, lon: zurich.lon)
        }
        func r(_ t: String, _ p: LatLon) -> SearchResult {
            SearchResult(
                title: t,
                kind: .station,
                origin: .kante,
                position: p
            )
        }
        let list = [r("Bellevue", geneva), r("Zürich, Bellevue", inZurich(1.1)), r("Bellevue", inZurich(1))]
        let got = SearchRank.nudgeNearYou(text: "Bellevue", list: list, nearestFirst: false, here: zurich)
        XCTAssertEqual(got.map(\.title), ["Zürich, Bellevue", "Bellevue", "Bellevue"])
        XCTAssertEqual(got[1], list[0])
        XCTAssertEqual(
            SearchRank.nudgeNearYou(
                text: "Bern",
                list: [
                    r("Bern", bern),
                    r("Bernstrasse", inZurich(0.5)),
                    r("Bern Wankdorf", LatLon(lat: bern.lat + 0.027, lon: bern.lon))
                ],
                nearestFirst: false,
                here: zurich
            ).map(\.title),
            ["Bern", "Bernstrasse", "Bern Wankdorf"]
        )
    }

    func testATownMappedTwiceIsShownOnce() {
        func ids(_ rows: [(String, String)]) -> [String] {
            KanteSearch.onceEach(rows.enumerated().map { enginePlace(
                "\($0)",
                $1.0,
                $1.1,
                lon: 7
            ) }).map(\.id)
        }
        XCTAssertEqual(
            ids([("Engelberg", "Village · 6390"), ("Engelberg OW", "Stop"), ("Engelberg", "Village · 6390")]),
            ["0", "1"]
        )
        XCTAssertEqual(
            ids([("Coop", "Supermarket · Bahnhofstrasse, Bern"), ("Coop", "Supermarket · Bahnhofstrasse, Bern")]),
            ["0", "1"]
        )
        XCTAssertEqual(ids([("Wil", "Town · 9500"), ("Wil", "Village · 8196")]), ["0", "1"])
    }

    func testDistances() {
        XCTAssertEqual(
            [3, 994, 995, 999, 999.9, 1000, 1049, 1051].map(Distance.engine),
            ["10 m", "990 m", "1.0 km", "1.0 km", "1.0 km", "1.0 km", "1.0 km", "1.1 km"]
        )
        XCTAssertEqual([945, 949, 950, 951, 1049, 1051, 9949, 9950, 12400].map(Distance.place),
                       ["950 m", "950 m", "1.0 km", "1.0 km", "1.0 km", "1.1 km", "9.9 km", "10 km", "12 km"])
    }

    func testOpenNowInOtherLanguages() {
        for (text, rest, open) in [
            ("Apotheke jetzt geöffnet", "apotheke", true),
            ("pharmacie ouvert", "pharmacie", true),
            ("Open Air Kino", "Open Air Kino", false)
        ] {
            let got = PlaceSearch.splitOpenNow(text)
            XCTAssertEqual(got.text, rest)
            XCTAssertEqual(got.openNow, open)
        }
    }
}
