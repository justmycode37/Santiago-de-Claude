// LOGIC_TEST
import XCTest
@testable import Santiago

/// "search-history, saved-places, saved-journeys & recent-shortcuts" of apps/web/tests/test_places_storage.mts, on the Swift port.
@MainActor
final class SearchHistoryTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    let min = 60e3, day = 24 * 3600e3
    let t0 = 1_795_000_000_000.0 // a time in November 2026 (ms)

    func defaults(_ name: String = #function) -> UserDefaults {
        let d = UserDefaults(suiteName: "santiago.tests.\(name)")!
        d.removePersistentDomain(forName: "santiago.tests.\(name)")
        return d
    }

    func place(
        _ title: String,
        _ ll: (Double, Double),
        kind: String = "station",
        origin: String = "kante",
        kanteID: String? = nil,
        sub: String = ""
    ) -> HistoryPlace {
        HistoryPlace(title: title, sub: sub, kind: kind, origin: origin, lat: ll.1, lon: ll.0, kanteID: kanteID)
    }
    func P(
        _ title: String,
        _ ll: (Double, Double),
        kind: String = "station",
        origin: String = "kante",
        kanteID: String? = nil,
        sub: String = ""
    ) -> HistoryItem {
        .place(place(title, ll, kind: kind, origin: origin, kanteID: kanteID, sub: sub))
    }
    func titles(_ es: [HistoryEntry]) -> String {
        es.map { $0.item.title }.joined(separator: ", ")
    }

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
        log.record(
            .trip(from: place("Bern", (7.4391, 46.9488), kanteID: "st:8507000"), to: place(
                "Thun",
                (7.6296, 46.7548),
                kanteID: "st:8507100"
            )),
            now: t0
        )
        log.record(
            .trip(from: place("Bern", (7.4391, 46.9488), origin: "gazetteer"), to: place(
                "Thun",
                (7.6297, 46.7549),
                origin: "gazetteer"
            )),
            now: t0 + day
        )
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
        XCTAssertEqual(
            titles(log.frequent(3, except: log.recent(1), now: now)),
            "Work, Home",
            "leaves out what Recent shows"
        )
        XCTAssertEqual(titles(log.frequent(3, except: log.recent(2), now: now)), "Home")
        XCTAssertEqual(
            titles(log.frequent(3, now: now + 25 * day)),
            "Work",
            "25 days on, two uses have faded, three not yet"
        )
        XCTAssertEqual(log.frequent(3, now: now + 90 * day).count, 0)
        let work = log.list.first { $0.item.title == "Work" }!
        XCTAssertEqual(HistoryLog.score(work, now: work.t + HistoryLog.halfLife), work.s / 2, accuracy: 1e-9)
        XCTAssertEqual(HistoryLog.score(work, now: work.t - day), work.s, "a clock set back does not raise the score")
    }

    func testTheCapKeepsTheNewest() {
        var log = HistoryLog()
        for i in 0 ..< HistoryLog.maxEntries { for j in 0 ..< 3 { log.record(
            P("Fav \(i)", (7 + Double(i) / 100, 46)),
            now: t0 + Double(j) * day + Double(i) * min
        ) } }
        XCTAssertEqual(log.list.count, HistoryLog.maxEntries)
        let t1 = t0 + 4 * day
        for i in 0 ..< 5 { log.record(P("New \(i)", (8 + Double(i) / 100, 47)), now: t1 + Double(i) * min) }
        XCTAssertEqual(log.list.count, HistoryLog.maxEntries)
        XCTAssertEqual(titles(log.recent(5)), "New 4, New 3, New 2, New 1, New 0")
        XCTAssertFalse(log.list.contains { $0.item.title == "Fav 0" }, "the least used favourite went")
    }

    func testTypedText() {
        var log = HistoryLog()
        log.record(P("Zürich HB", (8.5402, 47.3782)), now: t0)
        log.record(P("Bern Wankdorf", (7.4648, 46.9681)), now: t0 + min)
        log.record(
            .trip(from: place("Bern", (7.4391, 46.9488)), to: place("Zürich HB", (8.5402, 47.3782))),
            now: t0 + 2 * min
        )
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
        XCTAssertEqual(p["ll"] as? [Double], [7.45123, 46.94765])
        XCTAssertEqual(Set(item.keys), ["id", "k", "p", "s", "t"])
        XCTAssertEqual(Set(p.keys), ["kind", "ll", "origin", "sub", "title"])
        // it reads back
        XCTAssertEqual(SearchHistory(defaults: d).count, 1)
        // a pin is not a search, and a trip from a place to itself is not kept
        h.record(place: place("Dropped pin", (7, 46), origin: "pin"), now: t0)
        h.record(.trip(from: place("Bern", (7.4391, 46.9488)), to: place("Bern", (7.4392, 46.9488))), now: t0)
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(HistoryRules.stableSubtitle("Restaurant, italian · 1.2 km · Closed"), "Restaurant, italian")
    }

    func testAFileThatWasReplacedMeanwhileIsNotOverwritten() {
        let d = defaults(), stale = SavedPlaces(defaults: d)
        XCTAssertTrue(SavedPlaces(defaults: d).addFav(cafe))
        XCTAssertFalse(stale.addFav(zurich))
        XCTAssertEqual(SavedPlaces(defaults: d).list.map(\.p.title), [cafe.title])
    }

    func testAFileThatCannotBeReadIsDiscarded() {
        for broken in [Data("{".utf8), Data([0xff]), Data(#"{"v":2,"items":[]}"#.utf8)] {
            let d = defaults()
            d.set(broken, forKey: SavedPlaces.key)
            XCTAssertEqual(SavedPlaces(defaults: d).count, 0)
            XCTAssertTrue(SavedPlaces(defaults: d).addFav(zurich))
            XCTAssertEqual(SavedPlaces(defaults: d).list.map(\.p.title), [zurich.title])
            d.set(broken, forKey: SearchHistory.key)
            let h = SearchHistory(defaults: d)
            h.record(place: zurich)
            XCTAssertEqual(SearchHistory(defaults: d).count, 1)
            var cleared = 0
            h.whenCleared = { cleared += 1 }
            h.clear()
            XCTAssertNil(d.object(forKey: SearchHistory.key))
            XCTAssertEqual(cleared, 1)
        }
    }

    func testFindFollowsEveryChange() {
        let s = SavedPlaces(defaults: defaults()), zoo = HistoryPlace(
            title: "Zoo",
            sub: "",
            kind: "other",
            origin: "pin",
            lat: 47,
            lon: 8,
            kanteID: nil
        )
        XCTAssertNil(s.find(zoo))
        s.addFav(zoo)
        XCTAssertEqual(s.find(zoo)?.role, .fav)
        s.setRole(.home, zoo)
        XCTAssertEqual(s.find(zoo)?.role, .home)
        XCTAssertTrue(s.retitle(zoo, "Zoo Zürich"))
        XCTAssertNil(s.find(zoo))
        var named = zoo
        named.title = "Zoo Zürich"
        XCTAssertEqual(s.find(named)?.role, .home)
        s.remove(s.list[0].id)
        XCTAssertEqual(s.find(named)?.role, .fav, "the star it had")
    }

    /// Home was picked on the map and has no name yet; so has another spot 100 m on, whose name comes.
    func testALateNameIsForItsOwnSpotOnly() {
        let s = SavedPlaces(defaults: defaults()), home = place(
            "Dropped pin",
            (7.438612, 46.951234),
            kind: "address",
            origin: "pin"
        )
        let other = place("Dropped pin", (7.438612, 46.952134), kind: "address", origin: "pin")
        s.setRole(.home, home)
        XCTAssertFalse(s.retitle(other, "Lauben 3"))
        XCTAssertEqual(s.list.map(\.p.title), ["Dropped pin"])
        XCTAssertTrue(s.retitle(home, "Kramgasse 1"))
        XCTAssertEqual(s.list.map(\.p.title), ["Kramgasse 1"])
    }

    func testStoredDataThatIsNotRight() {
        let d = defaults()
        let bad = """
        {"v":1,"items":[
         {"id":"a","t":1795000000000,"s":1,"k":"p","p":{"title":"Good","sub":"","kind":"cafe","origin":"place","ll":[7,46]}},
         {"id":"b","t":1795000000000,"s":1,"k":"p","p":{"title":"Bad kind","sub":"","kind":"<img src=x>","origin":"place","ll":[7,46]}},
         {"id":"c","t":1795000000000,"s":1,"k":"p","p":{"title":"No coords","sub":"","kind":"cafe","origin":"place"}},
         {"id":"d","t":1795000000000,"s":-1,"k":"c","key":"bars","label":"Bars"},
         {"id":"e","t":"x","s":1,"k":"c","key":"bars","label":"Bars"},
         {"id":"f","t":1795000000000,"s":1,"k":"zzz"},
         {"id":"a","t":1795000000000,"s":1,"k":"c","key":"dup","label":"Same id"},
         null, 7]}
        """
        d.set(Data(bad.utf8), forKey: SearchHistory.key)
        let h = SearchHistory(defaults: d)
        XCTAssertEqual(h.recent(10).map(\.item.title), ["Good"])
        h.record(place: zurich)
        XCTAssertEqual(Set(SearchHistory(defaults: d).recent(10).map(\.item.title)), ["Good", zurich.title])
        d.set(Data("{not json".utf8), forKey: SearchHistory.key)
        let h2 = SearchHistory(defaults: d)
        XCTAssertEqual(h2.count, 0)
        h2.record(place: place("After", (7, 46)), now: t0)
        XCTAssertEqual(SearchHistory(defaults: d).recent(10).map(\.item.title), ["After"])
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

    let kramgasse = HistoryPlace(
        title: "Kramgasse 12",
        sub: "3011 Bern",
        kind: "address",
        origin: "address",
        lat: 46.9478,
        lon: 7.4512
    )
    let office = HistoryPlace(
        title: "Wankdorf City",
        sub: "",
        kind: "station",
        origin: "kante",
        lat: 46.9681,
        lon: 7.4648,
        kanteID: "st:8516161"
    )
    let cafe = HistoryPlace(
        title: "Café Fédéral",
        sub: "Café · 120 m · ★ 4.5 · Open · Bärenplatz 31",
        kind: "cafe",
        origin: "place",
        lat: 46.9467,
        lon: 7.4440
    )
    let zurich = HistoryPlace(
        title: "Zürich HB",
        sub: "",
        kind: "station",
        origin: "kante",
        lat: 47.3782,
        lon: 8.5402,
        kanteID: "st:8503000"
    )
    func names(_ s: SavedLog) -> String {
        s.list.map { "\($0.role.rawValue):\($0.label)" }.joined(separator: ", ")
    }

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
        var swisstopo = zurich; swisstopo.kanteID = nil; swisstopo.origin = "gazetteer"; swisstopo
            .lat += 0.0001; swisstopo.lon += 0.0001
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
        for i in 0 ..< SavedLog.maxFavs { XCTAssertTrue(s.addFav(
            place("P\(i)", (7 + Double(i) / 50, 46), kind: "other", origin: "place"),
            now: t0 + Double(i)
        )) }
        XCTAssertFalse(s.addFav(place("One more", (9, 46), kind: "other", origin: "place"), now: t0 + 99))
        XCTAssertEqual(s.list.count, SavedLog.maxFavs)
    }

    func testStarsHaveASymbolAndAnOrder() {
        var s = SavedLog()
        for (i, p) in [cafe, zurich, office].enumerated() { XCTAssertTrue(s.addFav(p, now: t0 + Double(i) * min)) }
        let ids = s.list.map(\.id)
        XCTAssertTrue(s.setIcon(ids[0], "heart.fill"))
        XCTAssertFalse(s.setIcon(ids[0], "not.a.symbol"))
        XCTAssertEqual(s.list[0].icon, "heart.fill")
        XCTAssertTrue(s.setIcon(ids[0], SavedIcon.star))
        XCTAssertNil(s.list[0].icon)
        s.order([ids[2], ids[0], ids[1]])
        XCTAssertEqual(s.list.map(\.id), [ids[2], ids[0], ids[1]])
        // a new star goes to the end, a moved one takes its place and its symbol along under Home and back
        XCTAssertTrue(s.addFav(kramgasse, now: t0 + 9 * min))
        XCTAssertEqual(s.list.last?.p.title, "Kramgasse 12")
        s.setIcon(ids[0], "book.fill")
        XCTAssertTrue(s.setRole(.home, cafe, now: t0 + 10 * min))
        s.remove(s.get(.home)!.id)
        XCTAssertEqual(s.list.map(\.p.title), [office, cafe, zurich, kramgasse].map(\.title))
        XCTAssertEqual(s.list[1].icon, "book.fill")
        XCTAssertEqual(Set(SavedIcon.all).count, SavedIcon.all.count)
        // what is stored stays readable, and what is not right is left out
        let data = try! JSONEncoder().encode(s.list[1]), back = try! JSONDecoder().decode(SavedPlace.self, from: data)
        XCTAssertEqual(back, s.list[1])
        var wrong = back
        (wrong.icon, wrong.pos) = ("not.a.symbol", -1)
        var empty = SavedLog()
        XCTAssertFalse(empty.restore(wrong))
    }

    func testWhatWasRemovedComesBackAsItWas() {
        var s = SavedLog()
        for (i, p) in [cafe, zurich].enumerated() { s.addFav(p, now: t0 + Double(i) * min) }
        s.rename(s.list[0].id, "Anna")
        s.setRole(.home, kramgasse, now: t0 + 5 * min)
        let before = s.list, anna = before[1], home = before[0]
        s.remove(anna.id)
        XCTAssertEqual(s.list.count, 2)
        XCTAssertTrue(s.restore(anna))
        XCTAssertEqual(s.list, before)
        s.remove(home.id)
        s.setRole(.home, office, now: t0 + 6 * min)
        XCTAssertFalse(s.restore(home), "another one is Home by now")
        // a Home that was starred went back to being a star: undone, it is Home again and no longer starred
        s.remove(s.get(.home)!.id)
        s.setRole(.home, cafe, now: t0 + 7 * min)
        let starred = s.list
        s.remove(s.get(.home)!.id)
        XCTAssertNil(s.get(.home))
        XCTAssertTrue(s.restore(starred[0]))
        XCTAssertEqual(s.list, starred)
    }

    func testALongGreyLineIsLeftOutNotThePlace() {
        var log = HistoryLog()
        log.record(P("Hof", (7.4391, 46.9488), sub: String(repeating: "x", count: 161)), now: t0)
        log.record(P("Bern", (7.5, 47), sub: String(repeating: "x", count: 160)), now: t0 + min)
        XCTAssertEqual(titles(log.recent(9)), "Bern, Hof")
        guard case .place(let bern) = log.list[0].item,
              case .place(let hof) = log.list[1].item else { return XCTFail() }
        XCTAssertEqual([bern.sub.count, hof.sub.count], [160, 0])
        log.record(P(String(repeating: "x", count: 161), (7.6, 47)), now: t0 + 2 * min)
        XCTAssertEqual(log.list.count, 2, "a name that long is none")
    }

    func testMuchUsedIsOneUseAQuarterHour() {
        var log = HistoryLog()
        for i in stride(from: 0.0, through: 30 * 24 * 6, by: 1) { log.record(
            P("Busy", (7.5, 47)),
            now: t0 + i * 10 * min
        ) }
        XCTAssertEqual(log.list[0].s, 0.5, accuracy: 0.01)
    }

    func testTypedTextInAnyScript() {
        var log = HistoryLog()
        log.record(P("Москва", (37.6173, 55.7558)), now: t0)
        log.record(P("القاهرة", (31.2357, 30.0444)), now: t0 + min)
        log.record(P("東京駅", (139.7671, 35.6812)), now: t0 + 2 * min)
        func hit(_ t: String) -> String {
            titles(log.matching(t, 5, now: t0 + 3 * min))
        }
        XCTAssertEqual(["моск", "МОСКВА", "القا", "東京", "zzz"].map(hit), ["Москва", "Москва", "القاهرة", "東京駅", ""])
        log = HistoryLog()
        log.record(P("नमस्ते दिल्ली", (77.2, 28.6)), now: t0)
        log.record(P("กรุงเทพ", (100.5, 13.75)), now: t0 + min)
        log.record(P("ベルン", (7.44, 46.95)), now: t0 + 2 * min)
        XCTAssertEqual(
            ["दिल्", "ते", "กรุง", "เทพ", "ベル", "ルン"].map(hit),
            ["नमस्ते दिल्ली", "", "กรุงเทพ", "", "ベルン", ""],
            "marks stay in their word"
        )
        var s = SavedLog()
        s.setRole(.home, kramgasse, now: t0)
        s.setRole(.work, office, now: t0)
        for (p, name) in [
            (cafe, "Дом друзей"),
            (zurich, "بيت أمي"),
            (place("Tokyo Station", (139.7671, 35.6812)), "東京駅")
        ] {
            s.addFav(p, now: t0)
            s.rename(s.find(p)!.id, name)
        }
        func typed(_ t: String,
                   _ names: [SavedRole: String] = [:]) -> String
        {
            s.matching(t, 5, roleNames: names).map(\.label)
                .joined(separator: ", ")
        }
        XCTAssertEqual(
            ["дом", "ДОМ д", "بيت", "東京", "дом zzz"].map { typed($0) },
            ["Дом друзей", "Дом друзей", "بيت أمي", "東京駅", ""]
        )
        XCTAssertEqual(
            ["zuhause", "arb", "home"].map { typed($0, [.home: "Zuhause", .work: "Arbeit"]) },
            ["Kramgasse 12", "Wankdorf City", "Kramgasse 12"]
        )
        XCTAssertEqual(typed("дом", [.home: "Дом"]), "Kramgasse 12, Дом друзей")
    }

    /// A star under Home or Work is kept with its name, and is back once the role moves or goes.
    func testAStarUnderHomeComesBack() {
        func roles(_ s: SavedLog) -> String {
            s.list
                .map { "\($0.role.rawValue):\($0.role == .fav ? $0.label : $0.p.title)" }.joined(separator: ", ")
        }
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
        for i in 0 ..< SavedLog.maxFavs { s.addFav(
            place("Fav \(i)", (7 + Double(i) / 100, 46), kind: "address", origin: "address"),
            now: t0 + Double(i)
        ) }
        s.setRole(.home, s.list[0].p, now: t0 + 99)
        XCTAssertTrue(s.addFav(cafe, now: t0 + 100), "not one of the 30 meanwhile")
        s.setRole(.home, kramgasse, now: t0 + 101)
        XCTAssertEqual(s.list.count, SavedLog.maxFavs + 2, "back as one over them, none lost")
        XCTAssertEqual(s.find(cafe)?.role, .fav)
        XCTAssertFalse(s.addFav(office, now: t0 + 102))
    }

    func testStoredSavedPlacesThatAreNotRight() {
        let d = defaults()
        let old = #"{"title":"Kramgasse 12","sub":"","kind":"address","origin":"address","lat":46.9478,"lon":7.4512}"#
        let good = #"{"title":"Wankdorf City","sub":"","kind":"station","origin":"kante","ll":[7.4648,46.9681]}"#
        let raw = Data("""
        {"v":1,"items":[{"id":"a","role":"home","t":1,"p":\(old)},{"id":"b","role":"work","t":1,"p":\(good)}]}
        """.utf8)
        d.set(raw, forKey: SavedPlaces.key)
        let s = SavedPlaces(defaults: d)
        XCTAssertEqual(names(s.log), "work:Wankdorf City", "without the one of the format up to build 19.1")
        XCTAssertTrue(s.addFav(cafe))
        XCTAssertEqual(names(SavedPlaces(defaults: d).log), "work:Wankdorf City, fav:\(cafe.title)")
    }

    // MARK: The timetable's offers

    func testTheTimetableOffersSavedPlacesAndTheLatest() {
        let d = defaults(), h = SearchHistory(defaults: d), s = SavedPlaces(defaults: d),
            now = SearchHistory.now() - 60 * min
        let thun = place("Thun", (7.6296, 46.7548), kanteID: "st:8507100"), bern = place(
            "Bern",
            (7.4391, 46.9490),
            kanteID: "st:8507000"
        )
        func said(_ start: HistoryPlace? = nil) -> String {
            let o = TimetableOffers(saved: s, history: h, start: start)
            return (o.saved.map(\.p.title) + ["|"] + o.recent.map(\.item.title)).joined(separator: " ")
        }
        XCTAssertTrue(TimetableOffers(saved: s, history: h).isEmpty)
        h.record(place: thun, now: now)
        h.record(.category(.init(key: "restaurants", label: "Restaurants")), now: now + min)
        h.record(.trip(from: bern, to: thun), now: now + 2 * min)
        h.record(place: zurich, now: now + 3 * min)
        XCTAssertEqual(said(), "| Zürich HB Bern → Thun Thun")
        s.setRole(.home, zurich)
        XCTAssertEqual(said(), "Zürich HB | Bern → Thun Thun", "a saved place is offered once")
        XCTAssertEqual(said(zurich), "| Thun", "nobody goes where the trip starts")
        XCTAssertEqual(said(bern), "Zürich HB | Bern → Thun Thun")
        for n in 0 ..<
            9 { h.record(place: place("Stop \(n)", (8 + Double(n) / 10, 47)), now: now + Double(4 + n) * min) }
        XCTAssertEqual(TimetableOffers(saved: s, history: h).recent.count, TimetableOffers.recentShown)
    }

    // MARK: The icon's shortcuts

    func testTheIconsShortcuts() {
        let d = defaults(), h = SearchHistory(defaults: d), s = SavedPlaces(defaults: d),
            now = SearchHistory.now() - 60 * min
        func labels() -> String {
            RecentShortcut.list(history: h, saved: s).map(\.label).joined(separator: ", ")
        }
        let thun = place("Thun", (7.6296, 46.7548), kanteID: "st:8507100"), bern = place(
            "Bern",
            (7.4391, 46.9490),
            kanteID: "st:8507000"
        )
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
        for other in ["#go=recent&id=", "#go=home", "#go=recent&id=a b", "#go=recent&id=abc&x=1"] { XCTAssertNil(
            RecentShortcut.id(in: other),
            other
        ) }
        h.isOn = { false }
        XCTAssertEqual(labels(), "")
    }

    func testAPlaceIsForgottenInAllItsEntries() {
        func p(_ name: String, _ lat: Double) -> HistoryPlace {
            HistoryPlace(
                title: name,
                sub: "",
                kind: "station",
                origin: "kante",
                lat: lat,
                lon: 7.4,
                kanteID: "st:\(name)"
            )
        }
        var log = HistoryLog()
        log.record(.place(p("Bern", 46.9)), now: 1e12)
        log.record(.place(p("Thun", 46.7)), now: 1e12)
        log.record(.trip(from: p("Basel", 47.5), to: p("Thun", 46.7)), now: 1e12)
        log.record(.trip(from: p("Thun", 46.7), to: p("Bern", 46.9)), now: 1e12)
        log.record(.trip(from: p("Basel", 47.5), to: p("Bern", 46.9)), now: 1e12)
        log.remove(place: p("Thun", 46.7))
        XCTAssertEqual(Set(log.list.map(\.item.title)), ["Bern", "Basel → Bern"])
    }

    func testRemovedSearchesComeBackAsTheyWere() {
        var log = HistoryLog()
        log.record(P("Thun", (7.6296, 46.7548)), now: t0)
        log.record(P("Thun", (7.6296, 46.7548)), now: t0 + day)
        log.record(
            .trip(from: place("Bern", (7.4391, 46.9488)), to: place("Thun", (7.6296, 46.7548))),
            now: t0 + day + min
        )
        log.record(P("Bern", (7.4391, 46.9488)), now: t0 + 2 * day)
        let before = log.list
        let one = log.remove(before[1].id)
        XCTAssertEqual(titles(one), "Bern → Thun")
        log.restore(one)
        XCTAssertEqual(log.list, before)
        let gone = log.remove(place: place("Thun", (7.6296, 46.7548)))
        XCTAssertEqual(gone.count, 2, "the place and the trip there")
        XCTAssertEqual(titles(log.list), "Bern")
        log.restore(gone)
        XCTAssertEqual(log.list, before, "in its old order, with its uses")
        log.restore(gone)
        XCTAssertEqual(log.entries.count, 3, "once is enough")
        XCTAssertEqual(log.remove("none"), [])
    }

    func testWhatWasSearchedSinceStays() {
        var log = HistoryLog()
        log.record(P("Thun", (7.6296, 46.7548)), now: t0)
        let gone = log.remove(place: place("Thun", (7.6296, 46.7548)))
        log.record(P("Bern", (7.4391, 46.9488)), now: t0 + min)
        log.record(P("Thun", (7.6296, 46.7548)), now: t0 + 2 * min)
        let since = log.list
        log.restore(gone)
        XCTAssertEqual(log.list, since, "Thun is there already, and more recent")
    }

    func testUndoIsKeptOnTheDevice() {
        let d = defaults(), h = SearchHistory(defaults: d)
        h.record(place: place("Thun", (7.6296, 46.7548)), now: t0)
        let gone = h.remove(h.log.list[0].id)
        XCTAssertTrue(SearchHistory(defaults: d).log.list.isEmpty)
        h.restore(gone)
        XCTAssertEqual(titles(SearchHistory(defaults: d).log.list), "Thun")
    }

    func testWhatWasErasedStaysErased() {
        let d = defaults(), h = SearchHistory(defaults: d), thun = place("Thun", (7.6296, 46.7548))
        h.record(place: thun, now: t0)
        h.record(place: place("Bern", (7.4391, 46.9488)), now: t0 + min)
        let gone = h.remove(place: thun)
        h.clear()
        h.restore(gone)
        XCTAssertTrue(h.log.entries.isEmpty)
        XCTAssertTrue(SearchHistory(defaults: d).log.entries.isEmpty)
        h.record(place: thun, now: t0 + 2 * min)
        let last = h.remove(place: thun)
        h.isOn = { false }
        h.restore(last)
        XCTAssertTrue(h.log.entries.isEmpty, "searches are not remembered any more")
    }

    /// Switched off, what is kept stays unseen. A place that is taken away then takes its searches with it, and "Undo" brings both back.
    func testUndoBringsBackWhatIsKeptUnseen() {
        let d = defaults(), h = SearchHistory(defaults: d), thun = place("Thun", (7.6296, 46.7548))
        h.record(place: thun, now: t0)
        h.isOn = { false }
        h.restore(h.remove(place: thun))
        XCTAssertEqual(titles(SearchHistory(defaults: d).log.list), "Thun")
        XCTAssertTrue(h.recent(5).isEmpty, "still unseen")
        // (cleared, it is gone all the same)
        let gone = h.remove(place: thun)
        h.clear()
        h.restore(gone)
        XCTAssertTrue(h.log.entries.isEmpty)
    }
}
