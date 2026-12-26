import CoreLocation
import XCTest
@testable import Santiago

/// The search's flows across the sheet and the map: Home set by a tap on the map, a list's pins while a trip is on, what is remembered.
final class SearchStoreTests: XCTestCase {
    private let clock = StoppedClock()
    private let engine = FakeEngine(["reverse-poi"]), web = FakeWeb()
    private lazy var defaults: UserDefaults = {
        let d = UserDefaults(suiteName: "search-store-tests")!
        d.removePersistentDomain(forName: "search-store-tests")
        return d
    }()
    private lazy var app = AppModel(settings: SettingsStore(defaults: defaults))
    private lazy var store: SearchStore = {
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(engine: engine, web: web.web, memory: AnswerMemory(), pictures: WikidataMemory()))
        s.attach(app)
        return s
    }()
    private let spot = CLLocationCoordinate2D(latitude: 46.9512, longitude: 7.4386)

    override func setUp() { clock.stop(for: self) }

    private func names(_ name: String) {
        engine.reverses { _ in enginePlace("poi:1", name, lon: 7.4386, lat: 46.9512) { $0.distM = 3 } }
    }
    private func place(_ name: String, _ lon: Double) -> SearchResult {
        SearchResult(title: name, subtitle: "Restaurant", kind: .food, origin: .kante, position: LatLon(lat: 46.95, lon: lon), kanteID: "poi:\(name)")
    }
    private func showList() -> [SearchResult] {
        let all = [place("One", 7.44), place("Two", 7.45)]
        store.list = PlaceList(title: "Restaurants", text: "restaurant", category: SearchCategories.byKey("restaurants"), places: all)
        store.clearPins()
        return all
    }

    /// Every place has a glyph of the web's, on a disc in a colour that is known.
    func testEveryPlaceHasItsGlyph() {
        for (icon, sign) in KanteSearch.engineIcons {
            XCTAssertNotNil(WebIcon.Glyph.named[sign.glyph], icon)
            XCTAssertNotNil(SearchIcon.disc(sign.tone), icon)
        }
        for group in MapGroup.allCases {
            XCTAssertNotNil(WebIcon.Glyph.named[group.glyph], group.rawValue)
            XCTAssertNotNil(SearchIcon.disc(group.rawValue), group.rawValue)
        }
        XCTAssertNil(SearchIcon.disc("blue"))
    }

    /// What opens the app from outside is not left behind a screen that covers everything.
    func testEverythingOverTheSheetIsClosed() {
        _ = store
        XCTAssertFalse(app.uncover(), "nothing there")
        (app.showSettings, app.showAR) = (true, true)
        app.menu = .open
        app.pisteMap = .init(area: .init(id: "a", name: "A", box: SportBox(8, 46, 8.1, 46.1)), map: PisteMap(url: URL(filePath: "/a.jpg")))
        XCTAssertTrue(app.uncover())
        XCTAssertFalse(app.showSettings || app.showAR)
        XCTAssertEqual(app.menu, .closed)
        XCTAssertNil(app.pisteMap)
        XCTAssertFalse(app.uncover())
        app.fareDialog = .suggestions
        XCTAssertTrue(app.uncover())
        XCTAssertNil(app.fareDialog)
    }

    /// The way back goes by the same stops the other way round, each with its stay.
    func testTheWayBackTurnsTheStopsRound() {
        (app.from, app.to) = (place("One", 7.44).appPlace, place("Two", 7.45).appPlace)
        app.journeys.via = .chain([("A", 600), ("B", 0), ("C", 1800)].map { JourneyVia(place: JourneyEnd(title: $0.0, latitude: 47, longitude: 7.5), stayS: $0.1) })
        XCTAssertEqual(store.swapEnds(), .trip)
        XCTAssertEqual(app.to?.name, "One")
        XCTAssertEqual(app.journeys.vias.map(\.place.title), ["C", "B", "A"])
        XCTAssertEqual(app.journeys.vias.map(\.stayS), [1800, 0, 600])
    }

    // MARK: Home by a tap on the map

    func testTheMapSaysWhatItWaitsFor() {
        store.startAssigning(.home)
        XCTAssertTrue(app.searching)
        store.pickOnMap(.saved(.home))
        XCTAssertFalse(app.searching)
        XCTAssertEqual(store.pickingOnMap, .saved(.home), "the hint with its Cancel stands at the top")
        store.leavePicking()
        XCTAssertNil(store.pickingOnMap)
        XCTAssertNil(store.assigning)
        XCTAssertFalse(app.searching)
    }

    /// The field's pin, tapped while Home is set: the spot is the trip's destination, and Home is not set any more.
    func testThePinOfTheFieldEndsSettingHome() async {
        names("Kramgasse 12")
        store.startAssigning(.work)
        store.pickOnMap(.trip(.to))
        XCTAssertNil(store.assigning)
        store.mapTapped(spot)
        await eventually { self.app.to != nil }
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertNil(store.saved.get(.work))
    }

    func testASpotBecomesHome() async {
        names("Kramgasse 12")
        store.startAssigning(.home)
        store.pickOnMap(.saved(.home))
        store.mapTapped(spot)
        XCTAssertTrue(store.isNamingSpot)
        await eventually { self.store.saved.get(.home) != nil }
        XCTAssertEqual(store.saved.get(.home)?.p.title, "Kramgasse 12")
        XCTAssertNil(store.assigning)
        XCTAssertNil(store.pickingOnMap)
        XCTAssertFalse(store.isNamingSpot)
    }

    func testCancelledWhileTheSpotIsNamedSetsNothing() async {
        let gate = Gate()
        engine.features = [] // (Photon is asked, and answers late)
        let slow = SearchWeb { _, _ in await gate.wait(); return Data(#"{"features":[]}"#.utf8) }
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(engine: engine, web: slow, memory: AnswerMemory(), pictures: WikidataMemory()))
        s.attach(app)
        s.startAssigning(.home)
        s.pickOnMap(.saved(.home))
        s.mapTapped(spot)
        let task = s.spotTask
        s.leavePicking()
        await gate.open()
        await task?.value
        XCTAssertNil(s.saved.get(.home))
        XCTAssertNil(s.assigning)
    }

    func testASpotWithoutAnAnswerIsStillSet() async {
        let never = Gate()
        engine.features = []
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(engine: engine, web: SearchWeb { _, _ in await never.wait(); return Data() }, memory: AnswerMemory(), pictures: WikidataMemory()))
        s.attach(app)
        s.pickOnMap(.saved(.work))
        s.mapTapped(spot)
        await clock.pass(2)
        await eventually { s.saved.get(.work) != nil }
        XCTAssertEqual(s.saved.get(.work)?.p.title, SearchStore.pinName)
        await never.open()
    }

    // MARK: A place of the trip by a tap on the map

    func testASpotBecomesTheStopOnTheWay() async {
        names("Rosengarten")
        app.path = [.place(place("One", 7.44).appPlace), .journeys]
        app.to = place("Two", 7.45).appPlace
        store.pickOnMap(.trip(.via))
        XCTAssertTrue(app.path.isEmpty, "what was open over the map makes way")
        XCTAssertFalse(store.hasLeftPick)
        XCTAssertNil(store.assigning)
        store.mapTapped(spot)
        await eventually { !self.app.journeys.vias.isEmpty }
        XCTAssertEqual(app.journeys.vias.first?.place.title, "Rosengarten")
        XCTAssertNil(store.pickingOnMap)
        XCTAssertEqual(app.path.count, 2)
        XCTAssertEqual(app.path.last, .journeys)
    }

    func testBothEndsAtOneSpotWaitForAnotherTap() async {
        names("Kramgasse 12")
        app.open(.journeys)
        app.from = SearchStore.pin(LatLon(spot), title: "Kramgasse 12").appPlace
        store.pickOnMap(.trip(.to))
        store.mapTapped(spot)
        await store.spotTask?.value
        XCTAssertNil(app.to)
        XCTAssertNotNil(store.notice)
        XCTAssertEqual(store.pickingOnMap, .trip(.to))
        XCTAssertFalse(store.isNamingSpot)
        store.leavePicking()
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertNil(store.pickingOnMap)
    }

    /// The trip that is open over the map makes way for the tap, and is there again after it.
    func testATripOverTheMapComesBack() {
        app.open(.journeys)
        app.detent = .full
        store.pickOnMap(.trip(.from))
        XCTAssertFalse(app.showsTrip)
        store.leavePicking()
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertEqual(app.detent, .mid)
    }

    /// The search, or something opened over the map: the map waits for nothing any more, and nobody is pulled back.
    func testLeavingAnotherWayEndsThePick() {
        app.open(.journeys)
        store.pickOnMap(.trip(.from))
        app.open(.stations3D) // (a page lies over the map)
        XCTAssertTrue(store.hasLeftPick)
        store.dropPick()
        XCTAssertNil(store.pickingOnMap)
        XCTAssertFalse(store.hasLeftPick)
        XCTAssertEqual(app.path, [.journeys, .stations3D], "over the trip, which is there again")

        app.path = [.journeys]
        store.pickOnMap(.trip(.from))
        app.open(.line) // (what takes the map ends the pick itself: `mapIsTaken`)
        XCTAssertNil(store.pickingOnMap)
        XCTAssertEqual(app.path, [.journeys, .line])

        store.pickOnMap(.saved(.home))
        app.searching = true
        XCTAssertTrue(store.hasLeftPick)
        store.dropPick()
        XCTAssertNil(store.assigning)
        XCTAssertTrue(app.searching)
    }

    // MARK: While Home is set

    func testOnlyAPlaceOfTheHistoryCanBeHome() {
        let bern = place("Bern", 7.44).historyPlace, thun = place("Thun", 7.63).historyPlace
        store.history.record(.category(HistoryCategory(key: "restaurants", label: "Restaurants")))
        store.history.record(.trip(from: bern, to: thun))
        store.history.record(place: bern)
        store.page = .saved
        store.startAssigning(.home)
        XCTAssertNil(store.page)
        for e in store.history.log.list { if case .place = e.item { continue }; store.pick(history: e) }
        XCTAssertEqual(store.assigning, .home)
        XCTAssertNil(store.list)
        XCTAssertNil(app.to)
        for e in store.history.log.list { if case .place = e.item { store.pick(history: e) } }
        XCTAssertEqual(store.saved.get(.home)?.p.title, "Bern")
        XCTAssertNil(store.assigning)
    }

    // MARK: The map is taken by something else

    func testATripShownOnTheMapEndsPicking() {
        store.pickOnMap(.saved(.home))
        app.open(.journeys)
        XCTAssertNil(store.pickingOnMap)
        XCTAssertNil(store.assigning)
        store.mapTapped(spot)
        XCTAssertFalse(store.isNamingSpot, "a tap on the map is no longer Home")
        XCTAssertNil(store.saved.get(.home))
    }

    func testAPlaceOfTheListLeavesTheListUnderIt() {
        _ = showList()
        app.open(.departures(AppPlace.currentLocation(spot)))
        XCTAssertNotNil(store.list)
    }

    /// What was opened while a category is looked for is not closed by its list; a page stays over that.
    func testALateListDoesNotComeOverWhatWasOpened() async throws {
        let bars = try XCTUnwrap(SearchCategories.byKey("bars")), board = SheetRoute.departures(AppPlace.currentLocation(spot))
        engine.features = ["search-tags"]
        for isInView in [false, true] {
            for leave in [{ self.app.open(board) }, { self.store.begin() }] {
                let gate = Gate()
                engine.answers { r in await gate.wait(); return r.tags.isEmpty ? [] : [enginePlace("poi:3", "Bar A", "Bar", lon: 7.449) { $0.tag = "amenity:bar" }] }
                store.leaveSearch()
                app.popToRoot()
                if isInView { _ = showList() }
                store.load(bars, inView: isInView)
                let task = store.listTask
                leave()
                XCTAssertNil(store.finding)
                XCTAssertNil(store.notice)
                let (path, isTyping) = (app.path, app.searching)
                await gate.open()
                await task?.value
                XCTAssertEqual(app.path, path)
                XCTAssertEqual(app.searching, isTyping)
                XCTAssertEqual(store.list?.title, isInView ? "Restaurants" : nil, "the list that was there waits")
                store.closeList()
            }
        }
        engine.answers { r in r.tags.isEmpty ? [] : [enginePlace("poi:3", "Bar A", "Bar", lon: 7.449) { $0.tag = "amenity:bar" }] }
        store.leaveSearch()
        app.popToRoot()
        store.load(bars)
        app.open(.stations3D)
        await eventually { self.store.list != nil }
        XCTAssertEqual(app.path, [.stations3D])
    }

    /// A pin that is a stop on the way plans the trip once.
    func testAPinOnTheWayPlansOnce() {
        (app.from, app.to) = (place("Bern", 7.44).appPlace, place("Thun", 7.63).appPlace)
        app.open(.journeys)
        let before = app.journeys.tripNumber
        store.drop(SearchStore.pin(LatLon(spot)).appPlace, as: .via)
        XCTAssertEqual(app.journeys.vias.count, 1)
        XCTAssertEqual(app.journeys.tripNumber, before + 1)
        XCTAssertEqual(app.path, [.journeys])
    }

    /// A list and its cards are one sheet: back from a card it is as high as it was, unless the card was pulled down.
    func testTheListIsAsHighAsItWas() {
        let all = showList(), ways: [(SheetDetent, SheetDetent, SheetDetent)] = [(.mid, .full, .mid), (.mid, .low, .low), (.full, .full, .full), (.full, .mid, .mid), (.low, .full, .mid)]
        for (list, card, back) in ways {
            app.detent = list
            store.select(all[0])
            XCTAssertEqual(app.detent, list == .full ? .full : .mid)
            app.detent = card
            store.select(all[1])
            XCTAssertEqual(app.detent, card == .full ? .full : .mid, "another one in its place")
            app.detent = card
            store.closeCard(of: all[1].appPlace)
            XCTAssertTrue(app.path.isEmpty)
            XCTAssertEqual(app.detent, back)
        }
    }

    // MARK: The fields at the top

    /// A field that is tapped says what it said, to be replaced or corrected, and nothing is searched for yet.
    func testAFieldOfTheTripIsTypedInWithWhatItSays() {
        (app.from, app.to) = (place("Bern", 7.44).appPlace, place("Thun", 7.63).appPlace)
        app.open(.journeys)
        store.begin(.from)
        XCTAssertEqual([store.query, store.typed], ["Bern", ""])
        XCTAssertTrue(store.isUntouched && app.searching)
        XCTAssertEqual(store.field, .from)
        store.pick(place("Olten", 7.9))
        XCTAssertEqual(app.from?.name, "Olten")
        XCTAssertEqual(app.to?.name, "Thun")
        XCTAssertFalse(app.searching)
        XCTAssertEqual(store.field, .to, "the next search is for a destination")
        XCTAssertEqual(app.path, [.journeys])
        store.begin(.from)
        store.pickEnd(nil)
        XCTAssertNil(app.from, "where you are")
        store.begin(.via)
        XCTAssertEqual(store.query, "")
        store.pick(place("Spiez", 7.68))
        XCTAssertEqual(app.journeys.vias.map(\.place.title), ["Spiez"])
        store.begin(.via, isMore: true)
        XCTAssertEqual(store.query, "", "another one, not that one")
        store.pick(place("Visp", 7.88))
        XCTAssertEqual(app.journeys.vias.map(\.place.title), ["Spiez", "Visp"])
        store.clear(.via)
        XCTAssertTrue(app.journeys.vias.isEmpty)
    }

    /// Group 30 of tools/test_via_plan.mts: a place's card or a category takes the destination away, the rest of the plan is the next one's.
    func testThePlanStaysForAnotherDestination() {
        let at9 = JourneyTimeQuery(arriveBy: true, date: Date(timeIntervalSinceNow: 40_000)), trip = app.journeys, spiez = JourneyVia(place: JourneyEnd(title: "Spiez", latitude: 46.69, longitude: 7.68), stayS: 600)
        func planned() {
            (app.from, app.to) = (place("Bern", 7.44).appPlace, place("Thun", 7.63).appPlace)
            (trip.via, trip.query) = (spiez, at9)
        }
        planned()
        trip.putAside()
        XCTAssertNil(app.to)
        XCTAssertTrue(trip.isPutAside)
        store.plan(to: place("Zentrum Paul Klee", 7.47).appPlace)
        XCTAssertEqual([app.from?.name, app.to?.name], ["Bern", "Zentrum Paul Klee"])
        XCTAssertEqual(trip.query, at9)
        XCTAssertEqual(trip.via, spiez)
        // closed, also with the place's card open: the next trip leaves now
        for isCard in [false, true] {
            planned()
            if isCard { trip.putAside() }
            trip.close()
            XCTAssertFalse(trip.isPutAside)
            store.plan(to: place("Olten", 7.9).appPlace)
            XCTAssertNil(app.from)
            XCTAssertNil(trip.via)
            XCTAssertTrue(trip.query.isNow)
        }
    }

    func testATripWithoutItsDestinationAsksForAnother() {
        app.to = place("Thun", 7.63).appPlace
        app.path = [.journeys, .journeyDetail("a")]
        store.clear(.to)
        XCTAssertNil(app.to)
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertTrue(app.searching)
        XCTAssertEqual(store.query, "")
    }

    /// From the home sheet the field is empty, whatever was planned last.
    func testTheHomeSheetsFieldIsEmpty() {
        app.to = place("Thun", 7.63).appPlace
        store.begin()
        XCTAssertEqual(store.query, "")
        XCTAssertFalse(store.isUntouched)
        app.back()
        XCTAssertFalse(app.searching)
    }

    /// Left without anything picked, the field goes on saying what was typed: over a stop's departures, and tapped it has its results again.
    func testTheFieldKeepsWhatWasTyped() {
        let stop = place("Bern, Zytglogge", 7.4479).appPlace
        store.begin()
        store.type("Bern, Zytglogge")
        store.openDepartures(stop)
        XCTAssertEqual(app.path, [.departures(stop)])
        XCTAssertFalse(app.searching)
        XCTAssertEqual(store.kept, "Bern, Zytglogge")
        store.begin()
        XCTAssertEqual([store.query, store.typed], ["Bern, Zytglogge", "Bern, Zytglogge"])
        store.leaveSearch()
        XCTAssertEqual(store.kept, "Bern, Zytglogge")
        store.clear(.to)
        XCTAssertEqual(store.query, "")
        store.leaveSearch()
        XCTAssertNil(store.kept)

        // (once something is picked it is over)
        for pick in [{ self.store.select(self.place("Zentrum Paul Klee", 7.47)) }, { self.store.plan(to: stop) }] {
            app.popToRoot()
            store.begin()
            store.type("Kle")
            store.leaveSearch()
            XCTAssertEqual(store.kept, "Kle")
            pick()
            XCTAssertNil(store.kept)
        }
        // (a trip's field says where it goes)
        store.begin()
        store.type("Kle")
        store.leaveSearch()
        XCTAssertNil(store.kept)
    }

    /// The search bar over an open list says which; its cross closes the list.
    func testTheFieldNamesTheOpenList() {
        XCTAssertNil(store.openName)
        let list = showList()
        XCTAssertEqual(store.openName, store.list?.title)
        store.select(list[0])
        XCTAssertEqual(store.openName, store.list?.title, "a place of it is part of it")
        store.begin()
        XCTAssertEqual([store.query, store.typed], [store.openName, ""])
        store.clear(.to)
        XCTAssertNil(store.list)
        XCTAssertNil(store.openName)
        XCTAssertEqual(app.path, [])
        app.open(.outdoor(.hikes))
        XCTAssertEqual(store.openName, String(localized: "Hikes"))
        store.clear(.to)
        XCTAssertEqual(app.path, [])
        XCTAssertTrue(app.searching)
        XCTAssertEqual(store.query, "")
    }

    /// The bar has the words of a typed search without the marks of the list's title, and tapped it has its results again.
    func testTheFieldOfATypedSearchHasItsWords() {
        store.list = PlaceList(title: "“Zentrum Paul Klee”", text: "Zentrum Paul Klee", places: [place("One", 7.44)])
        XCTAssertEqual(store.openName, "Zentrum Paul Klee")
        store.begin()
        XCTAssertEqual([store.query, store.typed], ["Zentrum Paul Klee", "Zentrum Paul Klee"])
        XCTAssertNotNil(store.list, "it stays until something is typed")
    }

    /// The list stays under a field that is only tapped; the first letter, or the cross, takes it away.
    func testTheListGoesWithTheFirstLetter() {
        for text in ["R", ""] {
            let all = showList()
            store.select(all[0])
            store.begin()
            XCTAssertNotNil(store.list)
            XCTAssertEqual(app.path.count, 1)
            store.type(text)
            XCTAssertNil(store.list)
            XCTAssertTrue(app.path.isEmpty && store.mapPins.isEmpty)
            XCTAssertTrue(app.searching)
            XCTAssertEqual(store.query, text)
        }
        // (a trip stays while another place for it is typed)
        app.to = place("Thun", 7.63).appPlace
        app.path = [.journeys]
        store.begin(.from)
        store.type("O")
        XCTAssertEqual(app.path, [.journeys])
    }

    // MARK: The pins

    func testTheListsPinsLeaveTheMapToATrip() {
        let all = showList()
        XCTAssertEqual(store.mapPins.map(\.id), all.map(\.id))
        store.select(all[0])
        XCTAssertEqual(store.mapPins.count, 2)
        store.plan(to: all[0].appPlace)
        XCTAssertEqual(app.path.last, .journeys)
        XCTAssertTrue(store.mapPins.isEmpty)
        app.open(.journeyDetail("1"))
        XCTAssertTrue(store.mapPins.isEmpty)
        app.popToRoot()
        XCTAssertEqual(store.mapPins.map(\.id), all.map(\.id), "back with the list")
    }

    /// "Show 2 places on the map" of the start's field: pins alone, and the one that is tapped is the start.
    func testTheStartIsChosenFromItsPins() {
        let all = [place("One", 7.44), place("Two", 7.45)], pins = SearchStore.StartPlaces(text: "cafe", places: all)
        app.to = all[1].appPlace
        app.open(.journeys)
        store.mapMovedByHand()
        XCTAssertFalse(store.areaOffered)
        store.startPlaces = pins
        XCTAssertEqual(store.mapPins.map(\.id), all.map(\.id), "over the trip")
        store.mapMovedByHand()
        XCTAssertTrue(store.areaOffered)
        store.pickStart(all[1])
        XCTAssertNil(app.from, "it ends there")
        XCTAssertEqual(store.mapPins.count, 2)
        store.pickStart(all[0])
        XCTAssertEqual(app.from?.name, "One")
        XCTAssertTrue(store.mapPins.isEmpty)
        for leave in [{ self.store.begin(.from) }, { self.app.closeTrip() }] {
            store.startPlaces = pins
            leave()
            XCTAssertNil(store.startPlaces)
        }
    }

    /// The list of a category opens once there is something in it; until then the bar names it, and a note says what is going on.
    func testACategoryIsLookedForFirst() throws {
        store.open(try XCTUnwrap(SearchCategories.byKey("cafes")))
        XCTAssertNil(store.list)
        XCTAssertFalse(app.searching)
        XCTAssertEqual(store.notice?.text, "Finding the best cafés here…")
        XCTAssertEqual(store.openName, "Cafés")
        store.closeList()
        XCTAssertNil(store.notice)
        XCTAssertNil(store.openName)
    }

    // MARK: Start here

    func testStartHereRemembersTheTrip() {
        store.startHere(place("Bern", 7.44).appPlace)
        XCTAssertEqual(store.history.count, 0, "no trip yet")
        app.to = place("Thun", 7.63).appPlace
        store.startHere(place("Olten", 7.9).appPlace)
        XCTAssertEqual(app.from?.name, "Olten")
        XCTAssertEqual(Set(store.history.log.list.map(\.item.title)), ["Olten", "Olten → Thun"])
        XCTAssertEqual(app.path.last, .journeys)
    }

    // MARK: A dropped pin

    func testAPressedSpotIsTheDestinationAtOnceAndNamedLater() async {
        let gate = Gate()
        engine.features = []
        let answer = #"{"features":[{"geometry":{"coordinates":[7.4386,46.9512]},"properties":{"name":"Grosse Schanze","osm_key":"leisure","osm_value":"park"}}]}"#
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(engine: engine, web: SearchWeb { _, _ in await gate.wait(); return Data(answer.utf8) }, memory: AnswerMemory(), pictures: WikidataMemory()))
        s.attach(app)
        s.pressed(at: spot)
        guard case .pinMenu(let pin) = app.mapCard else { return XCTFail("no menu") }
        s.drop(pin, as: .to)
        XCTAssertNil(app.mapCard)
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertEqual(app.to?.name, SearchStore.pinName)
        await gate.open()
        await eventually { self.app.to?.name != SearchStore.pinName }
        XCTAssertEqual(app.to?.id, pin.id)
        XCTAssertEqual(app.to?.name.contains("Grosse Schanze"), true)
    }

    // MARK: Words

    /// The line of a holiday without hours of its own, in every language: its " · " does not part it.
    func testTheHolidayLineIsTranslated() {
        let before = AppText.shared.table
        defer { AppText.shared.table = before }
        for (code, words) in [("de", "Feiertag"), ("fr", "Jour férié"), ("it", "Giorno festivo")] {
            let language = AppLanguage.of(code)!
            AppText.shared.table = .init(language: language, bundle: LanguageFiles.standard.bundle(language))
            let line = SearchWords.line("Café · Public holiday · hours may differ · 120 m")
            XCTAssertTrue(line.contains(words), line)
            XCTAssertFalse(line.contains("differ"), line)
            XCTAssertTrue(line.hasSuffix("120\u{A0}m"), line)
            XCTAssertFalse(SearchWords.parts("Public holiday · hours may differ")[0].contains("holiday"))
        }
    }

    /// A place on the map without a name has what it is as its title, in every language.
    func testAPlaceWithoutANameIsCalledWhatItIs() {
        let before = AppText.shared.table
        defer { AppText.shared.table = before }
        let kind = MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet")
        func name(_ own: String?) -> String {
            MapPlace(tile: "t", index: 0, row: PlaceRow(lon: 7.44, lat: 46.95, cat: 0, name: own, details: nil), category: kind).appPlace(sources: []).name
        }
        for (code, words) in [("de", "Öffentliches WC"), ("fr", "Toilettes publiques"), ("it", "WC pubblico")] {
            let language = AppLanguage.of(code)!
            AppText.shared.table = .init(language: language, bundle: LanguageFiles.standard.bundle(language))
            XCTAssertEqual(name(nil), words)
            XCTAssertEqual(name("Bahnhof WC"), "Bahnhof WC")
        }
    }

    func testTheFactsOfAPlaceOnTheMapInOneLine() {
        XCTAssertEqual(SearchWords.facts(["Fee CHF 1.00", "Wheelchair toilet", "Eurokey"]), "Fee CHF 1.00\u{A0}· Wheelchair toilet\u{A0}· Eurokey")
        XCTAssertEqual(SearchWords.facts(["Fee"]), "Fee")
    }
}
