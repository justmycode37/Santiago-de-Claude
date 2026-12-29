// LOGIC_TEST
import XCTest
@testable import Santiago

/// `searchPlaces` of apps/web/src/app/search-places.ts: the places of the map's own tiles.
final class BundledPlacesTests: XCTestCase {
    let here = LatLon(lat: 46.948, lon: 7.4474)
    let tiles = FakeTiles()
    func at(_ km: Double) -> LatLon {
        LatLon(lat: here.lat + km / 111.2, lon: here.lon)
    }

    override func setUp() {
        tiles.kinds = [
            .init(group: "toilets", glyph: "toilet", rank: 1, label: "Public toilet"), .init(
                group: "toilets",
                glyph: "toilet",
                rank: 3,
                label: "Customer toilet"
            ),
            .init(group: "health", glyph: "cross", rank: 2, label: "Pharmacy"), .init(
                group: "help",
                glyph: "mail",
                rank: 2,
                label: "Post office"
            ),
            .init(group: "transit", glyph: "bike", rank: 4, label: "Bike parking"), .init(
                group: "water",
                glyph: "drop",
                rank: 2,
                label: "Drinking water"
            ),
        ]
    }

    func search(_ q: String, area: SearchArea? = nil) async -> BundledPlaces.Matches {
        BundledPlaces.search(
            q,
            in: await tiles.searchIndex(),
            from: here,
            area: area
        )
    }

    func testTheNearestOfAKind() async {
        for i in 0 ..< 8 { tiles.add(i == 0 ? "Toilette Bärenplatz" : nil, 0, at(Double(8 - i))) }
        tiles.add(nil, 0, at(11))
        var only = MapPlaceDetails(); only.k = "customers"
        tiles.add("Café Bar", 1, at(0.1), only)
        for q in ["toilet", "closest wc", "nächste Toilette", "wo ist ein Klo"] {
            let m = await search(q)
            XCTAssertTrue(m.toilets, q)
            XCTAssertEqual(m.kinds.count, 6, q)
            XCTAssertEqual(m.kinds.first?.distance ?? 0, 1000, accuracy: 5, "a café's is not for everybody (\(q))")
            XCTAssertEqual(m.toiletSpots.count, 10)
        }
        let customers = await search("customer toilet")
        XCTAssertEqual(customers.kinds.map(\.title), ["Café Bar"])
        let area = await search("toilet", area: SearchArea(west: 7, south: 46.9, east: 8, north: 47.2))
        XCTAssertEqual(area.kinds.count, 9, "in a part of the map as far as it goes")
    }

    func testByName() async {
        var x = MapPlaceDetails(); x.a = "Marktgasse 3, 3011 Bern"
        tiles.add("Zytglogge Apotheke", 2, at(2), x)
        tiles.add("Neue Apotheke am Zytglogge", 2, at(1))
        tiles.add("Velo Zytglogge", 4, at(0.1))
        var same = MapPlaceDetails(); same.a = "Zytgloggelaube 2, Bern"
        tiles.add("Zytglogge", 5, at(0.1), same)
        let m = await search("zytglogge")
        XCTAssertTrue(m.kinds.isEmpty)
        XCTAssertEqual(
            m.names.map(\.title),
            ["Zytglogge Apotheke", "Neue Apotheke am Zytglogge"],
            "those that start with it first; none that is named by where it is"
        )
        XCTAssertEqual(m.names[0].subtitle, "Pharmacy · 2.0 km · Marktgasse 3")
        XCTAssertEqual(m.names[0].category, "Pharmacy")
        XCTAssertTrue(m.names[0].isPlace)
        let two = await search("apotheke neue")
        XCTAssertEqual(two.names.count + two.kinds.count, 1)
        let short = await search("zy")
        XCTAssertTrue(short.names.isEmpty)
    }

    func testTheStartOfAKindThatIsAWordOfAName() async {
        tiles.add("Bahnhof Apotheke", 2, at(1))
        var m = await search("pharma")
        XCTAssertEqual(m.kinds.map(\.title), ["Bahnhof Apotheke"], "the start of a kind")
        tiles.add("Pharma Shop", 5, at(2))
        m = await search("pharma")
        XCTAssertTrue(m.kinds.isEmpty)
        XCTAssertEqual(m.names.map(\.title), ["Pharma Shop"])
        XCTAssertTrue(BundledPlaces.asksKind("apotheke", kinds: tiles.kinds))
        XCTAssertTrue(BundledPlaces.asksKind("nearest pharmacies", kinds: tiles.kinds))
        XCTAssertFalse(BundledPlaces.asksKind("Zytglogge", kinds: tiles.kinds))
        XCTAssertFalse(BundledPlaces.asksKind("near me", kinds: tiles.kinds))
        let nothing = BundledPlaces.search("toilet", in: .empty, from: here)
        XCTAssertTrue(nothing.kinds.isEmpty)
    }

    /// A big town's tiles are searched at every letter: 60 000 places take milliseconds.
    func testABigTownIsFast() async {
        for i in 0 ..< 60_000 { tiles.add(
            i % 3 == 0 ? "Place number \(i) of the town" : nil,
            i % 6,
            LatLon(lat: here.lat + Double(i % 300) / 3000, lon: here.lon + Double(i % 200) / 2000)
        ) }
        let index = await tiles.searchIndex()
        var found = 0
        let took = cpuSeconds {
            for q in ["place 5999", "toilet", "town number", "nothing here"] { found += BundledPlaces.search(
                q,
                in: index,
                from: here
            ).names.count }
        }
        XCTAssertGreaterThan(found, 0)
        print("BENCH \(took / 4) s a search")
        XCTAssertLessThan(took, 4, "a search of a big town's places hangs")
    }
}
