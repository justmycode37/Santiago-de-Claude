package app.omniroute.santiago

import android.app.Application
import android.content.Context
import androidx.compose.runtime.*
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.eventPlace
import app.omniroute.santiago.explore.ExploreState
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.incoming.Incoming
import app.omniroute.santiago.incoming.PanelLink
import app.omniroute.santiago.incoming.SharedFields
import app.omniroute.santiago.incoming.resolveIncoming
import app.omniroute.santiago.indoor.RecentStationSigns
import app.omniroute.santiago.journeys.FlexiblePlanningUnavailable
import app.omniroute.santiago.journeys.JoinPreview
import app.omniroute.santiago.journeys.JourneyQuery
import app.omniroute.santiago.journeys.MAX_VIAS
import app.omniroute.santiago.journeys.PlanFlow
import app.omniroute.santiago.journeys.VIA_ROLE
import app.omniroute.santiago.journeys.ViaRefused
import app.omniroute.santiago.journeys.closeJoinPreview
import app.omniroute.santiago.journeys.lists
import app.omniroute.santiago.journeys.needsMap
import app.omniroute.santiago.journeys.pageDirection
import app.omniroute.santiago.journeys.planRequest
import app.omniroute.santiago.journeys.publicOriginRef
import app.omniroute.santiago.journeys.recordSelection
import app.omniroute.santiago.journeys.sameGuidedRoute
import app.omniroute.santiago.journeys.stationIdOnly
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.live.PlanLive
import app.omniroute.santiago.live.livePoll
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.live.runLocalVehicleLoop
import app.omniroute.santiago.map.*
import app.omniroute.santiago.places.withinBoardRange
import app.omniroute.santiago.search.*
import app.omniroute.santiago.sharing.*
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsRepository
import app.omniroute.santiago.sports.SportsSheetMemory
import app.omniroute.santiago.sports.SportsTripRequest
import app.omniroute.santiago.sports.usualDay
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationJourneyWalk
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationTrain
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.system.Fix
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.RideTaken
import app.omniroute.santiago.tracking.asks
import app.omniroute.santiago.transfers.refineTransfers
import java.io.IOException
import kante.v1.*
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.receiveAsFlow
import org.json.JSONObject
import santiago.android.v1.SessionSnapshot

/**
 * Sheet entries are separate from map state. Back from a vehicle, a platform or the station walk restores the preceding
 * sheet without making a new plan.
 */
internal sealed interface Panel {
    data class Search(val start: Boolean, val role: String? = null) : Panel

    data class Info(val place: Place) : Panel

    data class Board(val station: Place, val platform: String? = null, val localOnly: Boolean = false) : Panel {
        var filter by mutableStateOf(platform)
    }

    data class TripInfo(val request: TripRequest, val quayId: String? = null, val localOnly: Boolean = false) : Panel

    data class Station(
        val id: String,
        val from: String? = null,
        val to: String? = null,
        val fromSector: String? = null,
        val toSector: String? = null,
        val boarding: BoardingCoaches? = null,
        val fromQuay: Quay? = null,
        val toQuay: Quay? = null,
        val fromPoint: StationPoint? = null,
        val toPoint: StationPoint? = null,
        val rides: List<StationTrain.Ride> = emptyList(),
        /** The journey of the [rides]: which coach is best depends on all of it. */
        val journey: Journey? = null,
        /** Drawn where the station has a layout only. */
        val journeyWalk: StationJourneyWalk? = null,
        /** The [rides] are of a private trip. */
        val localOnly: Boolean = false,
    ) : Panel

    data class Addon(
        val id: String,
        val selected: Place? = null,
        val sportsTrip: SportsTripRequest? = null,
        val transport: Journey? = null,
        val hikeId: String? = null,
    ) : Panel {
        // One panel owns one in-memory route, independent of later visits to this add-on.
        val sportsMemory = if (id == "ski" || id == "mtb") SportsSheetMemory() else null
    }

    data object Results : Panel

    data object Details : Panel

    data object Nearby : Panel

    data object Onboard : Panel

    data object Time : Panel

    data object Options : Panel

    data object Settings : Panel

    data object Saved : Panel

    data object Now : Panel

    class Explore : Panel {
        val state = ExploreState()
    }

    data object Language : Panel

    data object Privacy : Panel

    data object Addons : Panel

    data object Stations3d : Panel

    data object Intro : Panel

    data object FollowRide : Panel
}

/** The detent belongs to a visit, even when the same page occurs twice in the stack. */
internal class PanelStack : AbstractMutableList<Panel>(), RandomAccess {
    private class Visit(val panel: Panel, initial: Float) {
        var fraction by mutableFloatStateOf(initial)
    }

    private val visits = mutableStateListOf<Visit>()
    private var homeFraction by mutableFloatStateOf(.5f)

    override val size
        get() = visits.size

    override fun get(index: Int) = visits[index].panel

    override fun add(index: Int, element: Panel) {
        val initial =
            when {
                element.overMap -> visits.getOrNull(index - 1)?.fraction ?: homeFraction
                element is Panel.Board || element is Panel.TripInfo || element == Panel.Details -> .57f
                element == Panel.FollowRide -> .32f
                element is Panel.Addon -> .53f
                element == Panel.Results ||
                    element == Panel.Nearby ||
                    element == Panel.Onboard ||
                    element == Panel.Stations3d -> .52f
                else -> .45f
            }
        visits.add(index, Visit(element, initial))
    }

    fun renderVisits(indices: List<Int>, next: Panel?) {
        // Open and Back preserve relative order and append at most one new view.
        val newId = size
        val kept = indices.toSet()
        for (i in lastIndex downTo 0) if (i !in kept) removeAt(i)
        if (newId in kept) add(checkNotNull(next))
    }

    override fun set(index: Int, element: Panel): Panel {
        val prior = visits[index]
        visits[index] = Visit(element, prior.fraction)
        return prior.panel
    }

    override fun removeAt(index: Int) = visits.removeAt(index).panel

    override fun clear() = visits.clear()

    fun fractionAt(index: Int) = visits[index].fraction

    var fraction: Float
        get() = visits.lastOrNull()?.fraction ?: homeFraction
        set(value) {
            val visit = visits.lastOrNull()
            if (visit == null) homeFraction = value else visit.fraction = value
        }
}

internal sealed interface Locate {
    data object Center : Locate

    data object Start : Locate

    data object Nearby : Locate

    data object Onboard : Locate

    // Capture this before flying to a destination. Never substitute a map point
    // for an explicit tap on "Your location".
    data class PlanStart(val mapCentre: Coord?) : Locate
}

internal sealed interface Effect {
    data class Message(val text: String) : Effect

    data object AskLocation : Effect

    data class Share(val description: String, val url: String) : Effect

    data class Browse(val url: String) : Effect

    data class Follow(val journey: Journey, val from: Place, val to: Place) : Effect

    /**
     * [publicTrip]: both its ends and what is on the way were picked as public stops, so the engine may load public
     * data files.
     */
    data class Reminder(val trip: SharedTrip, val journey: Journey, val publicTrip: Boolean = false) : Effect
}

internal fun Coord.inSwitzerland(): Boolean = withinSwissMap(lat, lon)

/** Camera pose captured before route auto-fit so leaving back to the plain map can restore it. */
internal data class RouteReturnViewport(
    val center: Coord,
    val zoom: Double,
    val bearing: Double,
    val tilt: Double,
)

/** These open over an existing map or page. Closing one should reveal the same scroll and camera. */
internal val Panel?.overMap
    get() = this == Panel.Time || this is Panel.Station || this is Panel.Addon && id == "ar"
internal val Place.isStation: Boolean
    get() = kind == PlaceKind.PLACE_KIND_STATION || id.startsWith("st:")

/** A live start records where you were, not a place you chose. */
internal fun Place.isLiveStart(): Boolean = name == "Your location" && id.isBlank()

/** The start was picked, and is not where they are or a vehicle they sit in. */
internal fun Effect.Follow.startsElsewhere(): Boolean =
    !from.isLiveStart() && journey.legsList.firstOrNull()?.takeIf { it.hasRide() }?.ride?.onboard != true

internal fun Quay.asPlace(): Place =
    Place.newBuilder()
        .setId(stationId)
        .setName(stationName)
        .setKind(PlaceKind.PLACE_KIND_STATION)
        .setIcon("station")
        .setPos(pos)
        .addAllModes(modesList)
        .build()

internal class Planner
@JvmOverloads
constructor(
    app: Application,
    val client: KanteClient = KanteClient(local = OwnEngine.of(app)),
) : AndroidViewModel(app) {
    val storage = NativeStorage(app)
    val settings = Settings(storage, app)
    val library = Library(storage) { settings.prefs.searchHistory }
    private val taskStore = TaskStore(app)
    val taskKey
        get() = taskStore.key

    var pendingPermission: Effect? = null
    var offeredAddon by mutableStateOf<Panel.Addon?>(null)
    private val events = Channel<Effect>(Channel.UNLIMITED)
    val effects = events.receiveAsFlow()

    fun send(effect: Effect) {
        events.trySend(effect)
    }

    private fun viaOmitted(request: PlanRequest) {
        val name = request.getVia(0).place.name.ifBlank { AppLocalization.translate("Via stop") }
        val reason =
            AppLocalization.translate(
                "is too close to the start or destination to route through it. Planned without it this time.",
            )
        tell("$name $reason")
    }

    fun tell(text: String) = send(Effect.Message(text))

    var ready by mutableStateOf(false)
    var categories by mutableStateOf<List<Category>>(emptyList())
    val stack = PanelStack()
    val panel
        get() = stack.lastOrNull()

    // A second search can sit on top of an ongoing trip. Only the options for the
    // followed journey itself must avoid discarding the guidance screen.
    val editingGuidance
        get() = stack.lastIndexOf(Panel.FollowRide) > stack.lastIndexOf(Panel.Results)

    var sheetFraction: Float
        get() = stack.fraction
        set(value) {
            stack.fraction = value
        }

    var origin by mutableStateOf<Place?>(null)
    var destination by mutableStateOf<Place?>(null)
    var onboard by mutableStateOf<OnboardRef?>(null)
    var onLine by mutableStateOf("")
    var windowS by mutableStateOf(0)
    private var tripPreferences by mutableStateOf<Preferences?>(null)
    val routePreferences: Preferences
        get() = tripPreferences?.let { settings.prefs.withPriorities(it) } ?: settings.prefs

    var time by mutableStateOf<Int?>(null)
    var arriveBy by mutableStateOf(false)
    var plan by mutableStateOf<PlanResponse?>(null)
    // Page-level work (e.g. finding nearby ski areas) depends on the original
    // plan, never on the individual 30-second forecast updates.
    var timetable by mutableStateOf<PlanResponse?>(null)
        private set

    var liveStaleAt by mutableStateOf<Long?>(null)
        private set

    var lastRefreshMs = 0L
        private set

    private var liveReader: PlanLive? = null
    internal var joinPreview by mutableStateOf<JoinPreview?>(null)
    var active by mutableStateOf<Journey?>(null)
    var trip by mutableStateOf<Trip?>(null)
    var loading by mutableStateOf(false)
    var loadingTimetable by mutableStateOf(false)
    var planError by mutableStateOf<String?>(null)
    var coverage by mutableStateOf(TimetableWindow.unknown)
        private set

    private var coverageJob: Job? = null
    private var nextCoverageCheck = 0L

    /** Metadata is optional. Do not delay a working timetable search when it is unavailable. */
    fun refreshCoverage(): Job? {
        coverageJob
            ?.takeIf { it.isActive }
            ?.let {
                return it
            }
        if (android.os.SystemClock.elapsedRealtime() < nextCoverageCheck) return null
        return viewModelScope
            .launch {
                try {
                    val window = withTimeoutOrNull(4_000) { TimetableWindow.parse(client.getMeta()) }
                    if (window != null) coverage = window
                    nextCoverageCheck =
                        android.os.SystemClock.elapsedRealtime() +
                            if (window == null || window == TimetableWindow.unknown) 60_000L else 3_600_000L
                } catch (_: IOException) {
                    nextCoverageCheck = android.os.SystemClock.elapsedRealtime() + 60_000L
                }
            }
            .also { coverageJob = it }
    }

    var plannedFrom by mutableStateOf<Place?>(null)
    var plannedTo by mutableStateOf<Place?>(null)
    /** The places on the way of a shared journey, with the destination it was opened with: gone with another one. */
    private var sharedVias by mutableStateOf<Pair<Place, List<Via>>?>(null)

    private fun viasTo(to: Place) = sharedVias?.takeIf { it.first === to }?.second.orEmpty()

    /** The places on the way that the next plan goes through. */
    val askedVias: List<Via>
        get() = destination?.let(::viasTo).orEmpty()

    var travelOptions by mutableStateOf<PlanOptions?>(null)
    var highlightedLeg by mutableStateOf<Int?>(null)
    var satellite by mutableStateOf(false)
    var terrainOpen by mutableStateOf(false)
    private var centerState by mutableStateOf(coord(46.948, 7.4474))
    var center: Coord
        get() = centerState
        set(value) {
            centerState = value
            clearPendingExplicitMove()
            if (value.usable()) viewportKnown = true
        }

    private var zoomState by mutableDoubleStateOf(13.0)
    var zoom: Double
        get() = zoomState
        set(value) {
            zoomState = value
            pendingMoveZoom = null
        }

    private var bearingState by mutableDoubleStateOf(0.0)
    var bearing: Double
        get() = bearingState
        set(value) {
            bearingState = value
            pendingMoveBearing = null
        }

    private var tiltState by mutableDoubleStateOf(0.0)
    var tilt: Double
        get() = tiltState
        set(value) {
            tiltState = value
            pendingMoveTilt = null
        }

    var bounds by mutableStateOf<BBox?>(null)
    var mapReady by mutableStateOf(false)
    var mapError by mutableStateOf<String?>(null)
    var camera by mutableStateOf<MapCamera?>(null)
    var pins by mutableStateOf<List<Place>>(emptyList())
    var trails by mutableStateOf<List<MapTrail>>(emptyList())
    var hikePins by mutableStateOf<HikePins?>(null)
    var community by mutableStateOf<List<Place>>(emptyList())
    var tapped by mutableStateOf<Coord?>(null)
    var pinTarget by mutableStateOf<Boolean?>(null)
    var pinRole by mutableStateOf<String?>(null)
    var fix by mutableStateOf<Fix?>(null)
    // There is no reason to remember the coordinates of an out-of-coverage fix.
    private var outsideAt by mutableStateOf<Long?>(null)
    private val outside
        get() = outsideAt?.let { android.os.SystemClock.elapsedRealtime() - it < 120_000L } == true

    var heading by mutableStateOf<Float?>(null)
    var lockPosition by mutableStateOf(false)
    var faceForward by mutableStateOf(false)
    var waitingFor by mutableStateOf<Locate?>(null)
    private var mapChosen by mutableStateOf(false)
    // The 3D station opens over the board or trip that supplied its stop.
    val localSelection: Boolean
        get() =
            when (val page = stack.lastOrNull { it !is Panel.Station }) {
                is Panel.Board -> page.localOnly
                is Panel.TripInfo -> page.localOnly
                Panel.Nearby,
                Panel.Onboard,
                Panel.FollowRide -> true
                Panel.Details -> active?.let { publicSelection(it) } != true
                Panel.Results -> !publicRequest
                else -> false
            }

    val privateViewport: Boolean
        get() = !mapChosen || localSelection || joinPreview != null || (plannedTo != null && !publicRequest)

    val explorer = VehicleExplorer()
    val recentSigns = RecentStationSigns()
    private var clearSigns: Job? = null

    fun confirmLiveSign(text: String) {
        recentSigns.remember(text)
        clearSigns?.cancel()
        clearSigns = viewModelScope.launch {
            delay(RecentStationSigns.TTL_MS)
            recentSigns.clear()
        }
        tell("Open the nearby station in 3D within two minutes to use this sign.")
    }

    var live by mutableStateOf<VehiclesResponse?>(null)
    var liveError by mutableStateOf(false)
    private var searchText by mutableStateOf("")
    var query: String
        get() = searchText
        set(value) {
            if (value == searchText) return
            // Invalidate before Compose can schedule the replacement, including A → B → A edits.
            searchRun++
            searchBusy = false
            searchText = value
        }

    var category by mutableStateOf<Category?>(null)
        private set

    private var frameNextSearch = false

    data class GuidanceQuery(val from: Place?, val to: Place, val vias: List<Via>, val publicTrip: Boolean)

    /** A tap on a clock in the progress pill only seeds the editor. Cancel keeps the original plan. */
    data class TappedTime(val seconds: Int, val arrive: Boolean, val guidance: GuidanceQuery? = null)

    var tappedTime: TappedTime? = null
        private set

    var searchReply by mutableStateOf<SearchResults?>(null)
    var searchArea by mutableStateOf<BBox?>(null)
    var searchNear by mutableStateOf<Coord?>(null)
    var searchBusy by mutableStateOf(false)
    /** Only the latest [performSearch] owns [searchReply] and [searchBusy]. */
    private var searchRun = 0L
    /** The [searchInputs] that [searchReply] answers, once it does. */
    private var answered by mutableStateOf<List<Any?>?>(null)
    var searchAttempt by mutableIntStateOf(0)
    /**
     * The same search once more. Unlike a new [searchAttempt] what is there stays, and the list where one has scrolled
     * it.
     */
    var searchAgain by mutableIntStateOf(0)
    private var searchedAgain = 0
    /** How often a network came back. What was asked before the last time and failed is asked again, once. */
    var networkReturns by mutableIntStateOf(0)
    private var searchSince by mutableIntStateOf(0)
    private var routeSince by mutableIntStateOf(0)
    val searchWaitsForNetwork
        get() = !searchBusy && searchReply?.offline == true && networkReturns > searchSince

    val routeWaitsForNetwork
        get() = !loading && (planError == NOT_REACHED || isStillLoading(planError)) && networkReturns > routeSince

    /** How often the engine in the app had been opened when the last route failed. */
    private var routeOpened by mutableIntStateOf(0)

    /** What the last route waited for came after all: the engine in the app has just [opened] once more. */
    fun routeIsReady(opened: Int) = !loading && isStillLoading(planError) && opened > routeOpened

    var retryMap by mutableIntStateOf(0)
    var reminderRevision by mutableIntStateOf(0)
    private var lastShared: SharedTrip? = null
    /** What a link says whose places could not be asked for yet. */
    private var lastLink: JSONObject? = null
    private var lastCustom: PlanOptions? = null
    private var moveId = 0L
    private var viewportKnown = false
    private var pendingMoveTarget: Coord? = null
    private var pendingMoveZoom: Double? = null
    private var pendingMoveBearing: Double? = null
    private var pendingMoveTilt: Double? = null
    internal var routeReturnViewport: RouteReturnViewport? = null
        private set

    private var inRouteSession = false
    private var routeAutoFitCameraId: Long? = null
    private var routeAutoFitExplorerSession: Long? = null
    private var linkPlanJob: Job? = null
    private var pinJob: Job? = null
    private var linkJob: Job? = null
    private var nearestBoardJob by mutableStateOf<Job?>(null)
    val findingBoard
        get() = nearestBoardJob != null

    private var locateTimeout: Job? = null
    private var lastRequest: PlanRequest? = null
    private var planFlow by mutableStateOf(PlanFlow())
    private val publicRequest
        get() = planFlow.publicTrip

    val request
        get() = lastRequest

    private var previousConnection: Triple<Journey?, Place?, Place?>? = null
    // Compare the preferences at planning time when returning from settings.
    private var plannedPreferences: Pair<PlanOptions, Boolean>? = null

    private fun routingPreferences() = settings.prefs.options() to settings.prefs.lessOutside

    private var lastLocationWrite = 0L

    /** Where they were when the app lost the permission: the map does not open there again. */
    private var takenPlace: Coord? = null

    /** The app may not know the position any more: no later start goes back to the last one. */
    internal fun forgetLocation() {
        takenPlace = fix?.point ?: settings.startPoint() ?: takenPlace
        lastLocationWrite = 0L
        settings.forgetLocation()
    }

    private fun isTaken(at: Coord) = takenPlace?.let { metres(it, at) <= TAKEN_M } == true

    private var categoriesJob: Job? = null
    private var startupSettled = false

    internal fun ensureCategories(): Job {
        categoriesJob?.let {
            return it
        }
        return viewModelScope
            .launch {
                categories =
                    try {
                        loadCategories(getApplication())
                    } catch (_: IOException) {
                        emptyList()
                    }
            }
            .also { categoriesJob = it }
    }

    /** Called once the first map frame lands (or startup falls back) to warm non-critical offline tables. */
    internal fun onStartupSettled() {
        if (startupSettled) return
        startupSettled = true
        val app = getApplication<Application>()
        ensureCategories()
        settings.ensureCommunityApplied(app)
        DeferredEmojiCompat.ensureInitialized(app)
    }

    suspend fun initialize(context: Context, restoreKey: String? = null) {
        settings.load()
        app.omniroute.santiago.sports.SportsSpeed.refresh()
        if (ready || settings.overlays) settings.applyCommunitySettings(context)
        satellite = storage["mapView"] == "satellite"
        library.load()
        if (ready) {
            refreshChangedPreferences()
            return
        }
        if (!context.hasLocation()) forgetLocation()
        settings.startPoint()?.let {
            center = it
            zoom = 15.0
        }
        val state = taskStore.restore(restoreKey)
        if (state != null && settings.onboarded) {
            restoreTask(state)
        }
        if (camera == null) moveInternal(center, zoom, bearing, tilt, animate = false, markViewportKnown = false)
        if (!settings.onboarded && panel == null) {
            storage["onboarding"] = "started"
            push(Panel.Intro)
        }
        ready = true
    }

    fun saveTask() {
        if (ready) taskStore.schedule(snapshot())
    }

    internal fun snapshot(): SessionSnapshot {
        val saved =
            SessionSnapshot.newBuilder()
                .setKey(taskKey)
                .setSavedAtMs(System.currentTimeMillis())
                .setBearing(bearing)
                .setTilt(tilt)
                .setArriveBy(arriveBy)
                .setSheetFraction(sheetFraction)
                .setOnLine(onLine)
        if (!isTaken(center)) saved.setCenter(center).setZoom(zoom)
        endpointAccess?.let(saved::setPublicEndpoints)
        origin?.let(saved::setOrigin)
        destination?.let(saved::setDestination)
        onboard?.let(saved::setOnboard)
        time?.let(saved::setTime)
        // Stop at the first temporary screen. Back must return to the actual
        // preceding connection, never to an unrelated add-on or camera.
        for (i in 0 until minOf(stack.size, 24)) {
            // The private draft is transient. A restored editor would submit the underlying query.
            if (stack[i] == Panel.Time && tappedTime?.guidance != null) break
            saved.addPages(stack[i].savePage(stack.fractionAt(i)) ?: break)
        }
        val result = plan
        val connection = previousConnection
        val selected = connection?.first ?: active
        lastRequest?.let(saved::setRequest)
        saved.publicRequest = publicRequest
        lastLink?.let { saved.sharedLink = it.toString() }
        lastShared?.rides?.let(saved::setWantedRides)
        lastCustom?.let(saved::setCustomOptions)
        if (result != null && selected != null) {
            result.recordSelection(selected)?.let { index ->
                saved.setPlan(result).setSelection(index).setFreshAtMs(lastRefreshMs)
                (connection?.second ?: plannedFrom)?.let(saved::setPlannedFrom)
                (connection?.third ?: plannedTo)?.let(saved::setPlannedTo)
                plannedPreferences?.let { (options, outside) ->
                    saved.setRoutingPreferences(options).setLessOutside(outside)
                }
                if (joinPreview == null) highlightedLeg?.let(saved::setFocusedLeg)
            }
        }
        return saved.build()
    }

    fun discardTask() {
        taskStore.schedule(null)
    }

    internal fun restoreTask(state: SessionSnapshot, returningPanels: List<Panel>? = null) {
        val restoredPages =
            if (returningPanels == null) {
                buildList {
                    for (saved in state.pagesList.take(24)) {
                        add(saved.restorePage() ?: break)
                    }
                }
            } else emptyList()
        val restoringRoute =
            returningPanels == null &&
                ((state.hasPlan() && state.hasSelection()) || restoredPages.any { isRouteFitPanel(it) })
        if (returningPanels == null) {
            clearRouteReturnState()
            clearPendingExplicitMove()
            if (restoringRoute) inRouteSession = true
        }
        if (
            state.hasCenter() &&
                !isTaken(state.center) &&
                state.center.lat in -90.0..90.0 &&
                state.center.lon in -180.0..180.0
        ) {
            val restoredZoom = state.zoom.takeIf { it in 1.0..23.0 } ?: 13.0
            val restoredBearing = state.bearing.takeIf { it.isFinite() } ?: 0.0
            val restoredTilt = state.tilt.takeIf { it in 0.0..85.0 } ?: 0.0
            if (restoringRoute) {
                centerState = state.center
                zoomState = restoredZoom
                bearingState = restoredBearing
                tiltState = restoredTilt
            } else {
                center = state.center
                zoom = restoredZoom
                bearing = restoredBearing
                tilt = restoredTilt
            }
        }
        origin = state.origin.takeIf { state.hasOrigin() }
        destination = state.destination.takeIf { state.hasDestination() }
        tripEnds = if (state.hasPublicEndpoints()) TripEnds(origin, destination, state.publicEndpoints) else null
        onboard = state.onboard.takeIf { state.hasOnboard() }
        onLine = state.onLine
        time = state.time.takeIf { state.hasTime() }
        arriveBy = time != null && state.arriveBy
        lastRequest = state.request.takeIf { state.hasRequest() }
        val choice = state.request.choose
        windowS = choice.windowS
        tripPreferences =
            if (choice.strictWalk)
                settings.prefs.copy(
                    lessWalking = choice.lessWalking,
                    avoidHills = choice.flatter,
                    fewerChanges = choice.fewerChanges,
                    lessOutside = choice.lessOutside,
                )
            else null
        val vias = lastRequest?.viaList.orEmpty()
        val end = destination ?: state.plannedTo.takeIf { state.hasPlannedTo() }
        sharedVias = end?.let { it to vias }
        lastLink = if (state.hasSharedLink()) runCatching { JSONObject(state.sharedLink) }.getOrNull() else null
        lastCustom = state.customOptions.takeIf { state.hasCustomOptions() }
        lastShared =
            if (state.hasWantedRides() && state.hasOrigin() && end != null && state.hasTime())
                SharedTrip(
                    state.origin,
                    end,
                    state.time,
                    state.wantedRides,
                    vias,
                    state.arriveBy,
                )
            else null
        var allowed = provenance().resume(state.publicRequest, vias)
        if (allowed && state.hasRequest()) {
            allowed =
                JourneyQuery(
                        state.request,
                        wanted = lastShared?.rides,
                        cacheOnly = false,
                        source = planSource,
                    )
                    .publicTrip
        }
        if (!state.hasPlan() || !state.hasSelection()) planFlow.cancel()
        else {
            val result = state.plan
            val selection = planFlow.restoreSelection(result, state.selection, state.publicRequest, allowed)
            if (selection != null) {
                setSchedule(result, state.freshAtMs)
                active = selection
                plannedFrom = if (state.hasPlannedFrom()) state.plannedFrom else result.from
                plannedTo = if (state.hasPlannedTo()) state.plannedTo else result.to
                if (end != null && end == plannedTo) plannedTo = end
                travelOptions = lastRequest?.options ?: settings.prefs.options()
                plannedPreferences =
                    if (state.hasRoutingPreferences()) state.routingPreferences to state.lessOutside
                    else routingPreferences()
                highlightedLeg = state.focusedLeg.takeIf { state.hasFocusedLeg() && it in 0 until selection.legsCount }
                updateLiveNotice()
            }
        }
        if (returningPanels != null) {
            // Navigation inside this process retains the original panel objects.
            // A change to routing settings takes effect when its results become visible.
            stack.addAll(returningPanels.filterNot { it == Panel.FollowRide && Follow.state.value == null })
            sheetFraction = state.sheetFraction
            return
        }
        for (saved in state.pagesList.take(24)) {
            val page = saved.restorePage() ?: break
            if (page == Panel.FollowRide && Follow.state.value == null) continue
            if (page == Panel.Results && plan == null) {
                if (lastLink != null || destination != null && (origin != null || onboard != null)) routeAgain()
                break
            }
            if (page == Panel.Details && active == null) continue
            if (page is Panel.Info) pins = listOf(page.place)
            push(page)
            if (saved.sheetFraction in .1f..1f) sheetFraction = saved.sheetFraction
        }
        sheetFraction = state.sheetFraction.takeIf { it in .1f..1f } ?: .5f
        // (Android ended the app during a ride: the map would stay where one was then)
        if (panel == Panel.FollowRide) moveAlong()
        if (stack.none { isRouteFitPanel(it) } && plan == null && active == null && !loading) {
            inRouteSession = false
        }
        refreshChangedPreferences()
    }

    fun push(next: Panel) {
        cancelNearestBoard()
        terrainOpen = false
        explorer.close()
        val top = panel
        // Widget and timetable place objects can differ for the same station.
        val sameBoard =
            next is Panel.Board &&
                top is Panel.Board &&
                next.platform == top.platform &&
                next.localOnly == top.localOnly &&
                (samePlace(top.station, next.station) ||
                    (uicOf(next.station.id) != null && uicOf(next.station.id) == uicOf(top.station.id)))
        val event = AppWire.Event.Open(AppWire.Card(stack.size, next.screen), duplicate = top == next || sameBoard)
        applyNavigation(stack.transition(event, next))
    }

    /** The live guidance, with the map moving along. */
    fun openGuidance() {
        push(Panel.FollowRide)
        moveAlong()
    }

    private fun moveAlong() {
        lockPosition = true
        faceForward = true
    }

    fun back(): Boolean = pop()

    private fun pop(choosingStart: Boolean = false): Boolean {
        cancelNearestBoard()
        if (explorer.back()) return true
        val event =
            AppWire.Event.Back(
                pin = pinTarget != null,
                waiting = waitingFor != null,
                preview = joinPreview != null,
                choosingStart = choosingStart,
            )
        return applyNavigation(stack.transition(event))
    }

    private fun applyNavigation(change: AppWire.Update): Boolean {
        for (effect in change.effects) {
            when (effect) {
                AppWire.Effect.RESET_TIME -> tappedTime = null
                AppWire.Effect.ENABLE_OVERLAYS -> settings.toggleOverlays(true)
                AppWire.Effect.APPLY_COMMUNITY -> settings.ensureCommunityApplied(getApplication())
                AppWire.Effect.DISCARD_VIEWPORT -> clearRouteReturnState()
                AppWire.Effect.CANCEL_PIN -> {
                    pinTarget = null
                    pinRole = null
                }
                AppWire.Effect.CANCEL_LOCATION -> {
                    waitingFor = null
                    locateTimeout?.cancel()
                }
                AppWire.Effect.CLOSE_PREVIEW -> closeJoinPreview()
                AppWire.Effect.END_INTRO -> settings.completeIntro()
                AppWire.Effect.CLEAR_RESULTS -> {
                    plannedTo?.let { if (getApplication<Application>().forgetDeparture(it.name)) reminderRevision++ }
                    clearResult()
                    if (hikePins != null) {
                        hikePins = null
                        trails = emptyList()
                    }
                }
                AppWire.Effect.CLEAR_HIGHLIGHT -> highlightedLeg = null
                AppWire.Effect.RESTORE_CONNECTION -> {
                    previousConnection?.let { (selected, a, b) ->
                        active = selected
                        plannedFrom = a
                        plannedTo = b
                    }
                    previousConnection = null
                }
                AppWire.Effect.CLEAR_SERVICE -> trip = null
                AppWire.Effect.SAVE_COMMUNITY -> settings.captureCommunitySettings(getApplication())
                AppWire.Effect.CLEAR_ADDON -> {
                    trails = emptyList()
                    pins = emptyList()
                    tapped = null
                    hikePins = null
                }
                AppWire.Effect.CLEAR_SEARCH -> {
                    searchReply = null
                    pins = emptyList()
                }
                AppWire.Effect.CLEAR_PLACE -> {
                    pinJob?.cancel()
                    pins = emptyList()
                }
                AppWire.Effect.RETURN_OUTING -> if (returnToOuting()) return true
                AppWire.Effect.SHOW_MATCHES -> pins = searchReply?.items.orEmpty()
                AppWire.Effect.SHOW_PIN -> pins = listOf((panel as Panel.Info).place)
                AppWire.Effect.FIT_ROUTE -> moveRouteFit()
                AppWire.Effect.FIT_BOARD -> move((panel as Panel.Board).station.pos, maxOf(zoom, 15.5))
                AppWire.Effect.FOLLOW -> moveAlong()
                AppWire.Effect.RESTORE_VIEWPORT -> {
                    if (
                        active == null &&
                            trip == null &&
                            pins.isEmpty() &&
                            trails.isEmpty() &&
                            hikePins == null &&
                            canRestoreRouteViewport()
                    ) {
                        restoreRouteReturnViewport()
                    } else clearRouteReturnState()
                }
                AppWire.Effect.REFRESH_PREFERENCES -> refreshChangedPreferences()
                // A single Compose stack covers the map. There is no separate map tab to reveal.
                AppWire.Effect.FREE_MAP,
                AppWire.Effect.DISMISS_SEARCH -> Unit
                AppWire.Effect.CLEAR_ADDRESS,
                AppWire.Effect.DROP_PAGE,
                AppWire.Effect.OPEN_PAGE,
                AppWire.Effect.FREE_MAP_LIST,
                AppWire.Effect.RAISE_SHEET,
                AppWire.Effect.CLOSE_TRIP -> Unit
            }
        }
        return change.handled
    }

    private fun refreshChangedPreferences() {
        if (plannedPreferences == null || plannedPreferences == routingPreferences()) return
        if (destination == null || editingGuidance) return
        // Hide the stale option immediately even if getting a fresh GPS fix
        // requires another permission request.
        clearForPlan(destination)
        route()
    }

    fun applyTravelPreferences(next: Preferences, save: Boolean = true) {
        val replan = next != routePreferences && destination != null && !editingGuidance
        val defaults = if (save) next else next.withPriorities(settings.prefs)
        tripPreferences = next.takeIf { it != defaults }
        if (defaults != settings.prefs) settings.update(defaults)
        if (replan) {
            clearForPlan(destination)
            route()
        } else back()
    }

    fun collapse() {
        sheetFraction = .12f
    }

    fun expand() {
        sheetFraction = .61f
    }

    fun clearResult() {
        joinPreview = null
        lastLink = null
        lastShared = null
        lastCustom = null
        if (plannedTo != null) {
            recentSigns.clear()
            clearSigns?.cancel()
        }
        linkPlanJob?.cancel()
        linkPlanJob = null
        highlightedLeg = null
        loading = false
        loadingTimetable = false
        planError = null
        plan = null
        timetable = null
        liveStaleAt = null
        lastRefreshMs = 0L
        liveReader = null
        active = null
        plannedFrom = null
        plannedTo = null
        lastRequest = null
        planFlow.cancel()
        travelOptions = null
        plannedPreferences = null
        previousConnection = null
    }

    private data class OutingReturn(val to: Place, val state: SessionSnapshot, val panels: List<Panel>)

    private var outingReturn: OutingReturn? = null

    private var tripEnds: TripEnds? = null
    private val endpointAccess: Boolean?
        get() = tripEnds?.boundTo(origin, destination)

    private fun provenance() =
        CatalogueSelection(origin, destination, askedVias, endpointAccess) { point ->
            library.places.any { samePlace(it.place, point) || point.hasPos() && it.place.pos == point.pos }
        }

    private fun publicSelection(journey: Journey, effect: Effect.Follow? = null): Boolean =
        provenance()
            .journey(
                granted = publicRequest,
                current = plannedFrom == origin && plannedTo == destination,
                held = joinPreview != null || previousConnection != null,
                listed = plan?.let { journey in it.journeysList || it.hasWalkOnly() && it.walkOnly == journey } == true,
                vias = journey.viaList,
                follow = effect?.let { (it.journey === active) to (it.from == plannedFrom && it.to == plannedTo) },
            )

    val publicReminder: Boolean
        get() = active?.let { publicSelection(it) } == true

    fun publicFollow(effect: Effect.Follow): Boolean = publicSelection(effect.journey, effect)

    val publicSportsTrip: Boolean
        get() =
            lastRequest?.let {
                provenance()
                    .sports(
                        granted = publicRequest,
                        matches =
                            it.from == origin?.publicOriginRef() && it.to == destination?.asRef()?.stationIdOnly(),
                        direct = it.viaCount == 0,
                    )
            } == true

    fun sportDirections(place: Place) {
        val sport = panel as? Panel.Addon ?: return
        if (sport.sportsMemory == null) return
        temporaryDirections(place) {}
    }

    fun exploreDirections(place: Place, at: Int?, arrive: Boolean) {
        if (panel !is Panel.Explore) return
        temporaryDirections(place) {
            origin = null
            onboard = null
            time = at
            arriveBy = arrive
        }
    }

    /** Back restores the outing and its map, including any journey underneath a mountain connection. */
    private inline fun temporaryDirections(place: Place, prepare: () -> Unit) {
        val previous = OutingReturn(place, snapshot(), stack.toList())
        prepare()
        choose(place)
        outingReturn = previous
    }

    /** A Ski day has already asked for this exact connection. Keep the sports panel under its results. */
    fun showSkiJourney(trip: app.omniroute.santiago.sports.SkiDayJourney) {
        if ((panel as? Panel.Addon)?.id != "ski") return
        val previous = OutingReturn(trip.to, snapshot(), stack.toList())
        clearWorkspace(keepRouteSession = true)
        outingReturn = previous
        gesture()
        tripEnds = TripEnds(trip.from, trip.to, trip.publicTrip)
        origin = trip.from
        destination = trip.to
        onboard = null
        sharedVias = null
        time = trip.request.time
        arriveBy = trip.request.arriveBy
        routeSince = networkReturns
        plannedFrom = trip.from
        plannedTo = trip.to
        planFlow.restore(trip.result, provenance().resume(trip.publicTrip, trip.request.viaList))
        lastRequest = trip.request
        travelOptions = trip.request.options
        plannedPreferences = routingPreferences()
        setSchedule(trip.result)
        showResults(Follow.state.value != null)
        details(trip.journey)
    }

    private fun clearForPlan(to: Place?) {
        val returning = outingReturn?.takeIf { to != null && samePlace(it.to, to) }
        clearWorkspace(keepRouteSession = true)
        outingReturn = returning
    }

    private fun returnToOuting(): Boolean {
        val previous = outingReturn ?: return false
        val sport = previous.panels.last() as? Panel.Addon
        outingReturn = null
        if (sport != null && settings.addons[sport.id] != true) return false
        clearWorkspace(keepRouteSession = false)
        restoreTask(previous.state, previous.panels)
        gesture()
        move(center, zoom, bearing, tilt, animate = false)
        return true
    }

    fun closeResults() {
        // Closing a temporary plan returns to the activity underneath it.
        // A direct detail opened from a ride or a mountain route has no list.
        if (panel == Panel.Details && stack.size > 1 && stack[stack.lastIndex - 1] != Panel.Results) {
            back()
            return
        }
        if (outingReturn != null || Panel.FollowRide in stack) {
            if (panel == Panel.Details) back()
            if (panel == Panel.Results) back()
        } else resetRoute()
    }

    fun home() {
        val shouldRestore = shouldRestoreFromWorkspace()
        clearWorkspace(keepRouteSession = shouldRestore)
        if (shouldRestore) restoreRouteReturnViewport()
    }

    private fun clearWorkspace(keepRouteSession: Boolean) {
        cancelNearestBoard()
        outingReturn = null
        explorer.close()
        if (stack.any { it is Panel.Addon && (it.id == "events" || it.id == "places") })
            settings.captureCommunitySettings(getApplication())
        pinJob?.cancel()
        linkJob?.cancel()
        locateTimeout?.cancel()
        waitingFor = null
        clearResult()
        trip = null
        stack.clear()
        tappedTime = null
        pins = emptyList()
        trails = emptyList()
        hikePins = null
        tapped = null
        pinTarget = null
        pinRole = null
        if (!keepRouteSession) clearRouteReturnState()
    }

    fun resetRoute() {
        tripEnds = null
        resetRouteState(restoreRouteViewport = true, keepRouteSession = false)
    }

    private fun resetRouteState(restoreRouteViewport: Boolean, keepRouteSession: Boolean) {
        val shouldRestore = restoreRouteViewport && shouldRestoreFromWorkspace()
        clearWorkspace(keepRouteSession = keepRouteSession || shouldRestore)
        destination = null
        origin = null
        onboard = null
        time = null
        windowS = 0
        tripPreferences = null
        arriveBy = false
        if (shouldRestore) restoreRouteReturnViewport()
    }

    private fun isRouteFitPanel(current: Panel? = panel): Boolean =
        current == Panel.Results || current == Panel.Details || current is Panel.TripInfo

    private fun effectivePanel(): Panel? = stack.lastOrNull { !it.overMap }

    private fun inProtectedSession(): Boolean = outingReturn != null || Panel.FollowRide in stack

    private fun clearPendingExplicitMove() {
        pendingMoveTarget = null
        pendingMoveZoom = null
        pendingMoveBearing = null
        pendingMoveTilt = null
    }

    private fun clearRouteReturnState() {
        routeReturnViewport = null
        inRouteSession = false
        routeAutoFitCameraId = null
        routeAutoFitExplorerSession = null
    }

    private fun currentViewportSnapshot(): RouteReturnViewport? {
        if (!viewportKnown) return null
        val point = pendingMoveTarget?.takeIf { it.usable() } ?: center
        if (!point.usable()) return null
        val level =
            (pendingMoveZoom?.takeIf { it.isFinite() } ?: zoom)
                .takeIf { it.isFinite() }
                ?.coerceIn(MIN_CAMERA_ZOOM, MAX_CAMERA_ZOOM) ?: return null
        val direction = (pendingMoveBearing?.takeIf { it.isFinite() } ?: bearing).takeIf { it.isFinite() } ?: 0.0
        val pitch =
            (pendingMoveTilt?.takeIf { it.isFinite() } ?: tilt).takeIf { it.isFinite() }?.coerceIn(0.0, 60.0) ?: 0.0
        return RouteReturnViewport(point, level, direction, pitch)
    }

    private fun canRestoreRouteViewport(): Boolean =
        !inProtectedSession() &&
            !lockPosition &&
            !explorer.active &&
            routeReturnViewport != null &&
            routeAutoFitCameraId != null &&
            camera?.id == routeAutoFitCameraId &&
            routeAutoFitExplorerSession == explorer.session

    private fun shouldRestoreFromWorkspace(): Boolean = canRestoreRouteViewport() && stack.any { isRouteFitPanel(it) }

    private fun restoreRouteReturnViewport(): Boolean {
        val saved = routeReturnViewport ?: return false
        clearRouteReturnState()
        if (!saved.center.usable()) return false
        moveInternal(
            point = saved.center,
            level = saved.zoom,
            direction = saved.bearing,
            pitch = saved.tilt,
            fit = false,
            animate = true,
            revealOnly = false,
            markViewportKnown = true,
            explicitRouteFit = false,
        )
        return true
    }

    private fun moveRouteFit() {
        moveInternal(fit = true, explicitRouteFit = true)
    }

    fun move(
        point: Coord? = null,
        level: Double? = null,
        direction: Double? = null,
        pitch: Double? = null,
        fit: Boolean = false,
        animate: Boolean = true,
        revealOnly: Boolean = false,
    ) {
        moveInternal(point, level, direction, pitch, fit, animate, revealOnly, markViewportKnown = true)
    }

    /** Closes the station list and flies the tilted map straight to a 3D station so its level picker appears. */
    fun showStationOnMap(pos: Coord) {
        home()
        move(point = pos, level = 16.8, direction = 0.0, pitch = 45.0, animate = true)
    }

    private fun moveInternal(
        point: Coord? = null,
        level: Double? = null,
        direction: Double? = null,
        pitch: Double? = null,
        fit: Boolean = false,
        animate: Boolean = true,
        revealOnly: Boolean = false,
        markViewportKnown: Boolean = true,
        explicitRouteFit: Boolean = false,
    ) {
        val routeFitRequested = fit && point == null && (explicitRouteFit || isRouteFitPanel(effectivePanel()))
        val trackRouteReturn = routeFitRequested && !inProtectedSession()
        if (routeFitRequested) {
            if (!inRouteSession) {
                routeReturnViewport = if (trackRouteReturn) currentViewportSnapshot() else null
                inRouteSession = true
            }
            clearPendingExplicitMove()
            if (!trackRouteReturn) {
                routeAutoFitCameraId = null
                routeAutoFitExplorerSession = null
            }
        } else {
            routeAutoFitCameraId = null
            routeAutoFitExplorerSession = null
            if (!fit) {
                if (!revealOnly) {
                    point?.takeIf { it.usable() }?.let { pendingMoveTarget = it }
                    level?.takeIf { it.isFinite() }?.let { pendingMoveZoom = it }
                    direction?.takeIf { it.isFinite() }?.let { pendingMoveBearing = it }
                    pitch?.takeIf { it.isFinite() }?.let { pendingMoveTilt = it }
                    if (markViewportKnown && point?.usable() == true) {
                        viewportKnown = true
                    }
                }
            } else {
                clearPendingExplicitMove()
            }
        }
        if (point != null || fit) mapChosen = false
        val next = MapCamera(++moveId, point, level, direction, pitch, fit, animate, revealOnly = revealOnly)
        camera = next
        if (trackRouteReturn) {
            routeAutoFitCameraId = next.id
            routeAutoFitExplorerSession = explorer.session
        }
    }

    fun mapGesture() {
        cancelNearestBoard()
        frameNextSearch = false
        mapChosen = true
        clearPendingExplicitMove()
        routeAutoFitCameraId = null
        routeAutoFitExplorerSession = null
        if (center.usable()) viewportKnown = true
        gesture()
    }

    fun gesture() {
        lockPosition = false
        faceForward = false
    }

    fun position(next: Fix) {
        if (!next.current || next.elapsed < (outsideAt ?: fix?.elapsed ?: 0L)) return
        if (!next.point.inSwitzerland()) {
            val newlyOutside = outsideAt == null
            outsideAt = next.elapsed
            fix = null
            if (panel != Panel.FollowRide) gesture()
            if (waitingFor != null) {
                locateTimeout?.cancel()
                locationDenied(outsideMap = true)
            } else if (newlyOutside) tell("You are outside Switzerland")
            return
        }
        outsideAt = null
        fix = next
        if (ready && (next.elapsed - lastLocationWrite > 45_000L || lastLocationWrite == 0L)) {
            settings.rememberLocation(next.point.lat, next.point.lon)
            takenPlace = null
            lastLocationWrite = next.elapsed
        }
        if (waitingFor != null) {
            val reason = waitingFor!!
            if (next.accuracy > 200 && next.ageMillis > 10_000) return
            waitingFor = null
            locateTimeout?.cancel()
            locate(reason)
        } else if (lockPosition && panel != Panel.FollowRide) {
            move(next.point, direction = if (faceForward) (next.course ?: heading)?.toDouble() else null)
        }
    }

    fun locate(reason: Locate) {
        cancelNearestBoard()
        if (outside && getApplication<Application>().hasLocation()) {
            waitingFor = reason
            locationDenied(outsideMap = true)
            return
        }
        val last = fix?.takeIf { it.current }
        if (last == null || !getApplication<Application>().hasLocation()) {
            waitingFor = reason
            if (!getApplication<Application>().hasLocation()) send(Effect.AskLocation) else waitForLocation()
            return
        }
        waitingFor = null
        when (reason) {
            Locate.Center -> {
                faceForward = lockPosition && !faceForward
                lockPosition = true
                move(last.point, maxOf(zoom, 16.0), if (faceForward) (last.course ?: heading ?: 0f).toDouble() else 0.0)
            }
            Locate.Start,
            is Locate.PlanStart -> {
                origin = null
                onboard = null
                if (panel is Panel.Search) pop(choosingStart = true)
                if (destination != null) route() else move(last.point, 16.0)
            }
            Locate.Nearby -> {
                move(last.point, 15.5)
                push(Panel.Nearby)
            }
            Locate.Onboard -> {
                move(last.point, 15.5)
                push(Panel.Onboard)
            }
        }
    }

    fun waitForLocation() {
        locateTimeout?.cancel()
        locateTimeout = viewModelScope.launch {
            delay(if (waitingFor is Locate.PlanStart) 5_000 else 12_000)
            if (waitingFor != null) {
                val app = getApplication<Application>()
                val lm = app.getSystemService(android.location.LocationManager::class.java)
                val enabled =
                    lm != null &&
                        runCatching {
                                androidx.core.location.LocationManagerCompat.isLocationEnabled(lm)
                            }
                            .getOrDefault(false)
                locationDenied(timedOut = enabled && app.hasLocation())
            }
        }
    }

    fun locationDenied(timedOut: Boolean = false, outsideMap: Boolean = false) {
        val reason = waitingFor ?: return
        waitingFor = null
        if (destination != null && (reason is Locate.PlanStart || reason == Locate.Start)) {
            if (reason is Locate.PlanStart && reason.mapCentre?.inSwitzerland() == true) {
                origin = coordinatePlace(reason.mapCentre, "Map centre")
                if (outsideMap) tell("You are outside Switzerland")
                route()
                return
            }
            search(true)
        }
        tell(
            if (outsideMap) "You are outside Switzerland"
            else if (timedOut) "No location fix yet. Try again outdoors or choose a starting point."
            else "Choose a starting point or enable location in Android settings.",
        )
    }

    fun search(start: Boolean, text: String = "", role: String? = null) {
        // A late fix must not dismiss an endpoint the passenger is choosing.
        waitingFor = null
        locateTimeout?.cancel()
        if (panel is Panel.Search) stack.removeAt(stack.lastIndex)
        searchRun++
        answered = null
        SearchFill.clear()
        query = text.take(200)
        frameNextSearch = false
        category = null
        searchArea = null
        searchNear =
            searchOrigin(
                center,
                bounds,
                fix?.takeIf { it.current }?.point,
                origin,
                pickingDestination = !start && role == null,
            )
        searchReply = null
        searchBusy = false
        pins = emptyList()
        push(Panel.Search(start, role))
        ensureCategories()
    }

    fun showCategory(c: Category) {
        if (panel !is Panel.Search) search(false)
        frameNextSearch = true
        category = c
        query = ""
        searchReply = null
        searchArea = null
        pins = emptyList()
        if (settings.prefs.searchHistory) library.category(c.id, c.label)
    }

    fun showNamedPlaces(c: Category, places: List<Place>) {
        searchArea = null
        searchReply = searchReply?.copy(items = places, category = c)
        category = c
        pins = places
        frameNextSearch = true
        frameSearchOnce(places)
    }

    fun closeCategory() {
        frameNextSearch = false
        category = null
        query = ""
        searchArea = null
        searchReply = null
        pins = emptyList()
    }

    private fun frameSearchOnce(places: List<Place>) {
        if (!frameNextSearch || category == null || panel !is Panel.Search) return
        frameNextSearch = false
        if (searchArea != null) return
        val points = searchFrame(places)
        if (points.isNotEmpty()) {
            gesture()
            clearPendingExplicitMove()
            routeAutoFitCameraId = null
            routeAutoFitExplorerSession = null
            camera = MapCamera(++moveId, fit = true, searchPoints = points)
        }
    }

    suspend fun performSearch() {
        val run = ++searchRun
        val inputs = searchInputs()
        fun reply() = searchResponse(run, searchRun, inputs, searchInputs())
        val again = searchAgain != searchedAgain && answered == inputs
        searchedAgain = searchAgain
        searchSince = networkReturns
        val text = query.trim()
        val fill = SearchFill.snapshot(text)
        if (categories.isEmpty() && (category != null || text.isNotBlank())) {
            ensureCategories().join()
            currentCoroutineContext().ensureActive()
            if (reply()?.getBoolean("accept") != true) return
        }
        val cat = category ?: matchCategory(categories, text)
        if (!again) answered = null
        // The map list for a name search already has matching pins. Keep them while
        // the broader map request runs, including on return from a place card.
        if (category == null && !again) {
            searchReply = if (cat == null) searchReply?.narrowed(text, searchArea) else null
            pins = searchReply?.items.orEmpty()
        }
        val plan = searchPlan(text, category != null)
        searchBusy = plan?.getBoolean("active") == true
        if (!searchBusy || plan == null) {
            searchReply = null
            pins = emptyList()
            return
        }
        try {
            delay(plan.getLong("delay"))
            if (reply()?.getBoolean("accept") != true) return
            val result =
                lookup(
                    client,
                    getApplication(),
                    text,
                    searchNear ?: center,
                    cat,
                    searchArea,
                    here = fix?.takeIf { it.current }?.point,
                    categories = categories,
                    fill = fill,
                    // Only a view chosen by hand can leave the phone. A search keeps its
                    // original centre even after the map follows a fix or a selected pin.
                    publicMap =
                        center.takeIf {
                            mapChosen &&
                                fix == null &&
                                origin == null &&
                                destination == null &&
                                searchNear == it &&
                                (searchArea == null || searchArea == bounds) &&
                                library.places.none { saved -> saved.place.pos == it }
                        },
                )
            currentCoroutineContext().ensureActive()
            // The page can change before the frame which cancels this request.
            if (reply()?.getBoolean("accept") != true) return
            searchReply = result
            answered = inputs
            pins = result.items
            frameSearchOnce(result.items)
            // A cancelled lookup can finish after its successor has started.
        } finally {
            if (reply()?.getBoolean("owner") == true) searchBusy = false
        }
    }

    /** What the screen restarts a search for; a reply for anything else is out of date. */
    private fun searchInputs() =
        listOf(stack.lastOrNull { it is Panel.Search }, query, category, searchArea, searchAttempt)

    /**
     * The search on screen has no reply yet. Unlike [searchBusy] it says so in the very frame that shows a new letter:
     * [performSearch] only starts after that one. A reply that found nothing is a reply.
     */
    val searchWaiting: Boolean
        get() =
            searchBusy && answered == null ||
                stack.any { it is Panel.Search } &&
                    (searchPlan(query, category != null)?.getBoolean("active") == true) &&
                    (searchReply == null || searchInputs() != answered)

    /** [searchReply] for the text on screen now. Until its own is here, one to an older text counts where it fits. */
    fun replyInSight(): SearchResults? {
        val reply = searchReply
        if (reply == null || category != null || searchInputs() == answered) return reply
        val text = query.trim()
        return if (matchCategory(categories, text) == null) reply.narrowed(text, searchArea) else null
    }

    fun choose(place: Place, start: Boolean = false, role: String? = null, localOnly: Boolean = localSelection) {
        if (role == VIA_ROLE) {
            if (panel is Panel.Search) back()
            addVia(place)
            return
        }
        if (role != null) {
            if (!library.savePlace(place, role)) tell("Could not save this place.")
            if (panel is Panel.Search) back()
            return
        }
        if (settings.prefs.searchHistory) library.remember(place)
        gesture()
        val keepHike = hikePins?.takeIf { it.includes(if (start) destination else place) }
        val trail = if (hikePins == null || keepHike != null) trails else emptyList()
        if (localOnly) tripEnds = if (start) TripEnds(place, destination, false) else TripEnds(origin, place, false)
        clearForPlan(if (start) destination else null)
        if (start) {
            origin = place
            onboard = null
        } else destination = place
        // The incoming route will fit both ends. Flying to the destination now
        // would interrupt the gesture twice, first here and again as the plan lands.
        if (destination != null) route() else if (place.hasPos()) move(place.pos, maxOf(zoom, 15.0))
        trails = trail
        hikePins = keepHike?.copy(cursor = null)
    }

    /** There is a trip with room for one more place on the way. */
    val takesVia: Boolean
        get() = destination != null && askedVias.size < MAX_VIAS

    /** The list of the places on the way is open. */
    var editingVias by mutableStateOf(false)

    /** One more place on the way, after the last. */
    fun addVia(place: Place) {
        if (!takesVia) return
        setVias(askedVias + Via.newBuilder().setPlace(place.asRef().toBuilder().setName(place.name)).build())
    }

    /** The trip goes through [vias] from now on, and all else about it stays. */
    fun setVias(vias: List<Via>) {
        val goal = destination ?: return
        sharedVias = goal to vias
        // (where someone goes on the way is nobody else's to know)
        tripEnds = TripEnds(origin, goal, false)
        route()
    }

    fun toggleFavorite(place: Place) {
        val existing = library.places.find { samePlace(it.place, place) }
        if (existing == null) {
            if (!library.savePlace(place, "fav")) tell("You can save up to 30 places.")
        } else if (existing.role == "fav") library.removePlace(existing.id) else push(Panel.Saved)
    }

    fun chooseOnMap(search: Panel.Search) {
        pop(choosingStart = search.start)
        pinTarget = search.start
        pinRole = search.role
    }

    fun placeTapped(place: Place) {
        val selection = pinTarget
        val search = panel as? Panel.Search
        if (selection != null) {
            val role = pinRole
            pinTarget = null
            pinRole = null
            choose(place, selection, role)
        } else if (search != null && (search.start || search.role != null)) {
            choose(place, search.start, search.role)
        } else if (place.id.startsWith("pl:") && (panel as? Panel.Addon)?.id != "places") {
            show(place)
        } else if (place.id.startsWith("ev:") || place.id.startsWith("pl:")) {
            val id = if (place.id.startsWith("ev:")) "events" else "places"
            push(Panel.Addon(id, place))
        } else show(place)
    }

    fun startFromHistory(saved: Recent) {
        if (!settings.prefs.searchHistory) return
        saved.category?.let { key ->
            ensureCategories()
            val match = categories.find { it.id == key || it.label == saved.label }
            if (match != null) showCategory(match) else search(false, saved.label)
            return
        }
        val place = saved.destination ?: return
        val search = panel as? Panel.Search
        if (saved.origin != null && search?.start != true && search?.role == null) {
            origin = saved.origin
            onboard = null
            time = null
            windowS = 0
            tripPreferences = null
            arriveBy = false
        }
        choose(place, search?.start == true, search?.role, localOnly = true)
    }

    internal fun cancelNearestBoard() {
        nearestBoardJob?.cancel()
        nearestBoardJob = null
    }

    /**
     * The launcher shortcut opens a board, unlike the dock's list. Show that list first so Back, a map gesture or
     * choosing another stop can always take precedence over a late fix.
     */
    fun launchDepartures() {
        waitingFor = null
        locateTimeout?.cancel()
        pinTarget = null
        pinRole = null
        push(Panel.Nearby)
        val app = getApplication<Application>()
        val fallback = center
        val task =
            viewModelScope.launch(start = CoroutineStart.LAZY) {
                val here =
                    if (app.hasLocation())
                        withTimeoutOrNull(5_000) {
                            snapshotFlow { fix?.takeIf { it.current }?.point to outside }
                                .first { (point, elsewhere) -> point != null || elsewhere }
                                .first
                        }
                    else null
                val at = here ?: fallback
                val closest = nearestStops(app, at, 1).firstOrNull()
                ensureActive()
                nearestBoardJob = null
                if (panel != Panel.Nearby) return@launch
                if (closest != null && closest.withinBoardRange()) {
                    show(closest, localOnly = true)
                    if (here == null) tell("Showing departures near the map centre.")
                } else if (here != null) {
                    move(here, 15.5)
                    tell("No stop within 1 km of you.")
                } else tell("No stop within 1 km of the map’s centre.")
            }
        nearestBoardJob = task
        task.start()
    }

    fun launchShortcut(key: String, id: String? = null) {
        val savedPlace = if (key == "home" || key == "work") library.places.find { it.role == key } else null
        val recentItem =
            if (key == "recent" && settings.prefs.searchHistory)
                library.recents.find { it.id == id && it.destination != null }
            else null
        val startsRoute = savedPlace != null || (recentItem != null && recentItem.category == null)
        resetRouteState(restoreRouteViewport = !startsRoute, keepRouteSession = startsRoute && inRouteSession)
        when (key) {
            "home",
            "work" -> if (savedPlace == null) search(false, role = key) else choose(savedPlace.place)
            "recent" -> if (recentItem == null) search(false) else startFromHistory(recentItem)
        }
    }

    fun swap() {
        val to = destination ?: return
        val from = origin ?: fix?.takeIf { it.current }?.let { coordinatePlace(it.point, "Your location") }
        if (from == null) {
            clearWorkspace(keepRouteSession = true)
            origin = to
            onboard = null
            destination = null
            search(false)
            return
        }
        val vias = askedVias.reversed()
        origin = to
        destination = from
        onboard = null
        if (vias.isNotEmpty()) {
            sharedVias = from to vias
            tripEnds = TripEnds(to, from, false)
        }
        route()
    }

    fun show(place: Place, platform: String? = null, localOnly: Boolean = localSelection) {
        gesture()
        if (place.hasPos())
            move(
                place.pos,
                maxOf(zoom, if (place.isStation) 16.2 else 15.5),
                revealOnly = !place.isStation,
            )
        if (place.isStation) push(Panel.Board(place, platform, localOnly))
        else {
            if (panel is Panel.Info) back()
            if (panel !is Panel.Search || place !in pins) pins = listOf(place)
            push(Panel.Info(place))
        }
    }

    fun station(id: String) = openStation(id, null)

    /**
     * Swiss base-map labels carry the public UIC. A small number of station symbols use a different number from the
     * timetable, so the web app also tries a nearby platform.
     */
    fun mapStation(id: String, point: Coord) = openStation(id, point)

    private fun openStation(id: String, labelPoint: Coord?) {
        cancelNearestBoard()
        val localOnly = localSelection
        val app = getApplication<Application>()
        val task =
            viewModelScope.launch(start = CoroutineStart.LAZY) {
                val stop =
                    lookupStop(app, id)
                        ?: labelPoint?.let { at ->
                            nearestStops(app, at, 1).firstOrNull()?.takeIf { it.hasDistM() && it.distM in 0..150 }
                        }
                ensureActive()
                nearestBoardJob = null
                if (stop != null) show(stop, localOnly = localOnly) else tell("Stop not found")
            }
        nearestBoardJob = task
        task.start()
    }

    /** The place of a pin that was let go there; null, and said so: no pin can stand there. */
    private fun droppedPin(point: Coord): Place? {
        if (!point.inSwitzerland()) {
            tell("Pins can only be placed in Switzerland.")
            return null
        }
        pinJob?.cancel()
        gesture()
        pinTarget = null
        return coordinatePlace(
            point,
            "Dropped pin",
            "%.5f, %.5f".format(java.util.Locale.ROOT, point.lat, point.lon),
        )
    }

    /** A pin of the trip on the map was let go at another place: it is planned again, and all else about it stays. */
    fun movePin(pin: TripPin, point: Coord) {
        val vias = active?.viaList ?: askedVias
        if (pin is TripPin.Via && (pin.index !in vias.indices || destination == null)) return
        val place = droppedPin(point) ?: return
        when (pin) {
            TripPin.Start -> choose(place, start = true)
            TripPin.End -> {
                sharedVias = place to vias
                choose(place)
            }
            is TripPin.Via -> {
                val moved = PlaceRef.newBuilder().setName(place.name).setPos(point)
                setVias(
                    vias.mapIndexed { i, via ->
                        if (i == pin.index) via.toBuilder().setPlace(moved).build() else via
                    },
                )
            }
        }
    }

    fun dropped(point: Coord, start: Boolean? = null) {
        val pin = droppedPin(point) ?: return
        if (start != null) {
            val role = pinRole
            pinRole = null
            choose(pin, start, role)
            return
        }
        if (panel is Panel.Info) back()
        show(pin)
        pinJob = viewModelScope.launch {
            try {
                val match = client.reverse(ReverseRequest.newBuilder().setPos(point).build())
                if (panel == Panel.Info(pin) && match.name.isNotBlank()) {
                    val exact = match.toBuilder().setPos(point).build()
                    stack[stack.lastIndex] = Panel.Info(exact)
                    pins = listOf(exact)
                }
            } catch (_: IOException) {
                /* a coordinate is usable on its own */
            }
        }
    }

    fun fromRide(ref: OnboardRef, label: String) {
        clearForPlan(destination)
        onboard = ref
        onLine = label
        origin = null
        time = null
        windowS = 0
        tripPreferences = null
        arriveBy = false
        if (destination != null) route() else search(false)
    }

    fun inspectVehicle(vehicle: Vehicle) {
        if (vehicle.tripId.isBlank()) return
        gesture()
        explorer.inspect(vehicle, live?.t)
    }

    fun ride(tripId: String, serviceDate: String, quayId: String? = null, localOnly: Boolean = localSelection) {
        trip = null
        push(Panel.TripInfo(TripRequest.newBuilder().setId(tripId).setDate(serviceDate).build(), quayId, localOnly))
    }

    /** "Have you been to …?", until they answer or put it away. */
    class ViaQuestion(val via: Via, val answer: (Boolean) -> Unit)

    var viaQuestion by mutableStateOf<ViaQuestion?>(null)
        private set

    fun dismissViaQuestion() {
        viaQuestion = null
    }

    /**
     * Asks whether they have been at each place on the way where only they can know, from the first up to one they have
     * not been to. [then] gets how many they have been at, null if without a position there was nothing to ask by, and
     * is not called when they put the question away.
     */
    private fun askVias(asking: TimelineWire.Asking, been: Int = 0, then: (Int?) -> Unit) {
        viaQuestion = null
        val trip = Follow.state.value ?: return
        if (!trip.asks(been, asking, EngineClock.nowMs())) return then(been.takeIf { it > 0 || trip.gps })
        viaQuestion =
            ViaQuestion(trip.journey.getVia(been)) { yes ->
                viaQuestion = null
                val same = Follow.state.value?.startedAtMs == trip.startedAtMs
                if (same) if (yes) askVias(asking, been + 1, then) else then(been)
            }
    }

    /** Another way from where they are. */
    fun resumeDirections() =
        askVias(TimelineWire.Asking(fromHere = true)) { been -> Follow.state.value?.let { resume(it, been ?: 0) } }

    private var takingOffer: Job? = null

    /** "Update route". The offer is used up only once they have answered; one that has gone is planned anew. */
    fun takeRideOffer() {
        val offer = Follow.rideOffer
        askVias(TimelineWire.Asking(onBoard = true)) { been ->
            if (takingOffer?.isActive != true)
                takingOffer = viewModelScope.launch {
                    val taken =
                        if (offer == null) RideTaken.GONE
                        else Follow.acceptRideOffer(getApplication<Application>(), offer, been)
                    when (taken) {
                        RideTaken.TAKEN -> {
                            joinPreview = null
                            lockPosition = true
                            faceForward = true
                        }
                        RideTaken.TOO_LATE ->
                            tell(
                                AppLocalization.format(
                                    "{1} no longer gets you there in time: route not changed",
                                    offer?.line.orEmpty(),
                                ),
                            )
                        RideTaken.FAILED -> tell("Couldn’t update the route. Try again.")
                        RideTaken.GONE -> {
                            tell("That connection is no longer available. Here are the alternatives.")
                            Follow.state.value?.let { resume(it, been ?: 0) }
                        }
                        RideTaken.ENDED -> {}
                    }
                }
        }
    }

    private fun resume(state: FollowState, been: Int) {
        val request =
            Follow.replanRequest(been)
                ?: run {
                    tell("Waiting for your location")
                    return
                }
        fun PlaceRef.endpoint(label: String) =
            coordinatePlace(pos, name.ifBlank { label })
                .toBuilder()
                .setId(id)
                .apply {
                    if (id.startsWith("st:")) kind = PlaceKind.PLACE_KIND_STATION
                }
                .build()
        origin = if (request.hasFrom()) request.from.endpoint("Your location") else null
        onboard = if (request.hasOnboard()) request.onboard else null
        onLine =
            state.journey.legsList
                .firstOrNull { request.hasOnboard() && it.hasRide() && it.ride.tripId == request.onboard.tripId }
                ?.ride
                ?.line
                ?.name
                .orEmpty()
        destination = request.to.endpoint(state.to).also { sharedVias = it to request.viaList }
        tripEnds = TripEnds(origin, destination, false)
        time = null
        windowS = 0
        tripPreferences = null
        arriveBy = false
        route(custom = request.options.takeIf { request.hasOptions() })
    }

    fun guidanceQuery(follow: FollowState): GuidanceQuery? {
        val journey = follow.journey
        val preview = joinPreview?.takeIf { it.guiding(follow) }
        val first = journey.legsList.firstOrNull() ?: return null
        val last = journey.legsList.last()
        // A restored follow session has endpoint names even when the temporary join preview is gone.
        val sameRoute =
            joinPreview == null &&
                !first.ride.onboard &&
                active?.sameGuidedRoute(journey) == true &&
                (follow.from.isBlank() || follow.from == plannedFrom?.name) &&
                (follow.to.isBlank() || follow.to == plannedTo?.name)
        val from =
            preview?.from
                ?: plannedFrom?.takeIf { sameRoute }
                ?: when {
                    first.hasRide() -> first.ride.from.quay.asPlace()
                    first.walk.from.hasPos() -> coordinatePlace(first.walk.from.pos, follow.from)
                    else -> null
                }
        val to =
            preview?.to
                ?: plannedTo?.takeIf { sameRoute }
                ?: when {
                    last.hasRide() -> last.ride.to.quay.asPlace()
                    last.walk.to.hasPos() -> coordinatePlace(last.walk.to.pos, follow.to)
                    else -> return null
                }
        // Only an existing public plan can authorize the same query. A join or a detected vehicle stays local.
        val publicTrip =
            provenance()
                .journey(
                    granted = publicRequest,
                    current = sameRoute && from == origin && to == destination && journey.viaList == viasTo(to),
                    held = joinPreview != null || previousConnection != null,
                    listed = plan?.lists(journey) == true,
                    vias = journey.viaList,
                )
        return GuidanceQuery(from?.takeUnless { it.isLiveStart() }, to, journey.viaList, publicTrip)
    }

    fun editJourneyTime(seconds: Int, arrive: Boolean, follow: FollowState? = null) {
        val guidance = follow?.let { guidanceQuery(it) ?: return tell("Connections could not be loaded") }
        push(Panel.Time)
        tappedTime = TappedTime(seconds, arrive, guidance)
    }

    fun updateTime(seconds: Int?, arrive: Boolean, span: Int = 0) {
        windowS = if (seconds == null) 0 else span
        if (panel == Panel.Time)
            tappedTime?.guidance?.let { query ->
                origin = query.from
                destination = query.to
                onboard = null
                onLine = ""
                sharedVias = query.to to query.vias
                tripEnds = TripEnds(origin, destination, query.publicTrip)
            }
        time = seconds
        arriveBy = arrive && seconds != null
        if (seconds != null) settings.rememberTimeMode(arrive)
        if (panel == Panel.Time) back()
        if (destination != null) route()
    }

    fun openTerrain() {
        if (panel == Panel.Settings) back()
        gesture()
        terrainOpen = true
    }

    fun selectMap(satellite: Boolean) {
        this.satellite = satellite
        storage["mapView"] = if (satellite) "satellite" else "map"
    }

    fun isSharedJourney(journey: Journey): Boolean = lastShared?.rides?.let { it == ridesOf(journey) } == true

    /** The last [route] once more, with the shared trip or the options it was for; or the last link. */
    fun routeAgain() = lastLink?.let(::openLink) ?: planRoute(lastShared, lastCustom, retry = lastRequest != null)

    private val planSource: PlanSource
        get() = if (lastShared == null) PlanSource.DIRECTORY else PlanSource.LINK

    fun route(shared: SharedTrip? = null, custom: PlanOptions? = null) = planRoute(shared, custom, retry = false)

    private fun planRoute(shared: SharedTrip?, custom: PlanOptions?, retry: Boolean) {
        val to =
            destination
                ?: run {
                    search(false)
                    return
                }
        val from = origin ?: fix?.takeIf { it.current }?.let { coordinatePlace(it.point, "Your location") }
        val ride = onboard
        if (from == null && ride == null) {
            // Only a viewport the passenger actually moved can stand in for a missing
            // fix. Do not start a trip from the launch view, a region or the destination.
            val facts =
                PlanWire.Launch(
                    mapChosen = mapChosen,
                    zoom = zoom,
                    distanceM = if (to.hasPos()) metres(center, to.pos) else null,
                )
            val fallback = center.takeIf { PlanWire.launch(facts)?.mapStart == true }
            locate(Locate.PlanStart(fallback))
            return
        }
        val cacheOnly = !provenance().query(ride != null, retry, publicRequest)
        val prefs = routePreferences
        val options = custom ?: prefs.options()
        val request =
            planRequest(
                from,
                to,
                ride,
                viasTo(to),
                options,
                prefs,
                time,
                arriveBy,
                windowS,
                directory = !cacheOnly,
                wanted = shared?.rides,
            )
                ?: run {
                    planError = NOT_REACHED
                    return
                }
        // A later location fix or a change of options can trigger another plan to the same trailhead.
        val hike = hikePins?.takeIf { it.includes(to) }
        val routeLines = trails
        val owner = planFlow.continuing()
        clearForPlan(to.takeIf { shared == null })
        planFlow = owner
        lastShared = shared
        lastCustom = custom
        routeSince = networkReturns
        if (hike != null) {
            hikePins = hike
            trails = routeLines
        }
        gesture()
        plannedFrom = from
        plannedTo = to
        if (getApplication<Application>().forgetDeparture(to.name, otherDestinations = true)) reminderRevision++
        travelOptions = options
        plannedPreferences = routingPreferences()
        val query = JourneyQuery(request, prefs.lessOutside, shared?.rides, cacheOnly = cacheOnly, source = planSource)
        lastRequest = request
        showResults(Follow.state.value != null)
        val ticket =
            owner.begin(retry, query.publicTrip, resetList = true)
                ?: run {
                    planError = NOT_REACHED
                    return
                }
        if (time != null) refreshCoverage()
        loading = true
        val local = client.local
        loadingTimetable =
            local != null &&
                local.state.value != LocalEngine.State.Open &&
                local.closedReason.value == LocalEngine.ClosedReason.None
        if (settings.prefs.searchHistory && from != null && ride == null && shared == null) library.remember(to, from)
        owner.work = viewModelScope.launch {
            try {
                suspend fun ask() = query.ask(client, getApplication(), ticket.remote)
                val result = local?.whenReady(onWait = { loadingTimetable = true }) { ask() } ?: ask()
                ensureActive()
                val rows = owner.complete(ticket, result, arriveBy = request.arriveBy) ?: return@launch
                if (query.leftOut) viaOmitted(request)
                val chosen = rows.shared
                if (shared != null) tellChanges(shared, chosen, result)
                plannedFrom = from ?: result.from
                setSchedule(rows.plan)
                val pick = rows.selected
                active = pick
                if (pick == null) {
                    planError =
                        if (windowS > 0)
                            "No journeys in this range. Try a wider time range or change your walking limit."
                        else "No connections found"
                    refreshCoverage()
                } else {
                    moveRouteFit()
                    if (chosen != null) details(chosen)
                }
            } catch (e: IOException) {
                ensureActive()
                if (!owner.finish(ticket)) return@launch
                routeOpened = client.local?.opened?.value ?: 0
                planError = e.readable()
            } finally {
                if (isActive) {
                    loading = false
                    loadingTimetable = false
                }
            }
        }
    }

    /** Back from a link, shortcut or reroute returns to ongoing navigation. */
    internal fun showResults(whileFollowing: Boolean) {
        if (whileFollowing) push(Panel.FollowRide)
        push(Panel.Results)
    }

    fun page(cursor: String) {
        val current = plan ?: return
        val request = lastRequest ?: return
        val earlier = current.pageDirection(cursor) ?: return
        val query =
            JourneyQuery(
                request.toBuilder().setPage(cursor).build(),
                cacheOnly = !provenance().resume(publicRequest, request.viaList),
                source = planSource,
                lessOutside = routePreferences.lessOutside,
                shown = current.choice,
                wanted = lastShared?.rides,
            )
        val owner = planFlow
        val ticket = owner.page(earlier, query.publicTrip) ?: return
        if (!ticket.remote) liveReader = planReader()
        loading = true
        owner.work = viewModelScope.launch {
            try {
                val next = query.ask(client, getApplication(), ticket.remote)
                ensureActive()
                val page =
                    owner.complete(
                        ticket,
                        next,
                        current,
                        request.arriveBy,
                        selection = { active },
                        coverage = {
                            withTimeoutOrNull(1_500) { refreshCoverage()?.join() }
                            ensureActive()
                            coverage
                        },
                    ) ?: return@launch
                if (query.leftOut) viaOmitted(request)
                setSchedule(page.plan)
                active = page.selected
                page.boundary?.let { day ->
                    val pattern =
                        if (earlier) "No earlier journeys. The timetable starts on {1}."
                        else "No later journeys. The timetable ends on {1}."
                    tell(AppLocalization.format(pattern, day))
                }
            } catch (e: IOException) {
                ensureActive()
                if (owner.finish(ticket)) tell(e.readable())
            } finally {
                if (isActive) loading = false
            }
        }
    }

    fun details(journey: Journey) {
        active = journey
        highlightedLeg = null
        push(Panel.Details)
        moveRouteFit()
    }

    private fun setSchedule(result: PlanResponse, freshAt: Long = System.currentTimeMillis()) {
        lastRefreshMs = freshAt
        timetable = result
        plan = result
        liveReader = planReader()
        liveStaleAt = null
    }

    internal fun livePoll(now: Long = System.currentTimeMillis()): LiveWire.Poll? =
        active?.livePoll(EngineClock.fromPhone(now), liveAtMs = EngineClock.fromPhone(lastRefreshMs))

    internal fun updateLiveNotice(now: Long = System.currentTimeMillis(), offline: Boolean = false) {
        val poll = livePoll(now) ?: return
        val notice = LiveWire.poll(poll.copy(offline = offline))?.notice
        liveStaleAt = lastRefreshMs.takeIf { notice == LiveWire.Notice.STALE || notice == LiveWire.Notice.OFFLINE }
    }

    private fun restrictPlan() {
        if (!publicRequest) return
        planFlow.revoke()
        liveReader = planReader()
    }

    private fun planReader(): PlanLive {
        val remote = publicRequest
        val owner = planFlow
        fun canRefresh() = remote && owner === planFlow && owner.publicTrip
        return PlanLive({ batch -> if (canRefresh()) client.refresh(batch) else client.cachedRefresh(batch) }) {
            trip,
            options ->
            refineTransfers(getApplication(), trip, options, client.takeIf { canRefresh() })
        }
    }

    /**
     * Only while a result or its details are visible. A request can finish after paging, a back gesture or a different
     * selection. Never resurrect it. False when nobody answered.
     */
    suspend fun refreshTimes(force: Boolean = false, now: Long = System.currentTimeMillis()): Boolean {
        val selected = active ?: return true
        if (joinPreview != null) return true
        if (previousConnection != null && !publicSportsTrip) return true
        if (publicRequest && previousConnection == null && !publicSelection(selected)) restrictPlan()
        if (publicRequest && !planFlow.refresh(allowed = true)) {
            // A replacement is in progress, or the rules bridge is no longer available.
            if (publicRequest) return true
            liveReader = planReader()
        }
        val reader = liveReader ?: return true
        val rows = plan
        val visible = panel
        if (loading || visible != Panel.Results && visible != Panel.Details) return true
        if (askWithMap()) return true
        if (reader !== liveReader) return true
        val result =
            reader.update(
                rows,
                selected,
                travelOptions ?: settings.prefs.options(),
                EngineClock.fromPhone(now),
                alternatives = visible == Panel.Results,
                force = force,
            )
        currentCoroutineContext().ensureActive()
        if (
            joinPreview != null ||
                selected !== active ||
                rows !== plan ||
                reader !== liveReader ||
                panel != visible ||
                loading
        )
            return true
        if (result.answered == null) {
            liveStaleAt = null
            return true
        }
        if (result.answered) {
            lastRefreshMs = now
            liveStaleAt = null
        } else updateLiveNotice(now)
        highlightedLeg?.let { index ->
            val old = selected.legsList.getOrNull(index)
            val new = result.selected.legsList.getOrNull(index)
            if (
                selected.legsCount != result.selected.legsCount ||
                    old == null ||
                    new == null ||
                    old.hasWalk() != new.hasWalk() ||
                    old.walk.geometry != new.walk.geometry ||
                    old.ride.tripId != new.ride.tripId
            )
                highlightedLeg = null
        }
        if (result.plan != rows) plan = result.plan
        if (result.selected != selected) active = result.selected
        return result.answered
    }

    /**
     * A trip known by its rides may have been told without the map, its walks guessed
     * (docs/shared-trips.md#without-the-map). Retry quietly until the map files are available. the page stays where it
     * is and gets the real walks, and what else there is to choose from. True once it has them.
     */
    private suspend fun askWithMap(): Boolean {
        val rows = plan ?: return false
        val old = active ?: return false
        val request = lastRequest ?: return false
        if (!rows.needsMap(old)) return false
        val query =
            JourneyQuery(
                request,
                routePreferences.lessOutside,
                ridesOf(old),
                cacheOnly = !publicSelection(old) || lastShared == null,
                source = PlanSource.LINK,
            )
        val owner = planFlow
        val hadGrant = owner.publicTrip
        val ticket = owner.begin(retry = true, allowed = query.publicTrip) ?: return false
        if (hadGrant && !ticket.remote) liveReader = planReader()
        var settled = false
        try {
            val result = coroutineScope {
                val ask = async { query.ask(client, getApplication(), ticket.remote) }
                owner.work = ask
                ask.await()
            }
            currentCoroutineContext().ensureActive()
            if (rows !== plan || old !== active || loading) return false
            val replacement = owner.complete(ticket, result, requireLive = true)
            settled = true
            val found = replacement?.shared ?: return false
            lastShared = lastShared?.copy(rides = ridesOf(found))
            setSchedule(replacement.plan)
            highlightedLeg = null
            active = found
            return true
        } catch (_: IOException) {
            return false
        } finally {
            if (!settled) owner.finish(ticket)
        }
    }

    fun mountainConnection(trip: SportsTripRequest, journey: Journey) {
        push(Panel.Addon(if (trip.bike) "mtb" else "ski", sportsTrip = trip, transport = journey))
    }

    fun transportConnection(panel: Panel.Addon) {
        val journey = panel.transport ?: return
        val route = panel.sportsTrip ?: return
        previousConnection = Triple(active, plannedFrom, plannedTo)
        if (route.downOnly) {
            plannedFrom =
                journey.legsList.firstOrNull()?.takeIf { it.hasRide() }?.ride?.from?.quay?.asPlace()
                    ?: coordinatePlace(coord(route.to.lat, route.to.lon), route.toTitle)
        } else {
            plannedTo =
                journey.legsList.lastOrNull()?.takeIf { it.hasRide() }?.ride?.to?.quay?.asPlace()
                    ?: coordinatePlace(coord(route.from.lat, route.from.lon), route.fromTitle)
        }
        details(journey)
    }

    fun focusLeg(index: Int, step: Int? = null) {
        val follow = Follow.state.value
        val journey = if (panel == Panel.FollowRide) follow?.journey else joinPreview?.shown(follow) ?: active
        val leg = journey?.legsList?.getOrNull(index) ?: return
        highlightedLeg = index
        val point =
            if (leg.hasRide()) leg.ride.from.quay.pos
            else {
                val vertex = step?.let { leg.walk.stepsList.getOrNull(it)?.from } ?: 0
                decodePath(leg.walk.geometry).getOrNull(vertex)
            }
        if (point != null) {
            move(point, if (step != null) 18.0 else 16.0)
            collapse()
        }
    }

    fun shareRecord(): SharedTrip? {
        if (joinPreview != null) return null
        val from = plannedFrom ?: return null
        val to = plannedTo ?: return null
        val journey = active ?: return null
        val listed = plan?.lists(journey) == true
        return buildShare(
            from,
            to,
            journey,
            arriveBy && listed,
            journey.viaList.ifEmpty { viasTo(to) },
        )
    }

    /** The journey on show as others get it: without where the traveller is. */
    private fun sent(): SentTrip? = shareRecord()?.let { trip -> active?.let { sentTrip(trip, it) } }

    fun save() {
        val record = shareRecord() ?: return
        val journey = active ?: return
        val bookmark = bookmarkFor(record, journey) ?: return
        val previous = library.findTrip(bookmark.trip)
        if (previous == null) {
            if (library.saveTrip(bookmark.trip, bookmark.dep, bookmark.arr, journey)) tell("Journey saved")
            else tell("Could not save this journey. You can keep up to 20 at a time.")
        } else {
            library.removeTrip(previous.id)
            tell("Journey removed")
        }
    }

    /** What is no longer as it was in [shared]; then its rides are called as they are now. */
    private fun tellChanges(shared: SharedTrip, found: Journey?, answer: PlanResponse) {
        val isEmpty = answer.journeysCount == 0 && !answer.hasWalkOnly()
        val changes =
            answer.choice.changesList
                .filter { it.stop.isNotEmpty() }
                .map {
                    val dep = swissTime(it.dep)
                    when {
                        !it.hasDepNow() -> AppLocalization.format("The {1} from {2} no longer runs.", dep, it.stop)
                        it.hasLineNow() ->
                            AppLocalization.format("The {1} from {2} is now line {3}", dep, it.stop, it.lineNow)
                        else ->
                            AppLocalization.format(
                                "Now leaves {1} at {2} instead of {3}",
                                it.stop,
                                swissTime(it.depNow),
                                dep,
                            )
                    }
                }
        when {
            // (with nothing to choose from, the page says so)
            changes.isEmpty() && isEmpty -> {}
            shared.rides == null -> tell("This older link doesn’t say which trains. These leave around its time.")
            changes.isNotEmpty() -> tell(changes.joinToString("\n"))
            found == null -> tell("That connection is no longer available. Here are the alternatives.")
        }
        val now = if (found == null) null else shared.copy(rides = ridesOf(found))
        // (an older link, once it has been opened, is a search as any other)
        lastShared = now ?: shared.takeIf { it.rides != null }
        if (now == null || found == null || now == shared) return
        bookmarkFor(now, found)?.let { library.renewTrip(shared, it.trip, it.dep, it.arr, found) }
    }

    fun share() {
        val sent = sent() ?: return
        send(Effect.Share(sent.description, sent.link.orEmpty()))
    }

    fun openShared(trip: SharedTrip) {
        origin = trip.from
        destination = trip.to
        sharedVias = trip.to to trip.vias
        tripEnds = if (library.findTrip(trip) != null) TripEnds(origin, destination, false) else null
        onboard = null
        windowS = 0
        tripPreferences = null
        time = trip.at
        arriveBy = trip.arriveBy
        route(trip)
    }

    /** A link to a trip, by what comes after its "#". */
    fun openLink(fragment: String) {
        val said = readShareLink(fragment, EngineClock.nowS())
        if (said == null) tell(UNREADABLE) else openLink(said)
    }

    private fun openLink(said: JSONObject) {
        clearForPlan(null)
        lastLink = said
        sharedVias = null
        tripEnds = null
        routeSince = networkReturns
        origin = null
        destination = null
        onboard = null
        time = null
        showResults(Follow.state.value != null)
        loading = true
        // (not at once: an older link needs no answer, and its plan would be there before this job)
        linkPlanJob =
            viewModelScope.launch(Dispatchers.Main) {
                try {
                    val trip = client.sharedTrip(said)
                    ensureActive()
                    if (trip != null) return@launch openShared(trip)
                    lastLink = null
                    closeResults()
                    tell(UNREADABLE)
                } catch (e: IOException) {
                    ensureActive()
                    planError = e.readable()
                } finally {
                    if (isActive) loading = false
                }
            }
    }

    fun cancelPendingLink() {
        cancelNearestBoard()
        offeredAddon = null
        linkJob?.cancel()
        linkJob = null
    }

    fun openPlace(fields: SharedFields, allowShortLinks: Boolean) {
        linkJob?.cancel()
        linkJob = viewModelScope.launch {
            val resolved =
                resolveIncoming(
                    client,
                    fields.text.orEmpty(),
                    fields.title,
                    center,
                    fields.url,
                    allowShortLinks,
                )
            ensureActive()
            linkJob = null
            when (resolved) {
                is Incoming.Destination ->
                    if (resolved.inside) choose(resolved.place) else tell("Pins can only be placed in Switzerland.")
                is Incoming.Query -> search(false, resolved.text)
                null -> tell("No place found in what was shared.")
            }
        }
    }

    fun openPanelLink(target: PanelLink) {
        cancelPendingLink()
        when (target) {
            PanelLink.Settings -> push(Panel.Settings)
            PanelLink.Language -> {
                push(Panel.Settings)
                push(Panel.Language)
            }
            PanelLink.AddOns -> push(Panel.Addons)
            PanelLink.Hikes -> offerOrShow(Panel.Addon("hiking"))
            is PanelLink.Hike -> offerOrShow(Panel.Addon("hiking", hikeId = target.id))
            is PanelLink.Event -> {
                linkJob = viewModelScope.launch {
                    val place =
                        withContext(Dispatchers.IO) {
                            CommunityEngine.of(getApplication()).event(target.id)?.let { eventPlace(it) }
                        }
                    if (place == null) tell("This event is no longer available")
                    else offerOrShow(Panel.Addon("events", selected = place))
                }
            }
            is PanelLink.SkiDay -> {
                linkJob = viewModelScope.launch {
                    val areas = SportsRepository.of(getApplication()).index(Sport.SKI)
                    val area = areas?.find { it.id == target.id }
                    val draft = usualDay(origin)
                    if (area == null || draft == null) {
                        tell("This link is unavailable")
                        return@launch
                    }
                    val next = Panel.Addon("ski")
                    next.sportsMemory?.pendingDay = area to draft.copy(day = target.day ?: draft.day)
                    offerOrShow(next)
                }
            }
        }
    }

    private fun offerOrShow(next: Panel.Addon) {
        if (settings.addons[next.id] != true) {
            offeredAddon = next
            return
        }
        push(next)
        next.selected?.takeIf { it.hasPos() }?.let { move(it.pos, maxOf(zoom, 15.5), revealOnly = true) }
    }

    fun acceptAddonLink() {
        val target = offeredAddon ?: return
        offeredAddon = null
        settings.addon(target.id, true)
        offerOrShow(target)
    }

    fun openStationDepartures(id: String) {
        val source = panel
        viewModelScope.launch {
            val uic =
                StationCatalog.uicOf(id)
                    ?: runCatching {
                        val index = StationCatalog.index(getApplication())
                        val key = index.key(id)
                        index.byUic.entries.firstOrNull { it.value == key }?.key
                    }
                        .getOrNull()
            ensureActive()
            if (panel !== source) return@launch
            if (uic == null) {
                tell("Stop not found")
                return@launch
            }
            val previous = stack.getOrNull(stack.lastIndex - 1) as? Panel.Board
            if (source is Panel.Station && previous != null && StationCatalog.uicOf(previous.station.id) == uic) back()
            else station(uic)
        }
    }

    suspend fun vehicles(box: BBox, localOnly: Boolean = privateViewport) {
        if (metres(box.southWest, box.northEast) > app.omniroute.santiago.map.VehicleViewport.MAX_M) {
            live = null
            liveError = false
            return
        }
        val query = VehiclesRequest.newBuilder().setBbox(box).build()
        runLocalVehicleLoop(
            online = networkAvailability(getApplication()),
            publicView = !localOnly,
            poll = { client.vehicles(query) },
            cached = { client.cachedVehicles(query, liveOnly = true) },
            onSnapshot = { live = it },
            onError = { liveError = it },
        )
    }
}

/** As far as the map may be from the last place that was kept (once a minute), also on a train. */
private const val TAKEN_M = 3_000.0
private const val UNREADABLE = "This shared journey could not be read."
internal const val NOT_REACHED = "Could not reach the journey planner. Check your connection."
internal const val NO_STORAGE = "Not enough storage space for the timetable. Free up some space and try again."
internal const val UPDATE_NEEDED = "Update the app to load the timetable."
internal const val NO_MEMORY = "Not enough free memory for the timetable. Close other apps and try again."
internal const val SAVES_DATA =
    "Data Saver is on. For departures near you and trips from your location or to a saved place, the app needs to load the timetable once."
internal const val LEFT_ALONE =
    "Santiago quit unexpectedly several times, so it does not open the timetable for a few days."
internal const val TIMETABLE_LATER = "The timetable is still loading on this device. Try again in a moment."
internal const val PATHS_LATER =
    "The paths with few or no stairs are still loading on this device. Try again in a moment."

/** One of the messages for what comes by itself: it is asked for again once it is there. */
internal fun isStillLoading(message: String?) = message == TIMETABLE_LATER || message == PATHS_LATER

/** One of the reasons below: no connection would change it. */
internal fun isWhyClosed(message: String?) =
    message != null && LocalEngine.ClosedReason.entries.any { it.readable() == message }

internal fun LocalEngine.ClosedReason.readable(): String? =
    when (this) {
        LocalEngine.ClosedReason.NoStorage -> NO_STORAGE
        LocalEngine.ClosedReason.UpdateNeeded -> UPDATE_NEEDED
        LocalEngine.ClosedReason.LowMemory -> NO_MEMORY
        LocalEngine.ClosedReason.DataSaver -> SAVES_DATA
        LocalEngine.ClosedReason.LeftAlone -> LEFT_ALONE
        LocalEngine.ClosedReason.None -> null
    }

internal fun IOException.readable(): String {
    if (this is FlexiblePlanningUnavailable) return "This engine does not support flexible journeys yet."
    if (this is ViaRefused)
        return if (adjacent)
            "Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both."
        else "A via stop is too close to the start or destination. Remove it, or choose one further away."
    val kante = this as? KanteException
    kante?.closedReason?.readable()?.let {
        return it
    }
    return when (kante?.code) {
        3 -> "No connections found. Check the stops and travel options."
        5 -> "This stop or journey is no longer available."
        8 -> "The journey planner is busy. Try again in a moment."
        NOT_READY -> TIMETABLE_LATER
        PATHS_NOT_READY -> PATHS_LATER
        NO_PATHS ->
            "The paths with few or no stairs could not be loaded on this device. Check the connection and free storage."
        11 -> "Choose a date within the current timetable."
        else -> NOT_REACHED
    }
}
