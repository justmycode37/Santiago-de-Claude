import CoreLocation
import MapKit
import XCTest
@testable import Santiago

/// The search's flows across the sheet and the map: Home set by a tap on the map, a list's pins while a trip is on, what is remembered.
final class SearchStoreTests: XCTestCase {
    private let clock = StoppedClock()
    private let engine = FakeEngine(), web = FakeWeb()
    private lazy var defaults: UserDefaults = {
        let d = UserDefaults(suiteName: "search-store-tests")!
        d.removePersistentDomain(forName: "search-store-tests")
        return d
    }()
    private lazy var app = AppModel(settings: SettingsStore(defaults: defaults))
    private lazy var store: SearchStore = {
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(
                                engine: engine,
                                web: web.web,
                                memory: AnswerMemory(),
                                pictures: WikidataMemory()
                            ))
        s.attach(app)
        return s
    }()
    private let spot = CLLocationCoordinate2D(latitude: 46.9512, longitude: 7.4386)

    override func setUp() {
        clock.stop(for: self)
    }

    private func panMap(by longitude: Double = 0.001) {
        // A simulator fix arriving between scenarios would make the map private.
        app.location.pretend(nil)
        let map = app.map
        var v = MapViewport(center: spot, region: .init(center: spot, latitudinalMeters: 900, longitudinalMeters: 900),
                            bounds: GeoBox(west: 7.4, south: 46.9, east: 7.5, north: 47),
                            zoom: 15, heading: 0, pitch: 0, distance: 1500, size: CGSize(width: 393, height: 852))
        map.settled(v)
        XCTAssertFalse(store.context.publicMap)
        map.gesture(.pan)
        XCTAssertFalse(store.context.publicMap)
        v.center.longitude += longitude
        v.region.center = v.center
        map.settled(v)
        XCTAssertTrue(map.wasPanned)
        XCTAssertTrue(store.context.publicMap)
    }

    func testProgrammaticMapMoveRevokesPlaceRequests() {
        panMap()
        app.journeys.via = JourneyVia(place: JourneyEnd(title: "A", latitude: 46.96, longitude: 7.42), stayS: 600)
        XCTAssertFalse(store.context.publicMap)
        app.journeys.via = nil
        app.map.show(spot)
        XCTAssertFalse(store.context.publicMap)
        engine.reverses { _ in XCTFail("private pin sent for lookup"); return nil }
        XCTAssertNil(store.dropPin(at: spot))
        XCTAssertTrue(web.asked.isEmpty)
    }

    private func place(_ name: String, _ lon: Double) -> SearchResult {
        SearchResult(
            title: name,
            subtitle: "Restaurant",
            kind: .food,
            origin: .kante,
            position: LatLon(lat: 46.95, lon: lon),
            kanteID: "poi:\(name)"
        )
    }
    private func showList() -> [SearchResult] {
        let all = [place("One", 7.44), place("Two", 7.45)]
        store.list = PlaceList(title: "Restaurants", text: "restaurant", places: all)
        store.clearPins()
        return all
    }

    /// What opens the app from outside is not left behind a screen that covers everything.
    func testEverythingOverTheSheetIsClosed() {
        _ = store
        XCTAssertFalse(app.uncover(), "nothing there")
        (app.showSettings, app.showAR, app.showMapLayers) = (true, true, true)
        app.menu.open()
        app.pisteMap = .init(
            area: .init(id: "a", name: "A", box: SportBox(8, 46, 8.1, 46.1)),
            map: PisteMap(url: URL(filePath: "/a.jpg"))
        )
        XCTAssertTrue(app.uncover())
        XCTAssertFalse(app.showSettings || app.showAR || app.showMapLayers || app.menu.isOpen)
        XCTAssertNil(app.pisteMap)
        XCTAssertFalse(app.uncover())
    }

    /// The way back goes by the same stops the other way round, each with its stay.
    func testTheWayBackTurnsTheStopsRound() {
        (app.from, app.to) = (place("One", 7.44).appPlace, place("Two", 7.45).appPlace)
        app.journeys.via = .chain([("A", 600), ("B", 0), ("C", 1800)].map { JourneyVia(
            place: JourneyEnd(title: $0.0, latitude: 47, longitude: 7.5),
            stayS: $0.1
        ) })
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
        XCTAssertEqual(app.page, .map)
        XCTAssertFalse(app.searching)
        XCTAssertEqual(app.detent, .peek, "the map is free")
        XCTAssertTrue(app.sheetIsUp(store), "with the hint in it")
        XCTAssertEqual(
            store.pickingOnMap,
            .saved(.home),
            "the hint with its Cancel stands in place of the field, which peek shows"
        )
        store.leavePicking()
        XCTAssertNil(store.pickingOnMap)
        XCTAssertNil(store.assigning)
        XCTAssertEqual(app.detent, .half)
        XCTAssertFalse(app.searching)
        XCTAssertEqual(app.page, .now, "back where it was asked for")
    }

    func testGPSAndHomePinsNeverGoToReverseSearch() async {
        engine.reverses { _ in XCTFail("private position sent to reverse search"); return nil }
        let pin = await store.spot(at: spot)
        XCTAssertEqual(pin?.name, SearchStore.pinName)
        store.startAssigning(.home)
        store.pickOnMap(.saved(.home))
        store.mapTapped(spot)
        XCTAssertTrue(store.isNamingSpot)
        await eventually { self.store.saved.get(.home) != nil }
        XCTAssertEqual(store.saved.get(.home)?.p.title, SearchStore.pinName)
        XCTAssertTrue(web.asked.isEmpty)
        XCTAssertNil(store.assigning)
        XCTAssertNil(store.pickingOnMap)
        XCTAssertFalse(store.isNamingSpot)
    }

    func testCancelledWhileTheSpotIsNamedSetsNothing() async {
        let gate = Gate()
        let slow = SearchWeb { _, _ in await gate.wait(); return Data(#"{"features":[]}"#.utf8) }
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(
                                engine: engine,
                                web: slow,
                                memory: AnswerMemory(),
                                pictures: WikidataMemory()
                            ))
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

    func testWorkPinNeedsNoNetwork() async {
        store.pickOnMap(.saved(.work))
        store.mapTapped(spot)
        await store.spotTask?.value
        XCTAssertEqual(store.saved.get(.work)?.p.title, SearchStore.pinName)
        XCTAssertTrue(web.asked.isEmpty)
    }

    func testTripPinsStayLocal() async {
        engine.reverses { _ in XCTFail("trip pin sent for lookup"); return nil }
        for end in [TripEnd.from, .to, .via(0)] {
            (app.from, app.to) = (nil, nil)
            store.pickOnMap(.trip(end))
            store.mapTapped(spot)
            await store.spotTask?.value
            switch end {
            case .from: XCTAssertEqual(app.from?.name, SearchStore.pinName)
            case .to: XCTAssertEqual(app.to?.name, SearchStore.pinName)
            case .via: XCTAssertEqual(app.journeys.via?.place.title, SearchStore.pinName)
            }
        }
        XCTAssertTrue(web.asked.isEmpty)
    }

    // MARK: A place of the trip by a tap on the map

    func testASpotBecomesTheStopOnTheWay() async {
        app.page = .now
        app.open(.journeys)
        app.paths[.map] = [.place(place("One", 7.44).appPlace)]
        app.to = place("Two", 7.45).appPlace
        store.pickOnMap(.trip(.via(0)))
        XCTAssertEqual(app.page, .map)
        XCTAssertTrue(app.mapPath.isEmpty, "what was open over the map makes way")
        XCTAssertTrue(app.sheetIsUp(store))
        XCTAssertFalse(store.hasLeftPick)
        XCTAssertNil(store.assigning)
        store.mapTapped(spot)
        await eventually { self.app.journeys.via != nil }
        XCTAssertEqual(app.journeys.via?.place.title, SearchStore.pinName)
        XCTAssertNil(store.pickingOnMap)
        XCTAssertEqual(app.page, .now, "back on the timetable")
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertEqual(app.mapPath.count, 1)
    }

    // MARK: A pin of the trip that is moved

    private func trip() {
        (app.from, app.to) = (place("One", 7.40).appPlace, place("Two", 7.45).appPlace)
        app.journeys.via = JourneyVia(place: JourneyEnd(title: "A", latitude: 46.96, longitude: 7.42), stayS: 600)
        app.open(.journeys)
    }

    func testAMovedPinSetsItsPlaceAndPlansAgain() async throws {
        let world = LocalEngineTests.World()
        let answer = Fx.chosen(.with { $0.journeys = [Fx.direct("pin", dep: 10)] }, for: .with { $0.choose = .init() })
        let data = try answer.serializedData()
        world.change { $0.replies["CachedPlan"] = .done(data, isLive: false) }
        let local = await world.opened()
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil, local: local))
        engine.reverses { _ in XCTFail("moved trip pin sent for lookup"); return nil }
        trip()
        let before = app.journeys.tripNumber
        XCTAssertTrue(store.movePin(.to, to: spot))
        XCTAssertEqual(store.moved?.end, .to, "it stands there at once")
        await store.moveTask?.value
        XCTAssertEqual(app.to?.name, SearchStore.pinName)
        XCTAssertGreaterThan(app.journeys.tripNumber, before, "planned again")
        XCTAssertEqual(app.from?.name, "One")
        XCTAssertTrue(world.now.asked.contains("CachedPlan"))
        XCTAssertEqual(app.journeys.phase, .loaded)
        XCTAssertNil(store.moved, "the journeys go there by now")

        XCTAssertTrue(store.movePin(.via(0), to: .init(latitude: 46.955, longitude: 7.43)))
        await eventually { self.app.journeys.vias.first?.place.title == SearchStore.pinName }
        XCTAssertEqual(app.journeys.vias.map(\.stayS), [600], "it keeps its stay")
        XCTAssertTrue(store.movePin(.from, to: .init(latitude: 46.94, longitude: 7.41)))
        await eventually { self.app.from?.name == SearchStore.pinName }
        XCTAssertEqual(app.from?.coordinate.longitude ?? 0, 7.41, accuracy: 1e-6)
    }

    func testAPinIsNotMovedOutOfSwitzerlandNorOntoTheOtherEnd() {
        trip()
        XCTAssertFalse(store.movePin(.to, to: .init(latitude: 48.86, longitude: 2.35)))
        XCTAssertEqual(store.notice?.text, SearchStore.onlySwitzerland)
        XCTAssertFalse(store.movePin(.to, to: app.from!.coordinate))
        XCTAssertEqual(store.notice?.text, SearchStore.sameEnds)
        XCTAssertNil(store.moved)
        XCTAssertEqual(app.to?.name, "Two")
    }

    /// The next pin moves before the previous move was applied.
    func testTwoPinsMovedQuickly() async {
        trip()
        let start = CLLocationCoordinate2D(latitude: 46.94, longitude: 7.41)
        XCTAssertTrue(store.movePin(.to, to: spot))
        XCTAssertTrue(store.movePin(.from, to: start))
        await eventually { self.app.from?.name == SearchStore.pinName && self.app.to?.name == SearchStore.pinName }
        XCTAssertEqual(app.to?.coordinate.longitude ?? 0, spot.longitude, accuracy: 1e-6)
        XCTAssertEqual(app.to?.name, SearchStore.pinName)
        XCTAssertEqual(app.from?.coordinate.longitude ?? 0, start.longitude, accuracy: 1e-6)
    }

    func testAMovedPinIsNotForATripClosedMeanwhile() async {
        trip()
        XCTAssertTrue(store.movePin(.to, to: spot))
        app.journeys.end()
        await eventually { self.store.moved == nil }
        XCTAssertNil(store.moved)
        XCTAssertNil(app.to)
    }

    /// "Pick a spot on the map" for the trip that is followed: its guide makes way and comes back, the planned trip stays as it is.
    func testASpotForTheTripUnderWay() async {
        app.open(.journeys)
        app.journeys.followedID = "a"
        app.open(.tracking("a"))
        var told: [String] = []
        func pick() {
            store.pickOnMap(.underWay) { [app] in told.append($0.name); XCTAssertEqual(
                app.mapPath.last,
                .tracking("a"),
                "the guide is back first"
            ) }
        }
        pick()
        XCTAssertTrue(app.mapPath.isEmpty)
        XCTAssertTrue(app.sheetIsUp(store))
        store.leavePicking()
        XCTAssertEqual(app.mapPath.last, .tracking("a"))
        XCTAssertEqual(told, [])

        pick()
        store.mapTapped(spot)
        await eventually { !told.isEmpty }
        XCTAssertEqual(told, [SearchStore.pinName])
        XCTAssertNil(store.pickingOnMap)
        XCTAssertNil(app.journeys.via)

        pick()
        app.journeys.followedID = nil // (the strip's cross)
        store.leavePicking()
        XCTAssertFalse(app.mapPath.contains(.tracking("a")), "it has ended meanwhile")
    }

    func testBothEndsAtOneSpotWaitForAnotherTap() async {
        app.page = .now
        app.open(.journeys)
        app.from = SearchStore.pin(LatLon(spot), title: "Kramgasse 12").appPlace
        store.pickOnMap(.trip(.to))
        store.mapTapped(spot)
        await store.spotTask?.value
        XCTAssertNil(app.to)
        XCTAssertNotNil(store.notice)
        XCTAssertEqual(store.pickingOnMap, .trip(.to))
        XCTAssertFalse(store.isNamingSpot)
        XCTAssertEqual(app.page, .map)
        store.leavePicking()
        XCTAssertEqual(app.page, .now)
        XCTAssertNil(store.pickingOnMap)
    }

    /// The trip that is open over the map makes way for the tap, and is there again after it.
    func testATripOverTheMapComesBack() {
        app.page = .map
        app.open(.journeys)
        store.pickOnMap(.trip(.from))
        XCTAssertFalse(app.showsTrip)
        store.leavePicking()
        XCTAssertEqual(app.mapPath, [.journeys])
        XCTAssertEqual(app.detent, .half)
    }

    /// "Show on the map", and a stop on the way picked there: ✕ still goes back to the page, with the trip.
    func testATripFromAPageStillGoesBackThereAfterThePick() {
        app.page = .now
        app.open(.journeys)
        app.showOnMap()
        store.pickOnMap(.trip(.via(0)))
        XCTAssertFalse(app.showsTrip)
        store.leavePicking()
        XCTAssertTrue(app.showsTrip)
        app.closeTrip()
        XCTAssertEqual(app.page, .now)
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertTrue(app.mapPath.isEmpty)
    }

    /// Another page, the search, or something opened over the map: the map waits for nothing any more, and nobody is pulled back.
    func testLeavingAnotherWayEndsThePick() {
        app.page = .now
        store.pickOnMap(.trip(.from))
        app.page = .explore
        XCTAssertTrue(store.hasLeftPick)
        store.dropPick()
        XCTAssertNil(store.pickingOnMap)
        XCTAssertFalse(store.hasLeftPick)
        XCTAssertEqual(app.page, .explore)

        app.page = .map
        app.open(.journeys)
        store.pickOnMap(.trip(.from))
        app.open(.stations3D) // (what takes the map ends the pick itself: `mapIsTaken`)
        XCTAssertNil(store.pickingOnMap)
        XCTAssertFalse(store.hasLeftPick)
        XCTAssertEqual(app.mapPath, [.journeys, .stations3D], "over the trip, which is there again")
        XCTAssertEqual(app.detent, .half)

        store.pickOnMap(.saved(.home))
        app.searching = true
        XCTAssertTrue(store.hasLeftPick)
        store.dropPick()
        XCTAssertNil(store.assigning)
        XCTAssertTrue(app.searching)
    }

    // MARK: While Home is set

    func testAStationSelectedAsHomeIsPrivateEvenWhenItWasFoundInSearch() throws {
        let row = KanteSearch.result(.with {
            ($0.id, $0.kind, $0.name, $0.pos) = ("st:Bern", .station, "Bern", Kante_V1_Coord(spot))
        })
        XCTAssertTrue(JourneyEnd(row.appPlace).isPublicStation)
        store.startAssigning(.home)
        store.pick(row)
        store.pick(saved: try XCTUnwrap(store.saved.get(.home)))
        let home = JourneyEnd(try XCTUnwrap(app.to))
        XCTAssertEqual(home.station, "st:Bern")
        XCTAssertNil(JourneyEnd(row.appPlace).publicStart(to: home))
        XCTAssertNil(home.publicStart(to: JourneyEnd(row.appPlace)))
    }

    func testOnlyAPlaceOfTheHistoryCanBeHome() {
        let bern = place("Bern", 7.44).historyPlace, thun = place("Thun", 7.63).historyPlace
        store.history.record(.category(HistoryCategory(key: "restaurants", label: "Restaurants")))
        store.history.record(.trip(from: bern, to: thun))
        store.history.record(place: bern)
        store.page = .history
        store.startAssigning(.home)
        XCTAssertNil(store.page, "the whole history is not offered")
        for e in store.history.log.list { if case .place = e.item { continue }; store.pick(history: e) }
        XCTAssertEqual(store.assigning, .home)
        XCTAssertNil(store.list)
        XCTAssertNil(app.to)
        store.page = .history
        for e in store.history.log.list { if case .place = e.item { store.pick(history: e) } }
        XCTAssertEqual(store.saved.get(.home)?.p.title, "Bern")
        XCTAssertNil(store.page)
        XCTAssertNil(store.assigning)
    }

    // MARK: The map is taken by something else

    func testATripShownOnTheMapEndsPicking() {
        app.page = .now
        store.pickOnMap(.saved(.home))
        app.page = .now // (the tabs lead back)
        app.open(.journeys)
        app.showOnMap()
        XCTAssertNil(store.pickingOnMap)
        XCTAssertNil(store.assigning)
        XCTAssertEqual(app.page, .map, "not back where it was asked for")
        store.mapTapped(spot)
        XCTAssertFalse(store.isNamingSpot, "a tap on the map is no longer Home")
        XCTAssertNil(store.saved.get(.home))
    }

    func testATripShownOnTheMapTakesTheListAway() {
        _ = showList()
        app.page = .now
        app.open(.journeys)
        app.showOnMap()
        XCTAssertNil(store.list)
        XCTAssertTrue(store.mapPins.isEmpty)
        XCTAssertEqual(app.mapPath, [.journeys])
    }

    /// Pan to a different centre for each case so a cached answer cannot bypass the gate.
    private func startBarSearch(_ bars: SearchCategory, inView: Bool = false, offset: Int = 0) async -> Gate {
        let gate = Gate()
        engine.asked = []
        engine.answers { r in await gate.wait(); return r.tags.isEmpty ? [] : [enginePlace(
            "poi:3",
            "Bar A",
            "Bar",
            lon: 7.449
        ) { $0.tag = "amenity:bar" }] }
        panMap(by: 0.008 + Double(offset) * 0.001)
        store.load(bars, inView: inView)
        await eventually { self.engine.asked.contains { !$0.tags.isEmpty } || self.store.list?.loading == false }
        XCTAssertTrue(engine.asked.contains { !$0.tags.isEmpty })
        XCTAssertEqual(store.list?.loading, true)
        return gate
    }

    /// A category is looked for, and they go elsewhere meanwhile: its places come into the list, and nothing else moves.
    func testALateListLeavesThemWhereTheyWent() async throws {
        let bars = try XCTUnwrap(SearchCategories.byKey("bars")),
            board = SheetRoute.departures(AppPlace.currentLocation(spot))
        for inView in [false, true] {
            let ways: [(String, () -> Void)] = [
                ("a stop", { self.app.open(board) }),
                ("another page", { self.app.show(.now) }),
                ("the search", { self.app.searching = true }),
                ("a tap on the map", { self.store.pickOnMap(.saved(.home)) }),
                ("nowhere", {})
            ]
            for (offset, way) in ways.enumerated() {
                let (what, leave) = way
                store.leaveSearch()
                app.page = .map
                app.popToRoot()
                if inView { _ = showList() }
                let gate = await startBarSearch(bars, inView: inView, offset: offset)
                app.detent = .large
                leave()
                let (page, path, isTyping, detent, moves) = (
                    app.page,
                    app.mapPath,
                    app.searching,
                    app.detent,
                    app.map.moves
                )
                await gate.open()
                await eventually { self.store.list?.loading == false }
                XCTAssertEqual(store.list?.places.map(\.title), ["Bar A"], what)
                XCTAssertEqual(store.pins.map(\.title), ["Bar A"], what)
                XCTAssertEqual(app.page, page, what)
                XCTAssertEqual(app.mapPath, path, what)
                XCTAssertEqual(app.searching, isTyping, what)
                XCTAssertEqual(app.detent, what == "nowhere" ? .half : detent, what)
                if what != "nowhere" { XCTAssertEqual(app.map.moves, moves, what) }
                store.closeList()
            }
        }
    }

    /// The place opened from the list of before keeps its pin alone.
    func testALateListLeavesTheOpenCardItsPin() async throws {
        let bars = try XCTUnwrap(SearchCategories.byKey("bars"))
        app.page = .map
        let gate = await startBarSearch(bars)
        let other = place("Other", 7.46)
        app.open(.place(other.appPlace))
        store.cardOpened(other)
        await gate.open()
        await eventually { self.store.list?.loading == false }
        XCTAssertEqual(store.selectedID, other.id)
        XCTAssertEqual(store.pins.map(\.id), [other.id])
        store.cardClosed(id: other.id)
        XCTAssertEqual(store.pins.map(\.title), ["Bar A"])
    }

    /// Thun to Bern by Münsingen, tomorrow, and a category opened over it.
    private struct Over {
        var start = AppPlace(
            id: "thun",
            name: "Thun",
            coordinate: .init(latitude: 46.7548, longitude: 7.6296),
            kind: .address
        )
        let bern = AppPlace(
            id: "bern",
            name: "Bern",
            coordinate: .init(latitude: 46.949, longitude: 7.439),
            kind: .address
        )
        var via = JourneyVia(place: JourneyEnd(title: "Münsingen", latitude: 46.874, longitude: 7.561), stayS: 600)
        var at = JourneyTimeQuery.picked(arriveBy: false, AppClock.now.addingTimeInterval(86_400))
        func cafe(_ id: String, _ lon: Double = 7.4386) -> AppPlace {
            AppPlace(
                id: id,
                name: id,
                coordinate: .init(latitude: 46.9512, longitude: lon),
                kind: .address
            )
        }
    }
    private func openList(over t: Over) throws {
        app.page = .map
        (app.from, app.to) = (t.start, t.bern)
        (app.journeys.query, app.journeys.via) = (t.at, t.via)
        app.open(.journeys)
        store.open(try XCTUnwrap(SearchCategories.core.first { $0.query != nil }))
        XCTAssertNotNil(store.list)
        XCTAssertFalse(app.isTripOpen)
    }

    /// Another destination, from a category opened over the trip: "to Bern at eight tomorrow, but to a café there". And then to another one.
    func testAPlaceOfAListOpenedOverTheTripIsAnotherDestinationOfIt() throws {
        let t = Over()
        // chosen while the trip is still there, or after it has ended with its page (`JourneyLinks`)
        for hasEnded in [false, true] {
            try openList(over: t)
            if hasEnded { app.journeys.end() }
            for cafe in [t.cafe("a"), t.cafe("b", 7.45), t.cafe("c", 7.46)] {
                store.plan(to: cafe)
                XCTAssertEqual([app.from?.id, app.to?.id], ["thun", cafe.id])
                XCTAssertEqual(app.journeys.query, t.at, cafe.id)
                XCTAssertEqual(app.journeys.via, t.via, cafe.id)
                XCTAssertEqual(app.path.last, .journeys)
                // back to the list
                app.popToRoot()
                if hasEnded { app.journeys.end() }
                XCTAssertNotNil(store.list)
            }
        }
        // the list closed, or on another page: a new trip
        for closes in [true, false] {
            try openList(over: t)
            app.journeys.end()
            if closes { store.closeList() } else { app.page = .now }
            store.plan(to: t.cafe("a"))
            XCTAssertEqual([app.from?.id, app.to?.id], [nil, "a"])
            XCTAssertTrue(app.journeys.query.isNow)
            XCTAssertNil(app.journeys.via)
        }
    }

    /// Home from the app's icon, a shared place, the last way home: from here and now, though a list is open over a trip.
    func testFromHereIsNoDestinationOfTheTripUnderAList() throws {
        let t = Over()
        for hasEnded in [false, true] {
            try openList(over: t)
            if hasEnded { app.journeys.end() }
            store.planFromHere(to: t.cafe("home"))
            XCTAssertEqual([app.from?.id, app.to?.id], [nil, "home"])
            XCTAssertTrue(app.journeys.query.isNow)
            XCTAssertNil(app.journeys.via)
        }
    }

    /// A slow network: what stands at the trip's start and at its stop is known once the list is over it.
    func testTheTripUnderAListGetsItsNamesToo() throws {
        let start = SearchStore.pin(LatLon(lat: 46.7548, lon: 7.6296)), stop = SearchStore.pin(LatLon(
            lat: 46.874,
            lon: 7.561
        ))
        var t = Over()
        (t.start, t.via) = (start.appPlace, JourneyVia(place: JourneyEnd(stop.appPlace), stayS: 600))
        try openList(over: t)
        store.rename(start, title: "Seestrasse 1")
        store.rename(stop, title: "Dorfplatz 2")
        store.plan(to: t.cafe("a"))
        XCTAssertEqual([app.from?.name, app.to?.name], ["Seestrasse 1", "a"])
        XCTAssertEqual(app.journeys.via?.place.title, "Dorfplatz 2")
        XCTAssertEqual(app.journeys.via?.stayS, 600)
    }

    /// The list was left open overnight: nobody wants to leave at eight yesterday.
    func testATimeThatIsOverIsNowForAPlaceOfTheList() throws {
        var t = Over()
        t.at = .picked(arriveBy: false, AppClock.now.addingTimeInterval(-3600))
        try openList(over: t)
        app.journeys.end()
        store.plan(to: t.cafe("a"))
        XCTAssertEqual([app.from?.id, app.to?.id], ["thun", "a"])
        XCTAssertTrue(app.journeys.query.isNow)
        XCTAssertEqual(app.journeys.via, t.via)
    }

    func testAPlaceOfTheListLeavesTheListUnderIt() {
        _ = showList()
        app.page = .map
        app.open(.departures(AppPlace.currentLocation(spot)))
        XCTAssertNotNil(store.list)
    }

    // MARK: A tab chosen once more

    /// (that the trip ends then, or goes on where it is followed or open elsewhere: ShellHostTests, PagePathsTests)
    func testTheTabClosesTheTripsPage() {
        for page in [AppPage.now, .map] {
            app.page = page
            app.to = .currentLocation(spot)
            app.open(.journeys)
            app.show(page)
            XCTAssertTrue(app.path.isEmpty)
            XCTAssertNotNil(app.to, "the page is not emptied on its way out: JourneyLinks ends the trip after it")
        }
    }

    // MARK: The pins

    func testTheListsPinsLeaveTheMapToATrip() {
        let all = showList()
        app.page = .map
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

    func testAPinStarredBeforeItsNameCameStaysSaved() async {
        panMap()
        let gate = Gate()
        let answer = #"{"features":[{"geometry":{"coordinates":[7.4386,46.9512]},"properties":{"name":"Grosse Schanze","osm_key":"leisure","osm_value":"park"}}]}"#
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(
                                engine: engine,
                                web: SearchWeb { _, _ in await gate.wait(); return Data(answer.utf8) },
                                memory: AnswerMemory(),
                                pictures: WikidataMemory()
                            ))
        s.attach(app)
        XCTAssertNotNil(s.dropPin(at: spot))
        guard case .place(let pin) = app.path.last else { return XCTFail("no card") }
        s.toggleStar(pin)
        XCTAssertEqual(s.saved.favs.map(\.label), [SearchStore.pinName])
        await gate.open()
        await eventually { s.latest(pin).name != SearchStore.pinName }
        XCTAssertEqual(s.saved.favs.map(\.label), [s.latest(pin).name])
        XCTAssertEqual(s.role(of: s.latest(pin)), .fav)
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

    /// A place on the map without a name has what it is as its title, in every language; so has a card its bay.
    func testAPlaceWithoutANameIsCalledWhatItIs() {
        let before = AppText.shared.table
        defer { AppText.shared.table = before }
        let kind = MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet")
        func name(_ own: String?) -> String {
            MapPlace(
                tile: "t",
                index: 0,
                row: PlaceRow(lon: 7.44, lat: 46.95, cat: 0, name: own, details: nil),
                category: kind
            ).appPlace(sources: []).name
        }
        for (code, words, quay) in [
            ("de", "Öffentliches WC", "Kante T"),
            ("fr", "Toilettes publiques", "Quai T"),
            ("it", "WC pubblico", "Corsia T")
        ] {
            let language = AppLanguage.of(code)!
            AppText.shared.table = .init(language: language, bundle: LanguageFiles.standard.bundle(language))
            XCTAssertEqual(name(nil), words)
            XCTAssertEqual(name("Bahnhof WC"), "Bahnhof WC")
            XCTAssertEqual(NowOption.Quay(kind: .bay, label: "T").title, quay, "on the cards of Now")
        }
    }

    func testTheFactsOfAPlaceOnTheMapInOneLine() {
        XCTAssertEqual(
            SearchWords.facts(["Fee CHF 1.00", "Wheelchair toilet", "Eurokey"]),
            "Fee CHF 1.00\u{A0}· Wheelchair toilet\u{A0}· Eurokey"
        )
        XCTAssertEqual(SearchWords.facts(["Fee"]), "Fee")
    }
}
