package app.omniroute.santiago.board

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.tr
import kante.v1.Mode
import kante.v1.OnboardRef
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

private enum class TripBodyPhase {
    LOADING,
    ERROR,
    CONTENT,
}

/**
 * Bounded bottom-sheet trip detail view for [request], with live 30 s updates, smooth 5 s vehicle position progression,
 * train formation (class/sector coaches + wheelchair & split-train support), occupancy forecasts, interactive stop
 * timeline, and "Already on board" routing handoff.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TripSheet(
    client: KanteClient,
    request: TripRequest,
    onClose: () -> Unit,
    onStation: (Quay) -> Unit,
    onRide: (OnboardRef) -> Unit,
    onLoaded: (Trip) -> Unit,
    modifier: Modifier = Modifier,
    /** Quay id, sloid, station id or UIC (e.g. from a map tap): preselects that stop for the coach order. */
    initialPlatform: String? = null,
    /** Opens the station 3D view at the selected stop's platform with the coaches standing there. */
    onStation3D: ((Quay, BoardingCoaches?) -> Unit)? = null,
    /** Reports the coaches at the selected stop whenever they change (null: none known). */
    onCoaches: ((BoardingCoaches?) -> Unit)? = null,
    /** Ask transport.opendata.ch (public, keyless) where the engine has no coach order or crowding forecast. */
    publicData: Boolean = true,
    localOnly: Boolean = false,
    onFollowVehicle: ((Trip) -> Unit)? = null,
) {
    val dataSource = remember(client, localOnly) { KanteBoardDataSource(client, localOnly) }
    val publicSource = remember(publicData, localOnly) { if (publicData && !localOnly) OpendataTrainSource() else null }
    internalTripSheet(
        dataSource = dataSource,
        publicSource = publicSource,
        request = request,
        onClose = onClose,
        onStation = onStation,
        onRide = onRide,
        onLoaded = onLoaded,
        modifier = modifier,
        initialPlatform = initialPlatform,
        onStation3D = onStation3D,
        onCoaches = onCoaches,
        onFollowVehicle = onFollowVehicle,
    )
}

internal fun shouldRefreshTripOnReconnect(
    state: TripUiState,
    nowMs: Long,
    engineNowSec: Long,
): Boolean {
    if (state.error != null || state.refreshFailed || state.isLoading || state.isRefreshing) return true
    val trip = state.trip ?: return false
    val loadedAt = state.lastLoadedMs ?: return false
    if (nowMs - loadedAt < TRIP_REFRESH_MS) return false
    val pos = if (trip.hasPosition()) advancePosition(trip.position, trip.callsList, engineNowSec) else null
    return !isTripEnded(trip, pos)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun internalTripSheet(
    dataSource: BoardDataSource,
    publicSource: PublicTrainSource?,
    request: TripRequest,
    onClose: () -> Unit,
    onStation: (Quay) -> Unit,
    onRide: (OnboardRef) -> Unit,
    onLoaded: (Trip) -> Unit,
    modifier: Modifier = Modifier,
    initialPlatform: String? = null,
    onStation3D: ((Quay, BoardingCoaches?) -> Unit)? = null,
    onCoaches: ((BoardingCoaches?) -> Unit)? = null,
    onFollowVehicle: ((Trip) -> Unit)? = null,
    networkOnline: Flow<Boolean>? = null,
    clockMs: () -> Long = System::currentTimeMillis,
) {
    val currentOnCoaches by rememberUpdatedState(onCoaches)
    val currentOnLoaded by rememberUpdatedState(onLoaded)
    val palette = rememberBoardPalette()
    val reducedMotion = rememberBoardReducedMotion()
    val requestKey = remember(request) { tripRequestKey(request) }
    val currentRequestKey by rememberUpdatedState(requestKey)

    val context = LocalContext.current
    val isPreview = LocalInspectionMode.current
    var networkOffline by remember { mutableStateOf(false) }

    val controller =
        remember(requestKey, dataSource) {
            TripSessionController(
                    request = request,
                    requestKey = requestKey,
                    dataSource = dataSource,
                    initialPlatform = initialPlatform,
                    clockMs = clockMs,
                )
                .apply { setNetworkOffline(networkOffline) }
        }
    DisposableEffect(controller) {
        onDispose { controller.cancelAll() }
    }

    val uiState = controller.uiState
    var nowMs by remember(controller) { mutableLongStateOf(clockMs()) }
    var refreshTrigger by remember(controller) { mutableIntStateOf(0) }
    var formationRetryTrigger by remember(controller) { mutableIntStateOf(0) }

    // Initial load & manual refresh scoped to this keyed request
    LaunchedEffect(controller, refreshTrigger) {
        controller
            .launchLoad(
                scope = this,
                silent = refreshTrigger > 0 && controller.uiState.trip != null,
                onLoaded = { loaded, loadedAt ->
                    if (currentRequestKey == controller.requestKey) {
                        nowMs = maxOf(nowMs, loadedAt)
                        currentOnLoaded(loaded)
                    }
                },
            )
            .join()
    }

    // Live 30 s updates (until the trip has ended) and the 5 s progress tick, only while the screen is STARTED.
    // Back on screen the tick catches up at once and the trip updates at once only if it is stale.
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
                            val now = clockMs()
                            val engineSec = EngineClock.fromPhone(now) / 1000L
                            if (shouldRefreshTripOnReconnect(st, now, engineSec)) {
                                refreshTrigger++
                            }
                        }
                        wasOffline = offline
                    }
                }
            }
            launch {
                snapshotFlow {
                    controller.uiState.trip to controller.uiState.lastLoadedMs
                }
                    .collectLatest { (currentTrip, loadedAt) ->
                        while (true) {
                            val now = clockMs()
                            nowMs = now
                            val engineSec = EngineClock.fromPhone(now) / 1000L
                            val pos =
                                if (currentTrip != null && currentTrip.hasPosition()) {
                                    advancePosition(currentTrip.position, currentTrip.callsList, engineSec)
                                } else {
                                    null
                                }
                            val waitMs = nextTripTickDelayMs(currentTrip, pos, loadedAt, now, engineSec) ?: break
                            delay(waitMs)
                        }
                    }
            }
            runResilientLivePolling(
                intervalMs = TRIP_REFRESH_MS,
                clockMs = clockMs,
                lastUpdateMs = { controller.uiState.lastLoadedMs },
                isOnline = { !networkOffline },
            ) {
                val currentTrip = controller.uiState.trip
                val currentPos =
                    if (currentTrip != null && currentTrip.hasPosition()) {
                        advancePosition(
                            currentTrip.position,
                            currentTrip.callsList,
                            EngineClock.fromPhone(clockMs()) / 1000L,
                        )
                    } else {
                        null
                    }
                if (currentTrip == null || isTripEnded(currentTrip, currentPos) || controller.uiState.isRefreshing) {
                    return@runResilientLivePolling true
                }
                var ok = false
                controller
                    .launchLoad(
                        scope = this,
                        silent = true,
                        onLoaded = { loaded, loadedAt ->
                            ok = true
                            if (currentRequestKey == controller.requestKey) {
                                nowMs = maxOf(nowMs, loadedAt)
                                currentOnLoaded(loaded)
                            }
                        },
                    )
                    .join()
                ok
            }
        }
    }

    // Load train formation for rail trips (with 3-min cache and [2s, 6s, 15s, 40s] retry backoff)
    val trip = uiState.trip
    val isRail = remember(trip) { trip != null && trip.hasLine() && isRailLine(trip.line) }
    val formationIdentity =
        remember(trip) {
            if (trip != null && trip.hasLine() && isRailLine(trip.line)) {
                "${trip.line.operator}|${trip.serviceDate}|${if (trip.hasNumber()) trip.number else ""}|${trip.tripId}"
            } else {
                null
            }
        }
    // The load and its retry backoff stop with the screen; back on screen a load cut short runs again (its finished
    // answer stays: [formationDone] names the identity and retry it settled).
    var formationDone by remember(controller) { mutableStateOf<String?>(null) }
    LaunchedEffect(controller, formationIdentity, formationRetryTrigger, lifecycleOwner) {
        if (formationIdentity == null || trip == null) {
            controller.setFormationState(FormationLoadState.Idle)
            return@LaunchedEffect
        }
        val loadKey = "$formationIdentity#$formationRetryTrigger"
        lifecycleOwner.whileStarted {
            if (formationDone == loadKey) return@whileStarted
            // the stop shown first decides whether the engine's formation is enough (port of formationFor)
            val shownCall = trip.callsList.firstOrNull { it.seq == controller.uiState.selectedFormationSeq }
            loadFormationWithFallback(
                dataSource = dataSource,
                operator = if (trip.hasLine()) trip.line.operator else null,
                serviceDate = trip.serviceDate,
                trainNumber = if (trip.hasNumber()) trip.number else null,
                tripId = trip.tripId,
                uic = shownCall?.takeIf { it.hasQuay() }?.quay?.let { uicOf(it.stationId, it.sloid) },
                depSec = shownCall?.let(::callExpectedDepSec),
                publicSource = publicSource,
                forceRefresh = formationRetryTrigger > 0,
                onState = { state -> controller.setFormationState(state) },
            )
            formationDone = loadKey
        }
    }

    // a coach order not published yet is asked again once it is due (at most hourly, at least after 30 s)
    // (only while the screen is STARTED: a stopped app asks nothing; the wait starts again once back on screen)
    LaunchedEffect(controller, uiState.formationState, lifecycleOwner) {
        val pending = uiState.formationState as? FormationLoadState.Unavailable ?: return@LaunchedEffect
        if (pending.reason != FormationMissing.PENDING) return@LaunchedEffect
        lifecycleOwner.whileStarted {
            val wait = ((pending.availableFromMs ?: 0L) - EngineClock.nowMs()).coerceIn(30_000L, 3_600_000L)
            delay(wait)
            formationRetryTrigger++
        }
    }

    val isOffline = networkOffline || uiState.isOffline
    val nowSec = EngineClock.fromPhone(nowMs) / 1000L
    val advancedPos =
        remember(trip, nowSec) {
            if (trip != null && trip.hasPosition()) {
                advancePosition(trip.position, trip.callsList, nowSec)
            } else {
                null
            }
        }
    val formationUics = remember(uiState.formationState) { formationStateStopUics(uiState.formationState) }
    var publicCrowd by remember(controller) { mutableStateOf<Pair<Int, kante.v1.Occupancy>?>(null) }
    val stopItems =
        remember(trip, advancedPos, nowSec, formationUics) {
            if (trip != null) buildStopItems(trip, advancedPos, nowSec, formationUics) else emptyList()
        }
    val statusSummary =
        remember(trip, advancedPos, nowSec) {
            if (trip != null) computeTripStatusSummary(trip, advancedPos, nowSec) else null
        }
    val isStale =
        uiState.refreshFailed ||
            (uiState.lastLoadedMs != null &&
                !isTripEnded(trip, advancedPos) &&
                nowMs - uiState.lastLoadedMs!! > TRIP_STALE_MS)

    val line = trip?.takeIf { it.hasLine() }?.line
    val lineColor =
        remember(line, trip?.headsign, palette.isDark) {
            boardLineStrokeColor(line, trip?.headsign.orEmpty(), palette.isDark)
        }
    val tripWord = tr("Trip")
    val headerTitle =
        when {
            trip != null && trip.headsign.isNotBlank() -> trip.headsign
            trip != null -> formatLineLabel(line, if (trip.hasNumber()) trip.number else null).ifEmpty { tripWord }
            else -> tripWord
        }
    val headerSubtitle =
        remember(trip) {
            if (trip == null) {
                request.date
            } else {
                buildList {
                        if (trip.hasNumber() && trip.number.isNotBlank()) add("#${trip.number}")
                        if (trip.hasLine() && trip.line.operator.isNotBlank()) add(trip.line.operator)
                        if (trip.serviceDate.isNotBlank()) add(trip.serviceDate)
                    }
                    .joinToString(" · ")
            }
        }

    val bodyPhase =
        when {
            uiState.isLoading && trip == null -> TripBodyPhase.LOADING
            uiState.error != null && trip == null -> TripBodyPhase.ERROR
            else -> TripBodyPhase.CONTENT
        }

    Column(modifier = modifier.fillMaxWidth()) {
        // Compact sheet header with large web .kj .badge.lg line badge
        CompactSheetHeader(
            title = headerTitle,
            subtitle = headerSubtitle,
            leading = {
                LineBadge(
                    line = line,
                    headsign = trip?.headsign.orEmpty(),
                    fallbackNumber = trip?.takeIf { it.hasNumber() }?.number,
                    large = true,
                    showModeIcon = true,
                )
            },
            isRefreshing = uiState.isRefreshing,
            onRefresh = { refreshTrigger++ },
            onClose = onClose,
        )

        BoardExpandVisibility(visible = isStale && trip != null && uiState.lastLoadedMs != null) {
            val loadedAt = uiState.lastLoadedMs
            if (loadedAt != null) {
                val stamp = formatSwissTimeMs(EngineClock.fromPhone(loadedAt))
                val msg =
                    if (isOffline) {
                        "${tr("No connection")} · ${tr("Last live update")} $stamp"
                    } else {
                        "${tr("Last live update")} $stamp"
                    }
                StaleNoticeBanner(
                    message = msg,
                    onRetry = { refreshTrigger++ },
                    isOffline = isOffline,
                )
            }
        }

        HorizontalDivider(color = palette.hair)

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
            label = "tripBodyPhase",
        ) { phase ->
            when (phase) {
                TripBodyPhase.LOADING -> {
                    SheetLoadingState(message = tr("Loading trip…"))
                }
                TripBodyPhase.ERROR -> {
                    SheetErrorState(
                        message = tr(if (isOffline) "No connection" else uiState.error ?: "Trip could not be loaded."),
                        subtitle = if (isOffline) tr("Check your connection, then try again.") else null,
                        isOffline = isOffline,
                        onRetry = { refreshTrigger++ },
                    )
                }
                TripBodyPhase.CONTENT -> {
                    if (trip != null) {
                        val selectedStop =
                            stopItems.firstOrNull { it.seq == uiState.selectedFormationSeq }
                                ?: stopItems.firstOrNull { !it.skipped }
                        val stopFormationView =
                            remember(selectedStop, uiState.formationState, stopItems) {
                                val destUic = stopItems.lastOrNull { !it.skipped }?.uic
                                stopFormationFor(
                                    state = uiState.formationState,
                                    uic = selectedStop?.uic,
                                    fallbackSectors = selectedStop?.sectors,
                                    toUic = destUic?.takeIf { it != selectedStop?.uic },
                                    arriving = selectedStop?.isDestination == true,
                                )
                            }
                        val boardingCoaches =
                            remember(
                                stopFormationView,
                                selectedStop,
                                uiState.selectedTravelClass,
                                uiState.wheelchairRequired,
                            ) {
                                if (!isRail || selectedStop == null) {
                                    null
                                } else {
                                    boardingCoachesOf(
                                        view = stopFormationView,
                                        stationUic = selectedStop.uic,
                                        platformLabel = selectedStop.platformLabel,
                                        travelClass = uiState.selectedTravelClass,
                                        wheelchair = uiState.wheelchairRequired,
                                    )
                                }
                            }
                        LaunchedEffect(boardingCoaches) { currentOnCoaches?.invoke(boardingCoaches) }
                        // how full, where the engine has no forecast at this stop: the public station board (crowdAt)
                        val engineOccupancyHere = selectedStop?.occupancy
                        LaunchedEffect(
                            controller,
                            selectedStop?.seq,
                            isRail,
                            engineOccupancyHere == null,
                            publicSource,
                        ) {
                            val stop = selectedStop ?: return@LaunchedEffect
                            val uic = stop.uic ?: return@LaunchedEffect
                            val dep = stop.depSec ?: return@LaunchedEffect
                            if (!isRail || engineOccupancyHere != null || publicSource == null || trip.cancelled)
                                return@LaunchedEffect
                            if (publicCrowd?.first == stop.seq) return@LaunchedEffect
                            val got =
                                loadStationboardOccupancy(
                                    publicSource = publicSource,
                                    uic = uic,
                                    depSec = dep,
                                    trainNumber = if (trip.hasNumber()) trip.number else null,
                                    lineLabel =
                                        if (trip.hasLine()) formatLineLabel(trip.line).replace(" ", "") else null,
                                    platformRef = stop.platformLabel,
                                )
                            if (got != null) publicCrowd = stop.seq to got
                        }
                        val selectableFormationStops =
                            remember(stopItems) {
                                stopItems.filter { it.hasFormationAtStop && !it.skipped }
                            }
                        val selectedOccupancy =
                            remember(trip, selectedStop, publicCrowd) {
                                selectedStop?.occupancy
                                    ?: publicCrowd?.takeIf { it.first == selectedStop?.seq }?.second
                                    ?: occupancyForStop(trip, selectedStop?.seq)
                            }
                        val showBoardAction = canBoardTrip(trip, advancedPos, nowSec)
                        val nextBoardCall =
                            remember(trip, advancedPos, nowSec) {
                                onboardNextCall(trip, advancedPos, nowSec)
                            }
                        val canFollow = onFollowVehicle != null && !trip.cancelled && !isTripEnded(trip, advancedPos)
                        val platformQuay = selectedStop?.quay
                        val canShow3D = isRail && onStation3D != null && platformQuay != null

                        LazyColumn(
                            modifier = Modifier.fillMaxWidth(),
                            contentPadding = PaddingValues(top = 6.dp, bottom = 16.dp),
                        ) {
                            // Live status, cancellation, extra journey, and headway card
                            if (statusSummary != null) {
                                item(key = "trip_status") {
                                    TripStatusSection(
                                        trip = trip,
                                        summary = statusSummary,
                                        palette = palette,
                                    )
                                }
                            }

                            // Action pills row: Follow vehicle + Platform in 3D
                            if (canFollow || canShow3D) {
                                item(key = "trip_actions") {
                                    FlowRow(
                                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalArrangement = Arrangement.spacedBy(4.dp),
                                    ) {
                                        if (canFollow) {
                                            BoardActionPill(
                                                label = tr("Follow vehicle"),
                                                onClick = { onFollowVehicle?.invoke(trip) },
                                                style = BoardPillStyle.TONAL,
                                                icon = modeIconVector(line?.mode),
                                            )
                                        }
                                        if (canShow3D && platformQuay != null) {
                                            BoardActionPill(
                                                label = tr("Platform in 3D"),
                                                onClick = { onStation3D?.invoke(platformQuay, boardingCoaches) },
                                                style = BoardPillStyle.PRIMARY,
                                                icon = BoardIcons.Cube,
                                            )
                                        }
                                    }
                                }
                            }

                            // "Already on board?" action card matching .kj .obcard + .pill-btn.start
                            if (showBoardAction) {
                                item(key = "already_on_board") {
                                    AlreadyOnBoardCard(
                                        mode = line?.mode,
                                        nextStopName = nextBoardCall?.takeIf { it.hasQuay() }?.quay?.stationName,
                                        onClick = {
                                            onRide(buildOnboardRef(trip, advancedPos, nowSec))
                                        },
                                    )
                                }
                            }

                            // Train formation & occupancy card (for rail trips, or occupancy card if non-rail has
                            // crowding)
                            if (isRail) {
                                item(key = "train_formation") {
                                    TrainFormationCard(
                                        formationState = uiState.formationState,
                                        stopView = stopFormationView,
                                        selectedStopName = selectedStop?.stationName,
                                        selectableStops = selectableFormationStops,
                                        selectedStopSeq = selectedStop?.seq,
                                        onSelectStop = { seq -> controller.selectFormationStop(seq) },
                                        occupancy = selectedOccupancy,
                                        selectedClass = uiState.selectedTravelClass,
                                        wheelchairRequired = uiState.wheelchairRequired,
                                        onSelectClass = { cls -> controller.selectTravelClass(cls) },
                                        onToggleWheelchair = {
                                            controller.toggleWheelchair()
                                        },
                                        onRetry = { formationRetryTrigger++ },
                                    )
                                }
                            } else if (hasOccupancyData(selectedOccupancy) && selectedOccupancy != null) {
                                item(key = "non_rail_occupancy") {
                                    Surface(
                                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                                        shape = RoundedCornerShape(14.dp),
                                        color = palette.card,
                                        border = BorderStroke(1.dp, palette.line),
                                    ) {
                                        CrowdingForecast(
                                            selectedOccupancy,
                                            Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                                        )
                                    }
                                }
                            }

                            // Stop timeline heading
                            item(key = "stops_heading") {
                                Text(
                                    text = "${tr("Stops")} (${stopItems.size})",
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    color = palette.ink2,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 4.dp),
                                )
                            }

                            // Interactive Swiss transit stop timeline
                            items(stopItems, key = { "stop:${it.seq}" }) { item ->
                                TripStopRow(
                                    item = item,
                                    lineColor = lineColor,
                                    isSelectedForFormation =
                                        isRail && item.seq == selectedStop?.seq && item.hasFormationAtStop,
                                    onClick = {
                                        item.quay?.let(onStation)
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

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TripStatusSection(
    trip: Trip,
    summary: TripStatusSummary,
    palette: BoardPalette,
) {
    val statusText =
        when (summary.kind) {
            TripStatusKind.CANCELLED -> tr("Cancelled today")
            TripStatusKind.BEFORE_START -> {
                val stop = summary.primaryStopName
                val time = summary.primaryTimeSec?.let(::formatSwissTime)
                when {
                    stop != null && time != null -> "${tr("Not on its way yet: due to start at")} $stop, $time"
                    time != null -> "${tr("Not on its way yet: due to start at")} $time"
                    else -> tr("Not on its way yet: due to start at")
                }
            }
            TripStatusKind.AT_STOP -> {
                val stop = summary.primaryStopName ?: tr("Stop")
                "${tr("At")} $stop"
            }
            TripStatusKind.BETWEEN_STOPS -> {
                val stop = summary.primaryStopName ?: tr("its last stop")
                "${tr("Next stop:")} $stop"
            }
            TripStatusKind.ENDED -> tr("This trip has ended")
            TripStatusKind.UNKNOWN -> {
                val stop = summary.primaryStopName
                if (stop != null) "${tr("Next stop:")} $stop" else ""
            }
        }

    val liveTags = buildList {
        when {
            summary.isStaleFeed -> add(tr("Live updates paused") to BoardTagStyle.WARN)
            summary.isTimetableOnly -> add(tr("Timetable only") to BoardTagStyle.NEUTRAL)
            summary.isLive -> add(tr("Live times") to BoardTagStyle.OK)
        }
        if (summary.inaccurate) add(tr("Times may vary") to BoardTagStyle.WARN)
        if (summary.congestion) add(tr("Traffic delays") to BoardTagStyle.WARN)
    }

    val containerColor =
        when {
            summary.kind == TripStatusKind.CANCELLED -> palette.alertContainer
            summary.isStaleFeed -> palette.warnContainer
            else -> palette.card
        }
    val contentColor =
        when {
            summary.kind == TripStatusKind.CANCELLED -> palette.alert
            summary.isStaleFeed -> palette.warnTextOnTint
            else -> palette.ink
        }
    val borderColor =
        when {
            summary.kind == TripStatusKind.CANCELLED -> palette.alert.copy(alpha = 0.28f)
            summary.isStaleFeed -> palette.warn.copy(alpha = 0.3f)
            else -> palette.line
        }

    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (statusText.isNotEmpty() || liveTags.isNotEmpty()) {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = containerColor,
                contentColor = contentColor,
                border = BorderStroke(1.dp, borderColor),
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (statusText.isNotEmpty()) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            when {
                                summary.kind == TripStatusKind.CANCELLED ->
                                    Icon(
                                        imageVector = BoardIcons.Alert,
                                        contentDescription = null,
                                        modifier = Modifier.size(16.dp),
                                    )
                                summary.isLive -> LiveDot(live = true, pulse = true)
                                else ->
                                    Icon(
                                        imageVector = BoardIcons.Clock,
                                        contentDescription = null,
                                        modifier = Modifier.size(15.dp),
                                        tint = palette.ink2,
                                    )
                            }
                            Text(
                                text = statusText,
                                fontSize = 14.sp,
                                lineHeight = 19.sp,
                                fontWeight =
                                    if (summary.kind == TripStatusKind.CANCELLED) FontWeight.Bold
                                    else FontWeight.SemiBold,
                            )
                        }
                    }
                    if (liveTags.isNotEmpty()) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            for ((label, tagStyle) in liveTags) {
                                BoardTag(text = label, style = tagStyle)
                            }
                        }
                    }
                }
            }
        }

        if (trip.extra) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.padding(horizontal = 4.dp),
            ) {
                Icon(
                    imageVector = BoardIcons.Info,
                    contentDescription = null,
                    tint = palette.warnTextOnTint,
                    modifier = Modifier.size(15.dp),
                )
                Text(
                    text = tr("Extra journey, not in the timetable"),
                    fontSize = 12.5.sp,
                    lineHeight = 17.sp,
                    fontWeight = FontWeight.Medium,
                    color = palette.warnTextOnTint,
                )
            }
        }

        if (trip.hasHeadwayS() && trip.headwayS > 0) {
            val mins = (trip.headwayS / 60).coerceAtLeast(1)
            Text(
                text = "${tr("Runs about every")} $mins ${tr("min")}",
                fontSize = 12.sp,
                lineHeight = 16.sp,
                color = palette.ink2,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }
    }
}

/** Matches `.kj .obcard` + `.kj .pill-btn.start` (Santiago Sun primary CTA). */
@Composable
private fun AlreadyOnBoardCard(
    mode: Mode?,
    nextStopName: String?,
    onClick: () -> Unit,
) {
    val palette = rememberBoardPalette()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
        shape = RoundedCornerShape(16.dp),
        color = palette.card,
        border = BorderStroke(1.dp, palette.line),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                modifier = Modifier.size(36.dp).clip(CircleShape).background(palette.tonal),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = modeIconVector(mode),
                    contentDescription = null,
                    tint = palette.ink,
                    modifier = Modifier.size(18.dp),
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = tr("Already on board?"),
                    fontSize = 14.5.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                )
                if (!nextStopName.isNullOrBlank()) {
                    Text(
                        text = "${tr("Next stop:")} $nextStopName",
                        fontSize = 13.sp,
                        lineHeight = 17.sp,
                        color = palette.ink2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            BoardActionPill(
                label = tr("On board"),
                onClick = onClick,
                style = BoardPillStyle.BRAND,
            )
        }
    }
}

/**
 * Interactive Swiss transit stop timeline row matching `.kj .tl-row` & `.tl-rail.ride` (`index.html:1333-1390`): bold
 * `14dp` line-colored rail with pill-rounded ends, white stop dots, animated live vehicle marker, tabular times, and
 * single-node spoken accessibility semantics.
 */
@Composable
internal fun TripStopRow(
    item: TripStopItem,
    lineColor: Color,
    isSelectedForFormation: Boolean,
    onClick: () -> Unit,
) {
    val palette = rememberBoardPalette()
    val reducedMotion = rememberBoardReducedMotion()
    val dimAlpha =
        when {
            item.skipped -> 0.48f
            item.isPassed && !item.isCurrent -> 0.58f
            else -> 1f
        }
    val arrStr = item.arrSec?.let(::formatSwissTime)
    val depStr = item.depSec?.let(::formatSwissTime)
    val aimedArrStr = item.aimedArrSec?.let(::formatSwissTime)
    val aimedDepStr = item.aimedDepSec?.let(::formatSwissTime)
    val showBothTimes = arrStr != null && depStr != null && arrStr != depStr
    val primaryTime = depStr ?: arrStr ?: ""
    val primaryDelay = if (depStr != null) item.depDelayMin else item.arrDelayMin
    val primaryAimed = if (depStr != null) aimedDepStr else aimedArrStr

    val skippedWord = tr("Skipped")
    val onRequestWord = tr("On request")
    val stopA11y = stopDescription(rememberBoardWords(), item, arrStr, depStr)

    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()

    val targetSurfaceColor =
        when {
            pressed && item.quay != null -> palette.tonal
            item.isCurrent -> palette.brandTint
            isSelectedForFormation -> palette.okContainer.copy(alpha = 0.72f)
            else -> Color.Transparent
        }
    val surfaceColor by
        animateColorAsState(
            targetValue = targetSurfaceColor,
            animationSpec = SantiagoMotion.easeTween(160, reducedMotion),
            label = "stopRowBg",
        )
    val animatedFrac by
        animateFloatAsState(
            targetValue = item.vehicleBetweenFrac.coerceIn(0.24f, 0.85f),
            animationSpec = SantiagoMotion.easeTween(360, reducedMotion),
            label = "vehicleBetweenFrac",
        )

    val railPassedColor = palette.tonal2
    val liveBlue = palette.you
    val dotFill = Color.White
    val passedDotFill = palette.surface

    Surface(color = surfaceColor) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .height(IntrinsicSize.Min)
                    .defaultMinSize(minHeight = 52.dp)
                    .clickable(
                        enabled = item.quay != null,
                        role = Role.Button,
                        interactionSource = interaction,
                        indication = null,
                        onClick = onClick,
                    )
                    .padding(horizontal = 16.dp)
                    // one node per stop: times, platform chip, wheelchair badge and crowding are all in stopA11y
                    .clearAndSetSemantics { contentDescription = stopA11y },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // Times column (tabular numerals)
            Column(
                modifier = Modifier.width(56.dp).alpha(dimAlpha).padding(vertical = 8.dp),
                horizontalAlignment = Alignment.End,
            ) {
                if (showBothTimes) {
                    Text(
                        text = arrStr!!,
                        fontSize = 11.5.sp,
                        lineHeight = 14.sp,
                        color = if (item.arrDelayMin > 0) palette.alert else palette.ink2,
                        textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    )
                    Text(
                        text = depStr!!,
                        fontSize = 13.sp,
                        lineHeight = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = if (item.depDelayMin > 0) palette.alert else palette.ink,
                        textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    )
                } else if (primaryTime.isNotEmpty()) {
                    Text(
                        text = primaryTime,
                        fontSize = 13.sp,
                        lineHeight = 16.sp,
                        fontWeight =
                            if (item.isOrigin || item.isDestination || item.isCurrent || item.isNext) {
                                FontWeight.Bold
                            } else {
                                FontWeight.Medium
                            },
                        color = if (primaryDelay > 0) palette.alert else palette.ink,
                        textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    )
                    if (primaryDelay > 0 && primaryAimed != null && primaryAimed != primaryTime) {
                        Text(
                            text = primaryAimed,
                            fontSize = 11.sp,
                            lineHeight = 14.sp,
                            color = palette.ink3,
                            textDecoration = TextDecoration.LineThrough,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        )
                    }
                }
                if (primaryDelay > 0 && !item.skipped) {
                    Text(
                        text = "+$primaryDelay",
                        fontSize = 11.5.sp,
                        lineHeight = 14.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.alert,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    )
                }
            }

            // Bold Swiss transit rail (.tl-rail.ride) & live vehicle position indicator
            Canvas(
                modifier = Modifier.width(30.dp).fillMaxHeight(),
            ) {
                val cx = size.width / 2f
                val cy = size.height / 2f
                val railW = 12.dp.toPx()
                val capR = railW / 2f
                val railLeft = cx - capR

                val topColor = if (item.isPassed || item.isCurrent) railPassedColor else lineColor
                val bottomColor = if (item.isPassed && !item.vehicleBetweenAfter) railPassedColor else lineColor

                if (!item.isOrigin) {
                    drawRect(
                        color = topColor,
                        topLeft = Offset(railLeft, 0f),
                        size = Size(railW, cy),
                    )
                }
                if (!item.isDestination) {
                    if (item.vehicleBetweenAfter) {
                        val segY = cy + (size.height - cy) * animatedFrac
                        drawRect(
                            color = railPassedColor,
                            topLeft = Offset(railLeft, cy),
                            size = Size(railW, (segY - cy).coerceAtLeast(0f)),
                        )
                        drawRect(
                            color = lineColor,
                            topLeft = Offset(railLeft, segY),
                            size = Size(railW, (size.height - segY).coerceAtLeast(0f)),
                        )
                    } else {
                        drawRect(
                            color = bottomColor,
                            topLeft = Offset(railLeft, cy),
                            size = Size(railW, size.height - cy),
                        )
                    }
                }
                // Rounded rail caps at origin / destination (and single-stop trips)
                if (item.isOrigin || item.isDestination) {
                    val capColor =
                        when {
                            item.isOrigin && item.vehicleBetweenAfter -> railPassedColor
                            item.isOrigin -> bottomColor
                            else -> topColor
                        }
                    drawCircle(
                        color = capColor,
                        radius = capR,
                        center = Offset(cx, cy),
                    )
                }

                // Stop node dot (.tl-enddot / .tl-stopdot / live .route-now)
                if (item.isCurrent) {
                    drawCircle(
                        color = liveBlue.copy(alpha = 0.25f),
                        radius = 12.dp.toPx(),
                        center = Offset(cx, cy),
                    )
                    drawCircle(
                        color = Color.White,
                        radius = 7.dp.toPx(),
                        center = Offset(cx, cy),
                    )
                    drawCircle(
                        color = liveBlue,
                        radius = 5.dp.toPx(),
                        center = Offset(cx, cy),
                    )
                } else {
                    val innerRadius = if (item.isOrigin || item.isDestination) 4.dp.toPx() else 2.6.dp.toPx()
                    val innerColor = if (item.isPassed) passedDotFill else dotFill
                    drawCircle(
                        color = innerColor,
                        radius = innerRadius,
                        center = Offset(cx, cy),
                    )
                }

                // Live vehicle dot positioned along segment after this stop when in transit
                if (item.vehicleBetweenAfter && !item.isDestination) {
                    val segY = cy + (size.height - cy) * animatedFrac
                    drawCircle(
                        color = liveBlue.copy(alpha = 0.28f),
                        radius = 9.dp.toPx(),
                        center = Offset(cx, segY),
                    )
                    drawCircle(
                        color = Color.White,
                        radius = 5.5.dp.toPx(),
                        center = Offset(cx, segY),
                    )
                    drawCircle(
                        color = liveBlue,
                        radius = 3.8.dp.toPx(),
                        center = Offset(cx, segY),
                    )
                }
            }

            // Stop name, tags, wheelchair access, occupancy
            Column(
                modifier = Modifier.weight(1f).alpha(dimAlpha).padding(vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = item.stationName,
                    fontSize = if (item.isOrigin || item.isDestination || item.isCurrent) 15.sp else 14.5.sp,
                    lineHeight = 19.sp,
                    fontWeight =
                        if (item.isOrigin || item.isDestination || item.isCurrent || item.isNext) {
                            FontWeight.Bold
                        } else {
                            FontWeight.Normal
                        },
                    color = palette.ink,
                    textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )

                val metaLine = buildList {
                    if (item.skipped) add(skippedWord)
                    if (item.onRequest) add(onRequestWord)
                }
                    .joinToString(" · ")
                if (metaLine.isNotEmpty()) {
                    Text(
                        text = metaLine,
                        fontSize = 12.sp,
                        lineHeight = 15.sp,
                        fontWeight = if (item.skipped) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (item.skipped) palette.alert else palette.ink2,
                    )
                }

                if (item.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED || item.occupancy != null) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (item.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED) {
                            WheelchairBadge(access = item.access, compact = true)
                        }
                        if (item.occupancy != null) {
                            OccupancyMeter(occupancy = item.occupancy, compact = true)
                        }
                    }
                }
            }

            // Platform / sectors chip + chevron
            if (item.platformLabel.isNotBlank()) {
                Spacer(modifier = Modifier.width(8.dp))
                PlatformChip(
                    label = item.platformLabel,
                    plannedLabel = item.plannedLabel,
                    nounKey = item.nounKey,
                    sectors = item.sectors,
                )
            }
            if (item.quay != null) {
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
}
