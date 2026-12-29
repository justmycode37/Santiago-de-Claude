package app.omniroute.santiago.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.omniroute.santiago.api.IncomingLink
import app.omniroute.santiago.api.KanteApi
import app.omniroute.santiago.api.KanteClient
import app.omniroute.santiago.api.KanteException
import app.omniroute.santiago.api.KanteRequests
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.ShareLink
import app.omniroute.santiago.api.SharedTrip
import app.omniroute.santiago.api.SwissFormat
import app.omniroute.santiago.data.AppLanguage
import app.omniroute.santiago.data.AppStorage
import app.omniroute.santiago.data.I18n
import app.omniroute.santiago.data.SavedJourney
import app.omniroute.santiago.data.SavedPlace
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.data.StoredPlace
import app.omniroute.santiago.data.ThemePreference
import app.omniroute.santiago.data.UserSettings
import app.omniroute.santiago.data.WalkSpeed
import app.omniroute.santiago.live.FollowController
import app.omniroute.santiago.live.FollowSnapshot
import java.util.UUID
import kante.v1.Departure
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Meta
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.Trip
import kante.v1.Vehicle
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

enum class SheetMode {
    PLANNER,
    SEARCH,
    JOURNEY_DETAIL,
    BOARD,
    TRIP_STOPS,
    SAVED,
    SETTINGS,
}

enum class SearchTarget {
    FROM,
    TO,
    VIA,
    BOARD,
    SAVE_HOME,
    SAVE_WORK,
    SAVE_FAVORITE,
}

data class SantiagoUiState(
    val sheetMode: SheetMode = SheetMode.PLANNER,
    val from: Place? = null,
    val to: Place? = null,
    val via: List<Place> = emptyList(),
    val timeEpochSec: Long? = null,
    val arriveBy: Boolean = false,
    val showOptions: Boolean = false,
    val searchTarget: SearchTarget = SearchTarget.TO,
    val searchQuery: String = "",
    val searchResults: List<Place> = emptyList(),
    val isSearching: Boolean = false,
    val searchError: String? = null,
    val journeys: List<Journey> = emptyList(),
    val walkOnly: Journey? = null,
    val earlierPage: String? = null,
    val laterPage: String? = null,
    val isPlanning: Boolean = false,
    val planError: String? = null,
    val planRealtime: Boolean = false,
    val selectedJourney: Journey? = null,
    val expandedLegIndices: Set<Int> = emptySet(),
    val isRefreshing: Boolean = false,
    val refreshError: String? = null,
    val boardStation: Place? = null,
    val boardQuays: List<Quay> = emptyList(),
    val boardSelectedQuayId: String? = null,
    val departures: List<Departure> = emptyList(),
    val isBoardLoading: Boolean = false,
    val boardError: String? = null,
    val boardRealtime: Boolean = false,
    val selectedTrip: Trip? = null,
    val isTripLoading: Boolean = false,
    val tripError: String? = null,
    val vehicles: List<Vehicle> = emptyList(),
    val mapTappedPlace: Place? = null,
    val isReversing: Boolean = false,
    val mapCenter: LatLon = SWISS_DEFAULT_CENTER,
    val mapZoom: Double = 8.2,
    val fitRouteNonce: Int = 0,
    val followSnapshot: FollowSnapshot? = null,
    val savedPlaces: List<SavedPlace> = emptyList(),
    val savedJourneys: List<SavedJourney> = emptyList(),
    val searchHistory: List<StoredPlace> = emptyList(),
    val settings: UserSettings = UserSettings(),
    val meta: Meta? = null,
    val isMetaLoading: Boolean = false,
    val metaError: String? = null,
    val engineUrl: String = "",
    val i18n: I18n = I18n.ENGLISH,
    val lineColors: LineColorCatalog = LineColorCatalog.EMPTY,
    val snackbarMessage: String? = null,
) {
    companion object {
        // Geographic centre of Switzerland (near Bern / Lake Lucerne).
        val SWISS_DEFAULT_CENTER = LatLon(46.8182, 8.2275)
    }
}

/**
 * Central state holder coordinating Kante RPCs, local persistence, i18n, live following, deep-link routing, and map
 * overlays.
 */
class AppViewModel(
    application: Application,
    private val api: KanteApi,
    private val storage: AppStorage,
    initialI18n: I18n,
    initialLineColors: LineColorCatalog,
    private val nowEpochSec: () -> Long = { System.currentTimeMillis() / 1000L },
    private val searchDebounceMs: Long = 220L,
) : AndroidViewModel(application) {
    constructor(
        application: Application,
    ) : this(
        application = application,
        api = KanteClient(),
        storage = AppStorage(application),
        initialI18n = I18n.load(application, AppStorage(application).loadSettings().language),
        initialLineColors = LineColorCatalog.loadFromAssets(application),
    )

    private val initialSettings = storage.loadSettings()
    private val _state =
        MutableStateFlow(
            SantiagoUiState(
                savedPlaces = storage.loadSavedPlaces(),
                savedJourneys = storage.loadSavedJourneys(),
                searchHistory = storage.loadSearchHistory(),
                settings = initialSettings,
                engineUrl = api.engineUrl,
                i18n = initialI18n,
                lineColors = initialLineColors,
                followSnapshot = FollowController.active.value,
            ),
        )
    val state: StateFlow<SantiagoUiState> = _state.asStateFlow()

    private val backStack = ArrayDeque<SheetMode>()
    private var searchJob: Job? = null
    private var planJob: Job? = null
    private var boardJob: Job? = null
    private var tripJob: Job? = null
    private var vehiclesJob: Job? = null
    private var reverseJob: Job? = null
    private var refreshJob: Job? = null
    private var lastVehicleFetchMs: Long = 0L
    // Preserves the immutable original planned Journey per id so Refresh always sends original HeldRide.dep/arr.
    private val plannedJourneys = LinkedHashMap<String, Journey>()
    private val lastRefreshedAtSec = LinkedHashMap<String, Long>()

    init {
        viewModelScope.launch {
            FollowController.active.collect { snapshot ->
                _state.update { it.copy(followSnapshot = snapshot) }
            }
        }
    }

    fun navigateTo(mode: SheetMode) {
        val current = _state.value.sheetMode
        if (current != mode) {
            backStack.addLast(current)
            _state.update { it.copy(sheetMode = mode, mapTappedPlace = null) }
        }
    }

    fun navigateBack(): Boolean {
        val previous = backStack.removeLastOrNull()
        if (previous != null) {
            _state.update { it.copy(sheetMode = previous) }
            return true
        }
        if (_state.value.sheetMode != SheetMode.PLANNER) {
            _state.update { it.copy(sheetMode = SheetMode.PLANNER) }
            return true
        }
        return false
    }

    fun openPlanner() {
        backStack.clear()
        _state.update { it.copy(sheetMode = SheetMode.PLANNER) }
    }

    fun openSaved() {
        navigateTo(SheetMode.SAVED)
    }

    fun openSettings() {
        navigateTo(SheetMode.SETTINGS)
        if (_state.value.meta == null && !_state.value.isMetaLoading) {
            loadMeta()
        }
    }

    fun toggleOptions() {
        _state.update { it.copy(showOptions = !it.showOptions) }
    }

    fun dismissSnackbar() {
        _state.update { it.copy(snackbarMessage = null) }
    }

    fun openSearch(target: SearchTarget, initialQuery: String = "") {
        searchJob?.cancel()
        navigateTo(SheetMode.SEARCH)
        _state.update {
            it.copy(
                searchTarget = target,
                searchQuery = initialQuery,
                searchResults = emptyList(),
                isSearching = false,
                searchError = null,
            )
        }
        if (initialQuery.isNotBlank()) {
            updateSearchQuery(initialQuery)
        }
    }

    fun updateSearchQuery(query: String) {
        _state.update { it.copy(searchQuery = query, searchError = null) }
        searchJob?.cancel()
        val trimmed = query.trim()
        if (trimmed.isEmpty()) {
            _state.update { it.copy(searchResults = emptyList(), isSearching = false) }
            return
        }
        searchJob = viewModelScope.launch {
            if (searchDebounceMs > 0L) delay(searchDebounceMs)
            _state.update { it.copy(isSearching = true, searchError = null) }
            val center = _state.value.mapCenter
            try {
                val response =
                    api.search(
                        KanteRequests.search(
                            query = trimmed,
                            nearLat = center.lat,
                            nearLon = center.lon,
                            limit = 15,
                        ),
                    )
                _state.update {
                    it.copy(
                        searchResults = response.resultsList,
                        isSearching = false,
                        searchError = null,
                    )
                }
            } catch (e: KanteException) {
                _state.update {
                    it.copy(
                        isSearching = false,
                        searchError = e.message ?: "Search failed.",
                    )
                }
            }
        }
    }

    fun selectSearchResult(place: Place) {
        val stored = StoredPlace.fromProtoPlace(place)
        val updatedHistory = storage.recordSearchHistory(stored)
        val target = _state.value.searchTarget
        _state.update { it.copy(searchHistory = updatedHistory) }

        when (target) {
            SearchTarget.FROM -> {
                _state.update { it.copy(from = place, sheetMode = SheetMode.PLANNER) }
                backStack.clear()
                if (_state.value.to != null) planRoute()
            }
            SearchTarget.TO -> {
                _state.update { it.copy(to = place, sheetMode = SheetMode.PLANNER) }
                backStack.clear()
                if (_state.value.from != null) planRoute()
            }
            SearchTarget.VIA -> {
                val updatedVia = (_state.value.via + place).take(3)
                _state.update { it.copy(via = updatedVia, sheetMode = SheetMode.PLANNER) }
                backStack.clear()
                if (_state.value.from != null && _state.value.to != null) planRoute()
            }
            SearchTarget.BOARD -> {
                if (backStack.lastOrNull() == SheetMode.BOARD) backStack.removeLast()
                openBoardForPlace(place)
            }
            SearchTarget.SAVE_HOME -> {
                savePlace(place, SavedPlaceRole.HOME, _state.value.i18n.t("Home"))
                navigateBack()
            }
            SearchTarget.SAVE_WORK -> {
                savePlace(place, SavedPlaceRole.WORK, _state.value.i18n.t("Work"))
                navigateBack()
            }
            SearchTarget.SAVE_FAVORITE -> {
                savePlace(place, SavedPlaceRole.FAVORITE, place.name)
                navigateBack()
            }
        }
    }

    fun useCurrentLocation(latLon: LatLon, forTarget: SearchTarget = SearchTarget.FROM) {
        reverseJob?.cancel()
        reverseJob = viewModelScope.launch {
            _state.update { it.copy(isReversing = true, mapCenter = latLon) }
            val resolved =
                try {
                    api.reverse(KanteRequests.reverse(latLon.lat, latLon.lon))
                } catch (_: KanteException) {
                    Place.newBuilder()
                        .setKind(PlaceKind.PLACE_KIND_COORD)
                        .setName(_state.value.i18n.t("Current location"))
                        .setPos(KanteRequests.coord(latLon.lat, latLon.lon))
                        .build()
                }
            _state.update { it.copy(isReversing = false) }
            when (forTarget) {
                SearchTarget.FROM -> {
                    _state.update { it.copy(from = resolved, sheetMode = SheetMode.PLANNER) }
                    if (_state.value.to != null) planRoute()
                }
                SearchTarget.TO -> {
                    _state.update { it.copy(to = resolved, sheetMode = SheetMode.PLANNER) }
                    if (_state.value.from != null) planRoute()
                }
                SearchTarget.BOARD -> openBoardForPlace(resolved)
                else -> selectSearchResult(resolved)
            }
        }
    }

    fun swapFromTo() {
        val current = _state.value
        _state.update {
            it.copy(
                from = current.to,
                to = current.from,
                via = current.via.reversed(),
            )
        }
        if (_state.value.from != null && _state.value.to != null) {
            planRoute()
        }
    }

    fun removeVia(index: Int) {
        val currentVia = _state.value.via
        if (index !in currentVia.indices) return
        _state.update { it.copy(via = currentVia.filterIndexed { i, _ -> i != index }) }
        if (_state.value.from != null && _state.value.to != null) {
            planRoute()
        }
    }

    fun clearRoute() {
        planJob?.cancel()
        _state.update {
            it.copy(
                from = null,
                to = null,
                via = emptyList(),
                journeys = emptyList(),
                walkOnly = null,
                selectedJourney = null,
                earlierPage = null,
                laterPage = null,
                planError = null,
                isPlanning = false,
            )
        }
    }

    fun setTripTime(epochSec: Long?, arriveBy: Boolean) {
        _state.update { it.copy(timeEpochSec = epochSec, arriveBy = arriveBy) }
        if (_state.value.from != null && _state.value.to != null) {
            planRoute()
        }
    }

    fun planRoute(page: String? = null, wantedRides: String? = null) {
        val snapshot = _state.value
        val from = snapshot.from ?: return
        val to = snapshot.to ?: return

        planJob?.cancel()
        planJob = viewModelScope.launch {
            _state.update {
                it.copy(
                    isPlanning = true,
                    planError = null,
                    sheetMode = if (it.sheetMode == SheetMode.SEARCH) SheetMode.PLANNER else it.sheetMode,
                )
            }
            val settings = _state.value.settings
            val request =
                KanteRequests.plan(
                    from = KanteRequests.placeRef(from),
                    to = KanteRequests.placeRef(to),
                    via = snapshot.via.map(KanteRequests::placeRef),
                    epochSec = snapshot.timeEpochSec ?: nowEpochSec(),
                    arriveBy = snapshot.arriveBy,
                    walkSpeed = settings.walkSpeed.factor,
                    stepFree = settings.stepFree,
                    allowedModes = settings.allowedModes(),
                    page = page,
                    wantedRides = wantedRides,
                )
            try {
                val response = api.plan(request)
                val newJourneys =
                    when {
                        page == null -> response.journeysList
                        page == snapshot.earlierPage -> mergeJourneys(response.journeysList, snapshot.journeys)
                        page == snapshot.laterPage -> mergeJourneys(snapshot.journeys, response.journeysList)
                        else -> response.journeysList
                    }
                val wantedId =
                    if (response.hasChoice() && response.choice.hasWanted()) {
                        response.choice.wanted
                    } else {
                        null
                    }
                val autoSelect =
                    if (wantedId != null) {
                        newJourneys.firstOrNull { it.id == wantedId }
                    } else {
                        null
                    }
                if (page == null) {
                    plannedJourneys.clear()
                    lastRefreshedAtSec.clear()
                }
                for (j in response.journeysList) {
                    plannedJourneys.putIfAbsent(j.id, j)
                }
                val nextEarlier =
                    when {
                        page == null || page == snapshot.earlierPage ->
                            if (response.hasEarlier()) response.earlier else null
                        else -> _state.value.earlierPage
                    }
                val nextLater =
                    when {
                        page == null || page == snapshot.laterPage -> if (response.hasLater()) response.later else null
                        else -> _state.value.laterPage
                    }
                _state.update { current ->
                    current.copy(
                        from = if (response.hasFrom()) response.from else current.from,
                        to = if (response.hasTo()) response.to else current.to,
                        journeys = newJourneys,
                        walkOnly =
                            if (page == null) {
                                if (response.hasWalkOnly()) response.walkOnly else null
                            } else {
                                if (response.hasWalkOnly()) response.walkOnly else current.walkOnly
                            },
                        earlierPage = nextEarlier,
                        laterPage = nextLater,
                        isPlanning = false,
                        planError = null,
                        planRealtime = response.realtime,
                        selectedJourney = if (page == null) autoSelect else (autoSelect ?: current.selectedJourney),
                        sheetMode = if (autoSelect != null) SheetMode.JOURNEY_DETAIL else current.sheetMode,
                        fitRouteNonce = current.fitRouteNonce + 1,
                    )
                }
            } catch (e: KanteException) {
                _state.update {
                    it.copy(
                        isPlanning = false,
                        planError = e.message ?: "Unable to plan journey.",
                    )
                }
            }
        }
    }

    fun loadEarlier() {
        val page = _state.value.earlierPage ?: return
        planRoute(page = page)
    }

    fun loadLater() {
        val page = _state.value.laterPage ?: return
        planRoute(page = page)
    }

    fun openJourney(journey: Journey) {
        plannedJourneys.putIfAbsent(journey.id, journey)
        navigateTo(SheetMode.JOURNEY_DETAIL)
        _state.update {
            it.copy(
                selectedJourney = journey,
                expandedLegIndices = emptySet(),
                refreshError = null,
                fitRouteNonce = it.fitRouteNonce + 1,
            )
        }
    }

    fun toggleLegExpanded(index: Int) {
        _state.update { current ->
            val updated =
                if (index in current.expandedLegIndices) {
                    current.expandedLegIndices - index
                } else {
                    current.expandedLegIndices + index
                }
            current.copy(expandedLegIndices = updated)
        }
    }

    fun refreshSelectedJourney() {
        val journey = _state.value.selectedJourney ?: return
        val planned = plannedJourneys.getOrPut(journey.id) { journey }
        val targetId = journey.id
        refreshJob?.cancel()
        refreshJob = viewModelScope.launch {
            _state.update { it.copy(isRefreshing = true, refreshError = null) }
            try {
                val held =
                    KanteRequests.heldJourney(
                        plannedJourney = planned,
                        currentJourney = journey,
                        lastRefreshedAtSec = lastRefreshedAtSec[targetId],
                    )
                val response = api.refresh(KanteRequests.refreshHeld(listOf(held)))
                val updatedJourney = applyRefresh(journey, response.tripsList, response.saidList.firstOrNull())
                if (response.realtime || response.tripsCount > 0 || response.saidCount > 0) {
                    lastRefreshedAtSec[targetId] = nowEpochSec()
                }
                _state.update { current ->
                    val updatedList =
                        current.journeys.map { item ->
                            if (item.id == targetId) updatedJourney else item
                        }
                    val stillSelected = current.selectedJourney?.id == targetId
                    current.copy(
                        selectedJourney = if (stillSelected) updatedJourney else current.selectedJourney,
                        journeys = updatedList,
                        isRefreshing = false,
                        planRealtime = response.realtime || current.planRealtime,
                    )
                }
                if (_state.value.followSnapshot?.journeyId == updatedJourney.id) {
                    val snapshot = FollowSnapshot.fromJourney(updatedJourney, nowEpochSec())
                    FollowController.start(getApplication(), snapshot)
                }
            } catch (e: KanteException) {
                _state.update {
                    it.copy(
                        isRefreshing = false,
                        refreshError = e.message ?: "Live update failed.",
                    )
                }
            }
        }
    }

    fun startFollowingSelectedJourney() {
        val journey = _state.value.selectedJourney ?: return
        val snapshot = FollowSnapshot.fromJourney(journey, nowEpochSec())
        FollowController.start(getApplication(), snapshot)
        _state.update { it.copy(snackbarMessage = it.i18n.t("Following")) }
    }

    fun stopFollowing() {
        FollowController.stop(getApplication())
    }

    fun saveSelectedJourney() {
        val current = _state.value
        val journey = current.selectedJourney ?: return
        val from = current.from ?: firstPlaceOfJourney(journey) ?: return
        val to = current.to ?: lastPlaceOfJourney(journey) ?: return
        val shareTrip = ShareLink.fromJourney(journey, from, to, current.via, current.arriveBy)
        val token = ShareLink.encodeToken(shareTrip)
        val lines =
            journey.legsList.mapNotNull { leg ->
                if (leg.kindCase == Leg.KindCase.RIDE) {
                    SwissFormat.displayLineName(leg.ride.line)
                } else {
                    null
                }
            }
        val saved =
            SavedJourney(
                id = journey.id.ifBlank { UUID.randomUUID().toString() },
                from = StoredPlace.fromProtoPlace(from),
                to = StoredPlace.fromProtoPlace(to),
                via = current.via.map(StoredPlace::fromProtoPlace),
                depEpochSec = journey.dep.toLong() and 0xFFFFFFFFL,
                arrEpochSec = journey.arr.toLong() and 0xFFFFFFFFL,
                durationSec = journey.durationS,
                transfers = journey.transfers,
                lines = lines,
                shareToken = token,
                savedAtMs = nowEpochSec() * 1000L,
            )
        val updated = storage.saveJourney(saved)
        _state.update {
            it.copy(
                savedJourneys = updated,
                snackbarMessage = it.i18n.t("Saved"),
            )
        }
    }

    fun deleteSavedJourney(id: String) {
        val updated = storage.removeSavedJourney(id)
        _state.update { it.copy(savedJourneys = updated) }
    }

    fun openSavedJourney(saved: SavedJourney) {
        val shared = ShareLink.decodeToken(saved.shareToken)
        if (shared != null) {
            openSharedTrip(shared)
            return
        }
        _state.update {
            it.copy(
                from = saved.from.toProtoPlace(),
                to = saved.to.toProtoPlace(),
                via = saved.via.map(StoredPlace::toProtoPlace),
                timeEpochSec = saved.depEpochSec.takeIf { sec -> sec > 0L },
                arriveBy = false,
                sheetMode = SheetMode.PLANNER,
            )
        }
        planRoute()
    }

    fun buildShareLinkForSelectedJourney(): Pair<String, String>? {
        val current = _state.value
        val journey = current.selectedJourney ?: return null
        val from = current.from ?: firstPlaceOfJourney(journey)
        val to = current.to ?: lastPlaceOfJourney(journey) ?: return null
        val sharedTrip = ShareLink.fromJourney(journey, from, to, current.via, current.arriveBy)
        val url = ShareLink.encodeUrl(sharedTrip)
        val title =
            if (from != null) {
                current.i18n.t("{1} to {2}", from.name, to.name)
            } else {
                to.name
            }
        val summary =
            "$title · ${SwissFormat.formatTime(journey.dep)} → ${SwissFormat.formatTime(journey.arr)} (${SwissFormat.formatDuration(journey.durationS)})\n$url"
        return title to summary
    }

    fun openBoardForPlace(place: Place) {
        val stationId = place.id.takeIf { it.isNotBlank() }
        if (stationId != null) {
            openBoard(stationId, place)
        } else if (place.hasPos()) {
            openNearestBoard(LatLon(place.pos.latE7 / 1e7, place.pos.lonE7 / 1e7))
        } else {
            openSearch(SearchTarget.BOARD, place.name)
        }
    }

    fun openBoard(stationId: String, knownStation: Place? = null) {
        boardJob?.cancel()
        if (_state.value.sheetMode == SheetMode.SEARCH) {
            if (backStack.lastOrNull() == SheetMode.BOARD) backStack.removeLast()
            _state.update { it.copy(sheetMode = SheetMode.BOARD, mapTappedPlace = null) }
        } else {
            navigateTo(SheetMode.BOARD)
        }
        _state.update {
            it.copy(
                boardStation = knownStation ?: it.boardStation,
                boardSelectedQuayId = null,
                isBoardLoading = true,
                boardError = null,
            )
        }
        boardJob = viewModelScope.launch {
            try {
                val response =
                    api.departures(
                        KanteRequests.departuresForStation(
                            stationId = stationId,
                            epochSec = nowEpochSec(),
                            limit = 30,
                        ),
                    )
                _state.update {
                    it.copy(
                        boardStation = if (response.hasStation()) response.station else knownStation,
                        boardQuays = response.quaysList,
                        departures = response.departuresList,
                        boardRealtime = response.realtime,
                        isBoardLoading = false,
                        boardError = null,
                    )
                }
            } catch (e: KanteException) {
                _state.update {
                    it.copy(
                        isBoardLoading = false,
                        boardError = e.message ?: "Departures unavailable.",
                    )
                }
            }
        }
    }

    fun openNearestBoard(near: LatLon = _state.value.mapCenter) {
        boardJob?.cancel()
        navigateTo(SheetMode.BOARD)
        _state.update { it.copy(isBoardLoading = true, boardError = null) }
        boardJob = viewModelScope.launch {
            try {
                val rev = runCatching { api.reverse(KanteRequests.reverse(near.lat, near.lon)) }.getOrNull()
                val query =
                    rev?.detail
                        ?.substringAfterLast('·')
                        ?.trim()
                        ?.replace(Regex("^\\d{4,5}\\s+"), "")
                        ?.ifBlank { rev.name }
                        .orEmpty()
                val response =
                    api.search(KanteRequests.search(query = query, nearLat = near.lat, nearLon = near.lon, limit = 10))
                val station =
                    response.resultsList
                        .filter { it.kind == PlaceKind.PLACE_KIND_STATION && it.id.isNotBlank() }
                        .minByOrNull { if (it.hasDistM()) it.distM else Int.MAX_VALUE }
                        ?: response.resultsList.firstOrNull { it.id.isNotBlank() }
                if (station == null) {
                    _state.update {
                        it.copy(
                            isBoardLoading = false,
                            boardError = it.i18n.t("No stops nearby. Move the map or search for a stop."),
                        )
                    }
                } else {
                    val board =
                        api.departures(
                            KanteRequests.departuresForStation(station.id, nowEpochSec(), 30),
                        )
                    _state.update {
                        it.copy(
                            boardStation = if (board.hasStation()) board.station else station,
                            boardQuays = board.quaysList,
                            departures = board.departuresList,
                            boardRealtime = board.realtime,
                            isBoardLoading = false,
                            boardError = null,
                        )
                    }
                }
            } catch (e: KanteException) {
                _state.update { it.copy(isBoardLoading = false, boardError = e.message ?: "Departures unavailable.") }
            }
        }
    }

    fun selectBoardQuay(quayId: String?) {
        _state.update { it.copy(boardSelectedQuayId = quayId) }
    }

    fun refreshBoard() {
        val station = _state.value.boardStation
        if (station != null && station.id.isNotBlank()) {
            openBoard(station.id, station)
        } else {
            openNearestBoard()
        }
    }

    fun openTrip(tripId: String, serviceDate: String) {
        tripJob?.cancel()
        navigateTo(SheetMode.TRIP_STOPS)
        _state.update { it.copy(isTripLoading = true, tripError = null, selectedTrip = null) }
        tripJob = viewModelScope.launch {
            try {
                val trip = api.getTrip(KanteRequests.trip(tripId, serviceDate))
                _state.update {
                    it.copy(
                        selectedTrip = trip,
                        isTripLoading = false,
                        tripError = null,
                        fitRouteNonce = it.fitRouteNonce + 1,
                    )
                }
            } catch (e: KanteException) {
                _state.update {
                    it.copy(
                        isTripLoading = false,
                        tripError = e.message ?: "Could not load trip stops.",
                    )
                }
            }
        }
    }

    fun onMapTap(latLon: LatLon) {
        reverseJob?.cancel()
        reverseJob = viewModelScope.launch {
            _state.update { it.copy(isReversing = true) }
            val place =
                try {
                    api.reverse(KanteRequests.reverse(latLon.lat, latLon.lon))
                } catch (_: KanteException) {
                    Place.newBuilder()
                        .setKind(PlaceKind.PLACE_KIND_COORD)
                        .setName(String.format("%.5f, %.5f", latLon.lat, latLon.lon))
                        .setPos(KanteRequests.coord(latLon.lat, latLon.lon))
                        .build()
                }
            _state.update { it.copy(mapTappedPlace = place, isReversing = false) }
        }
    }

    fun dismissMapTappedPlace() {
        _state.update { it.copy(mapTappedPlace = null) }
    }

    fun setFromPlace(place: Place) {
        _state.update {
            it.copy(
                from = place,
                mapTappedPlace = null,
                sheetMode = SheetMode.PLANNER,
            )
        }
        if (_state.value.to != null) planRoute()
    }

    fun setToPlace(place: Place) {
        _state.update {
            it.copy(
                to = place,
                mapTappedPlace = null,
                sheetMode = SheetMode.PLANNER,
            )
        }
        if (_state.value.from != null) planRoute()
    }

    fun onMapBoundsChanged(
        south: Double,
        west: Double,
        north: Double,
        east: Double,
        center: LatLon,
        zoom: Double,
    ) {
        _state.update { it.copy(mapCenter = center, mapZoom = zoom) }
        if (!_state.value.settings.showLiveVehicles || zoom < 10.5) {
            if (_state.value.vehicles.isNotEmpty() && !_state.value.settings.showLiveVehicles) {
                _state.update { it.copy(vehicles = emptyList()) }
            }
            return
        }
        val nowMs = nowEpochSec() * 1000L
        if (nowMs - lastVehicleFetchMs < 5_000L) return
        lastVehicleFetchMs = nowMs

        vehiclesJob?.cancel()
        vehiclesJob = viewModelScope.launch {
            try {
                val response = api.vehicles(KanteRequests.vehicles(south, west, north, east))
                _state.update { it.copy(vehicles = response.vehiclesList) }
            } catch (_: KanteException) {
                // Vehicle overlay is non-blocking; retain previous markers cleanly.
            }
        }
    }

    fun savePlace(
        place: Place,
        role: SavedPlaceRole = SavedPlaceRole.FAVORITE,
        label: String = place.name,
    ) {
        val id =
            when (role) {
                SavedPlaceRole.HOME -> "home"
                SavedPlaceRole.WORK -> "work"
                SavedPlaceRole.FAVORITE -> place.id.ifBlank { UUID.randomUUID().toString() }
            }
        val saved =
            SavedPlace(
                id = id,
                label = label.ifBlank { place.name },
                role = role,
                place = StoredPlace.fromProtoPlace(place),
                createdAtMs = nowEpochSec() * 1000L,
            )
        val updated = storage.upsertSavedPlace(saved)
        _state.update {
            it.copy(
                savedPlaces = updated,
                mapTappedPlace = null,
                snackbarMessage = it.i18n.t("Saved"),
            )
        }
    }

    fun deleteSavedPlace(id: String) {
        val updated = storage.removeSavedPlace(id)
        _state.update { it.copy(savedPlaces = updated) }
    }

    fun clearSearchHistory() {
        storage.clearSearchHistory()
        _state.update { it.copy(searchHistory = emptyList()) }
    }

    fun setLanguage(language: AppLanguage) {
        val updated = _state.value.settings.copy(language = language)
        storage.saveSettings(updated)
        val i18n = I18n.load(getApplication(), language)
        _state.update { it.copy(settings = updated, i18n = i18n) }
    }

    fun setTheme(theme: ThemePreference) {
        val updated = _state.value.settings.copy(theme = theme)
        storage.saveSettings(updated)
        _state.update { it.copy(settings = updated) }
    }

    fun setWalkSpeed(speed: WalkSpeed) {
        val updated = _state.value.settings.copy(walkSpeed = speed)
        storage.saveSettings(updated)
        _state.update { it.copy(settings = updated) }
    }

    fun setStepFree(enabled: Boolean) {
        val updated = _state.value.settings.copy(stepFree = enabled)
        storage.saveSettings(updated)
        _state.update { it.copy(settings = updated) }
    }

    fun setShowLiveVehicles(enabled: Boolean) {
        val updated = _state.value.settings.copy(showLiveVehicles = enabled)
        storage.saveSettings(updated)
        _state.update {
            it.copy(
                settings = updated,
                vehicles = if (enabled) it.vehicles else emptyList(),
            )
        }
    }

    fun toggleModeFilter(mode: Mode) {
        val currentExcluded = _state.value.settings.excludedModes
        val updatedExcluded =
            if (mode.name in currentExcluded) {
                currentExcluded - mode.name
            } else {
                // Keep at least one mode enabled.
                val next = currentExcluded + mode.name
                if (next.size >= UserSettings.FILTERABLE_MODES.size) currentExcluded else next
            }
        val updated = _state.value.settings.copy(excludedModes = updatedExcluded)
        storage.saveSettings(updated)
        _state.update { it.copy(settings = updated) }
    }

    fun loadMeta() {
        viewModelScope.launch {
            _state.update { it.copy(isMetaLoading = true, metaError = null) }
            try {
                val meta = api.getMeta()
                _state.update { it.copy(meta = meta, isMetaLoading = false) }
            } catch (e: KanteException) {
                _state.update {
                    it.copy(
                        isMetaLoading = false,
                        metaError = e.message ?: "Server info unavailable.",
                    )
                }
            }
        }
    }

    fun handleIncomingLink(link: IncomingLink) {
        when (link) {
            is IncomingLink.Trip -> openSharedTrip(link.sharedTrip)
            is IncomingLink.Destination -> {
                val dest = StoredPlace.fromSharedPlace(link.place).toProtoPlace()
                setToPlace(dest)
            }
            is IncomingLink.Board -> {
                val id = link.stationId
                if (id != null) openBoard(id) else openNearestBoard()
            }
            is IncomingLink.Shortcut -> {
                val role =
                    when (link.target) {
                        "home" -> SavedPlaceRole.HOME
                        "work" -> SavedPlaceRole.WORK
                        else -> null
                    }
                val saved = role?.let { storage.findSavedPlaceByRole(it) }
                if (saved != null) {
                    setToPlace(saved.place.toProtoPlace())
                } else {
                    openSearch(if (role == SavedPlaceRole.HOME) SearchTarget.SAVE_HOME else SearchTarget.SAVE_WORK)
                }
            }
            is IncomingLink.SearchQuery -> openSearch(SearchTarget.TO, link.query)
            is IncomingLink.Invalid -> {
                _state.update { it.copy(snackbarMessage = it.i18n.t(link.reason)) }
            }
        }
    }

    private fun openSharedTrip(sharedTrip: SharedTrip) {
        val from = sharedTrip.from?.let { StoredPlace.fromSharedPlace(it).toProtoPlace() }
        val to = StoredPlace.fromSharedPlace(sharedTrip.to).toProtoPlace()
        val via = sharedTrip.via.map { StoredPlace.fromSharedPlace(it).toProtoPlace() }
        backStack.clear()
        _state.update {
            it.copy(
                from = from,
                to = to,
                via = via,
                timeEpochSec = sharedTrip.atEpochSec,
                arriveBy = sharedTrip.arriveBy,
                sheetMode = SheetMode.PLANNER,
            )
        }
        if (from != null) {
            planRoute(wantedRides = sharedTrip.toKanteWantedRides())
        }
    }

    private fun mergeJourneys(first: List<Journey>, second: List<Journey>): List<Journey> {
        val seen = HashSet<String>(first.size + second.size)
        val merged = ArrayList<Journey>(first.size + second.size)
        for (j in first + second) {
            val key = j.id.ifBlank { "${j.dep}-${j.arr}-${j.transfers}" }
            if (seen.add(key)) {
                merged.add(j)
            }
        }
        return merged.sortedBy { it.dep.toLong() and 0xFFFFFFFFL }
    }

    private fun applyRefresh(
        journey: Journey,
        refreshedTrips: List<Trip>,
        updatedSaid: kante.v1.JourneySaid?,
    ): Journey {
        val tripByKey = refreshedTrips.associateBy { "${it.tripId}|${it.serviceDate}" }
        val builder = journey.toBuilder().clearLegs()
        for (leg in journey.legsList) {
            if (leg.kindCase != Leg.KindCase.RIDE) {
                builder.addLegs(leg)
                continue
            }
            val ride = leg.ride
            val trip = tripByKey["${ride.tripId}|${ride.serviceDate}"]
            if (trip == null) {
                builder.addLegs(leg)
                continue
            }
            val callsBySeq = trip.callsList.associateBy { it.seq }
            val rideBuilder = ride.toBuilder().setCancelled(trip.cancelled).setLive(trip.live)
            callsBySeq[ride.from.seq]?.let { rideBuilder.setFrom(it) }
            callsBySeq[ride.to.seq]?.let { rideBuilder.setTo(it) }
            if (ride.intermediateCount > 0) {
                rideBuilder.clearIntermediate()
                for (inter in ride.intermediateList) {
                    rideBuilder.addIntermediate(callsBySeq[inter.seq] ?: inter)
                }
            }
            builder.addLegs(Leg.newBuilder().setRide(rideBuilder.build()).build())
        }
        if (updatedSaid != null && updatedSaid.leave > 0) {
            builder.setSaid(updatedSaid)
            builder.setDep(updatedSaid.leave)
            builder.setArr(updatedSaid.arrive)
            if (updatedSaid.arrive >= updatedSaid.leave) {
                builder.setDurationS(updatedSaid.arrive - updatedSaid.leave)
            }
        }
        return builder.build()
    }

    private fun firstPlaceOfJourney(journey: Journey): Place? {
        val first = journey.legsList.firstOrNull() ?: return null
        return when (first.kindCase) {
            Leg.KindCase.RIDE -> {
                val q = first.ride.from.quay
                Place.newBuilder()
                    .setId(q.stationId)
                    .setName(q.stationName)
                    .setKind(PlaceKind.PLACE_KIND_STATION)
                    .apply { if (q.hasPos()) setPos(q.pos) }
                    .build()
            }
            Leg.KindCase.WALK -> {
                val p = first.walk.from
                Place.newBuilder()
                    .setName(p.name)
                    .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                    .apply { if (p.hasPos()) setPos(p.pos) }
                    .build()
            }
            else -> null
        }
    }

    private fun lastPlaceOfJourney(journey: Journey): Place? {
        val last = journey.legsList.lastOrNull() ?: return null
        return when (last.kindCase) {
            Leg.KindCase.RIDE -> {
                val q = last.ride.to.quay
                Place.newBuilder()
                    .setId(q.stationId)
                    .setName(q.stationName)
                    .setKind(PlaceKind.PLACE_KIND_STATION)
                    .apply { if (q.hasPos()) setPos(q.pos) }
                    .build()
            }
            Leg.KindCase.WALK -> {
                val p = last.walk.to
                Place.newBuilder()
                    .setName(p.name)
                    .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                    .apply { if (p.hasPos()) setPos(p.pos) }
                    .build()
            }
            else -> null
        }
    }
}
