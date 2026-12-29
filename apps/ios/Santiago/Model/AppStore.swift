import Foundation
#if canImport(Observation)
    import Observation
#endif

/// Top-level navigation tabs in the app sheet.
nonisolated enum AppTab: String, CaseIterable, Hashable, Sendable, Identifiable {
    case plan
    case departures
    case saved
    case settings

    var id: String { rawValue }

    var i18nKey: String {
        switch self {
        case .plan: return "Journeys"
        case .departures: return "Departures"
        case .saved: return "Saved"
        case .settings: return "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .plan: return "arrow.triangle.turn.up.right.diamond.fill"
        case .departures: return "clock.badge.checkmark"
        case .saved: return "bookmark.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Which search field is currently being edited in the search modal.
nonisolated enum SearchFieldTarget: Equatable, Sendable {
    case origin
    case destination
    case via(Int)
    case boardStation
}

/// Main-actor application state coordinating Kante RPCs, local storage, live refresh, and deep links.
#if canImport(Observation)
    @Observable
#endif
@MainActor
final class AppStore {
    private let api: KanteAPI
    private let storage: AppStorage
    private let colors: LineColors
    private let now: @Sendable () -> Date

    var settings: UserSettings
    var i18n: I18n
    var serverMeta: ServerMetaSummary?
    var isLoadingMeta = false

    var activeTab: AppTab = .plan
    var isSearchPresented = false
    var isJourneyDetailPresented = false
    var activeSearchField: SearchFieldTarget = .destination
    var userLocation: GeoPoint?
    var mapFocusBounds: GeoBounds?
    var mapFocusToken: Int = 0
    var statusToast: String?

    var searchQuery: String = ""
    var searchResults: [AppPlace] = []
    var isSearching = false
    var searchError: String?

    var origin: AppPlace?
    var destination: AppPlace?
    var filter: PlanFilter
    var journeys: [JourneySummary] = []
    var walkOnlyJourney: JourneySummary?
    var selectedJourneyID: String?
    var earlierCursor: String?
    var laterCursor: String?
    var isPlanning = false
    var isRefreshingJourney = false
    var planError: String?
    var lastPlanRealtime = false

    var boardStation: AppPlace?
    var departures: [DepartureItem] = []
    var boardRealtime = false
    var isLoadingBoard = false
    var boardError: String?

    var activeTrip: TripDetail?
    var isLoadingTrip = false
    var tripError: String?

    var vehicles: [LiveVehicle] = []
    var isLoadingVehicles = false

    var savedPlaces: [AppPlace]
    var savedJourneys: [SavedJourney]
    var recentPlaces: [AppPlace]

    private var refreshLoopTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var planGeneration = 0
    private var searchGeneration = 0

    init(
        api: KanteAPI = KanteClient.shared,
        storage: AppStorage = AppStorage(),
        i18n: I18n = I18n(),
        colors: LineColors = .empty,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.storage = storage
        self.colors = colors
        self.now = now

        let loadedSettings = storage.loadSettings()
        self.settings = loadedSettings
        var localized = i18n
        localized.language = loadedSettings.language
        self.i18n = localized

        var initialFilter = PlanFilter()
        initialFilter.walkSpeed = loadedSettings.walkSpeed
        initialFilter.stepFree = loadedSettings.stepFree
        initialFilter.avoidStairs = loadedSettings.avoidStairs
        self.filter = initialFilter

        self.savedPlaces = storage.loadSavedPlaces()
        self.savedJourneys = storage.loadSavedJourneys()
        self.recentPlaces = storage.loadRecentPlaces()
    }

    var selectedJourney: JourneySummary? {
        guard let selectedJourneyID else { return journeys.first }
        if let match = journeys.first(where: { $0.id == selectedJourneyID }) {
            return match
        }
        if walkOnlyJourney?.id == selectedJourneyID {
            return walkOnlyJourney
        }
        return journeys.first
    }

    var currentDate: Date {
        now()
    }

    // MARK: - Translation Helper

    func t(_ key: String, _ args: String...) -> String {
        i18n.t(key, args: args)
    }

    // MARK: - Bootstrap & Server Meta

    func loadMeta() async {
        guard !isLoadingMeta else { return }
        isLoadingMeta = true
        defer { isLoadingMeta = false }
        do {
            let meta = try await api.getMeta()
            serverMeta = ServerMetaSummary(proto: meta)
        } catch {
            // Non-fatal: server meta is informational in Settings.
        }
    }

    // MARK: - Search

    func openSearch(for target: SearchFieldTarget) {
        activeSearchField = target
        searchQuery = ""
        searchResults = []
        searchError = nil
        isSearchPresented = true
    }

    func updateSearchQuery(_ query: String) {
        searchQuery = query
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            searchError = nil
            isSearching = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            await runSearch(query: trimmed)
        }
    }

    func runSearch(query: String? = nil) async {
        let trimmed = (query ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchGeneration &+= 1
            isSearching = false
            searchResults = []
            searchError = nil
            return
        }
        searchGeneration &+= 1
        let gen = searchGeneration
        isSearching = true
        searchError = nil
        defer { if gen == searchGeneration { isSearching = false } }

        var request = Kante_V1_SearchRequest()
        request.q = trimmed
        request.limit = 15
        if let loc = userLocation, loc.isValid { request.near = loc.kanteCoord }

        do {
            let response = try await api.search(request)
            guard gen == searchGeneration else { return }
            searchResults = response.results.map(AppPlace.init(proto:))
        } catch let error as KanteError where error == .cancelled {
            return
        } catch {
            if gen == searchGeneration { searchError = t("The search does not answer right now.") }
        }
    }

    func selectPlace(_ place: AppPlace, for target: SearchFieldTarget? = nil) async {
        let field = target ?? activeSearchField
        recentPlaces = storage.recordRecentPlace(place)
        isSearchPresented = false
        searchQuery = ""
        searchResults = []

        switch field {
        case .origin:
            origin = place
            filter.wantedRides = []
            if destination != nil {
                activeTab = .plan
                await plan()
            } else {
                focusMap(around: [place.point])
            }
        case .destination:
            destination = place
            filter.wantedRides = []
            if origin == nil, let userLocation {
                origin = AppPlace.coordinate(userLocation, name: t("Your location"))
            }
            activeTab = .plan
            if origin != nil {
                await plan()
            } else {
                focusMap(around: [place.point])
            }
        case .via(let index):
            if index < filter.viaPlaces.count {
                filter.viaPlaces[index] = place
            } else {
                filter.viaPlaces.append(place)
            }
            filter.wantedRides = []
            if origin != nil, destination != nil {
                await plan()
            }
        case .boardStation:
            activeTab = .departures
            await loadDepartures(for: place)
        }
    }

    func useCurrentLocation(for target: SearchFieldTarget) async {
        guard let loc = userLocation, loc.isValid else { return }
        let place = await reversePlace(at: loc) ?? AppPlace.coordinate(loc, name: t("Your location"))
        await selectPlace(place, for: target)
    }

    func reversePlace(at point: GeoPoint) async -> AppPlace? {
        var request = Kante_V1_ReverseRequest()
        request.pos = point.kanteCoord
        guard let proto = try? await api.reverse(request) else { return nil }
        return AppPlace(proto: proto)
    }

    func swapOriginAndDestination() async {
        let previousOrigin = origin
        origin = destination
        destination = previousOrigin
        filter.wantedRides = []
        if origin != nil, destination != nil {
            await plan()
        }
    }

    func removeVia(at index: Int) async {
        guard filter.viaPlaces.indices.contains(index) else { return }
        filter.viaPlaces.remove(at: index)
        filter.wantedRides = []
        if origin != nil, destination != nil {
            await plan()
        }
    }

    func clearRoute() {
        planGeneration &+= 1
        isPlanning = false
        origin = nil
        destination = nil
        filter.viaPlaces = []
        filter.wantedRides = []
        journeys = []
        walkOnlyJourney = nil
        selectedJourneyID = nil
        earlierCursor = nil
        laterCursor = nil
        planError = nil
        isJourneyDetailPresented = false
    }

    func setTimeMode(useCurrentTime: Bool, arriveBy: Bool) async {
        if !useCurrentTime, filter.useCurrentTime { filter.time = now() }
        filter.useCurrentTime = useCurrentTime
        filter.arriveBy = arriveBy
        filter.wantedRides = []
        if useCurrentTime || (origin != nil && destination != nil) { await plan() }
    }

    func setFilterTime(_ date: Date) async {
        filter.useCurrentTime = false
        filter.time = date
        filter.wantedRides = []
        await plan()
    }

    func toggleAllowedMode(_ mode: TransitMode) async {
        if filter.allowedModes.contains(mode), filter.allowedModes.count > 1 {
            filter.allowedModes.remove(mode)
        } else {
            filter.allowedModes.insert(mode)
        }
        filter.wantedRides = []
        await plan()
    }

    func setStepFree(_ enabled: Bool) async {
        filter.stepFree = enabled
        filter.wantedRides = []
        await plan()
    }

    /// Computes a direct walking route between two places via `PlanWalk`.
    func planDirectWalk(from: AppPlace, to: AppPlace) async -> WalkLegSummary? {
        var request = Kante_V1_WalkRequest()
        request.from = from.toPlaceRef(exact: from.kind == .coordinate)
        request.to = to.toPlaceRef(exact: to.kind == .coordinate)
        request.options = filter.toPlanOptions()
        request.time = filter.effectiveTimestamp ?? SwissTime.kanteSeconds(from: now())

        do {
            let walk = try await api.planWalk(request)
            guard walk.durationS > 0 || walk.distanceM > 0 else { return nil }
            return WalkLegSummary(index: 0, proto: walk)
        } catch {
            return nil
        }
    }

    func inspectMapTap(at point: GeoPoint) async -> AppPlace {
        if let reversed = await reversePlace(at: point) {
            return reversed
        }
        return AppPlace.coordinate(point)
    }

    // MARK: - Planning

    enum PageDirection { case earlier, later }

    func plan(page: String? = nil, append: Bool = false, direction: PageDirection? = nil) async {
        guard let origin, let destination else { return }
        planGeneration &+= 1
        let generation = planGeneration
        isPlanning = true
        planError = nil
        defer {
            if generation == planGeneration {
                isPlanning = false
            }
        }

        var request = Kante_V1_PlanRequest()
        request.from = origin.toPlaceRef(exact: origin.kind == .coordinate)
        request.to = destination.toPlaceRef(exact: destination.kind == .coordinate)
        request.arriveBy = filter.arriveBy
        request.options = filter.toPlanOptions()
        if let timestamp = filter.effectiveTimestamp {
            request.time = timestamp
        } else {
            request.time = SwissTime.kanteSeconds(from: now())
        }
        if let page, !page.isEmpty {
            request.page = page
        }
        if !filter.viaPlaces.isEmpty {
            request.via = filter.viaPlaces.map { place in
                var via = Kante_V1_Via()
                via.place = place.toPlaceRef()
                if let stationID = place.stationID {
                    via.station = stationID
                }
                return via
            }
        }
        if page == nil, !filter.wantedRides.isEmpty {
            var choose = Kante_V1_Choose()
            let payload = SharedTripPayload(
                from: origin,
                to: destination,
                via: filter.viaPlaces,
                at: filter.effectiveTimestamp,
                arriveBy: filter.arriveBy,
                wantedRides: filter.wantedRides
            )
            if let wanted = payload.kanteWanted {
                choose.wanted = wanted
                request.choose = choose
            }
        }

        do {
            let response = try await api.plan(request)
            guard generation == planGeneration else { return }
            let resolvedFrom = response.hasFrom ? AppPlace(proto: response.from) : origin
            let resolvedTo = response.hasTo ? AppPlace(proto: response.to) : destination
            let mapped = response.journeys.map {
                JourneySummary(proto: $0, from: resolvedFrom, to: resolvedTo, colors: colors)
            }
            if append {
                var existing = journeys
                let known = Set(existing.map(\.id))
                for item in mapped where !known.contains(item.id) {
                    existing.append(item)
                }
                existing.sort { $0.dep < $1.dep }
                journeys = existing
            } else {
                journeys = mapped
            }

            if response.hasWalkOnly, response.walkOnly.durationS > 0 {
                walkOnlyJourney = JourneySummary(
                    proto: response.walkOnly,
                    from: resolvedFrom,
                    to: resolvedTo,
                    colors: colors
                )
            } else if !append {
                walkOnlyJourney = nil
            }

            if !append || direction == .earlier {
                earlierCursor = response.hasEarlier && !response.earlier.isEmpty ? response.earlier : nil
            }
            if !append || direction == .later {
                laterCursor = response.hasLater && !response.later.isEmpty ? response.later : nil
            }
            lastPlanRealtime = response.realtime

            if !append {
                if response.hasChoice, response.choice.hasBest,
                   let match = journeys.first(where: { $0.id == response.choice.best })
                {
                    selectedJourneyID = match.id
                } else {
                    selectedJourneyID = journeys.first?.id ?? walkOnlyJourney?.id
                }
            }

            if let selected = selectedJourney {
                focusMap(around: selected.allPoints)
            } else if journeys.isEmpty, walkOnlyJourney == nil {
                planError = t("No public transport connection found for this trip.")
            }
        } catch let error as KanteError where error == .cancelled {
            return
        } catch let error as KanteError where error.isOutsideTimetable {
            guard generation == planGeneration else { return }
            planError = t("There is no timetable for that day yet.")
        } catch {
            guard generation == planGeneration else { return }
            planError = t("Journeys unavailable right now.")
        }
    }

    func loadEarlier() async {
        guard let cursor = earlierCursor else { return }
        await plan(page: cursor, append: true, direction: .earlier)
    }

    func loadLater() async {
        guard let cursor = laterCursor else { return }
        await plan(page: cursor, append: true, direction: .later)
    }

    func selectJourney(_ journey: JourneySummary, openDetail: Bool = false) {
        selectedJourneyID = journey.id
        focusMap(around: journey.allPoints)
        if openDetail {
            isJourneyDetailPresented = true
        }
    }

    func refreshSelectedJourney(announceUnchanged: Bool = true) async {
        guard let current = selectedJourney, !current.rideLegs.isEmpty else { return }
        isRefreshingJourney = true
        defer { isRefreshingJourney = false }

        var request = Kante_V1_RefreshRequest()
        request.journeys = [current.toHeldJourney()]
        request.t = SwissTime.kanteSeconds(from: now())

        do {
            let response = try await api.refresh(request)
            guard response.realtime else { return }
            let updated = current.applying(
                refreshTrips: response.trips,
                newSaid: response.said.first,
                refreshedAt: request.t
            )
            if let index = journeys.firstIndex(where: { $0.id == current.id }) {
                journeys[index] = updated
            }
            if announceUnchanged || updated != current {
                statusToast = t("Route updated")
            }
        } catch {
            // Keep existing journey times intact when refresh fails.
        }
    }

    func shareURL(for journey: JourneySummary) -> URL? {
        guard let from = journey.fromPlace ?? origin,
              let to = journey.toPlace ?? destination
        else {
            return nil
        }
        let payload = SharedTripPayload(
            journey: journey,
            from: from,
            to: to,
            via: filter.viaPlaces,
            arriveBy: filter.arriveBy
        )
        return try? ShareLinkCodec.encodeURL(payload)
    }

    func loadDepartures(for place: AppPlace, focus: Bool = true) async {
        if boardStation?.id != place.id { departures = [] }
        boardStation = place
        isLoadingBoard = true
        boardError = nil
        defer { isLoadingBoard = false }

        var stationID = place.stationID
        if stationID == nil {
            var searchReq = Kante_V1_SearchRequest()
            searchReq.q = place.name
            searchReq.near = place.point.kanteCoord
            searchReq.limit = 5
            if let results = try? await api.search(searchReq).results,
               let nearest = results.first(where: { $0.kind == .station || $0.id.hasPrefix("st:") })
            {
                let resolved = AppPlace(proto: nearest)
                boardStation = resolved
                stationID = resolved.stationID
            }
        }
        guard let stationID else {
            departures = []
            boardError = t("Departures unavailable")
            return
        }

        var request = Kante_V1_DeparturesRequest()
        request.station = stationID
        request.time = SwissTime.kanteSeconds(from: now())
        request.limit = 30

        do {
            let response = try await api.departures(request)
            if response.hasStation { boardStation = AppPlace(proto: response.station) }
            let quayMap = Dictionary(
                response.quays.map { ($0.id, QuayInfo(proto: $0)) },
                uniquingKeysWith: { _, latest in latest }
            )
            departures = response.departures.map { DepartureItem(proto: $0, quays: quayMap, colors: colors) }
            boardRealtime = response.realtime
            if focus, let station = boardStation { focusMap(around: [station.point]) }
        } catch let error as KanteError where error == .cancelled {
            return
        } catch {
            boardError = t("Departures unavailable")
        }
    }

    func loadNearbyDepartures(near point: GeoPoint? = nil) async {
        let target = point ?? userLocation ?? .bern
        isLoadingBoard = true
        boardError = nil

        let reversed = await reversePlace(at: target)
        if let reversed, reversed.isStation {
            isLoadingBoard = false
            await loadDepartures(for: reversed)
            return
        }
        let detailTail = reversed?.detail?.split(separator: "·").last
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let locality = detailTail.replacingOccurrences(of: #"^\d{4,5}\s+"#, with: "", options: .regularExpression)
        let query = locality.isEmpty ? (reversed?.name ?? "") : locality

        var request = Kante_V1_SearchRequest()
        request.q = query
        request.near = target.kanteCoord
        request.radiusM = 2000
        request.limit = 10

        if let results = try? await api.search(request).results {
            let stations = results.filter { $0.kind == .station || $0.id.hasPrefix("st:") }
            if let closest = stations.min(by: { ($0.hasDistM ? $0.distM : .max) < ($1.hasDistM ? $1.distM : .max) }) {
                isLoadingBoard = false
                await loadDepartures(for: AppPlace(proto: closest))
                return
            }
        }
        isLoadingBoard = false
        boardError = t("No stops nearby. Move the map or search for a stop.")
    }

    func openTrip(tripID: String, serviceDate: String) async {
        isLoadingTrip = true
        tripError = nil
        defer { isLoadingTrip = false }

        var request = Kante_V1_TripRequest()
        request.id = tripID
        request.date = serviceDate
        request.t = SwissTime.kanteSeconds(from: now())

        do {
            let proto = try await api.getTrip(request)
            let trip = TripDetail(proto: proto, colors: colors)
            activeTrip = trip
            focusMap(around: trip.path)
        } catch let error as KanteError where error == .cancelled {
            return
        } catch {
            tripError = t("Departures unavailable")
        }
    }

    func closeTrip() {
        activeTrip = nil
        tripError = nil
    }

    // MARK: - Live Vehicles

    func loadVehicles(in bounds: GeoBounds) async {
        guard settings.showLiveVehicles else {
            vehicles = []
            return
        }
        // Avoid querying the entire country at low zoom.
        guard bounds.latSpan <= 0.6, bounds.lonSpan <= 0.9 else {
            vehicles = []
            return
        }
        isLoadingVehicles = true
        defer { isLoadingVehicles = false }

        var request = Kante_V1_VehiclesRequest()
        request.bbox = bounds.kanteBBox
        request.t = SwissTime.kanteSeconds(from: now())

        do {
            let response = try await api.vehicles(request)
            vehicles = response.vehicles.compactMap { LiveVehicle(proto: $0, colors: colors) }
        } catch {
            // Keep last known positions on transient vehicle poll error.
        }
    }

    // MARK: - Polling Lifecycle

    func startLivePolling(intervalSeconds: TimeInterval = 30) {
        stopLivePolling()
        let nanos = UInt64(max(1.0, intervalSeconds) * 1_000_000_000)
        refreshLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled, let self else { break }
                if self.activeTab == .plan, self.selectedJourney != nil {
                    await self.refreshSelectedJourney(announceUnchanged: false)
                } else if self.activeTab == .departures, let station = self.boardStation {
                    await self.loadDepartures(for: station, focus: false)
                }
            }
        }
    }

    func stopLivePolling() {
        refreshLoopTask?.cancel()
        refreshLoopTask = nil
    }

    // MARK: - Saved Places, Journeys & Settings

    func isPlaceSaved(_ place: AppPlace) -> Bool {
        savedPlaces.contains { $0.id == place.id }
    }

    func toggleSavedPlace(_ place: AppPlace) {
        savedPlaces = storage.toggleSavedPlace(place)
    }

    func isJourneySaved(_ journey: JourneySummary) -> Bool {
        guard let from = journey.fromPlace ?? origin,
              let to = journey.toPlace ?? destination
        else { return false }
        let candidate = SavedJourney(journey: journey, from: from, to: to, via: filter.viaPlaces)
        return savedJourneys.contains { $0.id == candidate.id }
    }

    func toggleSavedJourney(_ journey: JourneySummary) {
        guard let from = journey.fromPlace ?? origin,
              let to = journey.toPlace ?? destination
        else { return }
        let item = SavedJourney(journey: journey, from: from, to: to, via: filter.viaPlaces, savedAt: now())
        if savedJourneys.contains(where: { $0.id == item.id }) {
            savedJourneys = storage.removeSavedJourney(id: item.id)
        } else {
            savedJourneys = storage.addSavedJourney(item)
        }
    }

    func removeSavedJourney(id: String) {
        savedJourneys = storage.removeSavedJourney(id: id)
    }

    func openSavedJourney(_ saved: SavedJourney) async {
        origin = saved.from
        destination = saved.to
        filter.viaPlaces = saved.via
        filter.useCurrentTime = false
        filter.time = SwissTime.date(kanteSeconds: saved.dep)
        filter.arriveBy = false
        filter.wantedRides = saved.wantedRides
        activeTab = .plan
        await plan()
    }

    func clearRecentPlaces() {
        storage.clearRecentPlaces()
        recentPlaces = []
    }

    func updateSettings(_ update: (inout UserSettings) -> Void) {
        let prev = settings
        update(&settings)
        storage.saveSettings(settings)
        i18n.language = settings.language
        filter.walkSpeed = settings.walkSpeed
        filter.stepFree = settings.stepFree
        filter.avoidStairs = settings.avoidStairs
        if prev.walkSpeed != settings.walkSpeed || prev.stepFree != settings.stepFree || prev.avoidStairs != settings
            .avoidStairs
        {
            filter.wantedRides = []
        }
        if !settings.showLiveVehicles { vehicles = [] }
    }

    // MARK: - Deep Links

    @discardableResult
    func handleIncomingURL(_ url: URL) async -> Bool {
        do {
            let payload = try ShareLinkCodec.decode(url: url)
            origin = payload.from
            destination = payload.to
            filter.viaPlaces = payload.via
            filter.arriveBy = payload.arriveBy
            filter.wantedRides = payload.wantedRides
            if let at = payload.at {
                filter.useCurrentTime = false
                filter.time = SwissTime.date(kanteSeconds: at)
            } else {
                filter.useCurrentTime = true
            }
            activeTab = .plan
            await plan()
            return true
        } catch {
            planError = t("This shared journey could not be read.")
            return false
        }
    }

    // MARK: - Map Focus

    func focusMap(around points: [GeoPoint]) {
        guard let bounds = GeoBounds.enclosing(points) else { return }
        mapFocusBounds = bounds
        mapFocusToken &+= 1
    }
}
