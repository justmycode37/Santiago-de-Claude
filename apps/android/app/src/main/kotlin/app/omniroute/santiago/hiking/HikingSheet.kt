package app.omniroute.santiago.hiking

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapTrail
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private data class NoticeState(
    val message: String,
    val isError: Boolean,
)

private sealed interface RoutesListState {
    data object Loading : RoutesListState

    data object TooZoomedOut : RoutesListState

    data class Ready(val rows: List<RouteRow>) : RoutesListState

    data object Error : RoutesListState
}

internal enum class HikingViewTransition {
    NONE,
    OPEN_CARD,
    BACK_TO_LIST,
    SWITCH_CARD,
}

internal fun hikingViewTransition(
    fromKey: String,
    toKey: String,
    reducedMotion: Boolean,
): HikingViewTransition {
    if (reducedMotion || fromKey == toKey) return HikingViewTransition.NONE
    return when {
        fromKey == "list" -> HikingViewTransition.OPEN_CARD
        toKey == "list" -> HikingViewTransition.BACK_TO_LIST
        else -> HikingViewTransition.SWITCH_CARD
    }
}

/**
 * Native Android hiking add-on sheet mirroring `docs/hiking.md`, `hiking.css`, and `apps/web/src/extensions/hiking/`:
 * - Browse Switzerland's signed hiking routes (`ch.astra.wanderland`) in the current map [bounds] or by name search via
 *   swisstopo's `geo.admin.ch` API.
 * - Inspect a trail's distance, climb, DIN 33466 walking time, and interactive elevation profile (GPX `<ele>` when
 *   mostly present, else swisstopo `profile.json` in LV95).
 * - Import GPX files via Android SAF (bounded to 50 MB, thinned to 1,500 points, persisted in app-private storage under
 *   a 2M-char cap), rename, reverse, export back to GPX, or delete.
 * - Draw the active hike on the MapLibre map via [onRoutes] and plan journeys to trail endpoints via [onDirections]
 *   (keeping the trail drawn on the map through the journey).
 * - Report the open hike's start and end as [Place]s through [onEndpoints] (both null when no hike card is open) and
 *   the height profile's scrub position through [onScrubMarker] (null when the scrub is cleared), so the root can draw
 *   pins and a marker. Both are optional and do nothing unless given.
 */
@Composable
fun HikingSheet(
    center: Coord,
    bounds: BBox?,
    onRoutes: (List<MapTrail>) -> Unit,
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    onWeb: (String?) -> Unit,
    modifier: Modifier = Modifier,
    language: String = "en",
    initialHikeId: String? = null,
    onEndpoints: (start: Place?, end: Place?) -> Unit = { _, _ -> },
    onScrubMarker: (Coord?) -> Unit = {},
    fix: HikeFix? = null,
    walkKmh: Double = 4.7,
) {
    val context = LocalContext.current.applicationContext
    val store = remember(context) { FileHikeStore(context) }
    val repository = remember { SharedHikingApi.instance }

    HikingSheetContent(
        center = center,
        bounds = bounds,
        onRoutes = onRoutes,
        onDirections = onDirections,
        onClose = onClose,
        onWeb = onWeb,
        repository = repository,
        store = store,
        language = language,
        initialHikeId = initialHikeId,
        modifier = modifier,
        onEndpoints = onEndpoints,
        onScrubMarker = onScrubMarker,
        fix = fix,
        walkKmh = walkKmh,
    )
}

@Composable
internal fun HikingSheetContent(
    center: Coord,
    bounds: BBox?,
    onRoutes: (List<MapTrail>) -> Unit,
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    onWeb: (String?) -> Unit,
    repository: HikingRepository,
    store: HikeStore,
    language: String = "en",
    initialHikeId: String? = null,
    modifier: Modifier = Modifier,
    onEndpoints: (start: Place?, end: Place?) -> Unit = { _, _ -> },
    onScrubMarker: (Coord?) -> Unit = {},
    fix: HikeFix? = null,
    walkKmh: Double = 4.7,
) {
    val context = LocalContext.current
    val focusManager = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val reduced = isReducedMotion
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val currentOnEndpoints by rememberUpdatedState(onEndpoints)
    val currentOnScrubMarker by rememberUpdatedState(onScrubMarker)
    val currentOnRoutes by rememberUpdatedState(onRoutes)
    val currentOnDirections by rememberUpdatedState(onDirections)
    val currentOnClose by rememberUpdatedState(onClose)
    val currentOnWeb by rememberUpdatedState(onWeb)
    val apiLang = remember(language) { sanitizeLang(language) }

    var savedHikes by remember { mutableStateOf<List<Hike>>(emptyList()) }
    var unsavedHikes by remember { mutableStateOf<List<Hike>>(emptyList()) }
    var storageLoaded by remember { mutableStateOf(false) }

    var searchQuery by remember { mutableStateOf("") }
    var routesState by remember { mutableStateOf<RoutesListState>(RoutesListState.Loading) }
    var refreshNonce by remember { mutableIntStateOf(0) }

    var selectedHike by remember { mutableStateOf<Hike?>(null) }
    var loadingRouteId by remember { mutableStateOf<String?>(null) }
    var heights by remember { mutableStateOf<List<Double>>(emptyList()) }
    var heightsStatus by remember { mutableStateOf(HeightsStatus.LOADING) }

    var notice by remember { mutableStateOf<NoticeState?>(null) }
    var isImporting by remember { mutableStateOf(false) }
    var showDeleteDialog by remember { mutableStateOf(false) }
    var showRenameDialog by remember { mutableStateOf(false) }
    var pendingExportHike by remember { mutableStateOf<Hike?>(null) }
    var handledInitialId by remember { mutableStateOf<String?>(null) }
    var lastScrubCoord by remember { mutableStateOf<Coord?>(null) }

    var routeFetchJob by remember { mutableStateOf<Job?>(null) }
    var heightsFetchJob by remember { mutableStateOf<Job?>(null) }
    var pickSerial by remember { mutableIntStateOf(0) }

    // Preserve list scroll position across opening a hike card and navigating Back (matching web place-sheet.ts).
    val listScrollState = rememberLazyListState()

    val allMyHikes =
        remember(savedHikes, unsavedHikes) {
            val seen = HashSet<String>()
            (unsavedHikes + savedHikes).filter { seen.add(it.id) }
        }
    val unsavedIds = remember(unsavedHikes) { unsavedHikes.mapTo(HashSet()) { it.id } }
    val myHikeSubtitles =
        remember(allMyHikes) {
            allMyHikes.associate { it.id to hikeSubtitle(it) }
        }

    fun emitScrubCoord(next: Coord?) {
        if (lastScrubCoord != next) {
            lastScrubCoord = next
            currentOnScrubMarker(next)
        }
    }

    /** The open hike's start and end as pins for the map; both null once no hike is shown. */
    fun publishEndpoints(hike: Hike?) {
        if (hike == null) {
            currentOnEndpoints(null, null)
        } else {
            currentOnEndpoints(
                endpointPlace(hike, atEnd = false, translate = AppLocalization::translate),
                endpointPlace(hike, atEnd = true, translate = AppLocalization::translate),
            )
        }
    }

    /** Draws [hike]'s trail and pins; with null, takes them off the map. */
    fun publishTrail(hike: Hike?) {
        currentOnRoutes(toMapTrails(hike))
        publishEndpoints(hike)
    }

    fun loadHeightsFor(hike: Hike) {
        heightsFetchJob?.cancel()
        heights = emptyList()
        val fileHeights = ownHeights(hike.points, PROFILE_MAX_POINTS)
        if (hasMostlyOwnHeights(hike.points)) {
            heights = fileHeights
            heightsStatus = if (fileHeights.size >= 2) HeightsStatus.READY else HeightsStatus.UNAVAILABLE
            return
        }
        heightsStatus = HeightsStatus.LOADING
        val targetId = hike.id
        val targetCount = hike.points.size
        val targetFirst = hike.points.firstOrNull()
        heightsFetchJob = scope.launch {
            try {
                val remote = repository.profileHeights(hike.points)
                val current = selectedHike
                if (
                    current != null &&
                        current.id == targetId &&
                        current.points.size == targetCount &&
                        current.points.firstOrNull() == targetFirst
                ) {
                    val chosen = if (remote.count { it.isFinite() } >= 2) remote else fileHeights
                    heights = chosen
                    heightsStatus =
                        if (chosen.count { it.isFinite() } >= 2) {
                            HeightsStatus.READY
                        } else {
                            HeightsStatus.UNAVAILABLE
                        }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                val current = selectedHike
                if (
                    current != null &&
                        current.id == targetId &&
                        current.points.size == targetCount &&
                        current.points.firstOrNull() == targetFirst
                ) {
                    heights = fileHeights
                    heightsStatus =
                        if (fileHeights.size >= 2) {
                            HeightsStatus.READY
                        } else {
                            HeightsStatus.UNAVAILABLE
                        }
                }
            }
        }
    }

    fun showHikeCard(hike: Hike, clearNotice: Boolean = true) {
        routeFetchJob?.cancel()
        loadingRouteId = null
        if (clearNotice) notice = null
        emitScrubCoord(null)
        selectedHike = hike
        publishTrail(hike)
        loadHeightsFor(hike)
    }

    fun returnToList() {
        pickSerial++
        routeFetchJob?.cancel()
        heightsFetchJob?.cancel()
        loadingRouteId = null
        selectedHike = null
        heights = emptyList()
        heightsStatus = HeightsStatus.LOADING
        showDeleteDialog = false
        showRenameDialog = false
        publishTrail(null)
        emitScrubCoord(null)
    }

    fun openRouteById(id: String) {
        val local = allMyHikes.firstOrNull { it.id == id }
        if (local != null) {
            pickSerial++
            showHikeCard(local)
            return
        }
        if (!id.startsWith("s:")) return
        val myPick = ++pickSerial
        routeFetchJob?.cancel()
        loadingRouteId = id
        notice = null
        routeFetchJob = scope.launch {
            try {
                val loaded = repository.routeHike(id.removePrefix("s:"), apiLang)
                if (myPick == pickSerial) {
                    showHikeCard(loaded)
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                if (myPick == pickSerial) {
                    loadingRouteId = null
                    notice =
                        NoticeState(
                            message = "Could not load that route from swisstopo.",
                            isError = true,
                        )
                }
            }
        }
    }

    // Load locally persisted GPX hikes once
    LaunchedEffect(store) {
        savedHikes = withContext(Dispatchers.IO) { store.load() }
        storageLoaded = true
    }

    // Optional initial hike deep link (e.g. #hike/<id>)
    LaunchedEffect(storageLoaded, initialHikeId) {
        if (!storageLoaded || initialHikeId.isNullOrBlank() || handledInitialId == initialHikeId) return@LaunchedEffect
        handledInitialId = initialHikeId
        openRouteById(initialHikeId)
    }

    // Effective bounds key quantized to ~11 m so tiny map jitter does not re-fetch
    val effectiveBounds =
        remember(center, bounds) {
            if (bounds != null && bounds.hasSouthWest() && bounds.hasNorthEast()) {
                val lonSpan = abs(bounds.northEast.lon - bounds.southWest.lon)
                val latSpan = abs(bounds.northEast.lat - bounds.southWest.lat)
                if (lonSpan > 1e-5 && latSpan > 1e-5) bounds else fallbackBoundsFor(center)
            } else {
                fallbackBoundsFor(center)
            }
        }
    val boundsKey =
        remember(effectiveBounds) {
            String.format(
                Locale.US,
                "%.4f,%.4f,%.4f,%.4f",
                effectiveBounds.southWest.lon,
                effectiveBounds.southWest.lat,
                effectiveBounds.northEast.lon,
                effectiveBounds.northEast.lat,
            )
        }

    // Fetch signed routes by text search or current viewport bounds while the list is open
    val isListVisible = selectedHike == null
    LaunchedEffect(isListVisible, searchQuery, boundsKey, apiLang, refreshNonce) {
        if (!isListVisible) return@LaunchedEffect
        val trimmed = searchQuery.trim()
        if (trimmed.isEmpty() && isTooZoomedOut(effectiveBounds)) {
            routesState = RoutesListState.TooZoomedOut
            return@LaunchedEffect
        }
        // Debounce typing (300 ms) and map panning (250 ms)
        delay(if (trimmed.isNotEmpty()) 300L else 250L)
        routesState = RoutesListState.Loading
        try {
            val rows =
                if (trimmed.isNotEmpty()) {
                    repository.searchRoutes(trimmed, apiLang)
                } else {
                    repository.routesInView(effectiveBounds, lang = apiLang)
                }
            routesState = RoutesListState.Ready(rows)
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            routesState = RoutesListState.Error
        }
    }

    // SAF: Import GPX document
    val importLauncher =
        rememberLauncherForActivityResult(
            contract = ActivityResultContracts.OpenDocument(),
        ) { uri: Uri? ->
            if (uri == null) return@rememberLauncherForActivityResult
            val myPick = ++pickSerial
            isImporting = true
            notice = null
            scope.launch {
                try {
                    val outcome =
                        withContext(Dispatchers.IO) {
                            readAndParseGpxFromUri(context, uri)
                        }
                    when (outcome) {
                        is GpxImportOutcome.TooLarge -> {
                            notice = NoticeState("That file is too big for a hike.", isError = true)
                        }
                        is GpxImportOutcome.NoTrack -> {
                            notice = NoticeState("No track found in that file.", isError = true)
                        }
                        is GpxImportOutcome.Success -> {
                            val hike = outcome.hike
                            val latestSaved = withContext(Dispatchers.IO) { store.load() }
                            val nextSaved = listOf(hike) + latestSaved
                            when (withContext(Dispatchers.IO) { store.saveAll(nextSaved) }) {
                                StorageWriteResult.Saved -> {
                                    savedHikes = nextSaved
                                    if (myPick == pickSerial) {
                                        showHikeCard(hike)
                                    }
                                }
                                StorageWriteResult.QuotaExceeded -> {
                                    notice =
                                        NoticeState(
                                            "No room for more hikes on this device. Delete one of yours to import another.",
                                            isError = true,
                                        )
                                }
                                is StorageWriteResult.Failed -> {
                                    unsavedHikes = listOf(hike) + unsavedHikes
                                    savedHikes = latestSaved
                                    notice =
                                        NoticeState(
                                            "Not enough room on this device to keep it: it is here until you close the app.",
                                            isError = false,
                                        )
                                    if (myPick == pickSerial) {
                                        showHikeCard(hike, clearNotice = false)
                                    }
                                }
                            }
                        }
                    }
                } catch (ce: CancellationException) {
                    throw ce
                } catch (_: Throwable) {
                    notice = NoticeState("No track found in that file.", isError = true)
                } finally {
                    isImporting = false
                }
            }
        }

    // SAF: Export GPX document
    val exportLauncher =
        rememberLauncherForActivityResult(
            contract = ActivityResultContracts.CreateDocument("application/gpx+xml"),
        ) { uri: Uri? ->
            val hikeToExport = pendingExportHike
            pendingExportHike = null
            if (uri == null || hikeToExport == null) return@rememberLauncherForActivityResult
            scope.launch {
                val ok =
                    withContext(Dispatchers.IO) {
                        runCatching {
                            val xml = serializeGpx(hikeToExport)
                            context.contentResolver.openOutputStream(uri)?.use { stream ->
                                stream.write(xml.toByteArray(Charsets.UTF_8))
                                stream.flush()
                            } ?: error("Output stream unavailable")
                        }
                            .isSuccess
                    }
                notice =
                    if (ok) {
                        NoticeState("GPX exported.", isError = false)
                    } else {
                        NoticeState("Could not export GPX file.", isError = true)
                    }
            }
        }

    // System back closes the hike detail card back to the list before closing the sheet
    BackHandler(enabled = selectedHike != null) {
        returnToList()
    }

    val filteredMine =
        remember(allMyHikes, searchQuery) {
            val q = searchQuery.trim().lowercase(Locale.getDefault())
            if (q.isEmpty()) {
                allMyHikes
            } else {
                allMyHikes.filter { "${it.name} ${it.stretch}".lowercase(Locale.getDefault()).contains(q) }
            }
        }

    AnimatedContent(
        targetState = selectedHike?.id,
        modifier = modifier.fillMaxWidth(),
        transitionSpec = {
            val dir = if (rtl) -1 else 1
            val fromKey = initialState ?: "list"
            val toKey = targetState ?: "list"
            when (hikingViewTransition(fromKey, toKey, reduced)) {
                HikingViewTransition.NONE -> ContentTransform(EnterTransition.None, ExitTransition.None)
                HikingViewTransition.OPEN_CARD ->
                    (slideInHorizontally(SantiagoMotion.springTween<IntOffset>(260, false)) { dir * it / 5 } +
                        fadeIn(SantiagoMotion.easeTween<Float>(180, false))) togetherWith
                        (slideOutHorizontally(SantiagoMotion.easeTween<IntOffset>(200, false)) { -dir * it / 10 } +
                            fadeOut(SantiagoMotion.easeTween<Float>(140, false)))
                HikingViewTransition.BACK_TO_LIST ->
                    ((slideInHorizontally(SantiagoMotion.springTween<IntOffset>(240, false)) { -dir * it / 10 } +
                            fadeIn(SantiagoMotion.easeTween<Float>(170, false))) togetherWith
                            (slideOutHorizontally(SantiagoMotion.springTween<IntOffset>(220, false)) { dir * it / 5 } +
                                fadeOut(SantiagoMotion.easeTween<Float>(150, false))))
                        .apply { targetContentZIndex = -1f }
                HikingViewTransition.SWITCH_CARD ->
                    fadeIn(SantiagoMotion.easeTween<Float>(170, false)) togetherWith
                        fadeOut(SantiagoMotion.easeTween<Float>(130, false))
            }
        },
        label = "HikingSheetView",
    ) { cardId ->
        if (cardId != null) {
            val liveCurrent = selectedHike?.takeIf { it.id == cardId }
            var retainedHike by remember(cardId) { mutableStateOf(liveCurrent) }
            var retainedHeights by remember(cardId) { mutableStateOf(heights) }
            var retainedStatus by remember(cardId) { mutableStateOf(heightsStatus) }
            if (liveCurrent != null) {
                retainedHike = liveCurrent
                retainedHeights = heights
                retainedStatus = heightsStatus
            }
            val cardHike = retainedHike
            if (cardHike != null) {
                val trailIndex = remember(cardHike.points) { TrailDistanceIndex(cardHike.points) }
                HikeDetailView(
                    hike = cardHike,
                    progress = hikeProgress(trailIndex, cardHike.gapKm, retainedHeights, fix, walkKmh),
                    trailIndex = trailIndex,
                    isUnsaved = cardHike.id in unsavedIds,
                    heights = retainedHeights,
                    heightsStatus = retainedStatus,
                    notice = if (liveCurrent != null) notice else null,
                    onDismissNotice = { notice = null },
                    onBack = { returnToList() },
                    onScrub = { fraction ->
                        // Guard against an exiting card's delayed onDispose clobbering a newly opened hike's cursor
                        if (selectedHike?.id == cardHike.id) {
                            emitScrubCoord(fraction?.let { trailIndex.pointAtFraction(it) }?.toCoord())
                        }
                    },
                    onClose = {
                        publishTrail(null)
                        emitScrubCoord(null)
                        currentOnClose()
                    },
                    onWeb = { currentOnWeb(cardHike.id) },
                    onDirectionsStart = {
                        // The trail and its pins stay on the map while the journey to the start is planned
                        // (docs/hiking.md).
                        publishTrail(cardHike)
                        emitScrubCoord(null)
                        currentOnDirections(
                            endpointPlace(cardHike, atEnd = false, translate = AppLocalization::translate),
                        )
                        publishTrail(cardHike)
                    },
                    onDirectionsEnd = {
                        publishTrail(cardHike)
                        emitScrubCoord(null)
                        currentOnDirections(
                            endpointPlace(cardHike, atEnd = true, translate = AppLocalization::translate),
                        )
                        publishTrail(cardHike)
                    },
                    onReverse = {
                        val flipped = reverseHike(cardHike)
                        if (cardHike.isImported) {
                            scope.launch {
                                if (cardHike.id in unsavedIds) {
                                    unsavedHikes = unsavedHikes.map { if (it.id == flipped.id) flipped else it }
                                } else {
                                    val updatedSaved = savedHikes.map { if (it.id == flipped.id) flipped else it }
                                    val result = withContext(Dispatchers.IO) { store.saveAll(updatedSaved) }
                                    if (result != StorageWriteResult.Saved) {
                                        notice = NoticeState("Could not save that on this device.", isError = true)
                                        return@launch
                                    }
                                    savedHikes = updatedSaved
                                }
                                selectedHike = flipped
                                publishTrail(flipped)
                                if (heightsStatus == HeightsStatus.LOADING) {
                                    loadHeightsFor(flipped)
                                } else {
                                    heights = heights.asReversed()
                                }
                            }
                        } else {
                            selectedHike = flipped
                            publishTrail(flipped)
                            if (heightsStatus == HeightsStatus.LOADING) {
                                loadHeightsFor(flipped)
                            } else {
                                heights = heights.asReversed()
                            }
                        }
                    },
                    onExport = {
                        pendingExportHike = cardHike
                        runCatching {
                            exportLauncher.launch(suggestedGpxFilename(cardHike))
                        }
                            .onFailure {
                                pendingExportHike = null
                                notice = NoticeState("Could not open file saver.", isError = true)
                            }
                    },
                    onRename = { showRenameDialog = true },
                    onDelete = { showDeleteDialog = true },
                )
            }
        } else {
            HikesListView(
                listState = listScrollState,
                query = searchQuery,
                onQueryChange = { searchQuery = it },
                onSearchSubmit = {
                    focusManager.clearFocus()
                    refreshNonce++
                },
                isImporting = isImporting,
                loadingRouteId = loadingRouteId,
                myHikes = filteredMine,
                myHikeSubtitles = myHikeSubtitles,
                unsavedIds = unsavedIds,
                routesState = routesState,
                notice = notice,
                onDismissNotice = { notice = null },
                onImportClick = {
                    runCatching {
                        importLauncher.launch(arrayOf("*/*"))
                    }
                        .onFailure {
                            notice = NoticeState("Could not open file picker.", isError = true)
                        }
                },
                onRetryRoutes = { refreshNonce++ },
                onOpenHike = { id -> openRouteById(id) },
                onWeb = { currentOnWeb(null) },
                onClose = {
                    publishTrail(null)
                    currentOnClose()
                },
            )
        }
    }

    val dialogHike = selectedHike
    if (showDeleteDialog && dialogHike != null && dialogHike.isImported) {
        DeleteHikeDialog(
            hikeName = dialogHike.name,
            onConfirm = {
                showDeleteDialog = false
                scope.launch {
                    if (dialogHike.id in unsavedIds) {
                        unsavedHikes = unsavedHikes.filterNot { it.id == dialogHike.id }
                    } else {
                        val nextSaved = savedHikes.filterNot { it.id == dialogHike.id }
                        val result = withContext(Dispatchers.IO) { store.saveAll(nextSaved) }
                        if (result != StorageWriteResult.Saved) {
                            notice = NoticeState("Could not delete it on this device.", isError = true)
                            return@launch
                        }
                        savedHikes = nextSaved
                    }
                    returnToList()
                }
            },
            onDismiss = { showDeleteDialog = false },
        )
    }

    if (showRenameDialog && dialogHike != null && dialogHike.isImported) {
        RenameHikeDialog(
            initialName = dialogHike.name,
            initialStretch = dialogHike.stretch,
            onSave = { newName, newStretch ->
                showRenameDialog = false
                val renamed = dialogHike.copy(name = newName, stretch = newStretch)
                scope.launch {
                    if (dialogHike.id in unsavedIds) {
                        unsavedHikes = unsavedHikes.map { if (it.id == renamed.id) renamed else it }
                    } else {
                        val nextSaved = savedHikes.map { if (it.id == renamed.id) renamed else it }
                        val result = withContext(Dispatchers.IO) { store.saveAll(nextSaved) }
                        if (result != StorageWriteResult.Saved) {
                            notice = NoticeState("Could not save that on this device.", isError = true)
                            return@launch
                        }
                        savedHikes = nextSaved
                    }
                    selectedHike = renamed
                }
            },
            onDismiss = { showRenameDialog = false },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HikesListView(
    listState: LazyListState,
    query: String,
    onQueryChange: (String) -> Unit,
    onSearchSubmit: () -> Unit,
    isImporting: Boolean,
    loadingRouteId: String?,
    myHikes: List<Hike>,
    myHikeSubtitles: Map<String, String>,
    unsavedIds: Set<String>,
    routesState: RoutesListState,
    notice: NoticeState?,
    onDismissNotice: () -> Unit,
    onImportClick: () -> Unit,
    onRetryRoutes: () -> Unit,
    onOpenHike: (String) -> Unit,
    onWeb: () -> Unit,
    onClose: () -> Unit,
) {
    val palette = rememberHikingPalette()
    val reduced = isReducedMotion
    val largeFont = LocalDensity.current.fontScale >= 1.5f
    val trimmed = query.trim()

    Column(modifier = Modifier.fillMaxWidth()) {
        // Web .ps-head.hk-head: title + subtitle on the left, compact tonal .ps-btn circles on the right
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 6.dp, top = 2.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Column(
                modifier = Modifier.weight(1f).padding(end = 6.dp),
            ) {
                Text(
                    text = tr("Hikes"),
                    fontSize = 18.sp,
                    lineHeight = 24.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                    maxLines = if (largeFont) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics { heading() },
                )
                Text(
                    text =
                        if (loadingRouteId != null) {
                            tr("Loading the route…")
                        } else {
                            tr("Signed routes in Switzerland and your own")
                        },
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    color = palette.ink3,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            HikingCircleButton(
                glyphPath = HikingGlyphs.ExternalLink,
                contentDescriptionText = tr("Open web view"),
                onClick = onWeb,
                iconSize = 17.dp,
                stroke = 2.2f,
            )
            HikingCircleButton(
                glyphPath = HikingGlyphs.Close,
                contentDescriptionText = tr("Close"),
                onClick = onClose,
            )
        }

        if (listState.canScrollBackward) {
            HorizontalDivider(thickness = 0.5.dp, color = palette.line)
        }

        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            contentPadding = PaddingValues(bottom = 10.dp),
        ) {
            item(key = "search") {
                HikingSearchField(
                    query = query,
                    onQueryChange = { onQueryChange(it.take(120)) },
                    onSearchSubmit = onSearchSubmit,
                    placeholder = tr("Search hiking routes"),
                    modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 2.dp),
                )
            }

            // Web .ps-actions pill strip: Import GPX + Refresh (wraps cleanly at 200% text)
            item(key = "list_actions") {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    HikingActionPill(
                        label = tr("Import GPX"),
                        glyphPath = HikingGlyphs.FileImport,
                        onClick = onImportClick,
                        enabled = !isImporting,
                        loading = isImporting,
                    )
                    if (routesState is RoutesListState.Ready || routesState is RoutesListState.Error) {
                        HikingActionPill(
                            label = tr("Refresh"),
                            glyphPath = HikingGlyphs.Refresh,
                            onClick = onRetryRoutes,
                        )
                    }
                }
            }

            item(key = "list_notice") {
                HikingNoticeSlot(
                    notice = notice,
                    reducedMotion = reduced,
                    onDismiss = onDismissNotice,
                )
            }

            // Local GPX hikes section ("Your hikes")
            if (myHikes.isNotEmpty()) {
                item(key = "section_mine") {
                    HikingSectionHeader(title = tr("Your hikes"))
                }
                itemsIndexed(myHikes, key = { _, h -> h.id }) { index, hike ->
                    if (index > 0) {
                        HorizontalDivider(
                            modifier = Modifier.padding(start = 16.dp),
                            thickness = 0.5.dp,
                            color = palette.line,
                        )
                    }
                    HikeListRow(
                        id = hike.id,
                        name = hike.name,
                        subtitle = myHikeSubtitles[hike.id] ?: hikeSubtitle(hike),
                        unsavedBadge = hike.id in unsavedIds,
                        onClick = { onOpenHike(hike.id) },
                    )
                }
            }

            // Signed routes section ("On the map" or "Routes")
            item(key = "section_routes") {
                HikingSectionHeader(title = if (trimmed.isNotEmpty()) tr("Routes") else tr("On the map"))
            }

            when (routesState) {
                RoutesListState.Loading -> {
                    item(key = "routes_loading") {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 16.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = palette.ink3,
                            )
                            Text(
                                text = tr("Loading…"),
                                fontSize = 14.5.sp,
                                lineHeight = 20.sp,
                                color = palette.ink3,
                            )
                        }
                    }
                }
                RoutesListState.TooZoomedOut -> {
                    item(key = "routes_zoom") {
                        Text(
                            text = tr("Zoom in to see the hiking routes here, or search for one."),
                            fontSize = 14.5.sp,
                            lineHeight = 20.sp,
                            color = palette.ink3,
                            modifier =
                                Modifier.padding(horizontal = 16.dp, vertical = 16.dp).semantics {
                                    liveRegion = LiveRegionMode.Polite
                                },
                        )
                    }
                }
                RoutesListState.Error -> {
                    item(key = "routes_error") {
                        Column(
                            modifier =
                                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp).semantics {
                                    liveRegion = LiveRegionMode.Polite
                                },
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = tr("Could not reach swisstopo. Check the connection and try again."),
                                fontSize = 14.5.sp,
                                lineHeight = 20.sp,
                                color = palette.ink3,
                            )
                            HikingActionPill(
                                label = tr("Try again"),
                                glyphPath = HikingGlyphs.Refresh,
                                onClick = onRetryRoutes,
                            )
                        }
                    }
                }
                is RoutesListState.Ready -> {
                    if (routesState.rows.isEmpty()) {
                        item(key = "routes_empty") {
                            Text(
                                text =
                                    if (trimmed.isNotEmpty()) {
                                        tr("No hiking route by that name.")
                                    } else {
                                        tr("No signed hiking route here. Move the map, or search for one.")
                                    },
                                fontSize = 14.5.sp,
                                lineHeight = 20.sp,
                                color = palette.ink3,
                                modifier =
                                    Modifier.padding(horizontal = 16.dp, vertical = 16.dp).semantics {
                                        liveRegion = LiveRegionMode.Polite
                                    },
                            )
                        }
                    } else {
                        itemsIndexed(routesState.rows, key = { _, r -> r.id }) { index, row ->
                            if (index > 0) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(start = 16.dp),
                                    thickness = 0.5.dp,
                                    color = palette.line,
                                )
                            }
                            HikeListRow(
                                id = row.id,
                                name = row.name,
                                subtitle = row.stretch,
                                isLoading = loadingRouteId == row.id,
                                onClick = { onOpenHike(row.id) },
                            )
                        }
                    }
                }
            }

            item(key = "attribution") {
                Text(
                    text = tr(HIKE_ATTRIBUTION),
                    fontSize = 11.sp,
                    lineHeight = 15.sp,
                    color = palette.ink3,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 10.dp),
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HikeDetailView(
    hike: Hike,
    progress: HikeProgress?,
    trailIndex: TrailDistanceIndex,
    isUnsaved: Boolean,
    heights: List<Double>,
    heightsStatus: HeightsStatus,
    notice: NoticeState?,
    onDismissNotice: () -> Unit,
    onBack: () -> Unit,
    onClose: () -> Unit,
    onWeb: () -> Unit,
    onDirectionsStart: () -> Unit,
    onDirectionsEnd: () -> Unit,
    onReverse: () -> Unit,
    onExport: () -> Unit,
    onRename: () -> Unit,
    onDelete: () -> Unit,
    onScrub: (Double?) -> Unit,
) {
    val palette = rememberHikingPalette()
    val reduced = isReducedMotion
    val sign = remember(hike.id) { routeSign(hike.id) }
    val walkedKm = (trailIndex.totalKm - hike.gapKm).coerceAtLeast(0.0)
    val stats =
        remember(walkedKm, heights, heightsStatus) {
            computeHikeStats(walkedKm, heights, heightsStatus)
        }
    val hasProfile = stats.minEle != null && stats.maxEle != null && heights.count { it.isFinite() } >= 2
    val listState = rememberLazyListState()

    Column(modifier = Modifier.fillMaxWidth()) {
        // Web .ps-head.hk-head: Back (.ps-btn), title, Web (.ps-btn), Close (.ps-btn)
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 6.dp, end = 6.dp, top = 2.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            HikingCircleButton(
                glyphPath = HikingGlyphs.Back,
                contentDescriptionText = tr("All hikes"),
                onClick = onBack,
                mirrorInRtl = true,
            )
            Column(
                modifier = Modifier.weight(1f).padding(horizontal = 4.dp),
            ) {
                Text(
                    text = tr("Hikes"),
                    fontSize = 18.sp,
                    lineHeight = 24.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val kindSubtitle =
                    when {
                        sign != null -> routeSignLabel(sign)
                        isUnsaved -> tr("Imported GPX · temporary")
                        else -> tr("Imported GPX")
                    }
                Text(
                    text = kindSubtitle,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    color = palette.ink3,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            HikingCircleButton(
                glyphPath = HikingGlyphs.ExternalLink,
                contentDescriptionText = tr("Open web view"),
                onClick = onWeb,
                iconSize = 17.dp,
                stroke = 2.2f,
            )
            HikingCircleButton(
                glyphPath = HikingGlyphs.Close,
                contentDescriptionText = tr("Close"),
                onClick = onClose,
            )
        }

        if (listState.canScrollBackward) {
            HorizontalDivider(thickness = 0.5.dp, color = palette.line)
        }

        HikingNoticeSlot(
            notice = notice,
            reducedMotion = reduced,
            onDismiss = onDismissNotice,
        )

        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            contentPadding = PaddingValues(bottom = 12.dp),
        ) {
            // Web .ps-card-head + .hk-name-row: signed route badge (if signed) + full wrapped title + stretch
            item(key = "card_head") {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 4.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        if (sign != null) {
                            // (the header above already says which route it is)
                            RouteSignBadge(sign = sign, large = true, decorative = true)
                        }
                        Text(
                            text = hike.name,
                            fontSize = 22.sp,
                            lineHeight = 28.sp,
                            fontWeight = FontWeight.Bold,
                            color = palette.ink,
                            modifier = Modifier.weight(1f).semantics { heading() },
                        )
                    }
                    if (hike.stretch.isNotBlank()) {
                        Text(
                            text = hike.stretch,
                            fontSize = 14.sp,
                            lineHeight = 19.sp,
                            color = palette.ink2,
                        )
                    }
                }
            }

            // Web .hk-stats
            item(key = "card_stats") {
                if (progress != null) ProgressSummary(progress)
                HikeStatsRow(stats = stats, heightsStatus = heightsStatus, progress = progress)
            }

            // Web .hk-profile
            if (heightsStatus == HeightsStatus.LOADING) {
                item(key = "profile_loading") {
                    Row(
                        modifier =
                            Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 10.dp, bottom = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = palette.trailCurve,
                        )
                        Text(
                            text = tr("Loading height profile…"),
                            fontSize = 12.5.sp,
                            lineHeight = 17.sp,
                            color = palette.ink3,
                        )
                    }
                }
            } else if (hasProfile) {
                item(key = "profile_chart") {
                    ElevationProfileChart(
                        heights = heights,
                        distanceKm = stats.distanceKm,
                        fractions = remember(trailIndex, heights) { heightFractions(trailIndex, heights) },
                        position = progress?.fraction,
                        onScrub = onScrub,
                    )
                }
            }

            // Web .ps-actions pill strip directly below the height profile, wrapping cleanly at 200% text
            item(key = "card_actions") {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    HikingActionPill(
                        label = tr("To start"),
                        glyphPath = HikingGlyphs.Go,
                        onClick = onDirectionsStart,
                        primary = true,
                        mirrorGlyphInRtl = true,
                    )
                    HikingActionPill(
                        label = tr("To end"),
                        glyphPath = HikingGlyphs.Flag,
                        onClick = onDirectionsEnd,
                        mirrorGlyphInRtl = true,
                    )
                    HikingActionPill(
                        label = tr("Reverse"),
                        glyphPath = HikingGlyphs.Swap,
                        onClick = onReverse,
                    )
                    HikingActionPill(
                        label = tr("Export GPX"),
                        glyphPath = HikingGlyphs.FileExport,
                        onClick = onExport,
                    )
                    if (hike.isImported) {
                        HikingActionPill(
                            label = tr("Rename"),
                            glyphPath = HikingGlyphs.Edit,
                            onClick = onRename,
                        )
                        HikingActionPill(
                            label = tr("Delete"),
                            glyphPath = HikingGlyphs.Trash,
                            onClick = onDelete,
                            destructive = true,
                        )
                    }
                }
            }

            // Web .ps-info hairline rows for trail start and end coordinates + elevation
            item(key = "endpoints_info") {
                val startPt = hike.points.first()
                val endPt = hike.points.last()
                Column(
                    modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                ) {
                    HorizontalDivider(thickness = 0.5.dp, color = palette.line)
                    EndpointSummaryRow(
                        isEnd = false,
                        label = tr("Trail start"),
                        point = startPt,
                        fallbackEle = heights.firstOrNull { it.isFinite() },
                    )
                    HorizontalDivider(
                        modifier = Modifier.padding(start = 42.dp),
                        thickness = 0.5.dp,
                        color = palette.line,
                    )
                    EndpointSummaryRow(
                        isEnd = true,
                        label = tr("Trail end"),
                        point = endPt,
                        fallbackEle = heights.lastOrNull { it.isFinite() },
                    )
                    HorizontalDivider(thickness = 0.5.dp, color = palette.line)
                }
            }

            // Web .ps-attr attribution note
            item(key = "card_note") {
                Text(
                    text = tr(if (hike.isSigned) HIKE_ATTRIBUTION else HIKE_GPX_NOTE),
                    fontSize = 11.sp,
                    lineHeight = 15.sp,
                    color = palette.ink3,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 6.dp),
                )
            }
        }
    }
}

@Composable
private fun HikingNoticeSlot(
    notice: NoticeState?,
    reducedMotion: Boolean,
    onDismiss: () -> Unit,
) {
    val lastNotice = remember { mutableStateOf(notice) }
    if (notice != null) lastNotice.value = notice

    AnimatedVisibility(
        visible = notice != null,
        enter =
            if (reducedMotion) {
                EnterTransition.None
            } else {
                expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(SantiagoMotion.easeTween(160, false))
            },
        exit =
            if (reducedMotion) {
                ExitTransition.None
            } else {
                shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(SantiagoMotion.easeTween(120, false))
            },
    ) {
        val current = lastNotice.value
        if (current != null) {
            HikingNoticeBanner(
                message = tr(current.message),
                isError = current.isError,
                onDismiss = onDismiss,
            )
        }
    }
}

@Composable
private fun EndpointSummaryRow(
    isEnd: Boolean,
    label: String,
    point: HikePoint,
    fallbackEle: Double?,
) {
    val palette = rememberHikingPalette()
    val ele = point.ele?.takeIf { it.isFinite() } ?: fallbackEle?.takeIf { it.isFinite() }
    val coordText = buildString {
        append(String.format(Locale.US, "%.5f, %.5f", point.lat, point.lon))
        if (ele != null) {
            append(" · ")
            append(ele.roundToInt())
            append(" m")
        }
    }
    Row(
        modifier =
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp).clearAndSetSemantics {
                contentDescription = spokenLine(label, coordText)
            },
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        TrailEndpointMarker(
            isEnd = isEnd,
            modifier = Modifier.padding(top = 3.dp),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = label,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.ink,
            )
            Text(
                text = coordText,
                style =
                    androidx.compose.material3.MaterialTheme.typography.bodySmall.copy(
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                        fontFeatureSettings = "tnum",
                    ),
                color = palette.ink2,
            )
        }
    }
}

private sealed interface GpxImportOutcome {
    data object TooLarge : GpxImportOutcome

    data object NoTrack : GpxImportOutcome

    data class Success(val hike: Hike) : GpxImportOutcome
}

private fun readAndParseGpxFromUri(context: Context, uri: Uri): GpxImportOutcome {
    var displayName = ""
    var reportedSize = -1L
    runCatching {
        context.contentResolver
            .query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        displayName = cursor.getString(nameIdx).orEmpty()
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        reportedSize = cursor.getLong(sizeIdx)
                    }
                }
            }
    }
    if (reportedSize > MAX_IMPORT_FILE_BYTES) {
        return GpxImportOutcome.TooLarge
    }
    val stream = context.contentResolver.openInputStream(uri) ?: return GpxImportOutcome.NoTrack
    val bytes =
        stream.use { input ->
            readBoundedBytes(input, MAX_IMPORT_FILE_BYTES)
        } ?: return GpxImportOutcome.TooLarge

    val text = decodeGpx(bytes)
    val parsed = parseGpx(text) ?: return GpxImportOutcome.NoTrack
    val fallbackName = displayName.replace(Regex("""\.gpx$""", RegexOption.IGNORE_CASE), "").trim()
    val title = splitTitle(parsed.name.ifBlank { fallbackName })
    val kept = prepareImportedPoints(parsed.points, KEEP_POINTS)
    if (kept.size < 2) return GpxImportOutcome.NoTrack

    val hike =
        Hike(
            id = newImportedHikeId(),
            name = title.name.ifBlank { "Hike" },
            stretch = title.stretch,
            points = kept,
            gapKm = keptGapKm(parsed, kept),
        )
    return GpxImportOutcome.Success(hike)
}
