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
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.material.icons.rounded.Accessible
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.tr
import kante.v1.Mode
import kante.v1.Place
import kante.v1.QuayAccess
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private enum class BoardBodyPhase { LOADING, ERROR, EMPTY, LIST }

/**
 * Bounded bottom-sheet departure board for [station], with live 30 s refresh, 5 s departure expiry,
 * 60 s warm cache, quay/platform and wheelchair filtering, delay/platform-change/cancellation
 * indicators, and pagination for later departures.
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
    onFollowVehicle: ((String, String, Int, kante.v1.Line, String) -> Unit)? = null,
) {
    val dataSource = remember(client) { KanteBoardDataSource(client) }
    val palette = rememberBoardPalette()
    val reducedMotion = rememberBoardReducedMotion()
    val scope = rememberCoroutineScope()

    var uiState by remember(station.id, initialPlatform) {
        mutableStateOf(BoardUiState(selectedPlatformKey = initialPlatform?.takeIf { ':' !in it }?.let(::platformKey)?.ifEmpty { null }))
    }
    var nowMs by remember(station.id) { mutableLongStateOf(System.currentTimeMillis()) }
    var refreshTrigger by remember(station.id) { mutableIntStateOf(0) }
    // a map tap may name the quay by id/sloid, not by its label: resolved once the quays are known
    var platformHintPending by remember(station.id, initialPlatform) { mutableStateOf(!initialPlatform.isNullOrBlank()) }
    val currentOnPlatformChange by rememberUpdatedState(onPlatformChange)

    suspend fun loadBoard(silent: Boolean) {
        if (!silent) {
            val cached = SharedBoardCache.instance.get(station.id, System.currentTimeMillis())
            if (cached != null) {
                val activeCached = cached.rows.filter { it.depSec >= EngineClock.nowMs() / 1000L - 30L }
                if (activeCached.isNotEmpty()) {
                    val res = cached.response
                    val resolved = if (res.hasStation()) res.station else station
                    uiState = uiState.copy(
                        isLoading = false,
                        isRefreshing = true,
                        error = null,
                        resolvedStation = resolved,
                        realtime = res.realtime,
                        allRows = cached.rows,
                        quays = res.quaysList,
                        platformOptions = buildPlatformFilterOptions(res.quaysList, cached.rows),
                        relatedStations = extractRelatedStations(resolved.id.ifEmpty { station.id }, res.quaysList),
                        lastLoadedMs = cached.atMs,
                    )
                } else {
                    uiState = uiState.copy(isLoading = true, isRefreshing = false, error = null)
                }
            } else {
                uiState = uiState.copy(isLoading = true, isRefreshing = false, error = null)
            }
        } else {
            uiState = uiState.copy(isRefreshing = true)
        }

        try {
            val response = fetchDeparturesWithFallback(dataSource, station.id)
            val rows = mergeDepartures(response)
            val loadedAt = System.currentTimeMillis()
            SharedBoardCache.instance.put(station.id, response, rows, loadedAt)
            val resolved = if (response.hasStation()) response.station else station
            val canonicalId = resolved.id.ifEmpty { station.id }
            val mergedRows = if (uiState.allRows.size > rows.size && silent) {
                // Preserve any extra later-page rows already requested by the user while updating overlapping ones.
                val latestNew = rows.lastOrNull()?.depSec ?: 0L
                val extraTail = uiState.allRows.filter { it.depSec > latestNew }
                combineBoardPages(rows, extraTail)
            } else {
                rows
            }
            nowMs = loadedAt
            val hintedKey = if (platformHintPending) {
                platformHintPending = false
                resolvePlatformHint(initialPlatform, response.quaysList) ?: uiState.selectedPlatformKey
            } else {
                uiState.selectedPlatformKey
            }
            uiState = uiState.copy(
                selectedPlatformKey = hintedKey,
                isLoading = false,
                isRefreshing = false,
                error = null,
                staleSinceMs = null,
                resolvedStation = resolved,
                realtime = response.realtime,
                allRows = mergedRows,
                quays = response.quaysList,
                platformOptions = buildPlatformFilterOptions(response.quaysList, mergedRows),
                relatedStations = extractRelatedStations(canonicalId, response.quaysList),
                lastLoadedMs = loadedAt,
                hasMoreServerPages = response.departuresList.size >= BOARD_SERVER_LIMIT / 2,
            )
        } catch (ce: CancellationException) {
            uiState = uiState.afterCancelledLoad()
            throw ce
        } catch (_: Throwable) {
            val hadRows = uiState.allRows.isNotEmpty()
            uiState = if (hadRows) {
                uiState.copy(
                    isLoading = false,
                    isRefreshing = false,
                    staleSinceMs = uiState.staleSinceMs ?: uiState.lastLoadedMs ?: System.currentTimeMillis(),
                )
            } else {
                uiState.copy(
                    isLoading = false,
                    isRefreshing = false,
                    error = "Departures could not be loaded.",
                )
            }
        }
    }

    // Initial load & manual refresh trigger
    LaunchedEffect(station.id, refreshTrigger) {
        loadBoard(silent = refreshTrigger > 0 && uiState.allRows.isNotEmpty())
    }

    // Live 30 s refresh and 5 s expiry tick, only while the screen is STARTED: stopped/hidden apps poll nothing.
    // Back on screen the tick catches up at once and the board updates at once only if it is stale.
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(station.id, lifecycleOwner) {
        lifecycleOwner.whileStarted {
            launch {
                while (true) {
                    nowMs = System.currentTimeMillis()
                    delay(BOARD_EXPIRE_TICK_MS)
                }
            }
            runLivePolling(BOARD_REFRESH_MS, { System.currentTimeMillis() }, { uiState.lastLoadedMs }) {
                if (!uiState.isLoading && !uiState.isRefreshing && uiState.error == null) {
                    loadBoard(silent = true)
                }
            }
        }
    }

    LaunchedEffect(uiState.selectedPlatformKey) { currentOnPlatformChange?.invoke(uiState.selectedPlatformKey) }

    val activeStation = uiState.resolvedStation ?: station
    val primaryMode = activeStation.modesList.firstOrNull { it != Mode.MODE_UNSPECIFIED }
        ?: uiState.allRows.firstOrNull()?.line?.mode
    val nowSec = EngineClock.fromPhone(nowMs) / 1000L
    val filtered = remember(uiState.allRows, nowSec, uiState.selectedPlatformKey, uiState.wheelchairOnly) {
        filterVisibleRows(
            rows = uiState.allRows,
            nowSec = nowSec,
            selectedPlatformKey = uiState.selectedPlatformKey,
            wheelchairOnly = uiState.wheelchairOnly,
        )
    }
    val visibleRows = remember(filtered.rows, uiState.visibleLimit) {
        filtered.rows.take(uiState.visibleLimit)
    }
    val hasWheelchairData = remember(uiState.quays) { hasWheelchairAccessInfo(uiState.quays) }
    val selectedPlatformOption = remember(uiState.platformOptions, uiState.selectedPlatformKey) {
        uiState.selectedPlatformKey?.let { key -> uiState.platformOptions.firstOrNull { it.key == key } }
    }
    val isDataStale = uiState.staleSinceMs != null ||
        (uiState.lastLoadedMs != null && nowMs - uiState.lastLoadedMs!! > BOARD_STALE_MS)

    val liveModeLabel = if (uiState.realtime) tr("Live times") else tr("Timetable only")
    val departuresLabel = tr("Departures")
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

    val bodyPhase = when {
        uiState.isLoading && uiState.allRows.isEmpty() -> BoardBodyPhase.LOADING
        uiState.error != null && uiState.allRows.isEmpty() -> BoardBodyPhase.ERROR
        visibleRows.isEmpty() -> BoardBodyPhase.EMPTY
        else -> BoardBodyPhase.LIST
    }

    Column(modifier = modifier.fillMaxWidth()) {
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
                    modifier = Modifier
                        .widthIn(min = 36.dp)
                        .height(36.dp),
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
            onRefresh = { refreshTrigger++ },
            onClose = onClose,
            extraAction = {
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
                        onClick = { if (onModelAt != null) onModelAt(uiState.selectedPlatformKey) else onModel?.invoke() },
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
                            onClick = { uiState = uiState.copy(selectedPlatformKey = null) },
                            leadingIcon = if (uiState.selectedPlatformKey == null) BoardIcons.Check else null,
                        )
                    }
                    items(uiState.platformOptions, key = { "plat:${it.key}" }) { option ->
                        val selected = uiState.selectedPlatformKey == option.key
                        val nounText = tr(option.nounKey)
                        BoardFilterPill(
                            label = "$nounText ${option.displayLabel}",
                            selected = selected,
                            onClick = {
                                uiState = uiState.copy(
                                    selectedPlatformKey = if (selected) null else option.key,
                                )
                            },
                        )
                    }
                }
                if (hasWheelchairData) {
                    item(key = "wheelchair_filter") {
                        BoardFilterPill(
                            label = tr("Step-free boarding"),
                            selected = uiState.wheelchairOnly,
                            onClick = { uiState = uiState.copy(wheelchairOnly = !uiState.wheelchairOnly) },
                            leadingIcon = Icons.Rounded.Accessible,
                        )
                    }
                }
            }
        }

        // Selected platform metadata strip (access, floor level, street side)
        val showPlatformMeta = selectedPlatformOption != null &&
            (selectedPlatformOption.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED ||
                selectedPlatformOption.level != null ||
                !selectedPlatformOption.sideText.isNullOrBlank())
        BoardExpandVisibility(visible = showPlatformMeta) {
            val opt = selectedPlatformOption
            if (opt != null) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp),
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
                    opt.sideText?.takeIf { it.isNotBlank() }?.let { side ->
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

        // Stale / offline warning banner (keeps existing rows visible)
        BoardExpandVisibility(visible = isDataStale && uiState.allRows.isNotEmpty()) {
            val stamp = formatSwissTimeMs(EngineClock.fromPhone(uiState.staleSinceMs ?: uiState.lastLoadedMs ?: nowMs))
            StaleNoticeBanner(
                message = "${tr("Last live update")} $stamp",
                onRetry = { refreshTrigger++ },
            )
        }

        HorizontalDivider(
            modifier = Modifier.padding(top = 4.dp),
            color = palette.hair,
        )

        // Main scrollable content bounded inside the bottom sheet
        AnimatedContent(
            targetState = bodyPhase,
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f, fill = false),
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
                    SheetErrorState(
                        message = tr(uiState.error ?: "Departures could not be loaded."),
                        onRetry = { refreshTrigger++ },
                    )
                }
                BoardBodyPhase.EMPTY -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 24.dp, vertical = 28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(
                            text = tr("No departures in the next hours."),
                            fontSize = 14.sp,
                            lineHeight = 19.sp,
                            color = palette.ink2,
                        )
                        if (uiState.wheelchairOnly || uiState.selectedPlatformKey != null) {
                            BoardActionPill(
                                label = tr("Show all"),
                                onClick = {
                                    uiState = uiState.copy(selectedPlatformKey = null, wheelchairOnly = false)
                                },
                                style = BoardPillStyle.TONAL,
                            )
                        }
                    }
                }
                BoardBodyPhase.LIST -> {
                    LazyColumn(
                        modifier = Modifier.fillMaxWidth(),
                        contentPadding = PaddingValues(bottom = 16.dp),
                    ) {
                        if (filtered.showingOtherPlatforms) {
                            item(key = "other_platforms_header") {
                                Text(
                                    text = tr("From other platforms:"),
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    color = palette.warnTextOnTint,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                                )
                            }
                        }

                        items(visibleRows, key = { it.key }) { row ->
                            val itemMod = if (reducedMotion) {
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
                                    onFollow = if (onFollowVehicle != null && row.line != null && !row.cancelled) {
                                        { onFollowVehicle(row.tripId, row.serviceDate, row.seq, row.line, row.headsign) }
                                    } else {
                                        null
                                    },
                                    showPlatform = row.platformLabel.isNotBlank() && (
                                        uiState.selectedPlatformKey == null ||
                                            filtered.showingOtherPlatforms ||
                                            row.platformChanged ||
                                            row.platformKey != uiState.selectedPlatformKey
                                        ),
                                    onClick = {
                                        val request = TripRequest.newBuilder()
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

                        // Pagination footer matching .kj .more / .pf-later-btn
                        val hasMoreLocal = filtered.rows.size > visibleRows.size
                        val canFetchMoreFromServer = !hasMoreLocal &&
                            uiState.hasMoreServerPages &&
                            uiState.allRows.isNotEmpty()
                        if (hasMoreLocal || canFetchMoreFromServer) {
                            item(key = "later_departures") {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 16.dp, vertical = 12.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Surface(
                                        onClick = {
                                            if (hasMoreLocal) {
                                                uiState = uiState.copy(
                                                    visibleLimit = uiState.visibleLimit + BOARD_PAGE_STEP,
                                                )
                                            } else if (!uiState.isLoadingLater) {
                                                val lastDep = uiState.allRows.lastOrNull()?.depSec ?: return@Surface
                                                uiState = uiState.copy(isLoadingLater = true)
                                                scope.launch {
                                                    try {
                                                        val extraRes = fetchDeparturesWithFallback(
                                                            dataSource = dataSource,
                                                            stationId = station.id,
                                                            fromTimeSec = lastDep + 1L,
                                                            limit = BOARD_SERVER_LIMIT,
                                                            topUp = 0,
                                                        )
                                                        val extraRows = mergeDepartures(extraRes)
                                                        val combined = combineBoardPages(uiState.allRows, extraRows)
                                                        val added = combined.size > uiState.allRows.size
                                                        uiState = uiState.copy(
                                                            isLoadingLater = false,
                                                            allRows = combined,
                                                            visibleLimit = uiState.visibleLimit + BOARD_PAGE_STEP,
                                                            hasMoreServerPages = added && extraRes.departuresList.size >= BOARD_SERVER_LIMIT / 2,
                                                        )
                                                    } catch (ce: CancellationException) {
                                                        throw ce
                                                    } catch (_: Throwable) {
                                                        uiState = uiState.copy(
                                                            isLoadingLater = false,
                                                            staleSinceMs = uiState.lastLoadedMs ?: System.currentTimeMillis(),
                                                        )
                                                    }
                                                }
                                            }
                                        },
                                        enabled = !uiState.isLoadingLater,
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .heightIn(min = 44.dp),
                                        shape = RoundedCornerShape(22.dp),
                                        color = Color.Transparent,
                                        contentColor = if (uiState.isLoadingLater) palette.ink3 else palette.accentInk,
                                        border = BorderStroke(1.dp, palette.tonal2),
                                    ) {
                                        Row(
                                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.Center,
                                        ) {
                                            if (uiState.isLoadingLater) {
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
                    }
                }
            }
        }
    }
}

@Composable
internal fun DepartureRowItem(
    row: BoardRow,
    nowSec: Long,
    showPlatform: Boolean,
    onFollow: (() -> Unit)?,
    onClick: () -> Unit,
) {
    val palette = rememberBoardPalette()
    val reducedMotion = rememberBoardReducedMotion()
    val expectedTime = formatSwissTime(row.depSec)
    val aimedTime = row.aimedDepSec?.let(::formatSwissTime)
    val countdown = computeCountdown(row.depSec, nowSec)
    val cancelledWord = tr("Cancelled")
    val minWord = tr("min")
    val nowWord = tr("leaving now")

    val countdownText = when (countdown) {
        CountdownDisplay.Now -> nowWord
        is CountdownDisplay.Minutes -> "${countdown.minutes} $minWord"
        is CountdownDisplay.HoursMinutes -> "${countdown.hours} h ${countdown.minutes} $minWord"
        CountdownDisplay.Passed -> ""
    }

    val rowA11y = departureDescription(rememberBoardWords(), row, expectedTime, countdown is CountdownDisplay.Now)
    val followLabel = if (onFollow != null) tr("Follow vehicle") else null

    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val rowBg by animateColorAsState(
        targetValue = if (pressed) palette.tonal else Color.Transparent,
        animationSpec = SantiagoMotion.easeTween(110, reducedMotion),
        label = "depRowBg",
    )

    Row(
        modifier = Modifier
            .fillMaxWidth()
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
            .alpha(if (row.cancelled) 0.62f else 1f)
            .padding(horizontal = 16.dp, vertical = 9.dp)
            // one node per departure: its time, delay, platform and badges are all in rowA11y
            .clearAndSetSemantics { contentDescription = rowA11y },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        // Left column: tabular time + delay / aimed strikethrough + countdown (mirrors .pf-list time + .j-delay)
        Column(
            modifier = Modifier.width(66.dp),
            horizontalAlignment = Alignment.Start,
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
                    color = when {
                        row.cancelled -> palette.ink2
                        row.lateMin > 0 -> palette.alert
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
            when {
                row.cancelled -> {
                    Text(
                        text = cancelledWord,
                        fontSize = 12.sp,
                        lineHeight = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.alert,
                        maxLines = 1,
                    )
                }
                row.lateMin > 0 -> {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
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
                countdownText.isNotEmpty() -> {
                    Text(
                        text = countdownText,
                        fontSize = 12.sp,
                        lineHeight = 15.sp,
                        color = if (countdown is CountdownDisplay.Now) palette.live else palette.ink2,
                        fontWeight = if (countdown is CountdownDisplay.Now) FontWeight.SemiBold else FontWeight.Normal,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }

        Spacer(modifier = Modifier.width(8.dp))

        // Center column: line badge + destination + optional towards/headway/wheelchair details
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                LineBadge(line = row.line, fallbackNumber = row.trainNumber, headsign = row.headsign)
                Text(
                    text = row.headsign,
                    fontSize = 15.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (row.cancelled) palette.ink2 else palette.ink,
                    textDecoration = if (row.cancelled) TextDecoration.LineThrough else TextDecoration.None,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            }

            val secondaryNote = buildList {
                if (!row.towards.isNullOrBlank() && !row.towards.equals(row.headsign, ignoreCase = true)) {
                    add("→ ${row.towards}")
                }
                row.headwayS?.let { sec ->
                    val mins = (sec / 60).coerceAtLeast(1)
                    add("~${mins} $minWord")
                }
            }.joinToString(" · ")

            if (secondaryNote.isNotEmpty() || row.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (row.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED) {
                        WheelchairBadge(access = row.access, compact = true)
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

        // Right column: platform chip (with platform-change warning) + chevron
        if (showPlatform) {
            Spacer(modifier = Modifier.width(8.dp))
            PlatformChip(
                label = row.platformLabel,
                plannedLabel = row.plannedLabel,
                nounKey = row.nounKey,
                sectors = row.sectors,
            )
        }
        Spacer(modifier = Modifier.width(4.dp))
        Icon(
            imageVector = BoardIcons.Right,
            contentDescription = null,
            tint = palette.ink3,
            modifier = Modifier.size(16.dp),
        )
    }
}
