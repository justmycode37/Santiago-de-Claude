package app.omniroute.santiago.hiking

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Clear
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Directions
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.OpenInBrowser
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapTrail
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.ui.tr
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.roundToInt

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

/**
 * Native Android hiking add-on sheet mirroring `docs/hiking.md` and `src/extensions/hiking/`:
 * - Browse Switzerland's signed hiking routes (`ch.astra.wanderland`) in the current map [bounds]
 *   or by name search via swisstopo's `geo.admin.ch` API.
 * - Inspect a trail's distance, climb, DIN 33466 walking time, and interactive elevation profile
 *   (GPX `<ele>` when mostly present, else swisstopo `profile.json` in LV95).
 * - Import GPX files via Android SAF (bounded to 50 MB, thinned to 1,500 points, persisted in
 *   app-private storage under a 2M-char cap), rename, reverse, export back to GPX, or delete.
 * - Draw the active hike on the MapLibre map via [onRoutes] and plan journeys to trail endpoints
 *   via [onDirections] (keeping the trail drawn on the map through the journey).
 *
 * - Report the open hike's start and end as [Place]s through [onEndpoints] (both null when no hike card is open) and the
 *   height profile's scrub position through [onScrubMarker] (null when the scrub is cleared), so the root can draw
 *   pins and a marker. Both are optional and do nothing unless given.
 *
 * Designed for embedding inside a finite-height, resizable bottom sheet. The root already applies the system bars'
 * insets around the sheet, so this adds none of its own: only a compact 8 dp at the foot of what scrolls.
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
) {
    val context = LocalContext.current
    val focusManager = LocalFocusManager.current
    val scope = rememberCoroutineScope()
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

    var routeFetchJob by remember { mutableStateOf<Job?>(null) }
    var heightsFetchJob by remember { mutableStateOf<Job?>(null) }
    var pickSerial by remember { mutableIntStateOf(0) }

    val allMyHikes = remember(savedHikes, unsavedHikes) {
        val seen = HashSet<String>()
        (unsavedHikes + savedHikes).filter { seen.add(it.id) }
    }
    val unsavedIds = remember(unsavedHikes) { unsavedHikes.mapTo(HashSet()) { it.id } }

    /** The open hike's start and end as pins for the map; both null once no hike is shown. */
    fun publishEndpoints(hike: Hike?) {
        if (hike == null) {
            currentOnEndpoints(null, null)
        } else {
            currentOnEndpoints(endpointPlace(hike, atEnd = false, translate = AppLocalization::translate), endpointPlace(hike, atEnd = true, translate = AppLocalization::translate))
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
                if (current != null &&
                    current.id == targetId &&
                    current.points.size == targetCount &&
                    current.points.firstOrNull() == targetFirst
                ) {
                    val chosen = if (remote.count { it.isFinite() } >= 2) remote else fileHeights
                    heights = chosen
                    heightsStatus = if (chosen.count { it.isFinite() } >= 2) {
                        HeightsStatus.READY
                    } else {
                        HeightsStatus.UNAVAILABLE
                    }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                val current = selectedHike
                if (current != null &&
                    current.id == targetId &&
                    current.points.size == targetCount &&
                    current.points.firstOrNull() == targetFirst
                ) {
                    heights = fileHeights
                    heightsStatus = if (fileHeights.size >= 2) {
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
        currentOnScrubMarker(null)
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
                    notice = NoticeState(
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
    val effectiveBounds = remember(center, bounds) {
        if (bounds != null && bounds.hasSouthWest() && bounds.hasNorthEast()) {
            val lonSpan = kotlin.math.abs(bounds.northEast.lon - bounds.southWest.lon)
            val latSpan = kotlin.math.abs(bounds.northEast.lat - bounds.southWest.lat)
            if (lonSpan > 1e-5 && latSpan > 1e-5) bounds else fallbackBoundsFor(center)
        } else {
            fallbackBoundsFor(center)
        }
    }
    val boundsKey = remember(effectiveBounds) {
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
            val rows = if (trimmed.isNotEmpty()) {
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
    val importLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        val myPick = ++pickSerial
        isImporting = true
        notice = null
        scope.launch {
            try {
                val outcome = withContext(Dispatchers.IO) {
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
                                notice = NoticeState(
                                    "No room for more hikes on this device. Delete one of yours to import another.",
                                    isError = true,
                                )
                            }
                            is StorageWriteResult.Failed -> {
                                unsavedHikes = listOf(hike) + unsavedHikes
                                savedHikes = latestSaved
                                notice = NoticeState(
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
    val exportLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("application/gpx+xml"),
    ) { uri: Uri? ->
        val hikeToExport = pendingExportHike
        pendingExportHike = null
        if (uri == null || hikeToExport == null) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    val xml = serializeGpx(hikeToExport)
                    context.contentResolver.openOutputStream(uri)?.use { stream ->
                        stream.write(xml.toByteArray(Charsets.UTF_8))
                        stream.flush()
                    } ?: error("Output stream unavailable")
                }.isSuccess
            }
            notice = if (ok) {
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

    val activeHike = selectedHike
    if (activeHike != null) {
        HikeDetailView(
            hike = activeHike,
            isUnsaved = activeHike.id in unsavedIds,
            heights = heights,
            heightsStatus = heightsStatus,
            notice = notice,
            onDismissNotice = { notice = null },
            onBack = { returnToList() },
            onScrub = { fraction ->
                currentOnScrubMarker(
                    fraction?.let { pointAtFraction(activeHike.points, it) }?.toCoord(),
                )
            },
            onClose = {
                publishTrail(null)
                currentOnScrubMarker(null)
                currentOnClose()
            },
            onWeb = { currentOnWeb(activeHike.id) },
            onDirectionsStart = {
                // The trail and its pins stay on the map while the journey to the start is planned (docs/hiking.md):
                // drawn first, handed over, then drawn again in case the hand-over cleared what it found on the map.
                publishTrail(activeHike)
                currentOnScrubMarker(null)
                currentOnDirections(endpointPlace(activeHike, atEnd = false, translate = AppLocalization::translate))
                publishTrail(activeHike)
            },
            onDirectionsEnd = {
                publishTrail(activeHike)
                currentOnScrubMarker(null)
                currentOnDirections(endpointPlace(activeHike, atEnd = true, translate = AppLocalization::translate))
                publishTrail(activeHike)
            },
            onReverse = {
                val flipped = reverseHike(activeHike)
                if (activeHike.isImported) {
                    scope.launch {
                        if (activeHike.id in unsavedIds) {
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
                pendingExportHike = activeHike
                runCatching {
                    exportLauncher.launch(suggestedGpxFilename(activeHike))
                }.onFailure {
                    pendingExportHike = null
                    notice = NoticeState("Could not open file saver.", isError = true)
                }
            },
            onRename = { showRenameDialog = true },
            onDelete = { showDeleteDialog = true },
            modifier = modifier,
        )

        if (showDeleteDialog && activeHike.isImported) {
            DeleteHikeDialog(
                hikeName = activeHike.name,
                onConfirm = {
                    showDeleteDialog = false
                    scope.launch {
                        if (activeHike.id in unsavedIds) {
                            unsavedHikes = unsavedHikes.filterNot { it.id == activeHike.id }
                        } else {
                            val nextSaved = savedHikes.filterNot { it.id == activeHike.id }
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

        if (showRenameDialog && activeHike.isImported) {
            RenameHikeDialog(
                initialName = activeHike.name,
                initialStretch = activeHike.stretch,
                onSave = { newName, newStretch ->
                    showRenameDialog = false
                    val renamed = activeHike.copy(name = newName, stretch = newStretch)
                    scope.launch {
                        if (activeHike.id in unsavedIds) {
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
    } else {
        val filteredMine = remember(allMyHikes, searchQuery) {
            val q = searchQuery.trim().lowercase(Locale.getDefault())
            if (q.isEmpty()) {
                allMyHikes
            } else {
                allMyHikes.filter { "${it.name} ${it.stretch}".lowercase(Locale.getDefault()).contains(q) }
            }
        }

        HikesListView(
            query = searchQuery,
            onQueryChange = { searchQuery = it },
            onSearchSubmit = {
                focusManager.clearFocus()
                refreshNonce++
            },
            isImporting = isImporting,
            loadingRouteId = loadingRouteId,
            myHikes = filteredMine,
            unsavedIds = unsavedIds,
            routesState = routesState,
            notice = notice,
            onDismissNotice = { notice = null },
            onImportClick = {
                runCatching {
                    importLauncher.launch(arrayOf("*/*"))
                }.onFailure {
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
            modifier = modifier,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HikesListView(
    query: String,
    onQueryChange: (String) -> Unit,
    onSearchSubmit: () -> Unit,
    isImporting: Boolean,
    loadingRouteId: String?,
    myHikes: List<Hike>,
    unsavedIds: Set<String>,
    routesState: RoutesListState,
    notice: NoticeState?,
    onDismissNotice: () -> Unit,
    onImportClick: () -> Unit,
    onRetryRoutes: () -> Unit,
    onOpenHike: (String) -> Unit,
    onWeb: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val trimmed = query.trim()

    Column(modifier = modifier.fillMaxWidth()) {
        // Compact sheet header: the only part that stays put, so large text never leaves the list without room
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ImportedHikeBadge()
            Spacer(modifier = Modifier.width(10.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = tr("Hikes"),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics { heading() },
                )
                Text(
                    text = if (loadingRouteId != null) {
                        tr("Loading the route…")
                    } else {
                        tr("Signed routes in Switzerland and your own")
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            IconButton(onClick = onWeb) {
                Icon(
                    imageVector = Icons.Rounded.OpenInBrowser,
                    contentDescription = tr("Open web view"),
                )
            }
            IconButton(onClick = onClose) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = tr("Close"),
                )
            }
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

        // Everything else scrolls together (search and actions included), so a small sheet or 200 % text can still
        // reach every row; the bottom padding is compact because the root already insets the sheet for the system bars.
        LazyColumn(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f, fill = false),
            contentPadding = PaddingValues(bottom = 8.dp),
        ) {
            item(key = "search") {
                OutlinedTextField(
                    value = query,
                    onValueChange = { onQueryChange(it.take(120)) },
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                    placeholder = { Text(text = tr("Search hiking routes")) },
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.Rounded.Search,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                    },
                    trailingIcon = if (query.isNotEmpty()) {
                        {
                            IconButton(onClick = { onQueryChange("") }) {
                                Icon(
                                    imageVector = Icons.Rounded.Clear,
                                    contentDescription = tr("Clear"),
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                    } else {
                        null
                    },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { onSearchSubmit() }),
                )
            }

            // Action bar: Import GPX + Refresh (wraps instead of running off the side)
            item(key = "list_actions") {
                FlowRow(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    FilledTonalButton(
                        onClick = onImportClick,
                        enabled = !isImporting,
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                    ) {
                        if (isImporting) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                            )
                        } else {
                            Icon(
                                imageVector = Icons.Rounded.UploadFile,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                        Spacer(modifier = Modifier.width(6.dp))
                        Text(text = tr("Import GPX"))
                    }
                    if (routesState is RoutesListState.Ready || routesState is RoutesListState.Error) {
                        AssistChip(
                            onClick = onRetryRoutes,
                            label = { Text(text = tr("Refresh")) },
                            leadingIcon = {
                                Icon(
                                    imageVector = Icons.Rounded.Refresh,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                )
                            },
                        )
                    }
                }
            }

            if (notice != null) {
                item(key = "list_notice") {
                    HikingNoticeBanner(
                        message = tr(notice.message),
                        isError = notice.isError,
                        onDismiss = onDismissNotice,
                    )
                }
            }

            // Local GPX hikes section
            if (myHikes.isNotEmpty()) {
                item(key = "section_mine") {
                    HikingSectionHeader(title = tr("Your hikes"))
                }
                items(myHikes, key = { it.id }) { hike ->
                    HikeListRow(
                        id = hike.id,
                        name = hike.name,
                        subtitle = hikeSubtitle(hike),
                        unsavedBadge = hike.id in unsavedIds,
                        onClick = { onOpenHike(hike.id) },
                    )
                    HorizontalDivider(
                        modifier = Modifier.padding(start = 64.dp),
                        color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.35f),
                    )
                }
            }

            // Signed routes section (viewport or text search)
            item(key = "section_routes") {
                HikingSectionHeader(title = if (trimmed.isNotEmpty()) tr("Routes") else tr("On the map"))
            }

            when (routesState) {
                RoutesListState.Loading -> {
                    item(key = "routes_loading") {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                            Text(
                                text = tr("Loading…"),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
                RoutesListState.TooZoomedOut -> {
                    item(key = "routes_zoom") {
                        Text(
                            text = tr("Zoom in to see the hiking routes here, or search for one."),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                        )
                    }
                }
                RoutesListState.Error -> {
                    item(key = "routes_error") {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = tr("Could not reach swisstopo. Check the connection and try again."),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            OutlinedButton(onClick = onRetryRoutes) {
                                Text(text = tr("Try again"))
                            }
                        }
                    }
                }
                is RoutesListState.Ready -> {
                    if (routesState.rows.isEmpty()) {
                        item(key = "routes_empty") {
                            Text(
                                text = if (trimmed.isNotEmpty()) {
                                    tr("No hiking route by that name.")
                                } else {
                                    tr("No signed hiking route here. Move the map, or search for one.")
                                },
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                            )
                        }
                    } else {
                        items(routesState.rows, key = { it.id }) { row ->
                            HikeListRow(
                                id = row.id,
                                name = row.name,
                                subtitle = row.stretch,
                                isLoading = loadingRouteId == row.id,
                                onClick = { onOpenHike(row.id) },
                            )
                            HorizontalDivider(
                                modifier = Modifier.padding(start = 64.dp),
                                color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.35f),
                            )
                        }
                    }
                }
            }

            item(key = "attribution") {
                Text(
                    text = tr(HIKE_ATTRIBUTION),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HikeDetailView(
    hike: Hike,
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
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val sign = remember(hike.id) { routeSign(hike.id) }
    val stats = remember(hike, heights, heightsStatus) {
        computeHikeStats(hike, heights, heightsStatus)
    }
    val listState = rememberLazyListState()

    Column(modifier = modifier.fillMaxWidth()) {
        // Detail header with Back to list, Web, Close
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 4.dp, end = 8.dp, top = 6.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = tr("All hikes"),
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = tr("Hikes"),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
                // "Nationale Route 2" / "Itinéraire national 2" / "Percorso nazionale 2": one phrase in the app language
                val kindSubtitle = when {
                    sign != null -> routeSignLabel(sign)
                    isUnsaved -> tr("Imported GPX · temporary")
                    else -> tr("Imported GPX")
                }
                Text(
                    text = kindSubtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            IconButton(onClick = onWeb) {
                Icon(
                    imageVector = Icons.Rounded.OpenInBrowser,
                    contentDescription = tr("Open web view"),
                )
            }
            IconButton(onClick = onClose) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = tr("Close"),
                )
            }
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

        LazyColumn(
            state = listState,
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f, fill = false),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Hike identity header (sign + full wrapped title + stretch)
            item(key = "card_title") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    if (sign != null) {
                        // (the header above already says which route it is)
                        RouteSignBadge(sign = sign, large = true, decorative = true)
                    } else {
                        ImportedHikeBadge(large = true)
                    }
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Text(
                            text = hike.name,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.semantics { heading() },
                        )
                        if (hike.stretch.isNotBlank()) {
                            Text(
                                text = hike.stretch,
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }

            // Stats strip
            item(key = "card_stats") {
                HikeStatsRow(stats = stats, heightsStatus = heightsStatus)
            }

            // Height profile chart or loading bar
            if (heightsStatus == HeightsStatus.LOADING) {
                item(key = "profile_loading") {
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
                    ) {
                        Column(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = tr("Loading height profile…"),
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                        }
                    }
                }
            } else if (heights.count { it.isFinite() } >= 2) {
                item(key = "profile_chart") {
                    ElevationProfileChart(
                        heights = heights,
                        distanceKm = stats.distanceKm,
                        onScrub = onScrub,
                    )
                }
            }

            // Trail endpoints summary (Start & End coordinates + elevation if known)
            item(key = "endpoints_info") {
                val startPt = hike.points.first()
                val endPt = hike.points.last()
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        EndpointSummaryRow(
                            dotColor = palette.startBadge,
                            label = tr("Trail start"),
                            point = startPt,
                            fallbackEle = heights.firstOrNull { it.isFinite() },
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.35f))
                        EndpointSummaryRow(
                            dotColor = palette.endBadge,
                            label = tr("Trail end"),
                            point = endPt,
                            fallbackEle = heights.lastOrNull { it.isFinite() },
                        )
                    }
                }
            }

            // Secondary actions: Reverse, Export GPX, plus Rename & Delete for imported hikes. They wrap onto more
            // lines at large text instead of scrolling sideways out of reach.
            item(key = "secondary_actions") {
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    AssistChip(
                        onClick = onReverse,
                        label = { Text(text = tr("Reverse")) },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Rounded.SwapVert,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp),
                            )
                        },
                    )
                    AssistChip(
                        onClick = onExport,
                        label = { Text(text = tr("Export GPX")) },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Rounded.Download,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp),
                            )
                        },
                    )
                    if (hike.isImported) {
                        AssistChip(
                            onClick = onRename,
                            label = { Text(text = tr("Rename")) },
                            leadingIcon = {
                                Icon(
                                    imageVector = Icons.Rounded.Edit,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                )
                            },
                        )
                        AssistChip(
                            onClick = onDelete,
                            label = { Text(text = tr("Delete")) },
                            leadingIcon = {
                                Icon(
                                    imageVector = Icons.Rounded.DeleteOutline,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.size(16.dp),
                                )
                            },
                        )
                    }
                }
            }

            // Attribution note
            item(key = "card_note") {
                Text(
                    text = tr(if (hike.isSigned) HIKE_ATTRIBUTION else HIKE_GPX_NOTE),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        // A result (export done, could not save) stays in view above the actions, wherever the card is scrolled to
        if (notice != null) {
            HikingNoticeBanner(
                message = tr(notice.message),
                isError = notice.isError,
                onDismiss = onDismissNotice,
            )
        }

        // The two actions the card exists for are pinned under what scrolls, never below the fold
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
        HikeJourneyActions(
            onStart = onDirectionsStart,
            onEnd = onDirectionsEnd,
        )
    }
}

/** "To start" / "To end": plan the journey to either end of the trail. Pinned at the foot of the card. */
@Composable
private fun HikeJourneyActions(
    onStart: () -> Unit,
    onEnd: () -> Unit,
) {
    val large = LocalDensity.current.fontScale >= 1.3f
    val startLabel = tr("To start")
    val endLabel = tr("To end")
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Button(
            onClick = onStart,
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp),
        ) {
            if (!large) {
                Icon(
                    imageVector = Icons.Rounded.Directions,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(modifier = Modifier.width(6.dp))
            }
            Text(text = startLabel, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        FilledTonalButton(
            onClick = onEnd,
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp),
        ) {
            if (!large) {
                Icon(
                    imageVector = Icons.Rounded.Flag,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(modifier = Modifier.width(6.dp))
            }
            Text(text = endLabel, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun EndpointSummaryRow(
    dotColor: Color,
    label: String,
    point: HikePoint,
    fallbackEle: Double?,
) {
    val ele = point.ele?.takeIf { it.isFinite() } ?: fallbackEle?.takeIf { it.isFinite() }
    val coordText = buildString {
        append(String.format(Locale.US, "%.5f, %.5f", point.lat, point.lon))
        if (ele != null) {
            append(" · ")
            append(ele.roundToInt())
            append(" m")
        }
    }
    // One phrase for a screen reader ("Ende, 46.94, 7.44, 540 m"); the label sits above the coordinates, not in a
    // fixed-width column that clips "Arrivée" at large text.
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clearAndSetSemantics { contentDescription = spokenLine(label, coordText) },
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier
                .padding(top = 5.dp)
                .size(10.dp)
                .clip(CircleShape)
                .background(dotColor),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = coordText,
                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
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
        context.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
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
    val bytes = stream.use { input ->
        readBoundedBytes(input, MAX_IMPORT_FILE_BYTES)
    } ?: return GpxImportOutcome.TooLarge

    val text = decodeGpx(bytes)
    val parsed = parseGpx(text) ?: return GpxImportOutcome.NoTrack
    val fallbackName = displayName.replace(Regex("""\.gpx$""", RegexOption.IGNORE_CASE), "").trim()
    val title = splitTitle(parsed.name.ifBlank { fallbackName })
    val kept = prepareImportedPoints(parsed.points, KEEP_POINTS)
    if (kept.size < 2) return GpxImportOutcome.NoTrack

    val hike = Hike(
        id = newImportedHikeId(),
        name = title.name.ifBlank { "Hike" },
        stretch = title.stretch,
        points = kept,
    )
    return GpxImportOutcome.Success(hike)
}
