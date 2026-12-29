package app.omniroute.santiago.map

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DepartureBoard
import androidx.compose.material.icons.rounded.Route
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.board.BoardIcons
import app.omniroute.santiago.board.BoardPalette
import app.omniroute.santiago.board.BoardRoundButton
import app.omniroute.santiago.board.BoardTag
import app.omniroute.santiago.board.BoardTagStyle
import app.omniroute.santiago.board.KanteBoardDataSource
import app.omniroute.santiago.board.LineBadge
import app.omniroute.santiago.board.LiveDot
import app.omniroute.santiago.board.boardPaletteFor
import app.omniroute.santiago.board.formatSwissTime
import app.omniroute.santiago.board.rememberBoardPalette
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.shownMinutes
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.live.backoffWithJitterMs
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.search.distanceLabel
import app.omniroute.santiago.ui.GlassNightColors
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.glass.GlassDayColors
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import app.omniroute.santiago.ui.tr
import java.io.IOException
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlin.math.roundToInt
import kotlin.random.Random
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Polls trip updates for the vehicle explorer card only while online, stops once the trip ends, and backs off
 * exponentially with jitter on consecutive I/O failures.
 */
internal suspend fun runExplorerTripPolling(
    online: Flow<Boolean>,
    initialAgeMs: () -> Long?,
    initiallyFailed: () -> Boolean,
    intervalMs: Long = 30_000L,
    maxBackoffMs: Long = 120_000L,
    randomUnit: () -> Double = { Random.nextDouble() },
    fetch: suspend () -> Trip,
    onAnswer: (Trip) -> Unit,
    onFailed: () -> Unit,
    isEnded: (Trip) -> Boolean,
) {
    coroutineScope {
        var wasOffline = false
        launch {
            online.distinctUntilChanged().collectLatest { connected ->
                if (!connected) {
                    wasOffline = true
                    onFailed()
                    return@collectLatest
                }
                val age = initialAgeMs()
                if (!wasOffline && !initiallyFailed() && age != null && age in 0L until intervalMs) {
                    delay(intervalMs - age)
                }
                wasOffline = false
                var failures = 0
                while (currentCoroutineContext().isActive) {
                    val waitMs =
                        try {
                            val fresh = fetch()
                            failures = 0
                            onAnswer(fresh)
                            if (isEnded(fresh)) {
                                this@launch.cancel()
                                return@collectLatest
                            }
                            intervalMs
                        } catch (_: IOException) {
                            onFailed()
                            val ms = backoffWithJitterMs(failures, intervalMs, maxBackoffMs, randomUnit = randomUnit)
                            failures = (failures + 1).coerceAtMost(4)
                            ms
                        }
                    delay(waitMs)
                }
            }
        }
    }
}

@Immutable
internal data class VehicleCardClock(
    val elapsedMs: Long,
    val nowSec: Long,
)

private class VehicleClockFloor(
    var value: VehicleCardClock,
)

/**
 * Computes the monotonic evaluation clock for the card from the timer-driven [clock], the latest input-change sample
 * [sampled], and timestamps already carried by the active selection, line, fleet source, and trip answer.
 *
 * Advancing with sufficiently current source/answer time prevents a long fresh stream from leaving `clock` frozen at
 * session start and reviving an expired seed or stale onward leg when the vehicle later disappears from the stream,
 * without restoring per-frame or 1 s full-card ticks.
 */
internal fun effectiveVehicleCardClock(
    clock: VehicleCardClock,
    sampled: VehicleCardClock = clock,
    selection: VehicleSelection? = null,
    line: LineSelection? = null,
    source: TimedFleet? = null,
    answer: TimedTrip? = null,
): VehicleCardClock {
    var elapsedMs = maxOf(clock.elapsedMs, sampled.elapsedMs)
    var nowSec = maxOf(clock.nowSec, sampled.nowSec)

    fun considerReceipt(received: Long?) {
        if (received != null && received > elapsedMs) elapsedMs = received
    }

    fun considerTime(time: Int?) {
        if (time != null && time != 0) {
            val sec = time.toUInt().toLong()
            if (sec > nowSec) nowSec = sec
        }
    }

    considerReceipt(source?.received)
    considerTime(source?.time)
    considerReceipt(answer?.received)
    considerTime(answer?.trip?.position?.t)
    considerReceipt(selection?.seed?.received)
    considerTime(selection?.seed?.time)
    considerReceipt(selection?.trip?.received)
    considerTime(selection?.trip?.trip?.position?.t)
    considerReceipt(line?.seed?.received)
    considerTime(line?.seed?.time)

    return VehicleCardClock(elapsedMs = elapsedMs, nowSec = nowSec)
}

/**
 * Ensures an overlay handed to the map can never publish an already-expired focus vehicle or expired line peer fleet
 * even if composition runs before the wake timer updates [VehicleCardClock]. Returns the same instance when nothing is
 * expired to preserve overlay publish deduplication.
 */
internal fun sanitizeVehicleOverlay(
    overlay: VehicleOverlay,
    elapsedMs: Long,
): VehicleOverlay {
    val focus = overlay.focus
    val line = overlay.line
    val focusExpired = focus != null && elapsedMs - focus.received >= VEHICLE_EXPIRE_MS
    val lineExpired = line != null && line.vehicles.isNotEmpty() && elapsedMs - line.received >= VEHICLE_EXPIRE_MS
    if (!focusExpired && !lineExpired) return overlay
    return overlay.copy(
        focus = if (focusExpired) null else focus,
        line = if (lineExpired && line != null) line.copy(vehicles = emptyList()) else line,
    )
}

/**
 * Exact milliseconds until the next discrete state boundary in [VehicleSelection.activeAt], [lineReport], or
 * [vehicleReport]. Sleeping until the next real transition (rather than ticking every 1 s) prevents full-card
 * per-second recompositions while preserving exact dim/expiry/onward transitions. Returns null when no future time
 * threshold can alter the derived state.
 */
internal fun nextVehicleStateWakeMs(
    selection: VehicleSelection?,
    line: LineSelection?,
    source: TimedFleet?,
    answer: TimedTrip?,
    elapsedMs: Long,
    nowSec: Long,
): Long? {
    var bestMs: Long? = null

    fun consider(deltaMs: Long) {
        if (deltaMs <= 0L) return
        // Small 25 ms cushion guarantees the monotonic clock has crossed the threshold on wakeup.
        val wake = (deltaMs + 25L).coerceAtLeast(100L)
        if (bestMs == null || wake < bestMs!!) {
            bestMs = wake
        }
    }

    fun considerReceipt(receivedMs: Long, windowMs: Long) {
        val remaining = (receivedMs + windowMs) - elapsedMs
        if (remaining > 0L) consider(remaining)
    }

    if (selection != null) {
        for (leg in selection.legs) {
            val depSec = leg.from.departure?.toUInt()?.toLong() ?: continue
            if (depSec > nowSec) {
                consider((depSec - nowSec) * 1_000L)
            }
        }
        val active = selection.activeAt(nowSec)
        val effectiveTrip = (answer ?: active.trip)?.takeIf { it.trip.key == active.key }
        val cancelled = effectiveTrip?.trip?.cancelled ?: active.cancelled
        if (!cancelled) {
            val liveMarker =
                source
                    ?.vehicles
                    ?.firstOrNull {
                        it.tripId == active.key.tripId &&
                            it.serviceDate == active.key.serviceDate &&
                            it.location != null
                    }
                    ?.let { TimedVehicle(it, source.time, source.received) }
            val effectiveMarker = listOfNotNull(liveMarker, active.seed).maxByOrNull { it.received }
            if (effectiveMarker != null) {
                considerReceipt(effectiveMarker.received, VEHICLE_DIM_MS)
                considerReceipt(effectiveMarker.received, VEHICLE_EXPIRE_MS)
                if (elapsedMs - effectiveMarker.received < VEHICLE_EXPIRE_MS) {
                    considerOnwardSwitch(effectiveMarker.vehicle, nowSec, ::consider)
                }
            }
            if (effectiveTrip != null) {
                considerReceipt(effectiveTrip.received, VEHICLE_DIM_MS)
                considerReceipt(effectiveTrip.received, VEHICLE_EXPIRE_MS)
                if (elapsedMs - effectiveTrip.received < VEHICLE_EXPIRE_MS) {
                    effectiveTrip.trip.mapVehicle()?.let { mapped ->
                        considerOnwardSwitch(mapped, nowSec, ::consider)
                    }
                }
            }
        }
    }

    if (line != null) {
        considerReceipt(line.seed.received, 1_500L)
        considerReceipt(line.seed.received, VEHICLE_EXPIRE_MS)
        if (source != null) {
            considerReceipt(source.received, VEHICLE_EXPIRE_MS)
        }
    }

    return bestMs
}

private inline fun considerOnwardSwitch(
    vehicle: Vehicle,
    nowSec: Long,
    consider: (Long) -> Unit,
) {
    if (vehicle.hasOnward() && vehicle.from != vehicle.to) {
        val switchSec =
            maxOf(
                vehicle.onward.dep.toUInt().toLong(),
                vehicle.arr.toUInt().toLong(),
            )
        if (switchSec > nowSec) {
            consider((switchSec - nowSec) * 1_000L)
        }
    }
}

/**
 * Computes the rounded-up ETA minutes (`0..120`, where `0` renders as `"Now"`), or null when the stop timestamp has
 * passed or is > 120 minutes away.
 */
internal fun computeStopEtaMinutes(stopTimeSec: Long, nowSec: Long): Long? {
    if (stopTimeSec < nowSec) return null
    val minutes = (stopTimeSec - nowSec + 59L) / 60L
    return minutes.takeIf { it in 0L..120L }
}

/**
 * Exact milliseconds until [computeStopEtaMinutes] changes value (once per minute boundary, plus 1 s after `0` to hide
 * `"Now"`), or null once [stopTimeSec] has passed.
 */
internal fun nextStopEtaWakeMs(stopTimeSec: Long, nowSec: Long): Long? {
    if (nowSec > stopTimeSec) return null
    if (nowSec == stopTimeSec) return 1_025L
    val minutes = (stopTimeSec - nowSec + 59L) / 60L
    val targetMinute = if (minutes > 120L) 120L else (minutes - 1L).coerceAtLeast(0L)
    val nextChangeSec = stopTimeSec - 60L * targetMinute
    val deltaSec = (nextChangeSec - nowSec).coerceAtLeast(1L)
    return deltaSec * 1_000L + 25L
}

internal val VEHICLE_LIGHT_GLASS_SURFACE = GlassDayColors.Surface

/**
 * High-contrast [BoardPalette] for opt-in Liquid Glass [VehicleExplorerCard] surfaces. Defaults to dark glass (`light =
 * false`); `light = true` pairs crisp navy ink (`#1A1D21`) and secondary `#3F434B` with luminous frosted inner cards so
 * text clears 4.5:1 and controls clear 3:1 across black, busy, and bright maps.
 */
internal fun vehicleGlassPalette(light: Boolean = false): BoardPalette =
    if (light) {
        boardPaletteFor(isDark = false, hostSurface = Color.Transparent)
            .copy(
                card = Color(0x7AFFFFFF),
                tonal = GlassDayColors.Ink.copy(alpha = 0x1A / 255f),
                tonal2 = GlassDayColors.Hairline,
                ink = GlassDayColors.Ink,
                ink2 = GlassDayColors.InkSecondary,
                ink3 = GlassDayColors.InkSecondary,
                line = GlassDayColors.Ink.copy(alpha = 0x26 / 255f),
                hair = GlassDayColors.Ink.copy(alpha = 0x24 / 255f),
                navy = GlassDayColors.Navy,
                accentInk = GlassDayColors.AccentInk,
                you = GlassDayColors.You,
                alert = GlassDayColors.Alert,
                alertContainer = Color(0xE0F7EAEF),
                warn = GlassDayColors.Warn,
                warnTextOnTint = GlassDayColors.Warn,
                warnContainer = Color(0xE0FFECE5),
                ok = GlassDayColors.AccentInk,
                okContainer = Color(0xD9E9EBF0),
                live = GlassDayColors.Live,
            )
    } else {
        boardPaletteFor(isDark = true, hostSurface = Color.Transparent)
            .copy(
                card = LiquidGlassTokens.Field,
                tonal = Color(0x1AFFFFFF),
                tonal2 = LiquidGlassTokens.Selected,
                ink = LiquidGlassTokens.TextPrimary,
                ink2 = Color(0xFFE2E7F0),
                ink3 = Color(0xFFD2D9E5),
                line = LiquidGlassTokens.FieldLine,
                hair = LiquidGlassTokens.Separator,
                accentInk = GlassNightColors.AccentText,
                alert = GlassNightColors.AlertText,
                warnTextOnTint = GlassNightColors.WarnText,
                warnContainer = Color(0xD9452B25),
                live = GlassNightColors.LiveText,
            )
    }

/**
 * Place above the map, with its measured height included in SantiagoMap's top inset. The host owns the existing vehicle
 * stream. Only a selected trip needs an extra lookup.
 */
@Composable
fun VehicleExplorerCard(
    state: VehicleExplorer,
    client: KanteClient,
    live: VehiclesResponse?,
    center: Coord,
    bounds: BBox?,
    userLocation: Coord?,
    onTrip: (String, String) -> Unit,
    onBoard: (Place) -> Unit,
    modifier: Modifier = Modifier,
    localOnly: Boolean = false,
) {
    if (!state.active) return
    val owner = LocalLifecycleOwner.current
    val preview = LocalInspectionMode.current
    val glass = LocalLiquidGlassEnabled.current
    val glassLight = if (glass) LocalGlassLight.current else false
    val basePalette = rememberBoardPalette()
    val palette =
        remember(glass, glassLight, basePalette) {
            if (glass) vehicleGlassPalette(light = glassLight) else basePalette
        }
    val session = state.session
    val line = state.line
    val selection = state.selection
    val following = state.following

    var clock by
        remember(session) {
            mutableStateOf(
                VehicleCardClock(
                    elapsedMs = EngineClock.elapsedMs(),
                    nowSec = EngineClock.engineNow().toLong(),
                ),
            )
        }
    val clockFloor = remember(session) { VehicleClockFloor(clock) }

    val source =
        remember(state, live) {
            live?.let { TimedFleet(it.vehiclesList, it.t, state.timeOf(it)) }
        }
    // Sample current monotonic/engine time only when discrete feed or selection inputs change
    // (never on 60 fps camera updates), so long fresh streams keep the clock current without 1 s ticks.
    val inputSample =
        remember(session, selection, line, source) {
            VehicleCardClock(
                elapsedMs = EngineClock.elapsedMs(),
                nowSec = EngineClock.engineNow().toLong(),
            )
        }
    val targetClock =
        remember(clock, inputSample, selection, line, source) {
            effectiveVehicleCardClock(
                clock = effectiveVehicleCardClock(clock, clockFloor.value),
                sampled = inputSample,
                selection = selection,
                line = line,
                source = source,
            )
        }
    val target =
        remember(selection, targetClock.nowSec) {
            selection?.activeAt(targetClock.nowSec)
        }

    var answer by remember(target?.key) { mutableStateOf(target?.trip) }
    var failed by remember(target?.key) { mutableStateOf(false) }
    var attempt by remember(target?.key) { mutableIntStateOf(0) }

    val answerSample =
        remember(session, answer, failed) {
            VehicleCardClock(
                elapsedMs = EngineClock.elapsedMs(),
                nowSec = EngineClock.engineNow().toLong(),
            )
        }
    val effectiveClock =
        remember(targetClock, answerSample, answer) {
            effectiveVehicleCardClock(
                clock = targetClock,
                sampled = answerSample,
                answer = answer,
            )
        }

    // Sleep directly until the next real dim / expiry / onward / through-leg boundary instead of waking every 1 s.
    LaunchedEffect(owner, session, preview, selection, line, source, answer) {
        if (preview) return@LaunchedEffect
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                val nowElapsed = EngineClock.elapsedMs()
                val nowEngineSec = EngineClock.engineNow().toLong()
                val curClock =
                    effectiveVehicleCardClock(
                        clock = effectiveVehicleCardClock(clock, clockFloor.value),
                        sampled = effectiveVehicleCardClock(inputSample, answerSample),
                        selection = selection,
                        line = line,
                        source = source,
                        answer = answer,
                    )
                if (nowElapsed > curClock.elapsedMs || nowEngineSec > curClock.nowSec) {
                    val nextTarget = selection?.activeAt(nowEngineSec)
                    val nextPeers = line?.let { lineReport(it, source, nowElapsed) }
                    val nextReport = nextTarget?.let {
                        vehicleReport(it, source, answer, failed, nowElapsed, nowEngineSec)
                    }
                    val curTarget = selection?.activeAt(curClock.nowSec)
                    val curPeers = line?.let { lineReport(it, source, curClock.elapsedMs) }
                    val curReport = curTarget?.let {
                        vehicleReport(it, source, answer, failed, curClock.elapsedMs, curClock.nowSec)
                    }
                    if (nextTarget != curTarget || nextPeers != curPeers || nextReport != curReport) {
                        clock = VehicleCardClock(nowElapsed, nowEngineSec)
                    }
                }
                val wakeMs =
                    nextVehicleStateWakeMs(
                        selection = selection,
                        line = line,
                        source = source,
                        answer = answer,
                        elapsedMs = nowElapsed,
                        nowSec = nowEngineSec,
                    ) ?: break
                delay(wakeMs)
            }
        }
    }

    val appContext = LocalContext.current.applicationContext
    LaunchedEffect(owner, target?.key, client, attempt, preview, localOnly) {
        if (target == null || preview || target.cancelled) return@LaunchedEffect
        val trips = KanteBoardDataSource(client, localOnly)
        val request = TripRequest.newBuilder().setId(target.key.tripId).setDate(target.key.serviceDate).build()
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            runExplorerTripPolling(
                online = networkAvailability(appContext),
                initialAgeMs = { answer?.let { EngineClock.elapsedMs() - it.received } },
                initiallyFailed = { failed },
                fetch = { if (answer == null) trips.getTrip(request) else trips.liveTrip(request) },
                onAnswer = { fresh ->
                    if (fresh.key == target.key) {
                        answer = TimedTrip(fresh, vehicleReceipt(fresh.position.t))
                        failed = false
                    } else {
                        failed = true
                    }
                },
                onFailed = { failed = true },
                isEnded = { fresh ->
                    fresh.key == target.key &&
                        fresh.hasPosition() &&
                        fresh.position.state == PositionState.POSITION_STATE_ENDED
                },
            )
        }
    }

    val peers =
        remember(line, source, effectiveClock.elapsedMs) {
            line?.let { lineReport(it, source, effectiveClock.elapsedMs) }
        }
    val report =
        remember(target, answer, failed, source, effectiveClock) {
            target?.let { vehicleReport(it, source, answer, failed, effectiveClock.elapsedMs, effectiveClock.nowSec) }
        }
    val overlay =
        remember(peers, report, target?.key, following, session) {
            VehicleOverlay(
                line = peers,
                focus = report?.position,
                key = target?.key,
                following = following,
                still = report?.still.orEmpty(),
                session = session,
            )
        }
    SideEffect {
        if (effectiveClock.elapsedMs > clockFloor.value.elapsedMs || effectiveClock.nowSec > clockFloor.value.nowSec) {
            clockFloor.value = effectiveVehicleCardClock(clockFloor.value, effectiveClock)
        }
        val safeOverlay =
            sanitizeVehicleOverlay(
                overlay = overlay,
                elapsedMs = maxOf(effectiveClock.elapsedMs, EngineClock.elapsedMs()),
            )
        // Deduplicate overlay publishes across camera pans and unrelated recompositions.
        if (state.overlay != safeOverlay) {
            state.publish(safeOverlay)
        }
    }

    val currentCenter by rememberUpdatedState(center)
    val currentSource by rememberUpdatedState(source)
    val currentLine by rememberUpdatedState(line)
    val currentOnTrip by rememberUpdatedState(onTrip)
    val currentOnBoard by rememberUpdatedState(onBoard)

    val borderColor = if (palette.isDark) palette.tonal2 else palette.line
    val outerScheme = MaterialTheme.colorScheme
    val cardScheme =
        remember(glass, glassLight, outerScheme) {
            if (glass) {
                outerScheme.copy(
                    surface = if (glassLight) VEHICLE_LIGHT_GLASS_SURFACE else LiquidGlassTokens.CardSolid,
                )
            } else {
                outerScheme
            }
        }

    MaterialTheme(
        colorScheme = cardScheme,
        typography = MaterialTheme.typography,
        shapes = MaterialTheme.shapes,
    ) {
        Surface(
            modifier =
                modifier
                    .testTag("vehicle-card")
                    .then(if (glass) Modifier.liquidGlassSurface(GlassKind.CARD, 22.dp) else Modifier),
            shape = RoundedCornerShape(22.dp),
            color = if (glass) Color.Transparent else palette.surface,
            contentColor = palette.ink,
            tonalElevation = 0.dp,
            shadowElevation = if (glass) 0.dp else if (palette.isDark) 10.dp else 6.dp,
            border = if (glass) null else BorderStroke(1.dp, borderColor),
        ) {
            BoxWithConstraints {
                val cardMaxWidth = maxWidth
                val largeFont = LocalDensity.current.fontScale >= 1.15f
                val limit =
                    when {
                        maxHeight < 400.dp -> maxHeight * 0.52f
                        largeFont -> 348.dp
                        else -> 308.dp
                    }
                Column(
                    modifier = Modifier.fillMaxWidth().heightIn(max = limit).verticalScroll(rememberScrollState()),
                ) {
                    if (target != null && report != null) {
                        val onShowLineAction =
                            remember(state, target, report.position) {
                                {
                                    if (currentLine != null) {
                                        state.back()
                                    } else {
                                        val v = report.position?.vehicle
                                        val list = currentSource?.vehicles.orEmpty()
                                        val all = if (v == null || list.any { it.key == target.key }) list else list + v
                                        // After following at street zoom, also ask for the rest of the town.
                                        val area =
                                            lineSearchBox(
                                                v?.location
                                                    ?: target.station?.pos?.takeIf { it.usable() }
                                                    ?: currentCenter,
                                            )
                                        state.explore(
                                            target.line,
                                            all,
                                            area,
                                            currentSource?.time ?: report.position?.time,
                                        )
                                    }
                                    Unit
                                }
                            }
                        val onOpenTripAction =
                            remember(state, target.key) {
                                {
                                    state.close()
                                    currentOnTrip(target.key.tripId, target.key.serviceDate)
                                }
                            }
                        val onOpenBoardAction =
                            remember(state) {
                                { stationPlace: Place ->
                                    state.close()
                                    currentOnBoard(stationPlace)
                                }
                            }
                        val onFollowAction = remember(state) { { state.beginFollowing() } }
                        val onBackOrCloseAction =
                            remember(state) {
                                {
                                    state.back()
                                    Unit
                                }
                            }
                        val onRetryAction =
                            remember(target.key) {
                                {
                                    attempt++
                                    Unit
                                }
                            }

                        FocusedVehicleSection(
                            target = target,
                            report = report,
                            following = following,
                            failed = failed,
                            cardMaxWidth = cardMaxWidth,
                            palette = palette,
                            onFollow = onFollowAction,
                            onClose = onBackOrCloseAction,
                            onOpenBoard = onOpenBoardAction,
                            onShowLine = onShowLineAction,
                            onOpenTrip = onOpenTripAction,
                            onRetry = onRetryAction,
                        )
                    } else if (line != null && peers != null) {
                        val picks =
                            remember(peers, center, bounds, userLocation) {
                                vehicleChoices(peers.vehicles, center, bounds, userLocation)
                            }
                        LinePicker(
                            line = line,
                            peers = peers,
                            picks = picks,
                            palette = palette,
                            follow = { state.follow(it, peers.time) },
                            close = state::close,
                        )
                    }
                }
            }
        }
    }
}

/**
 * Whether [status] indicates the card still has a usable live or scheduled vehicle state even when the secondary
 * `getTrip` details request failed.
 */
internal fun isHealthyVehicleTrackingStatus(status: VehicleStatus): Boolean =
    status == VehicleStatus.OBSERVED ||
        status == VehicleStatus.PREDICTED ||
        status == VehicleStatus.APPROXIMATE ||
        status == VehicleStatus.TIMETABLE ||
        status == VehicleStatus.BEFORE ||
        status == VehicleStatus.ENDED

/**
 * Localized message key for [VehicleRetryBanner]. Distinguishes a failed `getTrip` details lookup from live fleet
 * tracking so the banner neither contradicts healthy live tracking nor duplicates the header's `"Live updates
 * unavailable"` status.
 */
internal fun vehicleRetryBannerMessageKey(): String = "Trip could not be loaded."

internal fun shouldStackRetryBanner(
    cardWidthDp: Float,
    fontScale: Float,
    retryLabelLength: Int,
): Boolean {
    val scale = fontScale.coerceAtLeast(1f)
    val retryWidthDp = maxOf(48f, retryLabelLength.coerceAtLeast(1) * 8.2f * scale + 20f)
    val availableForMessageDp = cardWidthDp - 24f - 14f - 23f - retryWidthDp
    return availableForMessageDp < 150f * scale
}

/**
 * Determines whether [FocusHeader] should stack its primary action pill (`Follow` / `End`) onto a dedicated row below
 * the identity row so the headsign and live status keep comfortable reading width across narrow screens, 1.3x+ font
 * scales, large badges (`IC 61`), and long localized labels (such as German `"Mitverfolgen"`).
 */
internal fun shouldStackFocusHeaderActions(
    cardWidthDp: Float,
    fontScale: Float,
    following: Boolean,
    badgeLabelLength: Int,
    actionLabelLength: Int,
): Boolean {
    val scale = fontScale.coerceAtLeast(1f)
    val horizontalPaddingDp = if (following) 24f else 18f
    val badgeWidthDp = (38f + badgeLabelLength.coerceAtLeast(1) * 8.5f * scale).coerceIn(48f, 96f)
    val textColumnPaddingDp = 20f
    val actionWidthDp = maxOf(48f, actionLabelLength.coerceAtLeast(1) * 8.4f * scale + 28f)
    val closeWidthDp = if (following) 0f else 48f
    val remainingForHeadsignDp =
        cardWidthDp - horizontalPaddingDp - badgeWidthDp - textColumnPaddingDp - actionWidthDp - closeWidthDp
    val minHeadsignDp = 120f * scale
    return remainingForHeadsignDp < minHeadsignDp
}

/**
 * Isolated from [VehicleExplorerCard]'s map camera parameters (`center`, `bounds`, `userLocation`) so 60 fps camera
 * tracking while following a vehicle never recomposes the card's UI tree.
 */
@Composable
private fun FocusedVehicleSection(
    target: VehicleSelection,
    report: VehicleReport,
    following: Boolean,
    failed: Boolean,
    cardMaxWidth: Dp,
    palette: BoardPalette,
    onFollow: () -> Unit,
    onClose: () -> Unit,
    onOpenBoard: (Place) -> Unit,
    onShowLine: () -> Unit,
    onOpenTrip: () -> Unit,
    onRetry: () -> Unit,
) {
    FocusHeader(
        target = target,
        report = report,
        following = following,
        cardMaxWidth = cardMaxWidth,
        palette = palette,
        onFollow = onFollow,
        onClose = onClose,
    )
    val stop = report.stop ?: report.board
    if (stop != null) {
        FocusStop(
            stop = stop,
            status = report.status,
            palette = palette,
            onClick = {
                if (stop.station != null) {
                    onOpenBoard(stop.station)
                }
            },
        )
    }
    if (failed && report.status != VehicleStatus.CANCELLED) {
        VehicleRetryBanner(
            status = report.status,
            cardMaxWidth = cardMaxWidth,
            palette = palette,
            onRetry = onRetry,
        )
    }
    HorizontalDivider(
        modifier = Modifier.padding(top = 4.dp),
        color = palette.hair,
    )
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        VehicleFooterButton(
            label = tr("Show line"),
            icon = Icons.Rounded.Route,
            palette = palette,
            onClick = onShowLine,
            modifier = Modifier.weight(1f).testTag("vehicle-line"),
        )
        VehicleFooterButton(
            label = tr("Trip details"),
            icon = BoardIcons.Info,
            palette = palette,
            onClick = onOpenTrip,
            modifier = Modifier.weight(1f).testTag("vehicle-trip"),
        )
    }
}

@Composable
private fun VehicleRetryBanner(
    status: VehicleStatus,
    cardMaxWidth: Dp,
    palette: BoardPalette,
    onRetry: () -> Unit,
) {
    val trackingHealthy = isHealthyVehicleTrackingStatus(status)
    val containerColor = if (trackingHealthy) palette.tonal else palette.warnContainer
    val messageColor = if (trackingHealthy) palette.ink2 else palette.warnTextOnTint
    val actionColor = if (trackingHealthy) palette.accentInk else palette.warnTextOnTint
    val icon = if (trackingHealthy) BoardIcons.Info else BoardIcons.Alert
    val iconTint = if (trackingHealthy) palette.accentInk else palette.warnTextOnTint
    val message = tr(vehicleRetryBannerMessageKey())
    val retryLabel = tr("Retry")
    val stackAction =
        shouldStackRetryBanner(
            cardWidthDp = cardMaxWidth.value,
            fontScale = LocalDensity.current.fontScale,
            retryLabelLength = retryLabel.length,
        )

    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 3.dp).testTag("vehicle-retry-banner"),
        shape = RoundedCornerShape(12.dp),
        color = containerColor,
        contentColor = messageColor,
    ) {
        if (stackAction) {
            Column(
                modifier = Modifier.fillMaxWidth().padding(start = 10.dp, end = 4.dp, top = 8.dp, bottom = 2.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(end = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = iconTint,
                        modifier = Modifier.size(15.dp),
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = message,
                        fontSize = 12.5.sp,
                        lineHeight = 16.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                }
                Box(
                    modifier =
                        Modifier.align(Alignment.End)
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .clickable(role = Role.Button, onClick = onRetry)
                            .padding(horizontal = 10.dp, vertical = 6.dp)
                            .testTag("vehicle-retry"),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = retryLabel,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = actionColor,
                        textDecoration = TextDecoration.Underline,
                        maxLines = 1,
                    )
                }
            }
        } else {
            Row(
                modifier = Modifier.padding(start = 10.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = iconTint,
                    modifier = Modifier.size(15.dp),
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text(
                    text = message,
                    fontSize = 12.5.sp,
                    lineHeight = 16.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(vertical = 6.dp),
                )
                Box(
                    modifier =
                        Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .clickable(role = Role.Button, onClick = onRetry)
                            .padding(horizontal = 10.dp, vertical = 6.dp)
                            .testTag("vehicle-retry"),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = retryLabel,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = actionColor,
                        textDecoration = TextDecoration.Underline,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@Composable
private fun VehicleFooterButton(
    label: String,
    icon: ImageVector,
    palette: BoardPalette,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        onClick = onClick,
        modifier = modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
        shape = RoundedCornerShape(14.dp),
        color = palette.tonal,
        contentColor = palette.ink,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = palette.accentInk,
                modifier = Modifier.size(16.dp),
            )
            Text(
                text = label,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun VehicleHeaderPill(
    label: String,
    primary: Boolean,
    palette: BoardPalette,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    fillWidth: Boolean = false,
) {
    val bg = if (primary) palette.navy else palette.tonal
    val fg = if (primary) Color.White else palette.ink
    val outerShape = RoundedCornerShape(if (fillWidth) 16.dp else 24.dp)
    val innerShape = RoundedCornerShape(if (fillWidth) 14.dp else 18.dp)
    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                .clip(outerShape)
                .clickable(role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier =
                Modifier.then(if (fillWidth) Modifier.fillMaxWidth() else Modifier)
                    .heightIn(min = if (fillWidth) 38.dp else 36.dp)
                    .background(bg, innerShape)
                    .padding(horizontal = 14.dp, vertical = 7.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = label,
                color = fg,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun CloseButton(
    onClose: () -> Unit,
    palette: BoardPalette,
) {
    BoardRoundButton(
        onClick = onClose,
        contentDescription = tr("Close"),
        containerColor = palette.tonal,
        contentColor = palette.ink,
        modifier = Modifier.testTag("vehicle-close"),
    ) {
        Icon(
            imageVector = BoardIcons.Close,
            contentDescription = null,
            modifier = Modifier.size(18.dp),
        )
    }
}

@Composable
private fun FocusHeaderIdentity(
    headsign: String,
    notes: String,
    isLiveStatus: Boolean,
    isAlertStatus: Boolean,
    isWarnStatus: Boolean,
    statusColor: Color,
    palette: BoardPalette,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            text = headsign,
            modifier = Modifier.testTag("vehicle-headsign").semantics { heading() },
            fontSize = 16.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Bold,
            color = palette.ink,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            when {
                isLiveStatus -> LiveDot(live = true)
                isAlertStatus || isWarnStatus ->
                    Icon(
                        imageVector = BoardIcons.Alert,
                        contentDescription = null,
                        tint = statusColor,
                        modifier = Modifier.size(13.dp),
                    )
                else ->
                    Icon(
                        imageVector = BoardIcons.Clock,
                        contentDescription = null,
                        tint = palette.ink3,
                        modifier = Modifier.size(13.dp),
                    )
            }
            Text(
                text = notes,
                fontSize = 12.5.sp,
                lineHeight = 16.sp,
                fontWeight = if (isAlertStatus) FontWeight.SemiBold else FontWeight.Normal,
                color = statusColor,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
        }
    }
}

@Composable
private fun FocusHeader(
    target: VehicleSelection,
    report: VehicleReport,
    following: Boolean,
    cardMaxWidth: Dp,
    palette: BoardPalette,
    onFollow: () -> Unit,
    onClose: () -> Unit,
) {
    val status =
        tr(
            when (report.status) {
                VehicleStatus.SEARCHING -> "Looking for it…"
                VehicleStatus.UNAVAILABLE -> "Live updates unavailable"
                VehicleStatus.MISSING -> "No position for it in the live data"
                VehicleStatus.CANCELLED -> "Cancelled today"
                VehicleStatus.BEFORE -> "Not on its way yet"
                VehicleStatus.ENDED -> "This trip has ended"
                VehicleStatus.PAUSED -> "Live updates paused"
                VehicleStatus.TIMETABLE -> "Timetable only"
                VehicleStatus.OBSERVED -> "Last stop observed"
                VehicleStatus.PREDICTED -> "Estimated position"
                VehicleStatus.APPROXIMATE -> "Approximate position"
            },
        )
    val notes =
        listOfNotNull(
                status,
                if (report.uncertain) tr("Times may vary") else null,
                if (report.congestion) tr("Congestion") else null,
            )
            .joinToString(" · ")

    val isLiveStatus =
        report.status == VehicleStatus.OBSERVED ||
            report.status == VehicleStatus.PREDICTED ||
            report.status == VehicleStatus.APPROXIMATE
    val isWarnStatus =
        report.status == VehicleStatus.PAUSED ||
            report.status == VehicleStatus.UNAVAILABLE ||
            report.status == VehicleStatus.MISSING
    val isAlertStatus = report.status == VehicleStatus.CANCELLED

    val statusColor =
        when {
            isAlertStatus -> palette.alert
            isWarnStatus -> palette.warnTextOnTint
            else -> palette.ink2
        }

    val badgeText = lineLabel(target.line)
    val headsign = target.headsign.ifBlank { badgeText }
    val actionLabel = tr(if (following) "End" else "Follow")
    val stackActions =
        shouldStackFocusHeaderActions(
            cardWidthDp = cardMaxWidth.value,
            fontScale = LocalDensity.current.fontScale,
            following = following,
            badgeLabelLength = badgeText.length,
            actionLabelLength = actionLabel.length,
        )

    if (stackActions) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 2.dp),
        ) {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .padding(
                            start = 14.dp,
                            end = if (following) 14.dp else 4.dp,
                        ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                LineBadge(
                    line = target.line,
                    headsign = target.headsign,
                    large = true,
                    showModeIcon = true,
                    modifier = Modifier.widthIn(max = 96.dp),
                )
                FocusHeaderIdentity(
                    headsign = headsign,
                    notes = notes,
                    isLiveStatus = isLiveStatus,
                    isAlertStatus = isAlertStatus,
                    isWarnStatus = isWarnStatus,
                    statusColor = statusColor,
                    palette = palette,
                    modifier = Modifier.weight(1f).padding(start = 10.dp, end = if (following) 0.dp else 4.dp),
                )
                if (!following) {
                    CloseButton(onClose = onClose, palette = palette)
                }
            }
            VehicleHeaderPill(
                label = actionLabel,
                primary = !following,
                fillWidth = true,
                palette = palette,
                onClick = if (following) onClose else onFollow,
                modifier =
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 12.dp)
                        .testTag(if (following) "vehicle-end" else "vehicle-follow"),
            )
        }
    } else {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .padding(
                        start = 14.dp,
                        end = if (following) 10.dp else 4.dp,
                        top = 8.dp,
                        bottom = 4.dp,
                    ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            LineBadge(
                line = target.line,
                headsign = target.headsign,
                large = true,
                showModeIcon = true,
                modifier = Modifier.widthIn(max = 96.dp),
            )
            FocusHeaderIdentity(
                headsign = headsign,
                notes = notes,
                isLiveStatus = isLiveStatus,
                isAlertStatus = isAlertStatus,
                isWarnStatus = isWarnStatus,
                statusColor = statusColor,
                palette = palette,
                modifier = Modifier.weight(1f).padding(horizontal = 10.dp),
            )
            if (following) {
                VehicleHeaderPill(
                    label = actionLabel,
                    primary = false,
                    palette = palette,
                    onClick = onClose,
                    modifier = Modifier.testTag("vehicle-end"),
                )
            } else {
                VehicleHeaderPill(
                    label = actionLabel,
                    primary = true,
                    palette = palette,
                    onClick = onFollow,
                    modifier = Modifier.testTag("vehicle-follow"),
                )
                CloseButton(onClose = onClose, palette = palette)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FocusStop(
    stop: VehicleStop,
    status: VehicleStatus,
    palette: BoardPalette,
    onClick: () -> Unit,
) {
    val open = stop.station != null
    val largeFont = LocalDensity.current.fontScale >= 1.15f
    val label =
        when {
            status == VehicleStatus.ENDED -> tr("Last stop")
            status == VehicleStatus.BEFORE -> tr("First stop")
            stop.departure -> tr("Departure")
            else -> tr("Next stop")
        }
    val metaCaption =
        if (stop.platform.isBlank()) {
            label
        } else {
            "$label · ${tr("Platform")} ${stop.platform}"
        }

    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
        shape = RoundedCornerShape(14.dp),
        color = palette.card,
        border = BorderStroke(1.dp, palette.line),
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .testTag("vehicle-board")
                    .clickable(
                        enabled = open,
                        role = Role.Button,
                        onClickLabel = tr("Departures"),
                        onClick = onClick,
                    )
                    .defaultMinSize(minHeight = 52.dp)
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (open) {
                Box(
                    modifier = Modifier.size(32.dp).clip(CircleShape).background(palette.tonal),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.DepartureBoard,
                        contentDescription = null,
                        modifier = Modifier.size(17.dp),
                        tint = palette.accentInk,
                    )
                }
            }
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(1.dp),
            ) {
                Text(
                    text = metaCaption,
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    color = palette.ink2,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = stop.name,
                    fontSize = 14.5.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = if (open) palette.accentInk else palette.ink,
                    maxLines = if (largeFont) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (stop.time != null && status != VehicleStatus.CANCELLED) {
                val timeSec = stop.time.toUInt().toLong()
                val delay = stop.aimed?.let { shownMinutes(it, stop.time) }
                Column(horizontalAlignment = Alignment.End) {
                    val clockText = formatSwissTime(timeSec)
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.End),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = clockText,
                            color = if (delay != null && delay > 0) palette.alert else palette.ink,
                            fontSize = 14.5.sp,
                            lineHeight = 18.sp,
                            fontWeight = FontWeight.Bold,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                            maxLines = 1,
                        )
                        if (delay != null && delay > 0) {
                            Text(
                                text = "+$delay",
                                color = palette.alert,
                                fontSize = 13.sp,
                                lineHeight = 16.sp,
                                fontWeight = FontWeight.Bold,
                                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                                maxLines = 1,
                            )
                        }
                    }
                    if (status != VehicleStatus.PAUSED) {
                        VehicleStopEtaText(
                            stopTimeSec = timeSec,
                            palette = palette,
                        )
                    }
                }
            }
            if (open) {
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

/**
 * Isolated leaf composable for the stop ETA minute label (`"Now"` / `"3 min"`). Sleeps directly until the next minute
 * boundary so minute rollovers recompose ONLY this leaf text, never the enclosing [VehicleExplorerCard].
 */
@Composable
private fun VehicleStopEtaText(
    stopTimeSec: Long,
    palette: BoardPalette,
) {
    val owner = LocalLifecycleOwner.current
    val preview = LocalInspectionMode.current
    var etaMinutes by
        remember(stopTimeSec) {
            mutableStateOf(computeStopEtaMinutes(stopTimeSec, EngineClock.engineNow().toLong()))
        }
    LaunchedEffect(owner, stopTimeSec, preview) {
        if (preview) return@LaunchedEffect
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                val nowSec = EngineClock.engineNow().toLong()
                etaMinutes = computeStopEtaMinutes(stopTimeSec, nowSec)
                val wakeMs = nextStopEtaWakeMs(stopTimeSec, nowSec) ?: break
                delay(wakeMs)
            }
        }
    }
    val mins = etaMinutes ?: return
    val isNow = mins == 0L
    Text(
        text = if (isNow) tr("Now") else "$mins ${tr("min")}",
        fontSize = 12.sp,
        lineHeight = 15.sp,
        fontWeight = if (isNow) FontWeight.SemiBold else FontWeight.Normal,
        color = if (isNow) palette.live else palette.ink2,
        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
        maxLines = 1,
    )
}

@Composable
private fun LinePicker(
    line: LineSelection,
    peers: TimedFleet,
    picks: VehicleChoices,
    palette: BoardPalette,
    follow: (Vehicle) -> Unit,
    close: () -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp, top = 6.dp, bottom = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        LineBadge(
            line = line.line,
            headsign = peers.vehicles.firstOrNull()?.headsign.orEmpty(),
            large = true,
            showModeIcon = true,
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = line.line.operator.ifBlank { lineLabel(line.line) },
                modifier = Modifier.semantics { heading() },
                fontSize = 16.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Bold,
                color = palette.ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text =
                    if (peers.vehicles.isEmpty()) {
                        tr("None on the way nearby right now")
                    } else {
                        tr("{1} on the way nearby").replace("{1}", peers.vehicles.size.toString())
                    },
                fontSize = 12.5.sp,
                lineHeight = 16.sp,
                color = palette.ink2,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        CloseButton(onClose = close, palette = palette)
    }

    if (picks.recommended != null) {
        key(picks.recommended.key) {
            Surface(
                onClick = { follow(picks.recommended) },
                modifier =
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 4.dp)
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("vehicle-nearest"),
                shape = RoundedCornerShape(16.dp),
                color = palette.navy,
                contentColor = Color.White,
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                ) {
                    Icon(
                        imageVector = BoardIcons.Follow,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(
                        text =
                            tr(
                                when {
                                    picks.approaching -> "Follow the nearest coming your way"
                                    picks.byLocation -> "Follow the nearest"
                                    else -> "Follow the nearest to the map centre"
                                },
                            ),
                        fontSize = 13.5.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }

    if (picks.nearest.isNotEmpty()) {
        Surface(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
            shape = RoundedCornerShape(14.dp),
            color = palette.card,
            border = BorderStroke(1.dp, palette.line),
        ) {
            Column(modifier = Modifier.fillMaxWidth()) {
                for ((i, choice) in picks.nearest.withIndex()) {
                    key(choice.vehicle.key) {
                        if (i > 0) {
                            HorizontalDivider(
                                modifier = Modifier.padding(start = 14.dp),
                                color = palette.hair,
                            )
                        }
                        val v = choice.vehicle
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .testTag("vehicle-peer-$i")
                                    .clickable(role = Role.Button, onClickLabel = tr("Follow")) { follow(v) }
                                    .defaultMinSize(minHeight = 50.dp)
                                    .padding(horizontal = 14.dp, vertical = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(
                                modifier = Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                Text(
                                    text = v.headsign.ifBlank { lineLabel(v.line) },
                                    fontSize = 14.5.sp,
                                    lineHeight = 19.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = palette.ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                if (v.nextStop.isNotBlank()) {
                                    Text(
                                        text = "${tr("Next stop")} · ${v.nextStop}",
                                        fontSize = 12.sp,
                                        lineHeight = 15.sp,
                                        color = palette.ink2,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                            BoardTag(
                                text = distanceLabel(choice.distance.roundToInt()),
                                style = BoardTagStyle.NEUTRAL,
                            )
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
        }
    }
    Spacer(modifier = Modifier.size(6.dp))
}
