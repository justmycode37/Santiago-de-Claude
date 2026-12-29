package app.omniroute.santiago.board

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Accessible
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.TIMETABLE_LATER
import app.omniroute.santiago.isWhyClosed
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.tr
import kante.v1.Mode
import kante.v1.Place
import kante.v1.QuayAccess
import kante.v1.TripRequest
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

private enum class BoardBodyPhase {
    LOADING,
    ERROR,
    EMPTY,
    LIST,
}

/**
 * Bounded bottom-sheet departure board for [station], with live 30 s refresh, 5 s departure expiry, 60 s warm cache,
 * quay/platform and wheelchair filtering, delay/platform-change/cancellation indicators, time-horizon grouping,
 * discoverable vehicle follow, and isolated later-departure pagination with inline retry.
 */
@Composable
fun BoardSheet(
    client: KanteClient,
    station: Place,
    onClose: () -> Unit,
    onTrip: (TripRequest) -> Unit,
    onDirections: (Place) -> Unit,
    onStation: (String) -> Unit,
    onWidget: () -> Unit,
    modifier: Modifier = Modifier,
    initialPlatform: String? = null,
    onModel: (() -> Unit)? = null,
    onFrom: (() -> Unit)? = null,
    onFavorite: (() -> Unit)? = null,
    saved: Boolean = false,
    /** Like [onTrip], with the departing quay's id (so the trip view can preselect that stop and platform). */
    onTripAt: ((TripRequest, String) -> Unit)? = null,
    /** Reports the platform filter (a [platformKey]) whenever it changes, e.g. to highlight it on the map. */
    onPlatformChange: ((String?) -> Unit)? = null,
    /** Like [onModel], with the platform filter in force when tapped (null: whole station). */
    onModelAt: ((String?) -> Unit)? = null,
    localOnly: Boolean = false,
    onFollowVehicle: ((String, String, Int, kante.v1.Line, String) -> Unit)? = null,
) {
    val dataSource = remember(client, localOnly) { KanteBoardDataSource(client, localOnly) }
    internalBoardSheet(
        dataSource = dataSource,
        station = station,
        onClose = onClose,
        onTrip = onTrip,
        onDirections = onDirections,
        onStation = onStation,
        // The home-screen widget always requests departures online.
        onWidget = onWidget.takeUnless { localOnly },
        modifier = modifier,
        initialPlatform = initialPlatform,
        onModel = onModel,
        onFrom = onFrom,
        onFavorite = onFavorite,
        saved = saved,
        onTripAt = onTripAt,
        onPlatformChange = onPlatformChange,
        onModelAt = onModelAt,
        onFollowVehicle = onFollowVehicle,
    )
}

internal fun shouldRefreshBoardOnReconnect(state: BoardUiState, nowMs: Long): Boolean =
    state.error != null ||
        state.staleSinceMs != null ||
        (state.isLoading && state.allRows.isEmpty()) ||
        state.isRefreshing ||
        (state.lastLoadedMs != null && nowMs - state.lastLoadedMs >= BOARD_REFRESH_MS)

@Composable
internal fun internalBoardSheet(
    dataSource: BoardDataSource,
    station: Place,
    onClose: () -> Unit,
    onTrip: (TripRequest) -> Unit,
    onDirections: (Place) -> Unit,
    onStation: (String) -> Unit,
    onWidget: (() -> Unit)?,
    modifier: Modifier = Modifier,
    initialPlatform: String? = null,
    onModel: (() -> Unit)? = null,
    onFrom: (() -> Unit)? = null,
    onFavorite: (() -> Unit)? = null,
    saved: Boolean = false,
    onTripAt: ((TripRequest, String) -> Unit)? = null,
    onPlatformChange: ((String?) -> Unit)? = null,
    onModelAt: ((String?) -> Unit)? = null,
    onFollowVehicle: ((String, String, Int, kante.v1.Line, String) -> Unit)? = null,
    cache: BoardCache = SharedBoardCache.instance,
    networkOnline: Flow<Boolean>? = null,
    clockMs: () -> Long = System::currentTimeMillis,
) {
    val palette = rememberBoardPalette()
    val reducedMotion = rememberBoardReducedMotion()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val isPreview = LocalInspectionMode.current
    var networkOffline by remember { mutableStateOf(false) }

    val controller =
        remember(station.id, initialPlatform, dataSource, cache) {
            BoardSessionController(
                    station = station,
                    dataSource = dataSource,
                    initialPlatform = initialPlatform,
                    cache = cache,
                    clockMs = clockMs,
                    engineNowMs = { EngineClock.fromPhone(clockMs()) },
                )
                .apply { setNetworkOffline(networkOffline) }
        }
    DisposableEffect(controller) {
        onDispose { controller.cancelAll() }
    }

    val uiState = controller.uiState
    var nowMs by remember(station.id) { mutableLongStateOf(clockMs()) }
    val currentOnPlatformChange by rememberUpdatedState(onPlatformChange)

    fun triggerManualRefresh() {
        nowMs = clockMs()
        controller.launchRefresh(
            scope = scope,
            silent = controller.uiState.allRows.isNotEmpty(),
            onLoaded = { loadedAt -> nowMs = maxOf(nowMs, loadedAt) },
        )
    }

    // Initial load when station changes
    LaunchedEffect(controller) {
        controller
            .launchRefresh(
                scope = this,
                silent = false,
                onLoaded = { loadedAt -> nowMs = maxOf(nowMs, loadedAt) },
            )
            .join()
    }

    // Live 30 s refresh, 5 s expiry tick, and automatic tunnel/offline recovery while STARTED.
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(controller, lifecycleOwner) {
        lifecycleOwner.whileStarted {
            val onlineFlow = networkOnline ?: if (!isPreview) networkAvailability(context) else null
            if (onlineFlow != null) {
                launch {
                    var wasOffline = networkOffline
                    onlineFlow.collect { available ->
                        val offline = !available
                        networkOffline = offline
                        controller.setNetworkOffline(offline)
                        val st = controller.uiState
                        if (available && wasOffline) {
                            when {
                                shouldRefreshBoardOnReconnect(st, clockMs()) -> {
                                    controller.launchRefresh(
                                        scope = scope,
                                        silent = st.allRows.isNotEmpty(),
                                        onLoaded = { loadedAt -> nowMs = maxOf(nowMs, loadedAt) },
                                    )
                                }
                                st.laterLoadFailed || st.isLoadingLater -> {
                                    controller.launchLater(
                                        scope = scope,
                                        hasMoreLocal = false,
                                        forceRestart = true,
                                    )
                                }
                            }
                        }
                        wasOffline = offline
                    }
                }
            }
            launch {
                snapshotFlow {
                    val st = controller.uiState
                    listOf(st.allRows, st.visibleLimit, st.lastLoadedMs, st.selectedPlatformKey, st.wheelchairOnly)
                }
                    .collectLatest {
                        while (true) {
                            val now = clockMs()
                            nowMs = now
                            val st = controller.uiState
                            val engineSec = EngineClock.fromPhone(now) / 1000L
                            val shown =
                                filterVisibleRows(st.allRows, engineSec, st.selectedPlatformKey, st.wheelchairOnly).rows
                            val waitMs =
                                nextBoardTickDelayMs(shown, st.visibleLimit, st.lastLoadedMs, now, engineSec) ?: break
                            delay(waitMs)
                        }
                    }
            }
            runResilientLivePolling(
                intervalMs = BOARD_REFRESH_MS,
                clockMs = clockMs,
                lastUpdateMs = { controller.uiState.lastLoadedMs },
                isOnline = { !networkOffline },
            ) {
                val st = controller.uiState
                if (st.isLoading || st.isRefreshing || st.error != null) return@runResilientLivePolling true
                var ok = false
                controller
                    .launchRefresh(
                        scope = this,
                        silent = true,
                        onLoaded = { loadedAt ->
                            ok = true
                            nowMs = maxOf(nowMs, loadedAt)
                        },
                    )
                    .join()
                ok
            }
        }
    }

    // The board of a stop nearby is the phone's own: it comes by itself as soon as the timetable is there.
    val waitsForTimetable = uiState.error == TIMETABLE_LATER
    LaunchedEffect(controller, lifecycleOwner, waitsForTimetable) {
        if (!waitsForTimetable) return@LaunchedEffect
        lifecycleOwner.whileStarted {
            awaitTimetable(dataSource, { controller.uiState.error == TIMETABLE_LATER }) {
                controller
                    .launchRefresh(
                        scope = this,
                        silent = true,
                        onLoaded = { loadedAt -> nowMs = maxOf(nowMs, loadedAt) },
                    )
                    .join()
            }
        }
    }

    LaunchedEffect(uiState.selectedPlatformKey) {
        currentOnPlatformChange?.invoke(uiState.selectedPlatformKey)
    }

    val activeStation = uiState.resolvedStation ?: station
    val primaryMode =
        activeStation.modesList.firstOrNull { it != Mode.MODE_UNSPECIFIED } ?: uiState.allRows.firstOrNull()?.line?.mode
    val nowSec = EngineClock.fromPhone(nowMs) / 1000L
    val filtered =
        remember(uiState.allRows, nowSec, uiState.selectedPlatformKey, uiState.wheelchairOnly) {
            filterVisibleRows(
                rows = uiState.allRows,
                nowSec = nowSec,
                selectedPlatformKey = uiState.selectedPlatformKey,
                wheelchairOnly = uiState.wheelchairOnly,
            )
        }
    val visibleRows =
        remember(filtered.rows, uiState.visibleLimit) {
            filtered.rows.take(uiState.visibleLimit)
        }
    val sections =
        remember(visibleRows, nowSec) {
            groupBoardRows(visibleRows, nowSec)
        }
    val disruptions =
        remember(visibleRows) {
            summarizeBoardDisruptions(visibleRows)
        }
    val hasWheelchairData = remember(uiState.quays) { hasWheelchairAccessInfo(uiState.quays) }
    val selectedPlatformOption =
        remember(uiState.platformOptions, uiState.selectedPlatformKey) {
            uiState.selectedPlatformKey?.let { key -> uiState.platformOptions.firstOrNull { it.key == key } }
        }
    val isOffline = networkOffline || uiState.isOffline
    val isDataStale =
        uiState.staleSinceMs != null || (uiState.lastLoadedMs != null && nowMs - uiState.lastLoadedMs > BOARD_STALE_MS)

    val departuresLabel = tr("Departures")
    val liveModeLabel =
        when {
            isOffline && uiState.allRows.isNotEmpty() -> tr("No connection")
            uiState.realtime -> tr("Live times")
            // Rows kept from an earlier live page still show live dots and delays: neither claim would be true of the
            // board.
            visibleRows.any { it.live } -> departuresLabel
            else -> tr("Timetable only")
        }
    val liveSubtitle = buildString {
        if (selectedPlatformOption != null) {
            append(tr(selectedPlatformOption.nounKey))
            append(' ')
            append(selectedPlatformOption.displayLabel)
            append(" · ")
        } else if (activeStation.hasDetail() && activeStation.detail.isNotBlank()) {
            append(activeStation.detail.trim())
            append(" · ")
        }
        append(liveModeLabel)
    }

    val bodyPhase =
        when {
            uiState.isLoading && uiState.allRows.isEmpty() -> BoardBodyPhase.LOADING
            uiState.error != null && uiState.allRows.isEmpty() -> BoardBodyPhase.ERROR
            visibleRows.isEmpty() -> BoardBodyPhase.EMPTY
            else -> BoardBodyPhase.LIST
        }

    Column(modifier = modifier.fillMaxWidth().testTag("board-sheet")) {
        // Web-faithful .pf-head header with .pf-dot platform/mode badge
        CompactSheetHeader(
            title = activeStation.name.ifBlank { departuresLabel },
            subtitle = if (uiState.isLoading && uiState.allRows.isEmpty()) departuresLabel else liveSubtitle,
            leading = {
                Surface(
                    shape = RoundedCornerShape(18.dp),
                    color = palette.platformDotBg,
                    contentColor = palette.platformDotFg,
                    border = BorderStroke(1.dp, palette.platformDotBorder),
                    modifier = Modifier.widthIn(min = 36.dp).height(36.dp),
                ) {
                    Box(
                        modifier = Modifier.padding(horizontal = 7.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        AnimatedContent(
                            targetState = selectedPlatformOption?.displayLabel,
                            transitionSpec = {
                                if (reducedMotion) {
                                    ContentTransform(EnterTransition.None, ExitTransition.None)
                                } else {
                                    (fadeIn(tween(150)) + scaleIn(tween(180), initialScale = 0.88f)) togetherWith
                                        fadeOut(tween(110))
                                }
                            },
                            label = "pfDotBadge",
                        ) { platLabel ->
                            if (platLabel != null) {
                                Text(
                                    text = platLabel,
                                    fontSize = 15.sp,
                                    lineHeight = 18.sp,
                                    fontWeight = FontWeight.Bold,
                                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                    maxLines = 1,
                                    softWrap = false,
                                )
                            } else {
                                Icon(
                                    imageVector = modeIconVector(primaryMode),
                                    contentDescription = null,
                                    modifier = Modifier.size(19.dp),
                                )
                            }
                        }
                    }
                }
            },
            isRefreshing = uiState.isRefreshing,
            onRefresh = ::triggerManualRefresh,
            onClose = onClose,
            extraAction = {
                if (onWidget != null)
                    BoardRoundButton(
                        onClick = onWidget,
                        contentDescription = tr("Add to home screen"),
                    ) {
                        Icon(
                            imageVector = BoardIcons.Widget,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                    }
            },
        )

        // Action row mirroring web .pf-acts (Directions, 3D view) and .pf-near (related stations)
        LazyRow(
            modifier = Modifier.fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            item(key = "directions") {
                BoardActionPill(
                    label = tr("Directions"),
                    onClick = { onDirections(activeStation) },
                    style = BoardPillStyle.PRIMARY,
                    icon = BoardIcons.Directions,
                )
            }
            if (onModelAt != null || onModel != null) {
                item(key = "model") {
                    BoardActionPill(
                        label = tr("3D view"),
                        onClick = {
                            if (onModelAt != null) onModelAt(uiState.selectedPlatformKey) else onModel?.invoke()
                        },
                        style = BoardPillStyle.PRIMARY,
                        icon = BoardIcons.Cube,
                    )
                }
            }
            if (onFrom != null) {
                item(key = "from") {
                    BoardActionPill(
                        label = tr("Start here"),
                        onClick = onFrom,
                        style = BoardPillStyle.TONAL,
                        icon = BoardIcons.OriginRing,
                    )
                }
            }
            if (onFavorite != null) {
                item(key = "favorite") {
                    BoardActionPill(
                        label = tr(if (saved) "Saved" else "Save"),
                        onClick = onFavorite,
                        style = if (saved) BoardPillStyle.ACTIVE else BoardPillStyle.TONAL,
                        icon = if (saved) BoardIcons.BookmarkFilled else BoardIcons.Bookmark,
                    )
                }
            }
            items(uiState.relatedStations, key = { "station:${it.stationId}" }) { rel ->
                BoardActionPill(
                    label = rel.name,
                    onClick = { onStation(rel.stationId) },
                    style = BoardPillStyle.TONAL,
                )
            }
        }

        // Platform / quay filter chips + step-free wheelchair toggle
        BoardExpandVisibility(visible = uiState.platformOptions.size > 1 || hasWheelchairData) {
            LazyRow(
                modifier = Modifier.fillMaxWidth(),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (uiState.platformOptions.size > 1) {
                    item(key = "all_platforms") {
                        BoardFilterPill(
                            label = tr("All"),
                            selected = uiState.selectedPlatformKey == null,
                            onClick = { controller.selectPlatform(null) },
                            leadingIcon = if (uiState.selectedPlatformKey == null) BoardIcons.Check else null,
                        )
                    }
                    items(uiState.platformOptions, key = { "plat:${it.key}" }) { option ->
                        val selected = uiState.selectedPlatformKey == option.key
                        val nounText = tr(option.nounKey)
                        BoardFilterPill(
                            label = "$nounText ${option.displayLabel}",
                            selected = selected,
                            onClick = { controller.togglePlatform(option.key) },
                        )
                    }
                }
                if (hasWheelchairData) {
                    item(key = "wheelchair_filter") {
                        BoardFilterPill(
                            label = tr("Step-free boarding"),
                            selected = uiState.wheelchairOnly,
                            onClick = { controller.toggleWheelchair() },
                            leadingIcon = Icons.AutoMirrored.Rounded.Accessible,
                        )
                    }
                }
            }
        }

        // Selected platform metadata strip (access, floor level, street side)
        val showPlatformMeta =
            selectedPlatformOption != null &&
                (selectedPlatformOption.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED ||
                    selectedPlatformOption.level != null ||
                    !selectedPlatformOption.sideText.isNullOrBlank())
        BoardExpandVisibility(visible = showPlatformMeta) {
            val opt = selectedPlatformOption
            if (opt != null) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (opt.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED) {
                        WheelchairBadge(access = opt.access, compact = false)
                    }
                    val streetLevelWord = tr("street level")
                    val floorWord = tr("Floor")
                    opt.level?.let { lvl ->
                        val formatted = formatLevel(lvl)
                        val levelLabel = if (formatted == "street level") streetLevelWord else "$floorWord $formatted"
                        BoardTag(text = levelLabel, style = BoardTagStyle.LEVEL)
                    }
                    opt.sideText
                        ?.takeIf { it.isNotBlank() }
                        ?.let { side ->
                            Text(
                                text = side,
                                fontSize = 12.sp,
                                lineHeight = 16.sp,
                                color = palette.ink2,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                }
            }
        }

        // Stale / offline warning banner (keeps existing rows visible; never triggered by pagination-only errors)
        BoardExpandVisibility(visible = isDataStale && uiState.allRows.isNotEmpty()) {
            val stamp = formatSwissTimeMs(EngineClock.fromPhone(uiState.staleSinceMs ?: uiState.lastLoadedMs ?: nowMs))
            val staleText =
                if (isOffline) {
                    "${tr("No connection")} · ${tr("Last live update")} $stamp"
                } else {
                    "${tr("Last live update")} $stamp"
                }
            StaleNoticeBanner(
                message = staleText,
                onRetry = ::triggerManualRefresh,
                isOffline = isOffline,
                modifier = Modifier.testTag("board-stale-banner"),
            )
        }

        HorizontalDivider(
            modifier = Modifier.padding(top = 4.dp),
            color = palette.hair,
        )

        // Main scrollable content bounded inside the bottom sheet
        AnimatedContent(
            targetState = bodyPhase,
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            transitionSpec = {
                if (reducedMotion) {
                    ContentTransform(EnterTransition.None, ExitTransition.None)
                } else {
                    fadeIn(tween(180)) togetherWith fadeOut(tween(120))
                }
            },
            label = "boardBodyPhase",
        ) { phase ->
            when (phase) {
                BoardBodyPhase.LOADING -> {
                    SheetLoadingState(message = tr("Loading departures…"))
                }
                BoardBodyPhase.ERROR -> {
                    val showOfflineError = isOffline && uiState.error != "Stop not found" && !isWhyClosed(uiState.error)
                    SheetErrorState(
                        message =
                            tr(
                                if (showOfflineError) "No connection"
                                else uiState.error ?: "Departures could not be loaded.",
                            ),
                        subtitle = if (showOfflineError) tr("Check your connection, then try again.") else null,
                        isOffline = showOfflineError,
                        onRetry = ::triggerManualRefresh,
                    )
                }
                BoardBodyPhase.EMPTY -> {
                    val hasActiveFilters = uiState.wheelchairOnly || uiState.selectedPlatformKey != null
                    val filteredOutAll = hasActiveFilters && filtered.totalActiveCount > 0
                    val emptyHeadline =
                        when {
                            filteredOutAll && uiState.wheelchairOnly -> tr("No step-free departures in the next hours.")
                            else -> tr("No departures in the next hours.")
                        }
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(
                            text = emptyHeadline,
                            fontSize = 14.5.sp,
                            lineHeight = 20.sp,
                            fontWeight = if (filteredOutAll) FontWeight.Medium else FontWeight.Normal,
                            color = palette.ink2,
                            textAlign = TextAlign.Center,
                        )
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (hasActiveFilters) {
                                BoardActionPill(
                                    label = tr("Show all"),
                                    onClick = { controller.clearFilters() },
                                    style = if (filteredOutAll) BoardPillStyle.PRIMARY else BoardPillStyle.TONAL,
                                )
                            }
                            if (!filteredOutAll) {
                                BoardActionPill(
                                    label = tr("Refresh"),
                                    onClick = ::triggerManualRefresh,
                                    style = BoardPillStyle.TONAL,
                                    icon = BoardIcons.Refresh,
                                )
                            }
                        }
                    }
                }
                BoardBodyPhase.LIST -> {
                    val anyFollowable =
                        remember(visibleRows, onFollowVehicle != null) {
                            onFollowVehicle != null && visibleRows.any { it.line != null && !it.cancelled }
                        }
                    LazyColumn(
                        modifier = Modifier.fillMaxWidth(),
                        contentPadding = PaddingValues(bottom = 16.dp),
                    ) {
                        val firstSection = sections.firstOrNull()
                        val hasDisruptions = disruptions.cancelledCount > 0 || disruptions.platformChangeCount > 0
                        val firstHasHeading = firstSection?.hasHeading == true || anyFollowable
                        // One item with one key for all that can stand above the first row. The list holds its place by
                        // the key of the first item it shows: a heading or notice added above that item would push the
                        // row that leaves next out at the top.
                        if (filtered.showingOtherPlatforms || hasDisruptions || firstHasHeading) {
                            item(key = "board_top") {
                                Column {
                                    if (filtered.showingOtherPlatforms) {
                                        OtherPlatformsNotice(onShowAll = { controller.selectPlatform(null) })
                                    } else if (hasDisruptions) {
                                        BoardDisruptionStrip(summary = disruptions)
                                    }
                                    if (firstSection != null && firstHasHeading) {
                                        BoardSectionHeader(
                                            section = firstSection,
                                            fallbackHeading = departuresLabel,
                                            showFollowColumnLabel = anyFollowable,
                                        )
                                    }
                                }
                            }
                        }

                        sections.forEachIndexed { sectionIndex, section ->
                            if (sectionIndex > 0 && section.hasHeading) {
                                item(key = "section_head:${section.key}") {
                                    BoardSectionHeader(
                                        section = section,
                                        fallbackHeading = departuresLabel,
                                        showFollowColumnLabel = false,
                                    )
                                }
                            }

                            items(section.rows, key = { it.key }) { row ->
                                val itemMod =
                                    if (reducedMotion) {
                                        Modifier
                                    } else {
                                        Modifier.animateItem(
                                            fadeInSpec = tween(180),
                                            fadeOutSpec = tween(140),
                                            placementSpec = SantiagoMotion.springTween<IntOffset>(260, false),
                                        )
                                    }
                                Column(modifier = itemMod) {
                                    DepartureRowItem(
                                        row = row,
                                        nowSec = nowSec,
                                        onFollow =
                                            if (onFollowVehicle != null && row.line != null && !row.cancelled) {
                                                {
                                                    onFollowVehicle(
                                                        row.tripId,
                                                        row.serviceDate,
                                                        row.seq,
                                                        row.line,
                                                        row.headsign,
                                                    )
                                                }
                                            } else {
                                                null
                                            },
                                        showPlatform =
                                            row.platformLabel.isNotBlank() &&
                                                (uiState.selectedPlatformKey == null ||
                                                    filtered.showingOtherPlatforms ||
                                                    row.platformChanged ||
                                                    row.platformKey != uiState.selectedPlatformKey),
                                        onClick = {
                                            val request =
                                                TripRequest.newBuilder()
                                                    .setId(row.tripId)
                                                    .setDate(row.serviceDate)
                                                    .build()
                                            if (onTripAt != null) onTripAt(request, row.quayId) else onTrip(request)
                                        },
                                    )
                                    HorizontalDivider(
                                        modifier = Modifier.padding(start = 16.dp),
                                        color = palette.hair,
                                    )
                                }
                            }
                        }

                        // Pagination footer with isolated error + inline retry
                        val hasMoreLocal = filtered.rows.size > visibleRows.size
                        val canFetchMoreFromServer =
                            !hasMoreLocal && uiState.hasMoreServerPages && uiState.allRows.isNotEmpty()
                        if (hasMoreLocal || canFetchMoreFromServer || uiState.laterLoadFailed) {
                            item(key = "later_departures") {
                                LaterDeparturesFooter(
                                    isLoading = uiState.isLoadingLater,
                                    failed = uiState.laterLoadFailed && !hasMoreLocal,
                                    onLoadOrRetry = {
                                        controller.launchLater(
                                            scope = scope,
                                            hasMoreLocal = hasMoreLocal,
                                        )
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private val BoardSection.hasHeading: Boolean
    get() = titleKey != null || clockHeading != null

@Composable
private fun OtherPlatformsNotice(onShowAll: () -> Unit) {
    val palette = rememberBoardPalette()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
        shape = RoundedCornerShape(12.dp),
        color = palette.warnContainer,
        contentColor = palette.warnTextOnTint,
    ) {
        Row(
            modifier = Modifier.padding(start = 12.dp, end = 6.dp, top = 2.dp, bottom = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = BoardIcons.Info,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = tr("From other platforms:"),
                fontSize = 13.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
            )
            Box(
                modifier =
                    Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .clickable(role = Role.Button, onClick = onShowAll)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = tr("Show all"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    textDecoration = TextDecoration.Underline,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BoardDisruptionStrip(summary: BoardDisruptionSummary) {
    FlowRow(
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (summary.platformChangeCount > 0) {
            BoardTag(
                text = "${tr("Platform changed")} (${summary.platformChangeCount})",
                style = BoardTagStyle.WARN,
            )
        }
        if (summary.cancelledCount > 0) {
            BoardTag(
                text = "${tr("Cancelled")} (${summary.cancelledCount})",
                style = BoardTagStyle.ALERT,
            )
        }
    }
}

@Composable
private fun BoardSectionHeader(
    section: BoardSection,
    fallbackHeading: String,
    showFollowColumnLabel: Boolean,
) {
    val palette = rememberBoardPalette()
    val heading = section.titleKey?.let { tr(it) } ?: section.clockHeading ?: fallbackHeading
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 12.dp, top = 8.dp, bottom = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = heading,
            fontSize = 12.5.sp,
            lineHeight = 16.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.ink2,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).then(if (section.hasHeading) Modifier.semantics { heading() } else Modifier),
        )
        if (showFollowColumnLabel) {
            Text(
                text = tr("Follow"),
                fontSize = 12.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.ink2,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.widthIn(max = 136.dp).clearAndSetSemantics {},
            )
        }
    }
}

@Composable
private fun LaterDeparturesFooter(
    isLoading: Boolean,
    failed: Boolean,
    onLoadOrRetry: () -> Unit,
) {
    val palette = rememberBoardPalette()
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (failed && !isLoading) {
            Surface(
                modifier = Modifier.fillMaxWidth().testTag("board-later-error"),
                shape = RoundedCornerShape(16.dp),
                color = palette.warnContainer,
                contentColor = palette.warnTextOnTint,
                border = BorderStroke(1.dp, palette.warn.copy(alpha = 0.35f)),
            ) {
                Row(
                    modifier = Modifier.padding(start = 12.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(
                        imageVector = BoardIcons.Alert,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(
                        text = tr("Later departures could not be loaded."),
                        fontSize = 13.sp,
                        lineHeight = 17.sp,
                        modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                    )
                    Box(
                        modifier =
                            Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .clickable(role = Role.Button, onClick = onLoadOrRetry)
                                .padding(horizontal = 12.dp, vertical = 8.dp)
                                .testTag("board-later-retry"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = tr("Try again"),
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold,
                            color = palette.warnTextOnTint,
                            textDecoration = TextDecoration.Underline,
                        )
                    }
                }
            }
        } else {
            Surface(
                onClick = onLoadOrRetry,
                enabled = !isLoading,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("board-later-btn"),
                shape = RoundedCornerShape(24.dp),
                color = Color.Transparent,
                contentColor = if (isLoading) palette.ink3 else palette.accentInk,
                border = BorderStroke(1.dp, palette.tonal2),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                ) {
                    if (isLoading) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = palette.accentInk,
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                    }
                    Text(
                        text = tr("Later departures"),
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        }
    }
}

internal data class DepartureRowLayoutMetrics(
    val compact: Boolean,
    val headsignBounds: Rect,
    val platformBounds: Rect?,
)

internal fun shouldUseCompactDepartureRow(
    maxWidthDp: Float,
    fontScale: Float,
    hasFollowAction: Boolean,
    showPlatform: Boolean,
    hasWidePlatform: Boolean = false,
): Boolean {
    if (fontScale >= 1.15f && maxWidthDp < 480f) return true
    if (maxWidthDp < 360f) return true
    if (maxWidthDp < 400f && hasFollowAction && showPlatform) return true
    if (maxWidthDp < 430f && hasFollowAction && showPlatform && hasWidePlatform) return true
    if (maxWidthDp < 380f && showPlatform && hasWidePlatform) return true
    return false
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DepartureRowItem(
    row: BoardRow,
    nowSec: Long,
    showPlatform: Boolean,
    onFollow: (() -> Unit)?,
    onClick: () -> Unit,
    onLayoutMetrics: ((DepartureRowLayoutMetrics) -> Unit)? = null,
) {
    val palette = rememberBoardPalette()
    val reducedMotion = rememberBoardReducedMotion()
    val density = LocalDensity.current
    val fontScale = density.fontScale.coerceAtLeast(1f)
    val largeFont = fontScale >= 1.15f
    val timeColWidth = (70f * fontScale).dp.coerceAtMost(104.dp)

    val expectedTime = formatSwissTime(row.depSec)
    val aimedTime = row.aimedDepSec?.let(::formatSwissTime)
    val countdown = computeCountdown(row.depSec, nowSec)
    val cancelledWord = tr("Cancelled")
    val minWord = tr("min")
    val nowWord = tr("leaving now")

    val countdownText =
        when (countdown) {
            CountdownDisplay.Now -> nowWord
            is CountdownDisplay.Minutes -> "${countdown.minutes} $minWord"
            is CountdownDisplay.HoursMinutes -> "${countdown.hours} h ${countdown.minutes} $minWord"
            CountdownDisplay.Passed -> ""
        }

    val rowA11y = departureDescription(rememberBoardWords(), row, expectedTime, countdown is CountdownDisplay.Now)
    val followWord = tr("Follow vehicle")
    val followLabel = if (onFollow != null) followWord else null
    val followButtonA11y =
        if (onFollow != null) {
            val targetName = "${row.lineLabel} ${row.headsign}".trim()
            if (targetName.isNotEmpty()) "$followWord: $targetName" else followWord
        } else {
            ""
        }

    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val rowBg by
        animateColorAsState(
            targetValue = if (pressed) palette.tonal else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(110, reducedMotion),
            label = "depRowBg",
        )

    val hasWidePlatform = showPlatform && (!row.sectors.isNullOrBlank() || row.platformChanged)
    val hasStatusTag = row.cancelled || row.lateMin > 0 || row.earlyMin > 0
    val measureHolder = if (onLayoutMetrics != null) remember(row.key) { arrayOfNulls<Rect>(2) } else null

    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val compactLayout =
            if (constraints.hasBoundedWidth) {
                shouldUseCompactDepartureRow(
                    maxWidthDp = maxWidth.value,
                    fontScale = fontScale,
                    hasFollowAction = onFollow != null,
                    showPlatform = showPlatform,
                    hasWidePlatform = hasWidePlatform,
                )
            } else {
                largeFont
            }
        val headsignMeasureMod =
            if (onLayoutMetrics != null && measureHolder != null) {
                Modifier.onGloballyPositioned { coords ->
                    val rect = coords.boundsInRoot()
                    measureHolder[0] = rect
                    onLayoutMetrics(DepartureRowLayoutMetrics(compactLayout, rect, measureHolder[1]))
                }
            } else {
                Modifier
            }
        val platformMeasureMod =
            if (onLayoutMetrics != null && measureHolder != null) {
                Modifier.onGloballyPositioned { coords ->
                    val rect = coords.boundsInRoot()
                    measureHolder[1] = rect
                    measureHolder[0]?.let { hb ->
                        onLayoutMetrics(DepartureRowLayoutMetrics(compactLayout, hb, rect))
                    }
                }
            } else {
                Modifier
            }

        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .alpha(if (row.cancelled) 0.68f else 1f)
                    .padding(end = if (onFollow != null) 4.dp else 0.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // Main departure route target: tap opens trip details, long-press still triggers follow
            val mainTargetModifier =
                Modifier.weight(1f)
                    .background(rowBg)
                    .defaultMinSize(minHeight = 58.dp)
                    .combinedClickable(
                        role = Role.Button,
                        interactionSource = interaction,
                        indication = null,
                        onClick = onClick,
                        onLongClick = onFollow,
                        onLongClickLabel = followLabel,
                    )
                    .padding(
                        start = 16.dp,
                        end = if (onFollow != null) 4.dp else 16.dp,
                        top = 9.dp,
                        bottom = 9.dp,
                    )
                    // one node per departure: its time, delay, platform and badges are all in rowA11y
                    .clearAndSetSemantics { contentDescription = rowA11y }

            if (compactLayout) {
                // Adaptive two-tier layout when width/fontScale/platform chips would squeeze the destination:
                // Tier 1 gives line badge + destination full width; Tier 2 anchors time/status left and platform right.
                Row(
                    modifier = mainTargetModifier,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            LineBadge(
                                line = row.line,
                                fallbackNumber = row.trainNumber,
                                headsign = row.headsign,
                                showModeIcon = true,
                            )
                            Text(
                                text = row.headsign,
                                fontSize = 15.sp,
                                lineHeight = 19.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (row.cancelled) palette.ink2 else palette.ink,
                                textDecoration = if (row.cancelled) TextDecoration.LineThrough else TextDecoration.None,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f).then(headsignMeasureMod),
                            )
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            FlowRow(
                                modifier = Modifier.weight(1f),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                DepartureExpectedTime(
                                    expectedTime = expectedTime,
                                    row = row,
                                    palette = palette,
                                )
                                if (hasStatusTag) {
                                    DepartureStatusTag(
                                        row = row,
                                        expectedTime = expectedTime,
                                        aimedTime = aimedTime,
                                        cancelledWord = cancelledWord,
                                        palette = palette,
                                        wrapDelay = false,
                                    )
                                }
                                if (!row.cancelled && countdownText.isNotEmpty()) {
                                    DepartureCountdownText(
                                        countdown = countdown,
                                        countdownText = countdownText,
                                        live = row.live,
                                        palette = palette,
                                    )
                                }
                            }

                            if (showPlatform) {
                                PlatformChip(
                                    label = row.platformLabel,
                                    plannedLabel = row.plannedLabel,
                                    nounKey = row.nounKey,
                                    sectors = row.sectors,
                                    modifier = platformMeasureMod,
                                )
                            }
                        }

                        DepartureSecondaryMeta(
                            row = row,
                            minWord = minWord,
                            palette = palette,
                        )
                    }

                    if (onFollow == null) {
                        Spacer(modifier = Modifier.width(4.dp))
                        Icon(
                            imageVector = BoardIcons.Right,
                            contentDescription = null,
                            tint = palette.ink3,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            } else {
                // Classic three-column Swiss departure board row when horizontal space is generous
                Row(
                    modifier = mainTargetModifier,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // Start column: tabular expected time + delay/disruption status + live countdown
                    Column(
                        modifier = Modifier.width(timeColWidth),
                        horizontalAlignment = Alignment.Start,
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        DepartureExpectedTime(
                            expectedTime = expectedTime,
                            row = row,
                            palette = palette,
                        )
                        if (hasStatusTag) {
                            DepartureStatusTag(
                                row = row,
                                expectedTime = expectedTime,
                                aimedTime = aimedTime,
                                cancelledWord = cancelledWord,
                                palette = palette,
                                wrapDelay = true,
                            )
                        }
                        if (!row.cancelled && countdownText.isNotEmpty()) {
                            DepartureCountdownText(
                                countdown = countdown,
                                countdownText = countdownText,
                                live = row.live,
                                palette = palette,
                            )
                        }
                    }

                    Spacer(modifier = Modifier.width(8.dp))

                    // Center column: line badge + destination + optional towards/headway/extra/wheelchair details
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            LineBadge(
                                line = row.line,
                                fallbackNumber = row.trainNumber,
                                headsign = row.headsign,
                                showModeIcon = true,
                            )
                            Text(
                                text = row.headsign,
                                fontSize = 15.sp,
                                lineHeight = 19.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (row.cancelled) palette.ink2 else palette.ink,
                                textDecoration = if (row.cancelled) TextDecoration.LineThrough else TextDecoration.None,
                                maxLines = if (largeFont) 2 else 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f).then(headsignMeasureMod),
                            )
                        }

                        DepartureSecondaryMeta(
                            row = row,
                            minWord = minWord,
                            palette = palette,
                        )
                    }

                    // Platform chip (with platform-change warning)
                    if (showPlatform) {
                        Spacer(modifier = Modifier.width(6.dp))
                        PlatformChip(
                            label = row.platformLabel,
                            plannedLabel = row.plannedLabel,
                            nounKey = row.nounKey,
                            sectors = row.sectors,
                            modifier = Modifier.testTag("board-row-platform-${row.key}"),
                        )
                    }
                    if (onFollow == null) {
                        Spacer(modifier = Modifier.width(4.dp))
                        Icon(
                            imageVector = BoardIcons.Right,
                            contentDescription = null,
                            tint = palette.ink3,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }

            // Discoverable 48dp Follow action button for people who don't know long-press
            if (onFollow != null) {
                BoardRoundButton(
                    onClick = onFollow,
                    contentDescription = followButtonA11y,
                    visualSize = 32.dp,
                    containerColor = palette.tonal,
                    contentColor = palette.accentInk,
                    modifier = Modifier.testTag("board-follow-${row.key}"),
                ) {
                    Icon(
                        imageVector = BoardIcons.Follow,
                        contentDescription = null,
                        modifier = Modifier.size(15.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun DepartureExpectedTime(
    expectedTime: String,
    row: BoardRow,
    palette: BoardPalette,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            text = expectedTime,
            fontSize = 15.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.Bold,
            color =
                when {
                    row.cancelled -> palette.ink2
                    row.lateMin > 0 -> palette.alert
                    row.earlyMin > 0 -> palette.warnTextOnTint
                    else -> palette.ink
                },
            textDecoration = if (row.cancelled) TextDecoration.LineThrough else TextDecoration.None,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
        )
        if (row.live && !row.cancelled) {
            LiveDot(live = true)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DepartureStatusTag(
    row: BoardRow,
    expectedTime: String,
    aimedTime: String?,
    cancelledWord: String,
    palette: BoardPalette,
    wrapDelay: Boolean,
) {
    when {
        row.cancelled -> {
            BoardTag(text = cancelledWord, style = BoardTagStyle.ALERT)
        }
        row.lateMin > 0 -> {
            val content: @Composable () -> Unit = {
                if (aimedTime != null && aimedTime != expectedTime) {
                    Text(
                        text = aimedTime,
                        fontSize = 11.5.sp,
                        lineHeight = 15.sp,
                        color = palette.ink3,
                        textDecoration = TextDecoration.LineThrough,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }
                if (row.lateMin >= 5) {
                    BoardTag(text = "+${row.lateMin}", style = BoardTagStyle.ALERT)
                } else {
                    Text(
                        text = "+${row.lateMin}",
                        fontSize = 12.sp,
                        lineHeight = 15.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.alert,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }
            }
            if (wrapDelay) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    content()
                }
            } else {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    content()
                }
            }
        }
        row.earlyMin > 0 -> {
            val content: @Composable () -> Unit = {
                if (aimedTime != null && aimedTime != expectedTime) {
                    Text(
                        text = aimedTime,
                        fontSize = 11.5.sp,
                        lineHeight = 15.sp,
                        color = palette.ink3,
                        textDecoration = TextDecoration.LineThrough,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }
                Text(
                    text = "−${row.earlyMin}",
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.warnTextOnTint,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
            }
            if (wrapDelay) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    content()
                }
            } else {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    content()
                }
            }
        }
    }
}

@Composable
private fun DepartureCountdownText(
    countdown: CountdownDisplay,
    countdownText: String,
    live: Boolean,
    palette: BoardPalette,
) {
    val isImminent =
        countdown is CountdownDisplay.Now || (countdown is CountdownDisplay.Minutes && countdown.minutes <= 5)
    Text(
        text = countdownText,
        fontSize = 12.sp,
        lineHeight = 15.sp,
        color =
            when {
                countdown is CountdownDisplay.Now -> palette.live
                isImminent && live -> palette.ink
                else -> palette.ink2
            },
        fontWeight =
            when {
                countdown is CountdownDisplay.Now -> FontWeight.Bold
                isImminent -> FontWeight.Medium
                else -> FontWeight.Normal
            },
        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DepartureSecondaryMeta(
    row: BoardRow,
    minWord: String,
    palette: BoardPalette,
) {
    val secondaryNote = buildList {
        if (!row.towards.isNullOrBlank() && !row.towards.equals(row.headsign, ignoreCase = true)) {
            add("→ ${row.towards}")
        }
        row.headwayS?.let { sec ->
            val mins = (sec / 60).coerceAtLeast(1)
            add("~${mins} $minWord")
        }
    }
        .joinToString(" · ")

    val showExtra = row.isExtra && !row.cancelled
    if (secondaryNote.isNotEmpty() || row.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED || showExtra) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            if (row.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED) {
                WheelchairBadge(access = row.access, compact = true)
            }
            if (showExtra) {
                BoardTag(
                    text = tr("Extra journey, not in the timetable"),
                    style = BoardTagStyle.WARN,
                )
            }
            if (secondaryNote.isNotEmpty()) {
                Text(
                    text = secondaryNote,
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    color = palette.ink2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}
