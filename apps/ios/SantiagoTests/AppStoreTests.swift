// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

private nonisolated final class StubKanteAPI: KanteAPI, @unchecked Sendable {
    var metaResponse = Kante_V1_Meta()
    var searchResults: [Kante_V1_Place] = []
    var reverseResponse = Kante_V1_Place()
    var planHandler: (@Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse)?
    var walkResponse = Kante_V1_Walk()
    var departuresResponse = Kante_V1_DeparturesResponse()
    var tripResponse = Kante_V1_Trip()
    var refreshResponse = Kante_V1_RefreshResponse()
    var vehiclesResponse = Kante_V1_VehiclesResponse()

    private let lock = NSLock()
    private var _planRequests: [Kante_V1_PlanRequest] = []
    private var _departuresRequests: [Kante_V1_DeparturesRequest] = []
    private var _refreshRequests: [Kante_V1_RefreshRequest] = []
    private var _vehiclesRequests: [Kante_V1_VehiclesRequest] = []

    var planRequests: [Kante_V1_PlanRequest] { lock.withLock { _planRequests } }
    var departuresRequests: [Kante_V1_DeparturesRequest] { lock.withLock { _departuresRequests } }
    var refreshRequests: [Kante_V1_RefreshRequest] { lock.withLock { _refreshRequests } }
    var vehiclesRequests: [Kante_V1_VehiclesRequest] { lock.withLock { _vehiclesRequests } }

    func getMeta() async throws -> Kante_V1_Meta {
        metaResponse
    }

    func search(_ request: Kante_V1_SearchRequest) async throws -> Kante_V1_SearchResponse {
        var res = Kante_V1_SearchResponse()
        res.results = searchResults
        return res
    }

    func reverse(_ request: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
        reverseResponse
    }

    func plan(_ request: Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse {
        lock.withLock { _planRequests.append(request) }
        if let planHandler {
            return try planHandler(request)
        }
        return Kante_V1_PlanResponse()
    }

    func planWalk(_ request: Kante_V1_WalkRequest) async throws -> Kante_V1_Walk {
        walkResponse
    }

    func departures(_ request: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse {
        lock.withLock { _departuresRequests.append(request) }
        return departuresResponse
    }

    func getTrip(_ request: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        tripResponse
    }

    func refresh(_ request: Kante_V1_RefreshRequest) async throws -> Kante_V1_RefreshResponse {
        lock.withLock { _refreshRequests.append(request) }
        return refreshResponse
    }

    func vehicles(_ request: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse {
        lock.withLock { _vehiclesRequests.append(request) }
        return vehiclesResponse
    }
}

nonisolated final class AppStoreTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_767_000_000)

    private func makePlace(id: String, name: String, point: GeoPoint) -> Kante_V1_Place {
        var place = Kante_V1_Place()
        place.id = id
        place.kind = .station
        place.name = name
        place.pos = point.kanteCoord
        place.modes = [.rail]
        return place
    }

    private func makeJourney(
        id: String,
        dep: UInt32,
        arr: UInt32,
        tripID: String = "trip-ic8"
    ) -> Kante_V1_Journey {
        var fromQuay = Kante_V1_Quay()
        fromQuay.id = "q:bern:7"
        fromQuay.stationID = "st:8507000"
        fromQuay.stationName = "Bern"
        fromQuay.label = "7"
        fromQuay.noun = .track
        fromQuay.pos = GeoPoint.bern.kanteCoord

        var toQuay = Kante_V1_Quay()
        toQuay.id = "q:zh:31"
        toQuay.stationID = "st:8503000"
        toQuay.stationName = "Zürich HB"
        toQuay.label = "31"
        toQuay.noun = .track
        toQuay.pos = GeoPoint.zurich.kanteCoord

        var fromCall = Kante_V1_StopCall()
        fromCall.seq = 1
        fromCall.quay = fromQuay
        fromCall.dep = dep
        fromCall.aimedDep = dep

        var toCall = Kante_V1_StopCall()
        toCall.seq = 2
        toCall.quay = toQuay
        toCall.arr = arr
        toCall.aimedArr = arr

        var ride = Kante_V1_RideLeg()
        ride.line.name = "IC8"
        ride.line.mode = .rail
        ride.line.operator = "Schweizerische Bundesbahnen SBB"
        ride.headsign = "Romanshorn"
        ride.tripID = tripID
        ride.serviceDate = "2026-12-29"
        ride.from = fromCall
        ride.to = toCall
        ride.live = .predicted

        var leg = Kante_V1_Leg()
        leg.ride = ride

        var journey = Kante_V1_Journey()
        journey.id = id
        journey.dep = dep
        journey.arr = arr
        journey.durationS = Int32(arr - dep)
        journey.transfers = 0
        journey.legs = [leg]
        return journey
    }

    @MainActor
    func testSearchSelectPlanEarlierLaterAndRefreshFlow() async {
        let api = StubKanteAPI()
        let bernProto = makePlace(id: "st:8507000", name: "Bern", point: .bern)
        let zurichProto = makePlace(id: "st:8503000", name: "Zürich HB", point: .zurich)
        api.searchResults = [bernProto, zurichProto]

        let initialJourney = makeJourney(id: "j1", dep: 1_767_000_600, arr: 1_767_004_000)
        let laterJourney = makeJourney(id: "j2", dep: 1_767_002_400, arr: 1_767_005_800, tripID: "trip-ic8-later")

        api.planHandler = { req in
            var response = Kante_V1_PlanResponse()
            response.from = bernProto
            response.to = zurichProto
            response.realtime = true
            if req.hasPage, req.page == "cursor-later" {
                response.journeys = [laterJourney]
            } else {
                response.journeys = [initialJourney]
                response.earlier = "cursor-earlier"
                response.later = "cursor-later"
            }
            return response
        }

        // Refresh adds +180s delay on departure and arrival.
        var refreshedTrip = Kante_V1_Trip()
        refreshedTrip.tripID = "trip-ic8"
        refreshedTrip.serviceDate = "2026-12-29"
        refreshedTrip.live = .observed
        var call1 = initialJourney.legs[0].ride.from
        call1.dep = 1_767_000_780
        var call2 = initialJourney.legs[0].ride.to
        call2.arr = 1_767_004_180
        refreshedTrip.calls = [call1, call2]

        var said = Kante_V1_JourneySaid()
        said.leave = 1_767_000_780
        said.arrive = 1_767_004_180
        said.lateMin = 3

        api.refreshResponse.trips = [refreshedTrip]
        api.refreshResponse.said = [said]
        api.refreshResponse.realtime = true

        let store = AppStore(
            api: api,
            storage: AppStorage(store: InMemoryKeyValueStore()),
            i18n: I18n(language: .en),
            now: { [fixedNow] in fixedNow }
        )

        await store.runSearch(query: "Bern")
        let results = store.searchResults
        XCTAssertEqual(results.count, 2)

        await store.selectPlace(results[0], for: .origin)
        await store.selectPlace(results[1], for: .destination)

        XCTAssertEqual(store.journeys.count, 1)
        XCTAssertEqual(store.selectedJourney?.id, "j1")
        XCTAssertEqual(store.recentPlaces.count, 2)

        await store.loadLater()
        XCTAssertEqual(store.journeys.map(\.id), ["j1", "j2"])

        await store.refreshSelectedJourney()
        XCTAssertEqual(api.refreshRequests.count, 1)
        XCTAssertEqual(store.selectedJourney?.dep, 1_767_000_780)
        XCTAssertEqual(store.selectedJourney?.firstDelayMinutes, 3)

        // Second refresh must preserve original planned dep/arr AND forward last_dep/last_arr/last_at.
        await store.refreshSelectedJourney()
        XCTAssertEqual(api.refreshRequests.count, 2)
        if case .ride(let heldRide)? = api.refreshRequests[1].journeys.first?.legs.first?.kind {
            XCTAssertEqual(heldRide.dep, 1_767_000_600)
            XCTAssertEqual(heldRide.arr, 1_767_004_000)
            XCTAssertEqual(heldRide.lastDep, 1_767_000_780)
            XCTAssertEqual(heldRide.lastArr, 1_767_004_180)
            XCTAssertEqual(heldRide.lastAt, 1_767_000_000)
        } else {
            XCTFail("Expected held ride on second refresh")
        }

        // Share URL round-trip from selected journey.
        let shareURL = store.shareURL(for: store.selectedJourney!)
        XCTAssertNotNil(shareURL)
    }

    @MainActor
    func testChangingTimeClearsSharedWantedRidesAndClearRouteCancelsInFlightPlan() async throws {
        let api = StubKanteAPI()
        let bern = AppPlace(id: "st:8507000", kind: .station, name: "Bern", point: .bern)
        let zurich = AppPlace(id: "st:8503000", kind: .station, name: "Zürich HB", point: .zurich)
        let j1 = makeJourney(id: "j-wanted", dep: 1_767_000_600, arr: 1_767_004_000)

        api.planHandler = { _ in
            var res = Kante_V1_PlanResponse()
            res.journeys = [j1]
            return res
        }

        let store = AppStore(
            api: api,
            storage: AppStorage(store: InMemoryKeyValueStore()),
            i18n: I18n(language: .en),
            now: { [fixedNow] in fixedNow }
        )

        let payload = SharedTripPayload(
            from: bern,
            to: zurich,
            at: 1_767_000_600,
            arriveBy: false,
            wantedRides: ["IC8|st:8507000|1767000600|st:8503000"]
        )
        let handled = await store.handleIncomingURL(try ShareLinkCodec.encodeURL(payload))
        XCTAssertTrue(handled)
        XCTAssertTrue(api.planRequests.last?.hasChoose ?? false)

        // Changing time drops stale wantedRides so the engine returns fresh journeys for the new time.
        await store.setFilterTime(Date(timeIntervalSince1970: 1_767_010_000))
        XCTAssertTrue(store.filter.wantedRides.isEmpty)
        XCTAssertFalse(api.planRequests.last?.hasChoose ?? true)

        // Clearing while a plan is in flight invalidates the pending response.
        api.planHandler = { _ in
            Thread.sleep(forTimeInterval: 0.05)
            var res = Kante_V1_PlanResponse()
            res.journeys = [j1]
            return res
        }
        let inFlight = Task { await store.plan() }
        try? await Task.sleep(nanoseconds: 10_000_000)
        store.clearRoute()
        XCTAssertFalse(store.isPlanning)
        await inFlight.value
        XCTAssertTrue(store.journeys.isEmpty)
        XCTAssertNil(store.selectedJourneyID)
    }

    @MainActor
    func testDepartureBoardAndTripInspection() async {
        let api = StubKanteAPI()
        let bernProto = makePlace(id: "st:8507000", name: "Bern", point: .bern)

        var quay = Kante_V1_Quay()
        quay.id = "q:bern:7"
        quay.stationID = "st:8507000"
        quay.stationName = "Bern"
        quay.label = "7"
        quay.noun = .track

        var dep = Kante_V1_Departure()
        dep.line.name = "IC8"
        dep.line.mode = .rail
        dep.headsign = "Zürich HB"
        dep.tripID = "trip-ic8"
        dep.serviceDate = "2026-12-29"
        dep.seq = 1
        dep.dep = 1_767_000_480
        dep.aimedDep = 1_767_000_300
        dep.live = true
        dep.quayID = "q:bern:7"

        api.departuresResponse.station = bernProto
        api.departuresResponse.quays = [quay]
        api.departuresResponse.departures = [dep]
        api.departuresResponse.realtime = true

        api.tripResponse.tripID = "trip-ic8"
        api.tripResponse.serviceDate = "2026-12-29"
        api.tripResponse.line.name = "IC8"
        api.tripResponse.headsign = "Zürich HB"
        var stopCall = Kante_V1_StopCall()
        stopCall.seq = 1
        stopCall.quay = quay
        stopCall.dep = 1_767_000_480
        api.tripResponse.calls = [stopCall]

        let store = AppStore(
            api: api,
            storage: AppStorage(store: InMemoryKeyValueStore()),
            i18n: I18n(language: .en),
            now: { [fixedNow] in fixedNow }
        )

        await store.loadDepartures(for: AppPlace(proto: bernProto))
        XCTAssertEqual(store.departures.count, 1)
        XCTAssertEqual(store.departures.first?.delayMinutes, 3)
        XCTAssertTrue(store.boardRealtime)

        await store.openTrip(tripID: "trip-ic8", serviceDate: "2026-12-29")
        XCTAssertEqual(store.activeTrip?.tripID, "trip-ic8")
        XCTAssertEqual(store.activeTrip?.calls.count, 1)

        store.closeTrip()
        XCTAssertNil(store.activeTrip)
    }

    @MainActor
    func testIncomingDeepLinkPopulatesPlanAndRejectsCorruptLink() async throws {
        let api = StubKanteAPI()
        let bern = AppPlace(id: "st:8507000", kind: .station, name: "Bern", point: .bern)
        let zurich = AppPlace(id: "st:8503000", kind: .station, name: "Zürich HB", point: .zurich)
        let j1 = makeJourney(id: "j-wanted", dep: 1_767_000_600, arr: 1_767_004_000)

        api.planHandler = { _ in
            var res = Kante_V1_PlanResponse()
            res.journeys = [j1]
            return res
        }

        let store = AppStore(
            api: api,
            storage: AppStorage(store: InMemoryKeyValueStore()),
            i18n: I18n(language: .en),
            now: { [fixedNow] in fixedNow }
        )

        let payload = SharedTripPayload(
            from: bern,
            to: zurich,
            at: 1_767_000_600,
            arriveBy: false,
            wantedRides: ["IC8|8507000|1767000600|8503000"]
        )
        let url = try ShareLinkCodec.encodeURL(payload)
        let handled = await store.handleIncomingURL(url)
        XCTAssertTrue(handled)
        XCTAssertEqual(store.origin?.id, bern.id)
        XCTAssertEqual(store.destination?.id, zurich.id)
        XCTAssertEqual(api.planRequests.count, 1)
        XCTAssertEqual(api.planRequests.first?.choose.wanted.rides, "st:8507000|1767000600|st:8503000|IC8")

        let badHandled = await store.handleIncomingURL(URL(string: "santiago://trip?trip=%%%")!)
        XCTAssertFalse(badHandled)
        XCTAssertEqual(store.planError, "This shared journey could not be read.")
    }

    @MainActor
    func testVehiclesRespectZoomBoundsAndSettingsToggle() async {
        let api = StubKanteAPI()
        var vehicle = Kante_V1_Vehicle()
        vehicle.tripID = "v1"
        vehicle.serviceDate = "2026-12-29"
        vehicle.line.name = "9"
        vehicle.line.mode = .tram
        vehicle.point = GeoPoint.bern.kanteCoord
        api.vehiclesResponse.vehicles = [vehicle]

        let store = AppStore(
            api: api,
            storage: AppStorage(store: InMemoryKeyValueStore()),
            i18n: I18n(language: .en),
            now: { [fixedNow] in fixedNow }
        )

        // Too wide (country level) -> skipped without hitting API.
        await store.loadVehicles(in: .switzerland)
        XCTAssertEqual(api.vehiclesRequests.count, 0)
        XCTAssertTrue(store.vehicles.isEmpty)

        // City-level bounds -> loads vehicles.
        let cityBounds = GeoBounds(
            southWest: GeoPoint(lat: 46.92, lon: 7.40),
            northEast: GeoPoint(lat: 46.98, lon: 7.48)
        )
        await store.loadVehicles(in: cityBounds)
        XCTAssertEqual(api.vehiclesRequests.count, 1)
        XCTAssertEqual(store.vehicles.count, 1)

        // Disabling setting clears vehicles and stops polling.
        store.updateSettings { $0.showLiveVehicles = false }
        XCTAssertTrue(store.vehicles.isEmpty)
        await store.loadVehicles(in: cityBounds)
        XCTAssertEqual(api.vehiclesRequests.count, 1)
    }

    @MainActor
    func testSavedPlacesAndJourneysPersistenceThroughStore() async {
        let api = StubKanteAPI()
        let backing = InMemoryKeyValueStore()
        let bern = AppPlace(id: "st:8507000", kind: .station, name: "Bern", point: .bern)
        let zurich = AppPlace(id: "st:8503000", kind: .station, name: "Zürich HB", point: .zurich)
        let j = JourneySummary(
            proto: makeJourney(id: "j-save", dep: 1_767_000_600, arr: 1_767_004_000),
            from: bern,
            to: zurich
        )

        let store = AppStore(api: api, storage: AppStorage(store: backing), i18n: I18n(language: .en))
        store.origin = bern
        store.destination = zurich

        store.toggleSavedPlace(bern)
        XCTAssertTrue(store.isPlaceSaved(bern))

        store.toggleSavedJourney(j)
        XCTAssertTrue(store.isJourneySaved(j))
        XCTAssertEqual(store.savedJourneys.count, 1)

        // Reloading a new store from the same backing storage restores bookmarks.
        let reloaded = AppStore(api: api, storage: AppStorage(store: backing), i18n: I18n(language: .en))
        XCTAssertEqual(reloaded.savedPlaces.map(\.id), [bern.id])
        XCTAssertEqual(reloaded.savedJourneys.count, 1)
    }

    @MainActor
    func testSwapViaClearRouteWalkAndErrorHandling() async {
        let api = StubKanteAPI()
        let bern = AppPlace(id: "st:8507000", kind: .station, name: "Bern", point: .bern)
        let zurich = AppPlace(id: "st:8503000", kind: .station, name: "Zürich HB", point: .zurich)
        let olten = AppPlace(
            id: "st:8500218",
            kind: .station,
            name: "Olten",
            point: GeoPoint(lat: 47.35193, lon: 7.90770)
        )

        api.metaResponse.feedVersion = "2026.12"
        api.metaResponse.validFrom = "2026-12-01"
        api.metaResponse.validTo = "2027-12-11"
        api.metaResponse.realtime.enabled = true
        api.metaResponse.realtime.trips = 420
        api.metaResponse.counts.stations = 29000

        api.walkResponse.durationS = 480
        api.walkResponse.distanceM = 620
        api.walkResponse.stepFree = true

        api.planHandler = { _ in
            throw KanteError.grpc(.outOfRange, "No timetable")
        }

        let store = AppStore(
            api: api,
            storage: AppStorage(store: InMemoryKeyValueStore()),
            i18n: I18n(language: .en),
            now: { [fixedNow] in fixedNow }
        )

        await store.loadMeta()
        XCTAssertEqual(store.serverMeta?.feedVersion, "2026.12")
        XCTAssertEqual(store.serverMeta?.realtimeTrips, 420)
        XCTAssertEqual(store.serverMeta?.stationCount, 29000)

        await store.selectPlace(bern, for: .origin)
        await store.selectPlace(zurich, for: .destination)
        XCTAssertEqual(store.planError, "There is no timetable for that day yet.")

        await store.selectPlace(olten, for: .via(0))
        XCTAssertEqual(store.filter.viaPlaces.map(\.id), [olten.id])

        await store.swapOriginAndDestination()
        XCTAssertEqual(store.origin?.id, zurich.id)
        XCTAssertEqual(store.destination?.id, bern.id)

        await store.removeVia(at: 0)
        XCTAssertTrue(store.filter.viaPlaces.isEmpty)

        let walk = await store.planDirectWalk(from: bern, to: zurich)
        XCTAssertEqual(walk?.distanceMeters, 620)
        XCTAssertEqual(walk?.durationSeconds, 480)

        store.clearRoute()
        XCTAssertNil(store.origin)
        XCTAssertNil(store.destination)
        XCTAssertTrue(store.journeys.isEmpty)
        XCTAssertNil(store.planError)
    }
}
