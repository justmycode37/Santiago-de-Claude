// LOGIC_TEST
import XCTest
@testable import Santiago

/// The list of places with pins on the map, and what Enter takes.
final class PlaceListTests: XCTestCase {
    private func place(_ n: Int, km: Double? = 1, open: Bool? = nil, lat: Double = 46.95,
                       lon: Double = 7.44) -> SearchResult
    {
        var r = SearchResult(
            id: "osm:N\(n)",
            title: "Café \(n)",
            kind: .cafe,
            origin: .place,
            position: LatLon(lat: lat, lon: lon),
            distance: km.map { $0 * 1000 },
            osmID: "osm:N\(n)"
        )
        r.openNow = open
        return r
    }

    func testFarOnesAreLeftOutWhenThereAreFiveNear() {
        let near = (0 ..< 4).map { place($0) }, far = place(9, km: 31), unknown = place(8, km: nil)
        XCTAssertEqual(PlaceList.shown(near + [far], openNow: false).count, 5)
        XCTAssertEqual(PlaceList.shown(near + [far, unknown], openNow: false).map(\.id), (near + [unknown]).map(\.id))
        XCTAssertEqual(
            PlaceList.shown([place(1), place(2, open: false), place(3, open: true)], openNow: true).map(\.id),
            ["osm:N3", "osm:N1"]
        )
    }

    func testTheMapMovesOnlyWhenNoneOfTheFirstIsInView() {
        let view = SearchArea(west: 7.4, south: 46.9, east: 7.5, north: 47),
            out = (0 ..< 10).map { place($0, lat: 47.3) }
        XCTAssertTrue(PlaceList.toFit([out[0], place(20)] + out, view: view).isEmpty)
        XCTAssertEqual(PlaceList.toFit(out + [place(20)], view: view).map(\.id), out.prefix(8).map(\.id))
        XCTAssertTrue(PlaceList.toFit([], view: view).isEmpty)
    }

    func testWords() throws {
        let c = try XCTUnwrap(SearchCategories.byKey("pharmacies"))
        XCTAssertEqual(PlaceList.nothing(of: c, answered: true, isOnline: true), "No pharmacies found here.")
        XCTAssertEqual(
            PlaceList.nothing(of: c, answered: false, isOnline: true),
            "Places could not be loaded right now."
        )
        XCTAssertEqual(
            PlaceList.nothing(of: c, answered: false, isOnline: false),
            "No connection. Places load once you’re online."
        )
        XCTAssertEqual(
            PlaceList(title: "Cafés", text: "cafe", category: SearchCategories.byKey("cafes")).findingText,
            "Finding the best cafés here…"
        )
        XCTAssertEqual(PlaceList(title: "“cafe”", text: "cafe").findingText, "Searching…")
        XCTAssertEqual(PlaceList(title: "", text: "", places: [place(1)]).count, "1 place")
        XCTAssertEqual(PlaceList(title: "", text: "", places: [place(1), place(2)]).count, "2 places")
        let stop = SearchResult(
            title: "Bern",
            kind: .station,
            origin: .kante,
            position: LatLon(lat: 46.95, lon: 7.44),
            kanteID: "st:1"
        )
        let two = [place(1), place(2)]
        XCTAssertEqual(PlaceList.rowText(results: two, category: "Cafés", field: .to), "See 2 cafés on the map")
        XCTAssertEqual(PlaceList.rowText(results: two + [stop], category: nil, field: .to), "See 2 places on the map")
        XCTAssertEqual(PlaceList.rowText(results: two, category: "Cafés", field: .from), "Show 2 places on the map")
        XCTAssertNil(PlaceList.rowText(results: [stop] + two, category: nil, field: .to))
        XCTAssertNil(PlaceList.rowText(results: [place(1), stop], category: nil, field: .to))
        XCTAssertNil(PlaceList.rowText(results: two, category: nil, field: .via))
    }

    func testOpenNowSwitchesWithoutLosingAPlace() {
        var l = PlaceList(title: "Cafés", text: "cafe", places: [place(1), place(2, open: false), place(3, open: true)])
        XCTAssertEqual(l.places.map(\.id), ["osm:N1", "osm:N2", "osm:N3"])
        XCTAssertTrue(l.knowsHours)
        l.openNow = true
        XCTAssertEqual(l.places.map(\.id), ["osm:N3", "osm:N1"])
        l.update([place(1, open: true), place(2, open: true), place(3, open: false)])
        XCTAssertEqual(l.places.map(\.id), ["osm:N1", "osm:N2"])
        l.openNow = false
        XCTAssertEqual(l.places.count, 3)
        l = PlaceList(title: "Cafés", text: "cafe", places: [place(2, open: false)], openNow: true)
        XCTAssertTrue(l.places.isEmpty)
        XCTAssertEqual(l.emptyText, "Nothing open found here right now.")
        l.openNow = false
        XCTAssertEqual(l.places.count, 1)
        XCTAssertEqual(PlaceList(title: "", text: "").emptyText, "Nothing found here.")
        XCTAssertFalse(PlaceList(title: "", text: "", places: [place(1)]).knowsHours)
    }

    func testAPlaceIsSharedAsALinkSantiagoReadsAgain() throws {
        let url = try XCTUnwrap(PlaceLinks.share(name: "Café A+B & C", lat: 46.94881, lon: 7.4391))
        XCTAssertEqual(url.absoluteString, "https://maps.apple.com/?ll=46.94881,7.43910&q=Caf%C3%A9%20A%2BB%20%26%20C")
        let read = try XCTUnwrap(SharedPlace(SharedPlace.Shared(url: url.absoluteString)))
        XCTAssertEqual(read.name, "Café A+B & C")
        XCTAssertEqual(read.at?.lat ?? 0, 46.94881, accuracy: 1e-6)
        XCTAssertNil(PlaceLinks.share(name: "x", lat: .nan, lon: 7))
    }

    func testAnEmptyListSaysWhy() {
        var l = PlaceList(title: "Cafés", text: "cafe", places: [place(1, open: false)], openNow: true)
        XCTAssertTrue(l.places.isEmpty)
        XCTAssertEqual(l.emptyText, "Nothing open found here right now.")
        var found = place(1)
        (found.openText, found.openNow) = ("Open · Closes 18:30", true)
        l.update(PlaceList.adding([found], to: [place(1, open: false)]))
        XCTAssertEqual(l.places.count, 1, "its hours have come: it is open")
        l.openNow = false
        XCTAssertEqual(l.emptyText, "Nothing found here.")
        l.message = "No cafés found here."
        XCTAssertEqual(l.emptyText, "No cafés found here.")
    }

    func testDetailsJoinTheRowsAndKeepWhatIsThere() {
        var own = place(1), more = place(1), other = place(2)
        own.photo = "a.jpg"
        (more.photo, more.openText, more.openNow, more.title) = ("b.jpg", "Open until 18:30", true, "Another")
        more.info[PlaceInfo.phone] = "031"
        (other.photo, other.photoIsLogo) = ("logo.png", true)
        let rows = PlaceList.adding([more, other], to: [own, place(2), place(3)])
        XCTAssertEqual(rows[0].photo, "a.jpg")
        XCTAssertEqual(rows[0].title, "Café 1")
        XCTAssertEqual(rows[0].openText, "Open until 18:30")
        XCTAssertEqual(rows[0].info[PlaceInfo.phone], "031")
        XCTAssertTrue(rows[1].photoIsLogo)
        XCTAssertEqual(rows[2], place(3))
    }

    func testEnter() {
        let a = place(1), b = place(2), stop = SearchResult(
            title: "Bern",
            kind: .station,
            origin: .kante,
            position: LatLon(lat: 46.95, lon: 7.44),
            kanteID: "st:1"
        )
        let kept = SavedPlace(id: "s", role: .fav, p: a.historyPlace, name: nil, t: 1), was = HistoryEntry(
            item: .place(b.historyPlace),
            id: "h",
            t: 1,
            s: 1
        )
        XCTAssertEqual(SearchEnter.row(saved: [kept], history: [was], results: [a], assigning: false), .saved(kept))
        XCTAssertEqual(SearchEnter.row(saved: [], history: [was], results: [a], assigning: true), .history(was))
        XCTAssertEqual(SearchEnter.row(saved: [], history: [], results: [a, stop, b], assigning: false), .places)
        XCTAssertEqual(SearchEnter.row(saved: [], history: [], results: [a, b], assigning: true), .result(a))
        XCTAssertEqual(SearchEnter.row(saved: [], history: [], results: [a, stop], assigning: false), .result(a))
        XCTAssertEqual(SearchEnter.row(saved: [], history: [], results: [stop, a, b], assigning: false), .result(stop))
        XCTAssertNil(SearchEnter.row(saved: [], history: [], results: [], assigning: false))
    }

    func testATripNeedsTwoEnds() {
        func end(_ id: String?, _ lat: Double) -> AppPlace {
            AppPlace(
                name: "x",
                coordinate: LatLon(lat: lat, lon: 7.44).coordinate,
                kind: .stop,
                kanteID: id
            )
        }
        XCTAssertFalse(end("st:1", 46.95).isSameEnd(as: nil))
        XCTAssertTrue(end("st:1", 46.95).isSameEnd(as: end("st:1", 46.96)))
        XCTAssertFalse(end("st:1", 46.95).isSameEnd(as: end("st:2", 46.95)), "two stations at one spot are two")
        XCTAssertTrue(end(nil, 46.95).isSameEnd(as: end("st:1", 46.9502)))
        XCTAssertFalse(end(nil, 46.95).isSameEnd(as: end("poi:1", 46.9503)))
    }
}
