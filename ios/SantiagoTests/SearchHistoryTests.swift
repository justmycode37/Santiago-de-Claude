// LOGIC_TEST
import XCTest
@testable import Santiago

/// "search-history, saved-places, saved-journeys & recent-shortcuts" of tools/test_places_storage.mts, on the Swift port.
@MainActor
final class SearchHistoryTests: XCTestCase {
    let min = 60e3, day = 24 * 3600e3
    let t0 = 1_795_000_000_000.0 // a time in November 2026 (ms)

    func defaults(_ name: String = #function) -> UserDefaults {
        let d = UserDefaults(suiteName: "santiago.tests.\(name)")!
        d.removePersistentDomain(forName: "santiago.tests.\(name)")
        return d
    }

    func place(_ title: String, _ ll: (Double, Double), kind: String = "station", origin: String = "kante", kanteID: String? = nil, sub: String = "") -> HistoryPlace {
        HistoryPlace(title: title, sub: sub, kind: kind, origin: origin, lat: ll.1, lon: ll.0, kanteID: kanteID)
    }
    func P(_ title: String, _ ll: (Double, Double), kind: String = "station", origin: String = "kante", kanteID: String? = nil, sub: String = "") -> HistoryItem {
        .place(place(title, ll, kind: kind, origin: origin, kanteID: kanteID, sub: sub))
    }
    func titles(_ es: [HistoryEntry]) -> String { es.map { $0.item.title }.joined(separator: ", ") }

    func testRecentIsDeduplicated() {
        var log = HistoryLog()
        log.record(P("Bern", (7.4391, 46.9488), kanteID: "st:8507000"), now: t0)
        log.record(P("Zürich HB", (8.5402, 47.3782), kanteID: "st:8503000"), now: t0 + min)
        log.record(.category(.init(key: "restaurants", label: "Restaurants")), now: t0 + 2 * min)
        log.record(P("Bern", (7.4391, 46.9488), kanteID: "st:8507000"), now: t0 + 3 * min)
        XCTAssertEqual(titles(log.recent(5)), "Bern, Restaurants, Zürich HB")
        XCTAssertEqual(log.list.count, 3)
    }

    func testTheSamePlaceFromAnotherSource() {
        var log = HistoryLog()
        log.record(P("Zürich HB", (8.5402, 47.3782), kanteID: "st:8503000"), now: t0)
        log.record(P("Zürich HB", (8.5403, 47.3783), origin: "gazetteer"), now: t0 + day)
        XCTAssertEqual(log.list.count, 1, "swisstopo's Zürich HB 15 m away merges into the engine's")
        guard case .place(let p) = log.list[0].item else { return XCTFail() }
        XCTAssertEqual(p.kanteID, "st:8503000", "the engine's id is kept")
        log.record(P("Zürich HB", (8.6, 47.4)), now: t0 + 2 * day)
        XCTAssertEqual(log.list.count, 2, "the same name 5 km away is another place")
        log.record(P("Bahnhof", (7.0, 46.0), kanteID: "st:1"), now: t0)
        log.record(P("Bahnhof", (7.0, 46.0), kanteID: "st:2"), now: t0)
        XCTAssertEqual(log.list.count, 4, "two stations with different ids stay two")
        log.record(P("Bahnhofstrasse 1", (8.0, 47.0), kind: "address", origin: "address"), now: t0)
        log.record(P("Bahnhofstrasse 1", (8.0005, 47.0), kind: "address", origin: "address"), now: t0)
        XCTAssertEqual(log.list.count, 6, "addresses merge only within 30 m (these are 38 m apart)")
    }

    func testATripKeepsTheIdsOfItsStations() {
        var log = HistoryLog()
        log.record(.trip(from: place("Bern", (7.4391, 46.9488), kanteID: "st:8507000"), to: place("Thun", (7.6296, 46.7548), kanteID: "st:8507100")), now: t0)
        log.record(.trip(from: place("Bern", (7.4391, 46.9488), origin: "gazetteer"), to: place("Thun", (7.6297, 46.7549), origin: "gazetteer")), now: t0 + day)
        XCTAssertEqual(log.list.count, 1)
        guard case .trip(let f, let t) = log.list[0].item else { return XCTFail() }
        XCTAssertEqual(f.kanteID, "st:8507000")
        XCTAssertEqual(t.kanteID, "st:8507100")
    }

    func testFrequentFades() {
        var log = HistoryLog()
        log.record(P("Home", (7.45, 46.95)), now: t0)
        log.record(P("Home", (7.45, 46.95)), now: t0 + 5 * min)
        XCTAssertEqual(log.frequent(3, now: t0 + 6 * min).count, 0, "twice within a quarter of an hour counts once")

        log = HistoryLog()
        log.record(P("Home", (7.45, 46.95)), now: t0)
        log.record(P("Home", (7.45, 46.95)), now: t0 + 5 * min)
        log.record(P("Home", (7.45, 46.95)), now: t0 + day)
        log.record(P("Work", (7.43, 46.94)), now: t0 + day + min)
        log.record(P("Work", (7.43, 46.94)), now: t0 + 2 * day)
        log.record(P("Work", (7.43, 46.94)), now: t0 + 3 * day)
        log.record(P("Once", (7.40, 46.90)), now: t0 + 3 * day + min)
        let now = t0 + 3 * day + 2 * min
        XCTAssertEqual(titles(log.frequent(3, now: now)), "Work, Home")
        XCTAssertEqual(titles(log.frequent(3, except: log.recent(1), now: now)), "Work, Home", "leaves out what Recent shows")
        XCTAssertEqual(titles(log.frequent(3, except: log.recent(2), now: now)), "Home")
        XCTAssertEqual(titles(log.frequent(3, now: now + 25 * day)), "Work", "25 days on, two uses have faded, three not yet")
        XCTAssertEqual(log.frequent(3, now: now + 90 * day).count, 0)
        let work = log.list.first { $0.item.title == "Work" }!
        XCTAssertEqual(HistoryLog.score(work, now: work.t + HistoryLog.halfLife), work.s / 2, accuracy: 1e-9)
        XCTAssertEqual(HistoryLog.score(work, now: work.t - day), work.s, "a clock set back does not raise the score")
    }

    func testTheCapKeepsTheNewest() {
        var log = HistoryLog()
        for i in 0..<HistoryLog.maxEntries { for j in 0..<3 { log.record(P("Fav \(i)", (7 + Double(i) / 100, 46)), now: t0 + Double(j) * day + Double(i) * min) } }
        XCTAssertEqual(log.list.count, HistoryLog.maxEntries)
        let t1 = t0 + 4 * day
        for i in 0..<5 { log.record(P("New \(i)", (8 + Double(i) / 100, 47)), now: t1 + Double(i) * min) }
        XCTAssertEqual(log.list.count, HistoryLog.maxEntries)
        XCTAssertEqual(titles(log.recent(5)), "New 4, New 3, New 2, New 1, New 0")
        XCTAssertFalse(log.list.contains { $0.item.title == "Fav 0" }, "the least used favourite went")
    }

    func testTypedText() {
        var log = HistoryLog()
        log.record(P("Zürich HB", (8.5402, 47.3782)), now: t0)
        log.record(P("Bern Wankdorf", (7.4648, 46.9681)), now: t0 + min)
        log.record(.trip(from: place("Bern", (7.4391, 46.9488)), to: place("Zürich HB", (8.5402, 47.3782))), now: t0 + 2 * min)
        XCTAssertEqual(titles(log.matching("zur", 5, now: t0 + 3 * min)), "Bern → Zürich HB, Zürich HB")
        XCTAssertEqual(titles(log.matching("wank bern", 5, now: t0 + 3 * min)), "Bern Wankdorf")
        XCTAssertTrue(log.matching("xyz", 5, now: t0).isEmpty)
        XCTAssertTrue(log.matching("  ", 5, now: t0).isEmpty)
        let placesOnly: HistoryLog.Filter = { if case .place = $0.item { return true } else { return false } }
        XCTAssertEqual(titles(log.matching("zur", 5, filter: placesOnly, now: t0 + 3 * min)), "Zürich HB")
    }

    func testWhatIsStored() throws {
        let d = defaults()
        let h = SearchHistory(defaults: d)
        h.record(place: place("Café Kramgasse", (7.451234567, 46.947654321), kind: "cafe", origin: "place",
                              sub: "Café · 120 m · ★ 4.5 · Open · Kramgasse 12"), now: t0)
        let data = try XCTUnwrap(d.data(forKey: SearchHistory.key))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let item = try XCTUnwrap((json["items"] as? [[String: Any]])?.first)
        let p = try XCTUnwrap(item["p"] as? [String: Any])
        XCTAssertEqual(p["sub"] as? String, "Café · Kramgasse 12", "no distance, rating or open now")
        XCTAssertEqual(p["lon"] as? Double, 7.45123)
        XCTAssertEqual(p["lat"] as? Double, 46.94765)
        XCTAssertEqual(Set(item.keys), ["id", "k", "p", "s", "t"])
        XCTAssertEqual(Set(p.keys), ["kind", "lat", "lon", "origin", "sub", "title"])
        // it reads back
        XCTAssertEqual(SearchHistory(defaults: d).count, 1)
        // a pin is not a search, and a trip from a place to itself is not kept
        h.record(place: place("Dropped pin", (7, 46), origin: "pin"), now: t0)
        h.record(.trip(from: place("Bern", (7.4391, 46.9488)), to: place("Bern", (7.4392, 46.9488))), now: t0)
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(HistoryRules.stableSubtitle("Restaurant, italian · 1.2 km · Closed"), "Restaurant, italian")
    }

    func testStoredDataThatIsNotRight() {
        let d = defaults()
        let bad = """
        {"v":1,"items":[
         {"id":"a","t":1795000000000,"s":1,"k":"p","p":{"title":"Good","sub":"","kind":"cafe","origin":"place","lat":46,"lon":7}},
         {"id":"b","t":1795000000000,"s":1,"k":"p","p":{"title":"Bad kind","sub":"","kind":"<img src=x>","origin":"place","lat":46,"lon":7}},
         {"id":"c","t":1795000000000,"s":1,"k":"p","p":{"title":"No coords","sub":"","kind":"cafe","origin":"place"}},
         {"id":"d","t":1795000000000,"s":-1,"k":"c","key":"bars","label":"Bars"},
         {"id":"e","t":"x","s":1,"k":"c","key":"bars","label":"Bars"},
         {"id":"f","t":1795000000000,"s":1,"k":"zzz"},
         {"id":"a","t":1795000000000,"s":1,"k":"c","key":"dup","label":"Same id"},
         null, 7]}
        """
        d.set(Data(bad.utf8), forKey: SearchHistory.key)
        let h = SearchHistory(defaults: d)
        XCTAssertEqual(titles(h.recent(10)), "Good")
        d.set(Data("{not json".utf8), forKey: SearchHistory.key)
        let h2 = SearchHistory(defaults: d)
        XCTAssertEqual(h2.count, 0)
        h2.record(place: place("After", (7, 46)), now: t0)
        XCTAssertEqual(h2.count, 1)
    }

    func testTheSwitch() {
        let d = defaults()
        let h = SearchHistory(defaults: d)
        h.isOn = { false }
        h.record(place: place("Secret", (7, 46)), now: t0)
        XCTAssertEqual(h.count, 0, "off: nothing is kept")
        h.isOn = { true }
        h.record(place: place("Kept", (7, 46)), now: t0)
        h.isOn = { false }
        XCTAssertEqual(h.count, 1, "what was kept stays until it is cleared")
        XCTAssertTrue(h.recent(5).isEmpty, "…but is not offered")
        XCTAssertTrue(h.matching("kept", 5).isEmpty)
        h.clear()
        XCTAssertEqual(h.count, 0)
        XCTAssertEqual(SearchHistory(defaults: d).count, 0)
    }

    // MARK: Saved places

    let kramgasse = HistoryPlace(title: "Kramgasse 12", sub: "3011 Bern", kind: "address", origin: "address", lat: 46.9478, lon: 7.4512)
    let office = HistoryPlace(title: "Wankdorf City", sub: "", kind: "station", origin: "kante", lat: 46.9681, lon: 7.4648, kanteID: "st:8516161")
    let cafe = HistoryPlace(title: "Café Fédéral", sub: "Café · 120 m · ★ 4.5 · Open · Bärenplatz 31", kind: "cafe", origin: "place", lat: 46.9467, lon: 7.4440)
    let zurich = HistoryPlace(title: "Zürich HB", sub: "", kind: "station", origin: "kante", lat: 47.3782, lon: 8.5402, kanteID: "st:8503000")
    func names(_ s: SavedLog) -> String { s.list.map { "\($0.role.rawValue):\($0.label)" }.joined(separator: ", ") }

    func testHomeAndWork() {
        var s = SavedLog()
        XCTAssertNil(s.get(.home))
        XCTAssertTrue(s.setRole(.home, kramgasse, now: t0))
        XCTAssertEqual(s.get(.home)?.p.title, "Kramgasse 12")
        XCTAssertTrue(s.setRole(.work, office, now: t0 + min))
        XCTAssertEqual(s.get(.work)?.p.kanteID, "st:8516161")
        var spital = kramgasse; spital.title = "Spitalgasse 4"; spital.lon = 7.4430
        XCTAssertTrue(s.setRole(.home, spital, now: t0 + 2 * min))
        XCTAssertEqual(s.get(.home)?.p.title, "Spitalgasse 4")
        XCTAssertEqual(s.list.count, 2, "Home changed: the one before is gone")
        s.remove(s.get(.home)!.id)
        XCTAssertNil(s.get(.home))
        XCTAssertNotNil(s.get(.work))
        var pin = kramgasse; pin.title = "Dropped pin"; pin.origin = "pin"
        XCTAssertTrue(s.setRole(.home, pin, now: t0))
        XCTAssertEqual(s.get(.home)?.p.origin, "pin", "a spot picked on the map can be Home")
        var nameless = kramgasse; nameless.title = ""
        var nowhere = kramgasse; nowhere.lat = 999
        XCTAssertFalse(s.setRole(.home, nameless, now: t0))
        XCTAssertFalse(s.setRole(.home, nowhere, now: t0))
    }

    func testOrderAndOneEntryPerPlace() {
        var s = SavedLog()
        s.addFav(cafe, now: t0)
        s.addFav(zurich, now: t0 + min)
        s.setRole(.work, office, now: t0 + 2 * min)
        s.setRole(.home, kramgasse, now: t0 + 3 * min)
        XCTAssertEqual(names(s), "home:Kramgasse 12, work:Wankdorf City, fav:Café Fédéral, fav:Zürich HB")

        s = SavedLog()
        XCTAssertTrue(s.addFav(zurich, now: t0))
        var swisstopo = zurich; swisstopo.kanteID = nil; swisstopo.origin = "gazetteer"; swisstopo.lat += 0.0001; swisstopo.lon += 0.0001
        XCTAssertFalse(s.addFav(swisstopo, now: t0))
        XCTAssertEqual(s.list.count, 1, "the same station from swisstopo is the same place")
        XCTAssertTrue(s.setRole(.home, zurich, now: t0 + min))
        XCTAssertEqual(names(s), "home:Zürich HB", "a starred place made Home moves there")
        XCTAssertFalse(s.addFav(zurich, now: t0 + 2 * min))
        XCTAssertEqual(s.find(zurich)?.role, .home)
        s.setRole(.work, zurich, now: t0 + 3 * min)
        XCTAssertEqual(names(s), "work:Zürich HB")
    }

    func testRename() {
        var s = SavedLog()
        s.addFav(cafe, now: t0)
        let id = s.list[0].id
        XCTAssertTrue(s.rename(id, "  Coffee   with Anna "))
        XCTAssertEqual(s.list[0].label, "Coffee with Anna")
        var byName = cafe; byName.title = "Coffee with Anna"
        XCTAssertEqual(s.find(byName)?.id, id, "found by the name you gave it")
        XCTAssertEqual(s.find(cafe)?.id, id, "…and by its own")
        XCTAssertTrue(s.rename(id, ""))
        XCTAssertEqual(s.list[0].label, "Café Fédéral")
        XCTAssertNil(s.list[0].name)
        s.rename(id, "Café Fédéral")
        XCTAssertNil(s.list[0].name, "its own name is not kept as yours")
        XCTAssertFalse(s.rename("nope", "x"))
    }

    func testTypedTextAndTheHistoryOverlap() {
        var s = SavedLog()
        s.setRole(.home, kramgasse, now: t0)
        s.setRole(.work, office, now: t0)
        s.addFav(cafe, now: t0)
        s.rename(s.find(cafe)!.id, "Coffee with Anna")
        XCTAssertEqual(s.matching("home", 5).first?.role, .home, "by role")
        XCTAssertEqual(s.matching("anna", 5).first?.role, .fav, "by the name you gave it")
        XCTAssertEqual(s.matching("fed", 5).count, 1, "by its own name")
        XCTAssertEqual(s.matching("wank", 5).first?.role, .work)
        XCTAssertTrue(s.matching("zzz", 5).isEmpty)
        // a saved place that is also recent is offered once, as saved
        var log = HistoryLog()
        log.record(.place(cafe), now: t0)
        log.record(.place(zurich), now: t0 + min)
        XCTAssertEqual(titles(log.recent(5, filter: s.notSaved())), "Zürich HB")
    }

    func testSavedPlacesPersistAndSurviveClearingTheHistory() {
        let d = defaults()
        let saved = SavedPlaces(defaults: d), history = SearchHistory(defaults: d)
        saved.setRole(.home, kramgasse, now: t0)
        saved.addFav(cafe, now: t0 + min)
        history.record(place: zurich, now: t0)
        history.clear()
        let back = SavedPlaces(defaults: d)
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back.get(.home)?.p.title, "Kramgasse 12")
        // the sub line is kept without what changes
        XCTAssertEqual(back.find(cafe)?.p.sub, "Café · Bärenplatz 31")
        back.remove(back.get(.home)!.id)
        XCTAssertEqual(SavedPlaces(defaults: d).count, 1)
    }

    func testStarsAreCapped() {
        var s = SavedLog()
        for i in 0..<SavedLog.maxFavs { XCTAssertTrue(s.addFav(place("P\(i)", (7 + Double(i) / 50, 46), kind: "other", origin: "place"), now: t0 + Double(i))) }
        XCTAssertFalse(s.addFav(place("One more", (9, 46), kind: "other", origin: "place"), now: t0 + 99))
        XCTAssertEqual(s.list.count, SavedLog.maxFavs)
    }

    func testMuchUsedIsOneUseAQuarterHour() {
        var log = HistoryLog()
        for i in stride(from: 0.0, through: 30 * 24 * 6, by: 1) { log.record(P("Busy", (7.5, 47)), now: t0 + i * 10 * min) }
        XCTAssertEqual(log.list[0].s, 0.5, accuracy: 0.01)
    }

    func testTypedTextInAnyScript() {
        var log = HistoryLog()
        log.record(P("Москва", (37.6173, 55.7558)), now: t0)
        log.record(P("القاهرة", (31.2357, 30.0444)), now: t0 + min)
        log.record(P("東京駅", (139.7671, 35.6812)), now: t0 + 2 * min)
        func hit(_ t: String) -> String { titles(log.matching(t, 5, now: t0 + 3 * min)) }
        XCTAssertEqual(["моск", "МОСКВА", "القا", "東京", "zzz"].map(hit), ["Москва", "Москва", "القاهرة", "東京駅", ""])
        log = HistoryLog()
        log.record(P("नमस्ते दिल्ली", (77.2, 28.6)), now: t0)
        log.record(P("กรุงเทพ", (100.5, 13.75)), now: t0 + min)
        log.record(P("ベルン", (7.44, 46.95)), now: t0 + 2 * min)
        XCTAssertEqual(["दिल्", "ते", "กรุง", "เทพ", "ベル", "ルン"].map(hit), ["नमस्ते दिल्ली", "", "กรุงเทพ", "", "ベルン", ""], "marks stay in their word")
        var s = SavedLog()
        s.setRole(.home, kramgasse, now: t0)
        s.setRole(.work, office, now: t0)
        for (p, name) in [(cafe, "Дом друзей"), (zurich, "بيت أمي"), (place("Tokyo Station", (139.7671, 35.6812)), "東京駅")] {
            s.addFav(p, now: t0)
            s.rename(s.find(p)!.id, name)
        }
        func typed(_ t: String, _ names: [SavedRole: String] = [:]) -> String { s.matching(t, 5, roleNames: names).map(\.label).joined(separator: ", ") }
        XCTAssertEqual(["дом", "ДОМ д", "بيت", "東京", "дом zzz"].map { typed($0) }, ["Дом друзей", "Дом друзей", "بيت أمي", "東京駅", ""])
        XCTAssertEqual(["zuhause", "arb", "home"].map { typed($0, [.home: "Zuhause", .work: "Arbeit"]) }, ["Kramgasse 12", "Wankdorf City", "Kramgasse 12"])
        XCTAssertEqual(typed("дом", [.home: "Дом"]), "Kramgasse 12, Дом друзей")
    }

    /// A star under Home or Work is kept with its name, and is back once the role moves or goes.
    func testAStarUnderHomeComesBack() {
        func roles(_ s: SavedLog) -> String { s.list.map { "\($0.role.rawValue):\($0.role == .fav ? $0.label : $0.p.title)" }.joined(separator: ", ") }
        func starred() -> SavedLog {
            var s = SavedLog()
            s.addFav(cafe, now: t0)
            s.rename(s.find(cafe)!.id, "Anna")
            s.addFav(zurich, now: t0 + min)
            XCTAssertTrue(s.setRole(.home, cafe, now: t0 + 2 * min))
            return s
        }
        var s = starred()
        XCTAssertEqual(roles(s), "home:Café Fédéral, fav:Zürich HB")
        XCTAssertEqual(s.get(.home)?.label, "Anna")
        s.setRole(.home, kramgasse, now: t0 + 3 * min)
        XCTAssertEqual(roles(s), "home:Kramgasse 12, fav:Anna, fav:Zürich HB")
        s = starred()
        s.setRole(.home, cafe, now: t0 + 3 * min)
        s.setRole(.work, cafe, now: t0 + 4 * min)
        XCTAssertEqual(roles(s), "work:Café Fédéral, fav:Zürich HB")
        s.remove(s.get(.work)!.id)
        XCTAssertEqual(roles(s), "fav:Anna, fav:Zürich HB")
        s.remove(s.find(cafe)!.id)
        XCTAssertEqual(roles(s), "fav:Zürich HB")
        s = SavedLog()
        s.setRole(.home, cafe, now: t0)
        s.setRole(.home, kramgasse, now: t0 + min)
        XCTAssertEqual(roles(s), "home:Kramgasse 12", "never starred: no star")
        s = SavedLog()
        for i in 0..<SavedLog.maxFavs { s.addFav(place("Fav \(i)", (7 + Double(i) / 100, 46), kind: "address", origin: "address"), now: t0 + Double(i)) }
        s.setRole(.home, s.list[0].p, now: t0 + 99)
        XCTAssertTrue(s.addFav(cafe, now: t0 + 100), "not one of the 30 meanwhile")
        s.setRole(.home, kramgasse, now: t0 + 101)
        XCTAssertEqual(s.list.count, SavedLog.maxFavs + 2, "back as one over them, none lost")
        XCTAssertEqual(s.find(cafe)?.role, .fav)
        XCTAssertFalse(s.addFav(office, now: t0 + 102))
    }

    func testStoredSavedPlacesThatAreNotRight() {
        let d = defaults()
        let k = #"{"title":"Kramgasse 12","sub":"","kind":"address","origin":"address","lat":46.9478,"lon":7.4512}"#
        let o = #"{"title":"Wankdorf City","sub":"","kind":"station","origin":"kante","lat":46.9681,"lon":7.4648}"#
        let c = #"{"title":"Café Fédéral","sub":"","kind":"cafe","origin":"place","lat":46.9467,"lon":7.4440}"#
        d.set(Data("""
        {"v":1,"items":[{"id":"a","role":"home","t":1,"p":\(k)},{"id":"b","role":"home","t":1,"p":\(o)},{"id":"c","role":"fav","t":1,"p":\(c.replacingOccurrences(of: "\"cafe\"", with: "\"<img>\""))},
         {"id":"d","role":"boss","t":1,"p":\(c)},{"id":"e","role":"fav","t":"x","p":\(c)},{"id":"a","role":"fav","t":1,"p":\(o)},
         {"id":"f","role":"fav","t":1,"p":\(k)},{"id":"g","role":"fav","t":1,"star":5,"p":\(c),"name":"\(String(repeating: "x", count: 500))"},null,7]}
        """.utf8), forKey: SavedPlaces.key)
        let s = SavedPlaces(defaults: d)
        XCTAssertEqual(names(s.log), "home:Kramgasse 12, fav:Café Fédéral")
        XCTAssertNil(s.list.last?.star)
        d.set(Data("{not json".utf8), forKey: SavedPlaces.key)
        XCTAssertEqual(SavedPlaces(defaults: d).count, 0)
    }

    // MARK: Saved journeys

    private let hour = 3600
    private var js0: Int { 1_797_000_000 }
    private var jt0: Double { Double(js0) * 1000 }
    private func end(_ title: String, _ ll: (Double, Double), id: String = "") -> Kante_V1_ShareEnd {
        var e = Kante_V1_ShareEnd()
        e.title = title
        e.pos.lonE7 = Int32((ll.0 * 1e7).rounded()); e.pos.latE7 = Int32((ll.1 * 1e7).rounded())
        if !id.isEmpty { e.kanteID = id }
        return e
    }
    private func trip(_ rides: String, dep: Int = 3600, to: Kante_V1_ShareEnd? = nil) -> Kante_V1_SharedJourney {
        var j = Kante_V1_SharedJourney()
        j.from = end("Bern", (7.4391, 46.9490), id: "st:8507000")
        j.to = to ?? end("Zürich HB", (8.5402, 47.3782), id: "st:8503000")
        j.mode = .depart
        j.at = UInt32(js0 + dep)
        j.rides = rides
        j.description_p = "\(rides) · IC 8"
        return j
    }
    private func add(_ log: inout SavedJourneyLog, _ rides: String, _ dep: Int = 3600, to: Kante_V1_ShareEnd? = nil) -> Bool {
        log.add(trip(rides, dep: dep, to: to), dep: js0 + dep, arr: js0 + dep + hour, now: jt0)
    }
    private func rides(_ log: SavedJourneyLog, _ now: Double? = nil) -> String { log.list(now: now ?? jt0).map(\.record.rides).joined(separator: ", ") }

    func testSavedJourneys() {
        var log = SavedJourneyLog()
        let basel = end("Basel SBB", (7.5895, 47.5476))
        XCTAssertTrue(add(&log, "ic|1", 3 * hour))
        XCTAssertTrue(add(&log, "ic|2"))
        XCTAssertTrue(add(&log, "ic|3", 2 * hour, to: basel))
        XCTAssertEqual(rides(log), "ic|2, ic|3, ic|1", "the next to leave first")
        XCTAssertNil(log.find(trip("ic|3"), now: jt0), "to another place")
        XCTAssertFalse(add(&log, "ic|2"), "saved already")
        var near = trip("ic|2")
        near.from = end("Your location", (7.43912, 46.94902))
        XCTAssertNotNil(log.find(near, now: jt0))
        var quay = trip("ic|2")
        quay.from = end("Bern", (7.4395, 46.9485), id: "st:8507000")
        XCTAssertNotNil(log.find(quay, now: jt0), "the station, wherever its point")
        quay.from.kanteID = ""
        XCTAssertNil(log.find(quay, now: jt0))
        // the stop on the way, and how long
        func via(_ stay: UInt32, _ ll: (Double, Double) = (7.9077, 47.3519), id: String = "st:8500218") -> Kante_V1_SharedJourney {
            var j = trip("ic|2")
            j.via = end("Olten", ll, id: id)
            j.viaStayS = stay
            return j
        }
        XCTAssertNil(log.find(via(300), now: jt0))
        XCTAssertTrue(log.add(via(300), dep: js0 + hour, arr: js0 + 2 * hour, now: jt0))
        XCTAssertNil(log.find(via(1800), now: jt0))
        XCTAssertNotNil(log.find(via(300, (7.9085, 47.3525)), now: jt0))
        XCTAssertNil(log.find(via(300, id: ""), now: jt0))
        let id = log.find(trip("ic|1"), now: jt0)!.id
        log.remove(id, now: jt0)
        log.remove("nope", now: jt0)
        XCTAssertNil(log.find(trip("ic|1"), now: jt0))
    }

    func testASavedJourneyStaysForTwoHoursAfterItsArrival() {
        var log = SavedJourneyLog()
        XCTAssertFalse(add(&log, "ic|0", -3 * hour), "over since two hours")
        XCTAssertTrue(add(&log, "ic|1", -hour / 2))
        XCTAssertTrue(add(&log, "ic|2", -2 * hour))
        XCTAssertTrue(add(&log, "ic|3"))
        XCTAssertEqual(rides(log), "ic|2, ic|1, ic|3")
        XCTAssertEqual(rides(log, jt0 + Double(hour) * 1000), "ic|1, ic|3")
        let e = log.find(trip("ic|3"), now: jt0)!, late = e.arr + 600
        log.extend(e.id, arr: late, now: jt0)
        log.extend(e.id, arr: js0, now: jt0)
        XCTAssertEqual(log.find(trip("ic|3"), now: jt0)?.arr, late)
        var full = SavedJourneyLog()
        for i in 0..<SavedJourneyLog.maxJourneys { XCTAssertTrue(add(&full, "ic|\(i)", hour + i * 60)) }
        XCTAssertFalse(add(&full, "ic|more"))
        var bad = trip("")
        XCTAssertFalse(log.add(bad, dep: js0, arr: js0 + 1, now: jt0), "no rides")
        bad = trip("x"); bad.from.pos.lonE7 = 2_000_000_000
        XCTAssertFalse(log.add(bad, dep: js0, arr: js0 + 1, now: jt0))
        XCTAssertFalse(log.add(trip("x"), dep: js0 + 10, arr: js0, now: jt0), "it arrives before it leaves")
    }

    func testSavedJourneysAreKept() {
        let d = defaults(), s = SavedJourneys(defaults: d)
        XCTAssertTrue(s.add(trip("ic|1"), dep: js0 + hour, arr: js0 + 2 * hour, now: jt0))
        SearchHistory(defaults: d).clear()
        let back = SavedJourneys(defaults: d)
        XCTAssertEqual(back.list(now: jt0).map(\.record.description_p), ["ic|1 · IC 8"])
        d.set(Data(#"{"v":1,"items":[{"id":"a","j":"AAAA","dep":1,"arr":2,"t":3},{"id":"b"},null]}"#.utf8), forKey: SavedJourneys.key)
        XCTAssertEqual(SavedJourneys(defaults: d).list(now: 1).count, 0)
    }

    func testTheIconsShortcuts() {
        let d = defaults(), h = SearchHistory(defaults: d), s = SavedPlaces(defaults: d), now = SearchHistory.now() - 60 * min
        func labels() -> String { RecentShortcut.list(history: h, saved: s).map(\.label).joined(separator: ", ") }
        let thun = place("Thun", (7.6296, 46.7548), kanteID: "st:8507100"), bern = place("Bern", (7.4391, 46.9490), kanteID: "st:8507000")
        XCTAssertEqual(labels(), "")
        h.record(place: thun, now: now)
        h.record(place: zurich, now: now + min)
        h.record(.category(.init(key: "restaurants", label: "Restaurants")), now: now + 2 * min)
        XCTAssertEqual(labels(), "Zürich HB, Thun")
        h.record(.trip(from: bern, to: thun), now: now + 3 * min)
        XCTAssertEqual(labels(), "Bern → Thun, Zürich HB")
        s.setRole(.home, zurich)
        XCTAssertEqual(labels(), "Bern → Thun, Thun")
        let first = RecentShortcut.list(history: h, saved: s)[0]
        XCTAssertEqual(RecentShortcut.id(in: first.link), first.id)
        for other in ["#go=recent&id=", "#go=home", "#go=recent&id=a b", "#go=recent&id=abc&x=1"] { XCTAssertNil(RecentShortcut.id(in: other), other) }
        h.isOn = { false }
        XCTAssertEqual(labels(), "")
    }
}
