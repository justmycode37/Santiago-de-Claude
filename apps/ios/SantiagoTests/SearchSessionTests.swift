// LOGIC_TEST
import XCTest
@testable import Santiago

/// A search as it is typed (`search`, `typeAhead` and the messages of apps/web/src/app/search-places.ts).
final class SearchSessionTests: XCTestCase {
    let here = LatLon(lat: 46.948, lon: 7.4474)
    let engine = FakeEngine(["match"]), web = FakeWeb(), tiles = FakeTiles()
    let clock = StoppedClock()
    var online = true, start: LatLon?
    private static let swiss = #"{"results":[{"attrs":{"label":"Kramgasse 12 <b>3011 Bern</b>","origin":"address","lon":7.4491,"lat":46.9479}}]}"#

    func session(_ field: SearchField = .to) -> SearchSession {
        let area = SearchArea(
            west: here.lon - 0.02,
            south: here.lat - 0.01,
            east: here.lon + 0.02,
            north: here.lat + 0.01
        )
        return SearchSession(field: field, env: .init(
            places: PlaceSearch(engine: engine, web: web.web, memory: AnswerMemory(), pictures: WikidataMemory()),
            tiles: tiles,
            context: { [here] in SearchContext(gps: nil, center: here, view: area, start: self.start) },
            isOnline: { self.online }
        ))
    }
    func search(_ s: SearchSession, _ q: String) async {
        s.type(q); await s.searchNow { false }
    }

    override func setUp() {
        clock.stop(for: self)
        engine.answers { r in r.q.lowercased().hasPrefix("kram") ? [
            enginePlace("st:Parentch:1:sloid:7000", "Kramgasse", lon: 7.449, kind: .station) { ($0.modes, $0.distM) = (
                [.bus],
                120
            ) },
            enginePlace("poi:3", "Kramgasse Bar", "Bar · Kramgasse 4, Bern", lon: 7.449)
        ] : [] }
        web.answers = [("api3.geo.admin.ch", Self.swiss), ("photon.komoot.io", #"{"features":[]}"#)]
    }

    func testTheRowsOfAllSources() async {
        let s = session()
        XCTAssertNil(s.message)
        s.type("kramgasse")
        XCTAssertEqual(s.message, .searching)
        await s.searchNow { false }
        XCTAssertEqual(s.results.map(\.title), ["Kramgasse", "Kramgasse Bar", "Kramgasse 12"])
        XCTAssertFalse(s.isPartial)
        XCTAssertEqual(s.visible.count, 3)
        XCTAssertFalse(s.hasMore)
        XCTAssertEqual(s.places.map(\.title), ["Kramgasse Bar"])
        s.type("k")
        XCTAssertTrue(s.results.isEmpty)
        XCTAssertNil(s.message)
    }

    /// Lets everything that can go on do so, for what must not happen: too short a time never fails a test.
    private func aMoment() async {
        for _ in 0 ..< 20 { await Task.yield(); try? await Task.sleep(for: .milliseconds(1)) }
    }

    func testASlowAnswerNeverReplacesTheRowsOfALaterText() async {
        // "ber" is answered after the search for "bern" was typed, but before it started
        let gate = Gate()
        engine.answers { r in
            if r.q == "ber" { await gate.wait() }
            return [enginePlace("st:\(r.q)", r.q == "ber" ? "Berneck" : "Bern", lon: 7.44, kind: .station)]
        }
        let s = session()
        s.type("ber")
        await clock.pass(SearchSession.pauseMs / 1000)
        await clock.isAwaited(1.5) // (its search runs, and the engine is asked)
        s.type("bern")
        await gate.open()
        await aMoment()
        XCTAssertFalse(s.results.contains { $0.title == "Berneck" }, "the rows of \"ber\" are not those of \"bern\"")
        await s.searchNow()
        XCTAssertEqual(s.results.first?.title, "Bern")
        XCTAssertFalse(s.results.contains { $0.title == "Berneck" })
        await aMoment()
        XCTAssertEqual(s.results.first?.title, "Bern")
        XCTAssertFalse(s.results.contains { $0.title == "Berneck" })
    }

    /// Once another text is searched for, the one before starts no further request; what it asked for already is kept.
    func testAnOvertakenSearchAsksForNothingMore() async {
        let gate = Gate()
        engine.features = ["search-register", "search-names", "search-tags"]
        engine.answers { r in
            if r.q == "ber" { await gate.wait(); throw KanteError(reason: .refused) }
            return [enginePlace("st:bern", "Bern", lon: 7.44, kind: .station)]
        }
        let s = session()
        s.type("ber")
        await clock.pass(SearchSession.pauseMs / 1000)
        await clock.isAwaited(4) // (its search runs)
        s.type("bern")
        await s.searchNow()
        await gate.open()
        await aMoment()
        XCTAssertEqual(s.results.map(\.title), ["Bern"])
        XCTAssertEqual(
            web.asked,
            [],
            "swisstopo and Photon stand in for the engine, but nobody wants the rows of \"ber\" any more"
        )
    }

    func testEnterDoesNotWaitForWhatCannotChangeTheFirstRow() async {
        let gate = Gate()
        let answers = web.web
        let slow = SearchWeb { url, t in
            if url.absoluteString.contains("photon") { await gate.wait() }
            return try await answers.get(url, t)
        }
        let area = SearchArea(
            west: here.lon - 0.02,
            south: here.lat - 0.01,
            east: here.lon + 0.02,
            north: here.lat + 0.01
        )
        func new() -> SearchSession {
            SearchSession(
                field: .to,
                env: .init(
                    places: PlaceSearch(engine: engine, web: slow, memory: AnswerMemory(), pictures: WikidataMemory()),
                    tiles: tiles,
                    context: { [here] in SearchContext(gps: nil, center: here, view: area, start: nil) },
                    isOnline: { true }
                )
            )
        }
        let s = new()
        s.type("kramgasse")
        let enter = Task { await s.searchNow() }
        await clock.pass(0.25) // (the places online had their moment)
        await enter.value
        XCTAssertFalse(s.isDone, "a stop of the engine leads: the places online are still on their way")
        XCTAssertEqual(s.results.first?.title, "Kramgasse")

        // a saved place counts only when none of the results is that place: all are waited for
        let all = new()
        var isBack = false
        all.type("kramgasse")
        Task { await all.searchNow { false }; isBack = true }
        await clock.pass(0.25)
        await eventually { !all.results.isEmpty }
        await aMoment()
        XCTAssertFalse(isBack)

        // a place on top: more of them may come, and are shown together on the map
        let place = new()
        var placeIsBack = false
        engine.answers { _ in [enginePlace("poi:3", "Kramgasse Bar", "Bar · Kramgasse 4, Bern", lon: 7.449)] }
        place.type("kramgasse bar")
        Task { await place.searchNow(); placeIsBack = true }
        await clock.pass(0.25)
        await eventually { !place.results.isEmpty }
        await aMoment()
        XCTAssertFalse(placeIsBack)
        await gate.open()
        await eventually { isBack && placeIsBack }
        XCTAssertTrue(all.isDone && place.isDone)
    }

    /// Enter goes on with the engine's rows while swisstopo is still asked; its address joins the list when it comes.
    func testAnAddressStillToComeJoinsTheRows() async {
        let gate = Gate(), answers = web.web
        let slow = SearchWeb { url, t in
            if url.absoluteString.contains("geo.admin") { await gate.wait() }
            return try await answers.get(url, t)
        }
        let area = SearchArea(
            west: here.lon - 0.02,
            south: here.lat - 0.01,
            east: here.lon + 0.02,
            north: here.lat + 0.01
        )
        let s = SearchSession(env: .init(
            places: PlaceSearch(engine: engine, web: slow, memory: AnswerMemory(), pictures: WikidataMemory()),
            tiles: tiles,
            context: { [here] in SearchContext(gps: nil, center: here, view: area) }
        ))
        s.type("kramgasse")
        await s.searchNow()
        XCTAssertEqual(s.results.map(\.title), ["Kramgasse", "Kramgasse Bar"])
        XCTAssertFalse(s.isDone)
        await gate.open()
        await eventually { s.isDone }
        XCTAssertEqual(s.results.map(\.title), ["Kramgasse", "Kramgasse Bar", "Kramgasse 12"])
    }

    func testEnterWaitsWhereANearerRowCouldComeFirst() async {
        // Geneva's stop is all the engine has; the address of that name in Bern joins from swisstopo, once it answers
        let gate = Gate(), answers = web.web
        let slow = SearchWeb { url, t in
            if url.absoluteString.contains("geo.admin") { await gate.wait() }
            return try await answers.get(url, t)
        }
        engine.answers { _ in [enginePlace("st:1", "Kramgasse", lon: 6.14, lat: 46.2, kind: .station)] }
        let area = SearchArea(
            west: here.lon - 0.02,
            south: here.lat - 0.01,
            east: here.lon + 0.02,
            north: here.lat + 0.01
        )
        let s = SearchSession(env: .init(
            places: PlaceSearch(engine: engine, web: slow, memory: AnswerMemory(), pictures: WikidataMemory()),
            tiles: tiles,
            context: { [here] in SearchContext(gps: here, center: here, view: area) }
        ))
        var isBack = false
        s.type("kramgasse 12")
        Task { await s.searchNow(); isBack = true }
        await eventually { s.results.first?.title == "Kramgasse" }
        await aMoment()
        XCTAssertFalse(isBack)
        await gate.open()
        await eventually { isBack }
        XCTAssertEqual(s.results.first?.title, "Kramgasse 12")
    }

    func testNothingFound() async {
        web.answers = [("api3.geo.admin.ch", #"{"results":[]}"#), ("photon.komoot.io", #"{"features":[]}"#)]
        let s = session()
        await search(s, "qwertz")
        XCTAssertEqual(s.message?.text, "No results")
    }

    func testNoConnectionAndAgainOnceOnline() async {
        (online, engine.isDown) = (false, true)
        let answers = web.answers
        web.answers = []
        let s = session()
        await search(s, "kramgasse")
        XCTAssertEqual(s.message?.text, "No connection. The search works again once you’re online.")
        (online, engine.isDown) = (true, false)
        web.answers = answers
        s.networkCameBack()
        await eventually { s.isDone }
        XCTAssertEqual(s.results.count, 3)
    }

    func testOnlyThePlacesOfTheMap() async {
        (online, engine.isDown) = (false, true)
        web.answers = []
        tiles.kinds = [.init(group: "water", glyph: "drop", rank: 2, label: "Drinking water")]
        tiles.add("Kramgassbrunnen", 0, here)
        let s = session()
        await search(s, "kramgassb")
        XCTAssertEqual(s.results.map(\.title), ["Kramgassbrunnen"])
        XCTAssertTrue(s.isPartial)
        XCTAssertEqual(s.partialNote, "No connection: stops and addresses show once you’re online.")
        online = true
        XCTAssertEqual(s.partialNote, "Stops and addresses could not be loaded.")
    }

    func testServicesThatFail() async {
        engine.isDown = true
        web.answers = []
        let s = session()
        await search(s, "kramgasse")
        XCTAssertEqual(s.message?.text, "Search unavailable")
        // "Try again", with everything back
        engine.isDown = false
        web.answers = [("api3.geo.admin.ch", Self.swiss), ("photon.komoot.io", #"{"features":[]}"#)]
        await s.searchNow { false }
        XCTAssertTrue(s.results.isEmpty, "Enter waits for a search that has answered already")
        s.again()
        XCTAssertEqual(s.message, .searching)
        await s.searchNow { false }
        XCTAssertEqual(s.results.first?.title, "Kramgasse")
    }

    func testAStopOnTheWayIsAStation() async {
        let s = session(.via)
        await search(s, "kramgasse")
        XCTAssertEqual(s.results.map(\.title), ["Kramgasse"])
        XCTAssertTrue(web.asked.isEmpty)
        engine.isDown = true
        await search(s, "kramg")
        XCTAssertEqual(s.message, .unavailable)
    }

    func testTheStreetFilledInIsLookedForInItsTown() async {
        let s = session()
        await search(s, "kramg")
        let row = s.results.last!
        XCTAssertEqual(row.subtitle, "3011 Bern")
        let text = s.fill(row)
        XCTAssertEqual(text, "Kramgasse ")
        await search(s, text + "3")
        XCTAssertEqual(s.text, "Kramgasse 3")
        XCTAssertTrue(engine.asked.contains { $0.q == "Kramgasse 3 3011 Bern" })
    }

    func testTheEngineWithTheRegisterReplacesSwisstopo() async {
        engine.features = ["search-register", "search-names"]
        let s = session()
        await search(s, "kramgasse")
        XCTAssertFalse(web.has("geo.admin"))
        engine.isDown = true
        await search(s, "kramgasse 1")
        XCTAssertTrue(web.has("geo.admin"), "asked when the engine does not answer")
    }

    func testAskedAheadWhileTyping() async {
        let s = session()
        s.type("kram")
        await eventually { !s.results.isEmpty }
        XCTAssertGreaterThan(engine.quietAsks, 0)
        XCTAssertEqual(s.results.first?.title, "Kramgasse")
        await s.searchNow()
        // typed on: the rows that still fit stay while the next answer comes
        s.type("kramgasse ba")
        XCTAssertEqual(s.results.map(\.title), ["Kramgasse Bar"])
        s.stop()
    }

    func testAPartOfTheMap() async {
        engine.features = ["search-tags"]
        engine.answers { r in r.hasWithin && !r.tags.isEmpty ? [
            enginePlace("poi:3", "Bar A", "Bar", lon: 7.449) { $0.tag = "amenity:bar" },
            enginePlace("poi:4", "Bar B", "Bar", lon: 7.6) { $0.tag = "amenity:bar" }
        ] : [] }
        let s = session()
        let got = await s.searchArea("bar")
        XCTAssertEqual(got?.places.map(\.title), ["Bar A"], "only what is in it")
        XCTAssertEqual(s.results.map(\.title), ["Bar A"])
        XCTAssertEqual(s.placeCategory, "Bars")
        let none = await s.searchArea("zzz")
        XCTAssertEqual(none?.places.count, 0)
        XCTAssertEqual(s.results.map(\.title), ["Bar A"], "the list stays when nothing is found")
    }

    func testTheBestPlacesOfACategory() async throws {
        let bars = try XCTUnwrap(SearchCategories.byKey("bars"))
        engine.features = ["search-tags"]
        let near = enginePlace("poi:3", "Bar A", "Bar", lon: 7.449) { $0.tag = "amenity:bar" }
        let famous = enginePlace("poi:5", "Bar C", "Bar", lon: 7.451) { ($0.tag, $0.prominence) = ("amenity:bar", 90) }
        let outside = enginePlace("poi:4", "Bar B", "Bar", lon: 7.6) { $0.tag = "amenity:bar" }
        engine.answers { r in r.tags.isEmpty ? [] : r.hasWithin ? [near] : [near, famous, outside] }
        let s = session(), a = await s.best(of: bars, inView: false)
        XCTAssertTrue(a.answered)
        XCTAssertEqual(Set(a.places.map(\.title)), ["Bar A", "Bar B", "Bar C"])
        XCTAssertEqual(a.places.last?.title, "Bar B", "out of view comes last")
        let inView = await s.best(of: bars, inView: true)
        XCTAssertEqual(inView.places.map(\.title), ["Bar A"])
        XCTAssertTrue(s.results.isEmpty, "the typed rows are not touched")
    }

    func testACategoryWithoutAnAnswerIsThatOfTheMap() async throws {
        let toilets = SearchCategory(key: "q:toilets", label: "Toilets", icon: SearchKind.toilet.icon, query: "toilets")
        engine.isDown = true
        web.answers = []
        tiles.kinds = [.init(group: "toilets", glyph: "wc", rank: 1, label: "Toilet")]
        tiles.add("Far", 0, LatLon(lat: 46.9515, lon: 7.4474))
        tiles.add("Near", 0, LatLon(lat: 46.9485, lon: 7.4474))
        let s = session(), a = await s.best(of: toilets, inView: false)
        XCTAssertFalse(a.answered)
        XCTAssertEqual(a.places.map(\.title), ["Near", "Far"])
        let better = await s.better(a, of: toilets)
        XCTAssertNil(better)
        tiles.places = []
        let none = await s.best(of: toilets, inView: false)
        XCTAssertTrue(none.places.isEmpty)
        XCTAssertFalse(none.answered)
    }

    func testAPlatformOfAStation() async throws {
        let file = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { $0 + "/Stops/platforms.bin" }
            ?? URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data/Stops/platforms.bin").path
        let pack = try XCTUnwrap(PlatformStore.unpack(try Data(contentsOf: URL(fileURLWithPath: file))))
        engine.answers { r in r.q == "Bern" ? [enginePlace(
            "st:Parentch:1:sloid:7000",
            "Bern",
            lon: 7.4391,
            kind: .station
        ) { $0.modes = [.rail] }] : [] }
        let base = session().env
        let s = SearchSession(env: .init(
            places: base.places,
            tiles: base.tiles,
            platforms: { KanteSearch.finder(pack) },
            context: base.context
        ))
        await search(s, "Bern Gleis 7")
        XCTAssertEqual(s.results.prefix(2).map(\.title), ["Bern, platform 7", "Bern"])
        XCTAssertEqual(s.results.first?.subtitle.hasPrefix("Train · "), true)
        XCTAssertNil(KanteSearch.finder(pack)("st:Parentch:1:sloid:7000", "99"))
    }

    /// Bays and piers only where it is known that nothing but buses and trams, or nothing but boats, stop.
    func testWhatAPlatformIsCalled() {
        func name(_ mode: String, _ modes: [Kante_V1_Mode]) -> String {
            KanteSearch.result(.init(stop: "X", ref: "2", mode: mode, position: here), modes: modes, from: here).title
        }
        XCTAssertEqual(
            [name("bus", [.bus]), name("tram", [.tram]), name("tram", [.bus, .tram]), name("boat", [.boat])],
            ["X, bay 2", "X, bay 2", "X, bay 2", "X, pier 2"]
        )
        for mode in [LineMode.train, .tram, .bus, .boat, .cable] { XCTAssertEqual(
            QuayText.Kind(stopOf: [mode]),
            QuayText.Kind(mode),
            "as in the timetable"
        ) }
        let others: [(String, [Kante_V1_Mode])] = [
            ("train", [.rail]),
            ("train", [.rail, .tram, .bus]),
            ("cable", [.funicular]),
            ("tram", [.tram, .funicular]),
            ("train", [.bus]),
            ("boat", [.boat, .bus]),
            ("bus", []),
            ("bus", [.bus, .other]),
            ("bus", [.unspecified]),
            ("", [.bus])
        ]
        for (mode, modes) in others { XCTAssertEqual(name(mode, modes), "X, platform 2", "\(mode) \(modes)") }
    }

    func testWhereTheSearchMeasuresFrom() {
        let view = SearchArea(west: 7.4, south: 46.9, east: 7.5, north: 47)
        var c = SearchContext(
            gps: LatLon(lat: 46.95, lon: 7.41),
            center: here,
            view: view,
            start: LatLon(lat: 46.91, lon: 7.49)
        )
        XCTAssertEqual(c.origin(for: .to), c.start)
        XCTAssertEqual(c.origin(for: .from), c.gps)
        c.start = LatLon(lat: 47.4, lon: 8.5)
        XCTAssertEqual(c.origin(for: .to), c.gps)
        c.gps = nil
        XCTAssertEqual(c.origin(for: .to), here)
        XCTAssertEqual(c.radiusKm, hypot((7.5 - here.lon) * 76, (47 - here.lat) * 111), accuracy: 0.001)
        XCTAssertEqual(
            SearchContext(center: here, view: SearchArea(
                west: here.lon,
                south: here.lat,
                east: here.lon,
                north: here.lat
            )).radiusKm,
            1
        )
    }
}
