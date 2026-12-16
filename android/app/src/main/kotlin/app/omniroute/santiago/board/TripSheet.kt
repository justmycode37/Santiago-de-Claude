package app.omniroute.santiago.board

import app.omniroute.santiago.kante.EngineClock
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.DirectionsTransit
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.ui.tr
import kante.v1.OnboardRef
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import androidx.lifecycle.compose.LocalLifecycleOwner

/**
 * Bounded bottom-sheet trip detail view for [request], with live 30 s updates, smooth 5 s vehicle
 * position progression, train formation (class/sector coaches + wheelchair & split-train support),
 * occupancy forecasts, interactive stop timeline, and "Already on board" routing handoff.
 */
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
    onFollowVehicle: ((Trip) -> Unit)? = null,
) {
    val dataSource = remember(client) { KanteBoardDataSource(client) }
    val publicSource = remember(publicData) { if (publicData) OpendataTrainSource() else null }
    val currentOnCoaches by rememberUpdatedState(onCoaches)
    val currentOnLoaded by rememberUpdatedState(onLoaded)
    val palette = rememberBoardPalette()
    val requestKey = remember(request) {
        "${request.id}|${request.date}|${if (request.hasT()) request.t else ""}"
    }

    var uiState by remember(requestKey) { mutableStateOf(TripUiState()) }
    var nowMs by remember(requestKey) { mutableLongStateOf(System.currentTimeMillis()) }
    var refreshTrigger by remember(requestKey) { mutableIntStateOf(0) }
    var formationRetryTrigger by remember(requestKey) { mutableIntStateOf(0) }

    suspend fun loadTrip(silent: Boolean) {
        uiState = if (silent) {
            uiState.copy(isRefreshing = true)
        } else {
            uiState.copy(isLoading = uiState.trip == null, isRefreshing = uiState.trip != null, error = null)
        }
        try {
            val loaded = dataSource.getTrip(request)
            val loadedAt = System.currentTimeMillis()
            val pos = if (loaded.hasPosition()) {
                advancePosition(loaded.position, loaded.callsList, EngineClock.fromPhone(loadedAt) / 1000L)
            } else {
                null
            }
            nowMs = loadedAt
            val nextFormationSeq = uiState.selectedFormationSeq?.takeIf { seq ->
                loaded.callsList.any { it.seq == seq }
            } ?: (if (uiState.trip == null) callSeqForHint(loaded, initialPlatform) else null)
                ?: defaultFormationStopSeq(loaded, pos, loadedAt / 1000L)

            uiState = uiState.copy(
                isLoading = false,
                isRefreshing = false,
                error = null,
                trip = loaded,
                lastLoadedMs = loadedAt,
                refreshFailed = false,
                selectedFormationSeq = nextFormationSeq,
            )
            currentOnLoaded(loaded)
        } catch (ce: CancellationException) {
            uiState = uiState.afterCancelledLoad()
            throw ce
        } catch (_: Throwable) {
            uiState = if (uiState.trip != null) {
                uiState.copy(
                    isLoading = false,
                    isRefreshing = false,
                    refreshFailed = true,
                )
            } else {
                uiState.copy(
                    isLoading = false,
                    isRefreshing = false,
                    error = "Trip could not be loaded.",
                )
            }
        }
    }

    // Initial load & manual refresh
    LaunchedEffect(requestKey, refreshTrigger) {
        loadTrip(silent = refreshTrigger > 0 && uiState.trip != null)
    }

    // Live 30 s updates (until the trip has ended) and the 5 s progress tick, only while the screen is STARTED.
    // Back on screen the tick catches up at once and the trip updates at once only if it is stale.
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(requestKey, lifecycleOwner) {
        lifecycleOwner.whileStarted {
            launch {
                while (true) {
                    nowMs = System.currentTimeMillis()
                    delay(TRIP_TICK_MS)
                }
            }
            runLivePolling(TRIP_REFRESH_MS, { System.currentTimeMillis() }, { uiState.lastLoadedMs }) {
                val currentTrip = uiState.trip
                val currentPos = if (currentTrip != null && currentTrip.hasPosition()) {
                    advancePosition(currentTrip.position, currentTrip.callsList, EngineClock.nowMs() / 1000L)
                } else {
                    null
                }
                if (currentTrip != null && !isTripEnded(currentTrip, currentPos) && !uiState.isRefreshing) {
                    loadTrip(silent = true)
                }
            }
        }
    }

    // Load train formation for rail trips (with 3-min cache and [2s, 6s, 15s, 40s] retry backoff)
    val trip = uiState.trip
    val isRail = remember(trip) { trip != null && trip.hasLine() && isRailLine(trip.line) }
    val formationIdentity = remember(trip) {
        if (trip != null && trip.hasLine() && isRailLine(trip.line)) {
            "${trip.line.operator}|${trip.serviceDate}|${if (trip.hasNumber()) trip.number else ""}|${trip.tripId}"
        } else {
            null
        }
    }
    // The load and its retry backoff stop with the screen; back on screen a load cut short runs again (its finished
    // answer stays: [formationDone] names the identity and retry it settled).
    var formationDone by remember(requestKey) { mutableStateOf<String?>(null) }
    LaunchedEffect(formationIdentity, formationRetryTrigger, lifecycleOwner) {
        if (formationIdentity == null || trip == null) {
            uiState = uiState.copy(formationState = FormationLoadState.Idle)
            return@LaunchedEffect
        }
        val loadKey = "$formationIdentity#$formationRetryTrigger"
        lifecycleOwner.whileStarted {
            if (formationDone == loadKey) return@whileStarted
            // the stop shown first decides whether the engine's formation is enough (port of formationFor)
            val shownCall = trip.callsList.firstOrNull { it.seq == uiState.selectedFormationSeq }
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
                onState = { state -> uiState = uiState.copy(formationState = state) },
            )
            formationDone = loadKey
        }
    }

    // a coach order not published yet is asked again once it is due (at most hourly, at least after 30 s)
    // (only while the screen is STARTED: a stopped app asks nothing; the wait starts again once back on screen)
    LaunchedEffect(uiState.formationState, lifecycleOwner) {
        val pending = uiState.formationState as? FormationLoadState.Unavailable ?: return@LaunchedEffect
        if (pending.reason != FormationMissing.PENDING) return@LaunchedEffect
        lifecycleOwner.whileStarted {
            val wait = ((pending.availableFromMs ?: 0L) - EngineClock.nowMs()).coerceIn(30_000L, 3_600_000L)
            delay(wait)
            formationRetryTrigger++
        }
    }

    val nowSec = EngineClock.fromPhone(nowMs) / 1000L
    val advancedPos = remember(trip, nowSec) {
        if (trip != null && trip.hasPosition()) {
            advancePosition(trip.position, trip.callsList, nowSec)
        } else {
            null
        }
    }
    val formationUics = remember(uiState.formationState) { formationStateStopUics(uiState.formationState) }
    var publicCrowd by remember(requestKey) { mutableStateOf<Pair<Int, kante.v1.Occupancy>?>(null) }
    val stopItems = remember(trip, advancedPos, nowSec, formationUics) {
        if (trip != null) buildStopItems(trip, advancedPos, nowSec, formationUics) else emptyList()
    }
    val statusSummary = remember(trip, advancedPos, nowSec) {
        if (trip != null) computeTripStatusSummary(trip, advancedPos, nowSec) else null
    }
    val isStale = uiState.refreshFailed ||
        (uiState.lastLoadedMs != null &&
            !isTripEnded(trip, advancedPos) &&
            nowMs - uiState.lastLoadedMs!! > TRIP_STALE_MS)

    val line = trip?.takeIf { it.hasLine() }?.line
    val lineColor = badgeStyleFor(line, trip?.headsign.orEmpty()).container
    val tripWord = tr("Trip")
    val headerTitle = when {
        trip != null && trip.headsign.isNotBlank() -> trip.headsign
        trip != null -> formatLineLabel(line, if (trip.hasNumber()) trip.number else null).ifEmpty { tripWord }
        else -> tripWord
    }
    val headerSubtitle = remember(trip) {
        if (trip == null) {
            request.date
        } else {
            buildList {
                if (trip.hasNumber() && trip.number.isNotBlank()) add("#${trip.number}")
                if (trip.hasLine() && trip.line.operator.isNotBlank()) add(trip.line.operator)
                if (trip.serviceDate.isNotBlank()) add(trip.serviceDate)
            }.joinToString(" · ")
        }
    }

    Column(modifier = modifier.fillMaxWidth()) {
        // Compact sheet header (no full-screen TopAppBar)
        CompactSheetHeader(
            title = headerTitle,
            subtitle = headerSubtitle,
            leading = {
                LineBadge(
                    line = line,
                    headsign = trip?.headsign.orEmpty(),
                    fallbackNumber = trip?.takeIf { it.hasNumber() }?.number,
                )
            },
            isRefreshing = uiState.isRefreshing,
            onRefresh = { refreshTrigger++ },
            onClose = onClose,
        )

        if (isStale && trip != null && uiState.lastLoadedMs != null) {
            StaleNoticeBanner(
                message = "${tr("Last live update")} ${formatSwissTimeMs(EngineClock.fromPhone(uiState.lastLoadedMs!!))}",
                onRetry = { refreshTrigger++ },
            )
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

        when {
            uiState.isLoading && trip == null -> {
                SheetLoadingState(message = tr("Loading trip…"))
            }
            uiState.error != null && trip == null -> {
                SheetErrorState(
                    message = tr(uiState.error!!),
                    onRetry = { refreshTrigger++ },
                )
            }
            trip != null -> {
                val selectedStop = stopItems.firstOrNull { it.seq == uiState.selectedFormationSeq }
                    ?: stopItems.firstOrNull { !it.skipped }
                val stopFormationView = remember(selectedStop, uiState.formationState, stopItems) {
                    val destUic = stopItems.lastOrNull { !it.skipped }?.uic
                    stopFormationFor(
                        state = uiState.formationState,
                        uic = selectedStop?.uic,
                        fallbackSectors = selectedStop?.sectors,
                        toUic = destUic?.takeIf { it != selectedStop?.uic },
                        arriving = selectedStop?.isDestination == true,
                    )
                }
                val boardingCoaches = remember(stopFormationView, selectedStop, uiState.selectedTravelClass, uiState.wheelchairRequired) {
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
                LaunchedEffect(selectedStop?.seq, isRail, engineOccupancyHere == null, publicSource) {
                    val stop = selectedStop ?: return@LaunchedEffect
                    val uic = stop.uic ?: return@LaunchedEffect
                    val dep = stop.depSec ?: return@LaunchedEffect
                    if (!isRail || engineOccupancyHere != null || publicSource == null || trip.cancelled) return@LaunchedEffect
                    if (publicCrowd?.first == stop.seq) return@LaunchedEffect
                    val got = loadStationboardOccupancy(
                        publicSource = publicSource,
                        uic = uic,
                        depSec = dep,
                        trainNumber = if (trip.hasNumber()) trip.number else null,
                        lineLabel = if (trip.hasLine()) formatLineLabel(trip.line).replace(" ", "") else null,
                        platformRef = stop.platformLabel,
                    )
                    if (got != null) publicCrowd = stop.seq to got
                }
                val selectableFormationStops = remember(stopItems) {
                    stopItems.filter { it.hasFormationAtStop && !it.skipped }
                }
                val selectedOccupancy = remember(trip, selectedStop, publicCrowd) {
                    selectedStop?.occupancy
                        ?: publicCrowd?.takeIf { it.first == selectedStop?.seq }?.second
                        ?: occupancyForStop(trip, selectedStop?.seq)
                }
                val showBoardAction = canBoardTrip(trip, advancedPos, nowSec)
                val nextBoardCall = remember(trip, advancedPos, nowSec) {
                    onboardNextCall(trip, advancedPos, nowSec)
                }

                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f, fill = false),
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

                    if (onFollowVehicle != null && !trip.cancelled && !isTripEnded(trip, advancedPos)) {
                        item(key = "follow_vehicle") {
                            androidx.compose.material3.AssistChip(
                                onClick = { onFollowVehicle(trip) },
                                label = { Text(tr("Follow vehicle")) },
                                leadingIcon = { Icon(Icons.Rounded.DirectionsTransit, contentDescription = null) },
                                modifier = Modifier.padding(horizontal = 16.dp),
                            )
                        }
                    }

                    // "Already on board?" action
                    if (showBoardAction) {
                        item(key = "already_on_board") {
                            AlreadyOnBoardCard(
                                nextStopName = nextBoardCall?.takeIf { it.hasQuay() }?.quay?.stationName,
                                onClick = {
                                    onRide(buildOnboardRef(trip, advancedPos, nowSec))
                                },
                            )
                        }
                    }

                    // Train formation & occupancy card (for rail trips, or occupancy card if non-rail has crowding)
                    if (isRail) {
                        item(key = "train_formation") {
                            TrainFormationCard(
                                formationState = uiState.formationState,
                                stopView = stopFormationView,
                                selectedStopName = selectedStop?.stationName,
                                selectableStops = selectableFormationStops,
                                selectedStopSeq = selectedStop?.seq,
                                onSelectStop = { seq -> uiState = uiState.copy(selectedFormationSeq = seq) },
                                occupancy = selectedOccupancy,
                                selectedClass = uiState.selectedTravelClass,
                                wheelchairRequired = uiState.wheelchairRequired,
                                onSelectClass = { cls -> uiState = uiState.copy(selectedTravelClass = cls) },
                                onToggleWheelchair = {
                                    uiState = uiState.copy(wheelchairRequired = !uiState.wheelchairRequired)
                                },
                                onRetry = { formationRetryTrigger++ },
                            )
                        }
                        val platformQuay = selectedStop?.quay
                        if (onStation3D != null && platformQuay != null) {
                            item(key = "platform_3d") {
                                androidx.compose.material3.AssistChip(
                                    onClick = { onStation3D(platformQuay, boardingCoaches) },
                                    label = { Text(tr("Platform in 3D")) },
                                    modifier = Modifier.padding(horizontal = 16.dp),
                                )
                            }
                        }
                    } else if (hasOccupancyData(selectedOccupancy) && selectedOccupancy != null) {
                        item(key = "non_rail_occupancy") {
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 6.dp),
                                shape = RoundedCornerShape(12.dp),
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
                            ) {
                                Row(
                                    modifier = Modifier.padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                ) {
                                    Text(
                                        text = tr("Expected crowding"),
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        // the meter's own description starts with this heading
                                        modifier = Modifier.clearAndSetSemantics {},
                                    )
                                    OccupancyMeter(occupancy = selectedOccupancy)
                                }
                            }
                        }
                    }

                    // Stop timeline heading
                    item(key = "stops_heading") {
                        Text(
                            text = "${tr("Stops")} (${stopItems.size})",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 10.dp, bottom = 4.dp),
                        )
                    }

                    // Interactive stop list
                    items(stopItems, key = { "stop:${it.seq}" }) { item ->
                        TripStopRow(
                            item = item,
                            lineColor = lineColor,
                            isSelectedForFormation = isRail && item.seq == selectedStop?.seq && item.hasFormationAtStop,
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

@Composable
private fun TripStatusSection(
    trip: Trip,
    summary: TripStatusSummary,
    palette: BoardPalette,
) {
    val statusText = when (summary.kind) {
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

    val liveNotes = mutableListOf<String>()
    when {
        summary.isStaleFeed -> liveNotes.add(tr("Live updates paused"))
        summary.isTimetableOnly -> liveNotes.add(tr("Timetable only"))
        summary.isLive -> liveNotes.add(tr("Live times"))
    }
    if (summary.inaccurate) liveNotes.add(tr("Times may vary"))
    if (summary.congestion) liveNotes.add(tr("Traffic delays"))

    val containerColor = when {
        summary.kind == TripStatusKind.CANCELLED -> palette.alertContainer
        summary.isStaleFeed -> palette.warnContainer
        else -> MaterialTheme.colorScheme.surfaceContainerLow
    }
    val contentColor = when {
        summary.kind == TripStatusKind.CANCELLED -> palette.alert
        summary.isStaleFeed -> palette.warn
        else -> MaterialTheme.colorScheme.onSurface
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (statusText.isNotEmpty() || liveNotes.isNotEmpty()) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = containerColor,
                contentColor = contentColor,
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    if (statusText.isNotEmpty()) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            when {
                                summary.kind == TripStatusKind.CANCELLED -> Icon(
                                    imageVector = Icons.Rounded.Warning,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                )
                                summary.isLive -> LiveDot(live = true)
                                else -> Icon(
                                    imageVector = Icons.Rounded.Schedule,
                                    contentDescription = null,
                                    modifier = Modifier.size(15.dp),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Text(
                                text = statusText,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = if (summary.kind == TripStatusKind.CANCELLED) FontWeight.Bold else FontWeight.Medium,
                            )
                        }
                    }
                    if (liveNotes.isNotEmpty()) {
                        Text(
                            text = liveNotes.joinToString(" · "),
                            style = MaterialTheme.typography.labelSmall,
                            color = if (summary.kind == TripStatusKind.CANCELLED) {
                                palette.alert
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            },
                        )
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
                    imageVector = Icons.Rounded.Info,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(15.dp),
                )
                Text(
                    text = tr("Extra journey, not in the timetable"),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        if (trip.hasHeadwayS() && trip.headwayS > 0) {
            val mins = (trip.headwayS / 60).coerceAtLeast(1)
            Text(
                text = "${tr("Runs about every")} $mins ${tr("min")}",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }
    }
}

@Composable
private fun AlreadyOnBoardCard(
    nextStopName: String?,
    onClick: () -> Unit,
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 6.dp),
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.25f)),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.DirectionsTransit,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(22.dp),
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = tr("Already on board?"),
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                if (!nextStopName.isNullOrBlank()) {
                    Text(
                        text = "${tr("Next stop:")} $nextStopName",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            Button(onClick = onClick) {
                Text(text = tr("On board"))
            }
        }
    }
}

@Composable
internal fun TripStopRow(
    item: TripStopItem,
    lineColor: Color,
    isSelectedForFormation: Boolean,
    onClick: () -> Unit,
) {
    val palette = rememberBoardPalette()
    val dimAlpha = when {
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

    val surfaceColor = when {
        item.isCurrent -> MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.25f)
        isSelectedForFormation -> MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.22f)
        else -> Color.Transparent
    }
    val railColorPassed = MaterialTheme.colorScheme.outlineVariant
    val activeHalo = MaterialTheme.colorScheme.primary
    val surfaceBg = MaterialTheme.colorScheme.surface

    Surface(color = surfaceColor) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(IntrinsicSize.Min)
                .defaultMinSize(minHeight = 52.dp)
                .clickable(enabled = item.quay != null, role = Role.Button, onClick = onClick)
                .padding(horizontal = 16.dp)
                // one node per stop: times, platform chip, wheelchair badge and crowding are all in stopA11y
                .clearAndSetSemantics { contentDescription = stopA11y },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // Times column
            Column(
                modifier = Modifier
                    .width(56.dp)
                    .alpha(dimAlpha)
                    .padding(vertical = 8.dp),
                horizontalAlignment = Alignment.End,
            ) {
                if (showBothTimes) {
                    Text(
                        text = arrStr!!,
                        style = MaterialTheme.typography.labelSmall,
                        color = if (item.arrDelayMin > 0) palette.alert else MaterialTheme.colorScheme.onSurfaceVariant,
                        textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                    )
                    Text(
                        text = depStr!!,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = if (item.depDelayMin > 0) palette.alert else MaterialTheme.colorScheme.onSurface,
                        textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                    )
                } else if (primaryTime.isNotEmpty()) {
                    Text(
                        text = primaryTime,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = if (item.isOrigin || item.isDestination || item.isCurrent || item.isNext) {
                            FontWeight.Bold
                        } else {
                            FontWeight.Medium
                        },
                        color = if (primaryDelay > 0) palette.alert else MaterialTheme.colorScheme.onSurface,
                        textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                    )
                    if (primaryDelay > 0 && primaryAimed != null && primaryAimed != primaryTime) {
                        Text(
                            text = primaryAimed,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textDecoration = TextDecoration.LineThrough,
                        )
                    }
                }
                if (primaryDelay > 0 && !item.skipped) {
                    Text(
                        text = "+$primaryDelay",
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.Bold,
                        color = palette.alert,
                    )
                }
            }

            // Vertical transit timeline rail & live vehicle indicator
            Canvas(
                modifier = Modifier
                    .width(28.dp)
                    .fillMaxHeight(),
            ) {
                val cx = size.width / 2f
                val cy = size.height / 2f
                val stroke = 3.5.dp.toPx()

                if (!item.isOrigin) {
                    val topColor = if (item.isPassed && !item.isCurrent) railColorPassed else lineColor
                    drawLine(
                        color = topColor,
                        start = Offset(cx, 0f),
                        end = Offset(cx, cy),
                        strokeWidth = stroke,
                        cap = StrokeCap.Butt,
                    )
                }
                if (!item.isDestination) {
                    val bottomColor = if (item.isPassed && !item.vehicleBetweenAfter) railColorPassed else lineColor
                    drawLine(
                        color = bottomColor,
                        start = Offset(cx, cy),
                        end = Offset(cx, size.height),
                        strokeWidth = stroke,
                        cap = StrokeCap.Butt,
                    )
                }

                // Stop node dot
                val dotRadius = when {
                    item.isCurrent -> 6.5.dp.toPx()
                    item.isOrigin || item.isDestination -> 5.5.dp.toPx()
                    else -> 4.dp.toPx()
                }
                if (item.isCurrent) {
                    drawCircle(
                        color = activeHalo.copy(alpha = 0.28f),
                        radius = 10.5.dp.toPx(),
                        center = Offset(cx, cy),
                    )
                    drawCircle(
                        color = activeHalo,
                        radius = dotRadius,
                        center = Offset(cx, cy),
                    )
                } else {
                    val ringColor = if (item.isPassed) railColorPassed else lineColor
                    drawCircle(
                        color = ringColor,
                        radius = dotRadius,
                        center = Offset(cx, cy),
                    )
                    if (!item.isOrigin && !item.isDestination) {
                        drawCircle(
                            color = surfaceBg,
                            radius = (dotRadius - 1.8.dp.toPx()).coerceAtLeast(1.dp.toPx()),
                            center = Offset(cx, cy),
                        )
                    }
                }

                // Live vehicle dot positioned along segment after this stop when in transit
                if (item.vehicleBetweenAfter && !item.isDestination) {
                    val segY = cy + (size.height - cy) * item.vehicleBetweenFrac.coerceIn(0.25f, 0.85f)
                    drawCircle(
                        color = activeHalo.copy(alpha = 0.30f),
                        radius = 8.dp.toPx(),
                        center = Offset(cx, segY),
                    )
                    drawCircle(
                        color = activeHalo,
                        radius = 4.5.dp.toPx(),
                        center = Offset(cx, segY),
                    )
                }
            }

            // Stop name, tags, wheelchair access, occupancy
            Column(
                modifier = Modifier
                    .weight(1f)
                    .alpha(dimAlpha)
                    .padding(vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = item.stationName,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = if (item.isOrigin || item.isDestination || item.isCurrent || item.isNext) {
                        FontWeight.SemiBold
                    } else {
                        FontWeight.Normal
                    },
                    color = MaterialTheme.colorScheme.onSurface,
                    textDecoration = if (item.skipped) TextDecoration.LineThrough else TextDecoration.None,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )

                val metaLine = buildList {
                    if (item.skipped) add(skippedWord)
                    if (item.onRequest) add(onRequestWord)
                }.joinToString(" · ")
                if (metaLine.isNotEmpty()) {
                    Text(
                        text = metaLine,
                        style = MaterialTheme.typography.labelSmall,
                        color = if (item.skipped) palette.alert else MaterialTheme.colorScheme.onSurfaceVariant,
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
                Spacer(modifier = Modifier.width(2.dp))
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f),
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}
