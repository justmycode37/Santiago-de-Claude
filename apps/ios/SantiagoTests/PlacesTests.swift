// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class PlacesTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let indexJSON = """
    {"generated":"2026-11-27T23:51:35.144Z","version":"v1","about":"x","sources":["OpenStreetMap","Stadt Bern"],
     "cats":[["toilets","wc",2,"Public toilet"],["water","drop",3,"Drinking water"],["rest","bench",5,"Bench"],["transit","sign",5,"Platform sector sign"]],
     "tiles":[["3-48-370",6,46.25,6.125,46.375,40],["3-49-371",7.375,46.875,7.5,47,12],["3-49-372",7.375,47,7.5,47.125,3]]}
    """

    func testTheIndexParses() throws {
        let index = try PlaceParsing.index(Data(indexJSON.utf8))
        XCTAssertEqual(index.version, "v1")
        XCTAssertEqual(index.cats[0].group, "toilets")
        XCTAssertEqual(index.cats[0].mapGroup, .toilets)
        XCTAssertEqual(index.tiles.count, 3)
        XCTAssertEqual(index.tiles[1].key, "3-49-371")
        XCTAssertEqual(index.tiles[1].count, 12)
    }

    func testTilesTouchingABox() throws {
        let index = try PlaceParsing.index(Data(indexJSON.utf8))
        // Bern's centre is in the second tile only
        let bern = GeoBox(center: .init(latitude: 46.948, longitude: 7.4474), latitudeDelta: 0.02, longitudeDelta: 0.02)
        XCTAssertEqual(index.tiles(touching: bern).map(\.key), ["3-49-371"])
        // a box across the border of two tiles gets both; edges that only touch do not count
        let across = GeoBox(west: 7.4, south: 46.99, east: 7.45, north: 47.01)
        XCTAssertEqual(index.tiles(touching: across).map(\.key), ["3-49-371", "3-49-372"])
        let edge = GeoBox(west: 7.5, south: 46.9, east: 7.6, north: 46.95)
        XCTAssertEqual(index.tiles(touching: edge).map(\.key), [])
    }

    func testBoxWithMargin() {
        let b = GeoBox(
            center: .init(latitude: 46.9, longitude: 7.4),
            latitudeDelta: 0.04,
            longitudeDelta: 0.08,
            margin: 0.25
        )
        XCTAssertEqual(b.west, 7.4 - 0.06, accuracy: 1e-9)
        XCTAssertEqual(b.east, 7.4 + 0.06, accuracy: 1e-9)
        XCTAssertEqual(b.south, 46.9 - 0.03, accuracy: 1e-9)
        XCTAssertEqual(b.north, 46.9 + 0.03, accuracy: 1e-9)
    }

    func testATileFileParsesRowsWithAndWithoutNamesAndDetails() throws {
        let index = try PlaceParsing.index(Data(indexJSON.utf8))
        let tile = """
        {"v":"v1","x":[7440000,10000,10000,10000],"y":[46950000,10000,10000,10000],"c":[0,1,1,1,2,1,9,1],"n":["Bahnhof WC",0,0,0],
         "d":{"f":[[0],["yes"]],"pr":[[0],["CHF 1.00"]],"w":[[0],["yes"]],"e":[[0],[1]],"c":[[0],[1]],"s":[[0],[1]],"a":[[2],["Hauptstrasse 1"]],"zz":[[1],[null]]}}
        """
        let places = try XCTUnwrap(PlaceParsing.places(tile: "3-49-371", data: Data(tile.utf8), index: index))
        XCTAssertEqual(places.count, 3) // the row with a category the index does not know is dropped
        XCTAssertEqual(places[0].title, "Bahnhof WC")
        XCTAssertEqual(places[2].row.lon, 7.46)
        XCTAssertEqual(places[2].row.lat, 46.97)
        XCTAssertEqual(places[0].id, "3-49-371:0")
        XCTAssertEqual(places[0].row.details?.e, 1)
        XCTAssertEqual(places[1].title, "Drinking water") // unnamed: the kind
        XCTAssertNil(places[1].row.name)
        XCTAssertEqual(places[2].row.details?.a, "Hauptstrasse 1")
    }

    func testATileOfAnotherBuildIsRejected() throws {
        let index = try PlaceParsing.index(Data(indexJSON.utf8))
        let tile = #"{"v":"older","x":[7440000],"y":[46950000],"c":[0,1],"n":[0],"d":{}}"#
        XCTAssertNil(try PlaceParsing.places(tile: "3-49-371", data: Data(tile.utf8), index: index))
    }

    /// Every damage of apps/web/tests/test_infra.mts: nothing of a file whose columns do not fit is used, and none stops the app.
    func testATileWhoseColumnsDoNotFitIsRefused() throws {
        func rows(_ json: String) -> [PlaceRow]? {
            (try? JSONDecoder().decode(
                PlaceTileFile.self,
                from: Data(json.utf8)
            ))?.rows()
        }
        func file(x: String = "[7440000,10,10]", y: String = "[46950000,10,10]", c: String = "[3,2,0,1]",
                  n: String = #"["A",0,0]"#,
                  d: String = #"{"a":[[0,2],["Weg 1","Weg 2"]]}"#)
            -> String
        {
            #"{"v":"v1","x":\#(x),"y":\#(y),"c":\#(c),"n":\#(n),"d":\#(d)}"#
        }
        let good = try XCTUnwrap(rows(file()))
        XCTAssertEqual(good.map(\.cat), [3, 3, 0])
        XCTAssertEqual(good.map { $0.details?.a }, ["Weg 1", nil, "Weg 2"])
        XCTAssertEqual(rows(file(x: "[]", y: "[]", c: "[]", n: "[]", d: "{}"))?.count, 0)
        for bad in [
            file(x: "[7440000,10]"),
            file(y: "[46950000]"),
            file(n: "[0]"),
            file(c: "[3,2,0]"),
            file(c: "[3,2]"),
            file(c: "[3,4]"),
            file(c: "[3,2,0,0,1,1]"),
            file(c: "[3,-1,0,4]"),
            file(c: "[3,9223372036854775807]"),
            file(d: #"{"a":[[0,99],["x","y"]]}"#),
            file(d: #"{"a":[[0,0],["x","y"]]}"#),
            file(d: #"{"a":[[0,2],["x"]]}"#),
            file(d: #"{"a":[[-1],["x"]]}"#),
            file(d: #"{"a":[[1,9223372036854775807],["x","y"]]}"#),
            file(d: #"{"a":[[0]]}"#),
            file(d: "7"),
            file(x: "[9223372036854775807,9223372036854775807,1]"),
            #"{"v":"v1","rows":[[7.44,46.95,0,0]]}"#
        ] {
            XCTAssertNil(rows(bad), bad)
        }
    }

    func testTheFirstOfSeveralPhonesAndWebsites() {
        XCTAssertEqual(ContactText.first(" +41 31 000 00 00 ; +41 79 000 00 00"), "+41 31 000 00 00")
        XCTAssertEqual(ContactText.telURL("+41 31 000 00 00; +41 79 1")?.absoluteString, "tel:+41310000000")
        XCTAssertNil(ContactText.telURL("on request"))
        XCTAssertNil(ContactText.telURL(nil))
        XCTAssertEqual(ContactText.webURL("example.ch; b.ch")?.absoluteString, "https://example.ch")
        XCTAssertEqual(ContactText.webURL("HTTP://a.ch")?.host(), "a.ch")
        XCTAssertNil(ContactText.webURL(""))
        XCTAssertNil(ContactText.webURL("javascript:alert(1)")?.scheme.flatMap { $0 == "javascript" ? $0 : nil })
        var x = MapPlaceDetails(); x.p = "+41 31 000 00 00;+41 79 000 00 00"
        XCTAssertEqual(PlaceDetails.from(info: card(x).info ?? [:]).phone, "+41 31 000 00 00")
    }

    func testRankingPutsMajorPlacesAndNamedPlacesFirst() throws {
        let index = try PlaceParsing.index(Data(indexJSON.utf8))
        let named = MapPlace(
            tile: "t",
            index: 0,
            row: PlaceRow(lon: 7, lat: 46, cat: 0, name: "A"),
            category: index.cats[0]
        )
        let unnamed = MapPlace(tile: "t", index: 1, row: PlaceRow(lon: 7, lat: 46, cat: 0), category: index.cats[0])
        let bench = MapPlace(
            tile: "t",
            index: 2,
            row: PlaceRow(lon: 7, lat: 46, cat: 2, name: "B"),
            category: index.cats[2]
        )
        XCTAssertLessThan(named.order, unnamed.order)
        XCTAssertLessThan(unnamed.order, bench.order)
    }

    // MARK: Zoom and thinning

    func testZoomOfAView() {
        // a 390-point-wide view of 0.0167° is zoom 14 on the web's 512-point tiles
        XCTAssertEqual(MapZoom.zoom(longitudeDelta: 360 * 390 / (512 * 16384), width: 390), 14, accuracy: 1e-9)
    }

    func testSpacingShrinksWithZoom() {
        XCTAssertEqual(PlaceLayout.spacing(zoom: 12), 16)
        XCTAssertEqual(PlaceLayout.spacing(zoom: 15), 12)
        XCTAssertEqual(PlaceLayout.spacing(zoom: 17), 8)
        XCTAssertEqual(PlaceLayout.spacing(zoom: 20), 3)
    }

    private func place(_ i: Int, lon: Double, lat: Double, cat: MapPlaceCategory, name: String? = nil) -> MapPlace {
        MapPlace(tile: "t", index: i, row: PlaceRow(lon: lon, lat: lat, cat: 0, name: name), category: cat)
    }

    func testCrowdedIconsKeepOnlyTheBetterRankedOne() {
        let wc = MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet")
        let bench = MapPlaceCategory(group: "rest", glyph: "bench", rank: 5, label: "Bench")
        let box = GeoBox(west: 7.40, south: 46.94, east: 7.42, north: 46.96)
        let near = [place(0, lon: 7.4100, lat: 46.9500, cat: bench), place(1, lon: 7.4101, lat: 46.9500, cat: wc)]
        let shown = PlaceLayout.select(near, in: box, groups: [.toilets, .rest], zoom: 15)
        XCTAssertEqual(shown.map(\.id), ["t:1"]) // the toilet is placed first, the bench has no room left
        let far = [place(0, lon: 7.4100, lat: 46.9500, cat: bench), place(1, lon: 7.4190, lat: 46.9500, cat: wc)]
        XCTAssertEqual(PlaceLayout.select(far, in: box, groups: [.toilets, .rest], zoom: 15).count, 2)
    }

    func testOnlyShownGroupsInsideTheBoxAndNoSigns() {
        let wc = MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet")
        let sign = MapPlaceCategory(group: "transit", glyph: "sign", rank: 5, label: "Platform sector sign")
        let box = GeoBox(west: 7.40, south: 46.94, east: 7.42, north: 46.96)
        let places = [
            place(0, lon: 7.41, lat: 46.95, cat: wc),
            place(1, lon: 7.30, lat: 46.95, cat: wc),
            place(2, lon: 7.411, lat: 46.9505, cat: sign)
        ]
        XCTAssertEqual(PlaceLayout.select(places, in: box, groups: [.toilets, .transit], zoom: 18).map(\.id), ["t:0"])
        XCTAssertEqual(PlaceLayout.select(places, in: box, groups: [.water], zoom: 18), [])
    }

    func testTheNumberOfIconsIsCapped() {
        let wc = MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet")
        let box = GeoBox(west: 7.0, south: 46.0, east: 7.1, north: 46.1)
        let many = (0 ..< 400).map { place(
            $0,
            lon: 7.0 + Double($0 % 20) * 0.005,
            lat: 46.0 + Double($0 / 20) * 0.005,
            cat: wc
        ) }
        XCTAssertLessThanOrEqual(PlaceLayout.select(many, in: box, groups: [.toilets], zoom: 19, limit: 50).count, 50)
    }

    // MARK: The card

    func testToiletTags() {
        var x = MapPlaceDetails()
        x.f = "yes"; x.pr = "CHF 1.00"; x.tw = "yes"; x.e = 1; x.c = 1; x.k = "key"
        XCTAssertEqual(
            PlaceCard.tags(x),
            ["Fee CHF 1.00", "Wheelchair toilet", "Eurokey", "Baby changing", "Key needed"]
        )
        var free = MapPlaceDetails()
        free.f = "no"; free.w = "limited"
        XCTAssertEqual(PlaceCard.tags(free), ["Free", "Partly wheelchair accessible"])
        var noToilet = MapPlaceDetails()
        noToilet.w = "yes"; noToilet.tw = "no"
        XCTAssertEqual(PlaceCard.tags(noToilet), ["Wheelchair accessible", "No wheelchair toilet"])
    }

    private func card(_ x: MapPlaceDetails) -> AppPlace {
        MapPlace(tile: "t", index: 0, row: PlaceRow(lon: 7.44, lat: 46.95, cat: 0, name: "Bahnhof WC", details: x),
                 category: MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet"))
            .appPlace(sources: [
                "OpenStreetMap",
                "Stadt Bern"
            ])
    }

    func testTheCardSaysAllThatIsKnownOfAPlaceOnTheMap() {
        var x = MapPlaceDetails()
        (x.a, x.h, x.p, x.u) = (
            "Neuengasse 15, 3011 Bern",
            "Mo-Fr 08:00-17:00",
            "+41 31 000 00 00;+41 79 1",
            "https://www.example.ch/page"
        )
        (x.f, x.pr, x.ft, x.w, x.tw, x.e, x.c, x.k) = (
            "yes",
            "CHF 1.00",
            "Free for customers.",
            "yes",
            "yes",
            1,
            1,
            "customers"
        )
        (x.l, x.d, x.o, x.s) = ("-1", "Beside the lift", "Stadt Bern", 1)
        let info = card(x).info ?? [:], d = PlaceDetails.from(info: info)
        XCTAssertEqual(
            d.facts,
            ["Fee CHF 1.00", "Wheelchair accessible", "Wheelchair toilet", "Eurokey", "Baby changing", "Customers only"]
        )
        XCTAssertEqual(
            [d.fee, d.floor, d.about, d.runBy, d.source],
            ["Free for customers.", "−1", "Beside the lift", "Stadt Bern", "Stadt Bern"]
        )
        XCTAssertEqual(
            [d.phone, d.website, d.weekLines.first],
            ["+41 31 000 00 00", "https://www.example.ch/page", "Monday: 08:00–17:00"]
        )
        // every key it is given says something on the card; the address is the card's own (`PlaceCardInfo.address`)
        for key in info.keys where key != PlaceInfo.address {
            XCTAssertNotEqual(PlaceDetails.from(info: info.filter { $0.key != key }), d, "\(key) is not shown")
        }
        XCTAssertEqual(info[PlaceInfo.address], x.a)
    }

    /// The words are those of the data (`map-places/`).
    func testAFeeIsSaidOnce() {
        func said(_ f: String, _ price: String?, _ words: String?, eurokey: Bool = true) -> [String] {
            var x = MapPlaceDetails()
            (x.f, x.pr, x.ft, x.e) = (f, price, words, eurokey ? 1 : nil)
            let d = PlaceDetails.from(info: card(x).info ?? [:])
            return d.facts.filter { $0 != "Eurokey" } + [d.fee]
        }
        // no more than the price and the key, which stand at the top
        for words in [
            "Fr. 1.-- oder Eurokey",
            "Gebühr Fr. 1.-- oder Eurokey",
            "Gebühr Fr. 1.--.",
            "Fr. 1.-, mit Eurokey gratis",
            "Fr. 1.-, Eurokey Gratis",
            "Eurokey oder Fr. 1.--"
        ] {
            XCTAssertEqual(said("yes", "CHF 1.00", words), ["Fee CHF 1.00", ""], words)
        }
        // more than that, or another price: the words of who runs it, and no price at the top
        for words in [
            "Gebühr Fr. 1.--. Behinderten-WC nur mit Eurokey",
            "Gebühr Fr. 1.--. Pissoir gratis.",
            "Fr. 2.-- oder Eurokey",
            "Fr. 1.50 oder Eurokey"
        ] {
            XCTAssertEqual(said("yes", "CHF 1.00", words), [words], words)
        }
        XCTAssertEqual(
            said("yes", "CHF 1.00", "Fr. 1.-- oder Eurokey", eurokey: false),
            ["Fr. 1.-- oder Eurokey"],
            "the key is said nowhere else"
        )
        // no price in them: they add to the one at the top
        for words in ["Free for customers.", "Geöffnet 24h. Behinderten-WC ohne Eurokey von 06.00-22.00 Uhr."] {
            XCTAssertEqual(said("yes", "CHF 1.00", words), ["Fee CHF 1.00", words])
        }
        let some = "Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis"
        XCTAssertEqual(said("mixed", "CHF 1.00", some), ["Partly free", some])
        XCTAssertEqual(said("yes", "CHF 1.50", nil), ["Fee CHF 1.50", ""])
    }

    func testHoursAreSaidOnce() {
        func about(_ hours: String?, _ about: String) -> String {
            var x = MapPlaceDetails()
            (x.h, x.d) = (hours, about)
            return PlaceDetails.from(info: card(x).info ?? [:]).about
        }
        let week = "Mo-Fr 08:00-17:00"
        for words in [
            "Mo. - Fr. 08:00 - 17:00 Uhr",
            "Montag - Freitag, 08.00 Uhr - 12.00 Uhr, 13.00 Uhr - 17.00 Uhr",
            "Öffnungszeiten 05:00 – 21:30 Uhr"
        ] {
            XCTAssertEqual(about(week, words), "", words)
            XCTAssertEqual(about(nil, words), words, "said nowhere else")
            XCTAssertEqual(about("Zeitweise öffentlich", words), words, "hours that cannot be read say something else")
            XCTAssertEqual(about(week, "Beim Empfang · \(words)"), "Beim Empfang")
        }
        for words in ["Selbstbedienung. Ab 18.00 Uhr Zutritt nach Anruf.", "17.09.2005", "Mo-Fr"] { XCTAssertEqual(
            about(week, words),
            words
        ) }
    }

    func testTheSignOfAFloor() {
        XCTAssertEqual(
            ["-1", "0", "-1;0;1", "-0.5", "0; -1", "", "0;-1;-2;-3;…"]
                .map { PlaceNotes.floors($0, isRightToLeft: false) },
            ["−1", "0", "−1, 0, 1", "−0.5", "0, −1", "", "0, −1, −2, −3, …"]
        )
        XCTAssertEqual(PlaceNotes.floors("-1", isRightToLeft: true), SignedNumber.kept("−1", isRightToLeft: true))
    }

    func testAFeeForSomeOfTheToilets() {
        var x = MapPlaceDetails()
        (x.f, x.pr) = ("mixed", "CHF 2.00")
        XCTAssertEqual(PlaceDetails.from(info: card(x).info ?? [:]).fee, "CHF 2.00 for some of the toilets")
        XCTAssertEqual(PlaceDetails.from(info: card(x).info ?? [:]).facts, ["Partly free"])
    }

    func testPlaceBecomesAnAppPlace() throws {
        let index = try PlaceParsing.index(Data(indexJSON.utf8))
        var d = MapPlaceDetails()
        d.h = "Mo-Fr 08:00-17:00"; d.p = "+41 31 000 00 00"; d.f = "no"
        let p = MapPlace(
            tile: "3-49-371",
            index: 4,
            row: PlaceRow(lon: 7.44, lat: 46.95, cat: 0, name: "Bahnhof WC", details: d),
            category: index.cats[0]
        )
        let app = p.appPlace(sources: index.sources)
        XCTAssertEqual(app.name, "Bahnhof WC")
        XCTAssertEqual(app.subtitle, "Public toilet")
        XCTAssertEqual(app.kind, .poi)
        XCTAssertEqual(app.info?[PlaceInfo.openingHours], "Mo-Fr 08:00-17:00")
        XCTAssertEqual(app.info?[PlaceInfo.phone], "+41 31 000 00 00")
        XCTAssertEqual(app.info?[PlaceInfo.facts], "Free")
        XCTAssertEqual(app.info?[PlaceInfo.source], "OpenStreetMap")
        XCTAssertEqual(app.coordinate.latitude, 46.95, accuracy: 1e-9)
    }

    func testAnIndexWhoseNamesWouldLeaveTheCacheFolderIsRefused() throws {
        for name in ["163a0ab5d6", "3-47-369", "v1.2_b"] { XCTAssertTrue(PlaceParsing.isFileName(name), name) }
        for name in [
            "",
            "..",
            ".hidden",
            "../../Documents",
            "a/b",
            "a\\b",
            "a b",
            "é",
            String(repeating: "a", count: 65)
        ] {
            XCTAssertFalse(PlaceParsing.isFileName(name), name)
        }
        func index(version: String, tile: String) -> Data {
            Data(#"{"generated":"g","version":"\#(version)","sources":[],"cats":[],"tiles":[["\#(tile)",7,46,8,47,1]]}"#
                .utf8)
        }
        XCTAssertNoThrow(try PlaceParsing.index(index(version: "abc", tile: "3-1-2")))
        XCTAssertThrowsError(try PlaceParsing.index(index(version: "../..", tile: "3-1-2")))
        XCTAssertThrowsError(try PlaceParsing.index(index(version: "abc", tile: "../../../Library/Preferences/x")))
        XCTAssertThrowsError(try PlaceParsing.index(index(version: "index.json", tile: "3-1-2")))
    }

    func testAnIndexWithARankThatIsNoneIsRefused() throws {
        func index(rank: String) -> Data {
            Data(#"{"generated":"g","version":"v1","sources":[],"cats":[["rest","bench",\#(rank),"Bench"]],"tiles":[]}"#
                .utf8)
        }
        for rank in ["1", "5", "0", "1000"] { XCTAssertNoThrow(try PlaceParsing.index(index(rank: rank)), rank) }
        for rank in ["\(Int.max)", "\(Int.min)", "-1", "1001"] { XCTAssertThrowsError(
            try PlaceParsing.index(index(rank: rank)),
            rank
        ) }
    }

    /// A star saves a place: as the sign of a sight it was taken for that button.
    func testNoKindOfPlaceIsAStar() {
        let signs = MapGroup.allCases.map { PlaceGlyph.symbol($0.glyph) } + [PlaceGlyph.symbol("star")] + KanteSearch
            .engineIcons.values.map(\.symbol) + SearchKind.allCases.map(\.icon.symbol)
        XCTAssertEqual(signs.filter { $0.hasPrefix("star") }, [])
        XCTAssertEqual(KanteSearch.engineIcons["sight"]?.symbol, "binoculars")
    }

    /// "Events and places" is on and none is there: why, one reason at a time.
    func testWhyTheMapShowsNone() {
        func hint(
            trip: Bool = false,
            hidden: [String] = MapGroup.defaultHidden,
            events: Bool = true,
            places: Bool = true,
            zoom: Double = 14
        ) -> OverlayHint? {
            OverlayHint(showsTrip: trip, hidden: hidden, events: events, places: places, zoom: zoom)
        }
        let all = MapGroup.allCases.map(\.rawValue)
        XCTAssertNil(hint())
        XCTAssertNil(hint(zoom: PlaceLayout.minZoom))
        XCTAssertEqual(hint(zoom: 12.4), .zoom)
        XCTAssertEqual(hint(hidden: all, zoom: 9), .noKind)
        XCTAssertEqual(hint(trip: true, hidden: all, zoom: 9), .trip)
        XCTAssertEqual(hint(hidden: ["events"], places: false), .noKind, "only the add-on whose kind is off is there")
        XCTAssertNil(hint(hidden: all.filter { $0 != "water" }, events: false))
    }
}
