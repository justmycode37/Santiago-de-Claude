package app.omniroute.santiago.board

import app.omniroute.santiago.journeys.shownMinutes
import app.omniroute.santiago.kante.StationIdentity
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Basis
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.OccupancyLevel
import kante.v1.OnboardRef
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.QuayAccess
import kante.v1.QuayNoun
import kante.v1.StopCall
import kante.v1.Trip
import kotlin.math.abs
import kotlin.math.roundToInt

internal val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")
private val SWISS_HM_FORMATTER: DateTimeFormatter =
    DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(SWISS_ZONE)

private val LEADING_ZEROS = Regex("^0+(?=\\d)")
private val HAS_ALNUM = Regex("[A-Za-z0-9]")
private val RAIL_CATEGORY_RE = Regex("^(IC|ICE|ICN|IR|IRE|EC|EN|EXT|NJ|RE|R|RB|S|SN|PE|TGV|RJ|RJX|GEX|BEX|VAE|TER)$")
private val S_PREFIX_RE = Regex("^(S|SN)$")
private val RAIL_SPACE_PREFIX_RE = Regex("^(R|RE|IR|IC|EC|ICE)$")
private val UNPREFIXED_ROAD_RE = Regex("^(B|T|BUS|TRAM)$")

internal fun uint32ToLong(value: Int): Long = value.toUInt().toLong()

internal fun formatSwissTime(epochSec: Long): String = SWISS_HM_FORMATTER.format(Instant.ofEpochSecond(epochSec))

internal fun formatSwissTimeMs(epochMs: Long): String = SWISS_HM_FORMATTER.format(Instant.ofEpochMilli(epochMs))

internal sealed interface CountdownDisplay {
    data object Now : CountdownDisplay

    data class Minutes(val minutes: Int) : CountdownDisplay

    data class HoursMinutes(val hours: Int, val minutes: Int) : CountdownDisplay

    data object Passed : CountdownDisplay
}

/**
 * Formats relative time until a departure or arrival. Values within [-30s, +59s] show as [CountdownDisplay.Now]; values
 * earlier than -30s are [CountdownDisplay.Passed].
 */
internal fun computeCountdown(targetSec: Long, nowSec: Long): CountdownDisplay {
    val diff = targetSec - nowSec
    if (diff < -30L) return CountdownDisplay.Passed
    if (diff < 60L) return CountdownDisplay.Now
    val totalMinutes = (diff / 60L).toInt()
    return if (totalMinutes < 60) {
        CountdownDisplay.Minutes(totalMinutes)
    } else {
        CountdownDisplay.HoursMinutes(totalMinutes / 60, totalMinutes % 60)
    }
}

internal fun liveDelayMinutes(aimedSec: Long?, expectedSec: Long?, live: Boolean): Int =
    if (live && aimedSec != null && expectedSec != null) shownMinutes(aimedSec, expectedSec) else 0

internal fun platformKey(raw: String?): String = StationIdentity.key(raw)

internal fun isPlatformChanged(currentLabel: String?, plannedLabel: String?): Boolean =
    StationIdentity.changed(plannedLabel, currentLabel)

internal fun uicOf(stationId: String?, sloid: String? = null, id: String? = null): String? =
    StationIdentity.uic(stationId, sloid, id)

/**
 * Formats a line badge label matching Swiss conventions (`engine-departures.ts` & `journey-steps.ts`). Examples: `S7`
 * -> `"S7"`, `IC` + `61` -> `"IC 61"`, bus `"000063"` -> `"63"`, rail without line number -> `"IC 1345"` (using
 * [fallbackNumber]).
 */
internal fun formatLineLabel(line: Line?, fallbackNumber: String? = null): String {
    if (line == null) return fallbackNumber?.trim().orEmpty()
    val category = line.category.trim().uppercase(Locale.ROOT)
    val rawName = line.name.trim()
    val isRoad = line.mode == Mode.MODE_BUS || line.mode == Mode.MODE_TRAM || line.mode == Mode.MODE_ON_DEMAND

    val stripped =
        if (!isRoad && category.isNotEmpty() && rawName.startsWith(category, ignoreCase = true)) {
            rawName.drop(category.length).trim()
        } else {
            rawName
        }
    val candidate = stripped.ifEmpty { if (isRoad) "" else fallbackNumber?.trim().orEmpty() }
    val number =
        if (HAS_ALNUM.containsMatchIn(candidate)) {
            candidate.replace(LEADING_ZEROS, "")
        } else {
            ""
        }

    if (number.isEmpty()) return category.ifEmpty { rawName }
    if (S_PREFIX_RE.matches(category)) return "$category$number"
    if (RAIL_SPACE_PREFIX_RE.matches(category)) return "$category $number"
    if (UNPREFIXED_ROAD_RE.matches(category) || isRoad) return number
    return if (category.isNotEmpty()) "$category $number" else number
}

internal fun isRailLine(line: Line?): Boolean {
    if (line == null) return false
    if (line.mode == Mode.MODE_RAIL || line.mode == Mode.MODE_RACK) return true
    return line.mode == Mode.MODE_UNSPECIFIED && RAIL_CATEGORY_RE.matches(line.category.trim().uppercase(Locale.ROOT))
}

internal fun quayNounKey(noun: QuayNoun, mode: Mode? = null): String =
    when (noun) {
        QuayNoun.QUAY_NOUN_TRACK -> "Platform"
        QuayNoun.QUAY_NOUN_PIER -> "Pier"
        QuayNoun.QUAY_NOUN_BAY -> "Bay"
        QuayNoun.QUAY_NOUN_STOP -> "Stop"
        QuayNoun.QUAY_NOUN_EDGE ->
            when (mode) {
                Mode.MODE_RAIL,
                Mode.MODE_RACK,
                Mode.MODE_METRO -> "Platform"
                Mode.MODE_BOAT -> "Pier"
                else -> "Bay"
            }
        else ->
            when (mode) {
                Mode.MODE_RAIL,
                Mode.MODE_RACK,
                Mode.MODE_METRO -> "Platform"
                Mode.MODE_BOAT -> "Pier"
                Mode.MODE_BUS,
                Mode.MODE_TRAM -> "Bay"
                else -> "Platform"
            }
    }

internal fun formatLevel(level: Float): String {
    if (abs(level) < 0.05f) return "street level"
    val rounded = level.roundToInt()
    val isInt = abs(level - rounded) < 0.05f
    val num = if (isInt) rounded.toString() else String.format(Locale.ROOT, "%.1f", level)
    return if (level > 0f) "+$num" else num
}

internal fun quayAccessKey(access: QuayAccess): String? =
    when (access) {
        QuayAccess.QUAY_ACCESS_AUTONOMOUS -> "Step-free boarding"
        QuayAccess.QUAY_ACCESS_ASSISTED -> "Boarding with staff help"
        QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE -> "Boarding help must be booked ahead"
        QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE -> "Not wheelchair accessible"
        else -> null
    }

internal fun occupancyLevelInt(level: OccupancyLevel): Int? =
    when (level) {
        OccupancyLevel.OCCUPANCY_LEVEL_LOW -> 1
        OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM -> 2
        OccupancyLevel.OCCUPANCY_LEVEL_HIGH -> 3
        else -> null
    }

internal fun occupancyWordKey(level: OccupancyLevel): String? =
    when (level) {
        OccupancyLevel.OCCUPANCY_LEVEL_LOW -> "low"
        OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM -> "moderate"
        OccupancyLevel.OCCUPANCY_LEVEL_HIGH -> "high"
        else -> null
    }

internal fun callExpectedArrSec(call: StopCall): Long? =
    when {
        call.hasArr() -> uint32ToLong(call.arr)
        call.hasDep() -> uint32ToLong(call.dep)
        else -> null
    }

internal fun callExpectedDepSec(call: StopCall): Long? =
    when {
        call.hasDep() -> uint32ToLong(call.dep)
        call.hasArr() -> uint32ToLong(call.arr)
        else -> null
    }

/** Vehicle position advanced to [nowSec] (port of `apps/web/src/live.ts` `advance()`). */
internal data class AdvancedPosition(
    val state: PositionState,
    val seq: Int,
    val nextSeq: Int?,
    val frac: Float,
    val basis: Basis,
    val depSec: Long?,
    val arrSec: Long?,
    val stepped: Boolean = false,
)

internal fun advancePosition(
    pos: Position?,
    calls: List<StopCall>,
    nowSec: Long,
): AdvancedPosition? {
    if (pos == null || pos.state == PositionState.POSITION_STATE_UNSPECIFIED) return null
    val bySeq = calls.associateBy { it.seq }
    fun nextUnskipped(afterSeq: Int): StopCall? =
        calls.asSequence().filter { it.seq > afterSeq && !it.skipped }.minByOrNull { it.seq }

    return when (pos.state) {
        PositionState.POSITION_STATE_BETWEEN -> {
            val nextSeq = if (pos.hasNextSeq()) pos.nextSeq else nextUnskipped(pos.seq)?.seq
            val dep = if (pos.hasDep()) uint32ToLong(pos.dep) else bySeq[pos.seq]?.let(::callExpectedDepSec)
            val arr = if (pos.hasArr()) uint32ToLong(pos.arr) else nextSeq?.let { bySeq[it] }?.let(::callExpectedArrSec)
            val span = if (dep != null && arr != null && arr > dep) (arr - dep).toFloat() else null
            val t0 = if (pos.t != 0) uint32ToLong(pos.t) else nowSec
            val deltaFrac = if (span != null) (nowSec - t0).toFloat() / span else 0f
            AdvancedPosition(
                state = PositionState.POSITION_STATE_BETWEEN,
                seq = pos.seq,
                nextSeq = nextSeq,
                frac = (pos.frac + deltaFrac).coerceIn(0f, 1f),
                basis = pos.basis,
                depSec = dep,
                arrSec = arr,
            )
        }
        PositionState.POSITION_STATE_AT -> {
            val leave = if (pos.hasDep()) uint32ToLong(pos.dep) else bySeq[pos.seq]?.let(::callExpectedDepSec)
            val next = nextUnskipped(pos.seq)
            val arr = next?.let(::callExpectedArrSec)
            val span = if (leave != null && arr != null && arr > leave) (arr - leave).toFloat() else null
            if (next != null && leave != null && span != null && nowSec > leave) {
                AdvancedPosition(
                    state = PositionState.POSITION_STATE_BETWEEN,
                    seq = pos.seq,
                    nextSeq = next.seq,
                    frac = ((nowSec - leave).toFloat() / span).coerceIn(0f, 1f),
                    basis = pos.basis,
                    depSec = leave,
                    arrSec = arr,
                    stepped = true,
                )
            } else {
                AdvancedPosition(
                    state = PositionState.POSITION_STATE_AT,
                    seq = pos.seq,
                    nextSeq = next?.seq,
                    frac = 0f,
                    basis = pos.basis,
                    depSec = leave,
                    arrSec = if (pos.hasArr()) uint32ToLong(pos.arr) else bySeq[pos.seq]?.let(::callExpectedArrSec),
                )
            }
        }
        else ->
            AdvancedPosition(
                state = pos.state,
                seq = pos.seq,
                nextSeq = if (pos.hasNextSeq()) pos.nextSeq else null,
                frac = pos.frac.coerceIn(0f, 1f),
                basis = pos.basis,
                depSec = if (pos.hasDep()) uint32ToLong(pos.dep) else null,
                arrSec = if (pos.hasArr()) uint32ToLong(pos.arr) else null,
            )
    }
}

/**
 * Picks the next stop call for an "Already on board" plan from this trip. Prefers live vehicle position (`BETWEEN` ->
 * `nextSeq`, `AT` -> next unskipped stop after `seq`, `BEFORE_START` -> first unskipped stop), falling back to the
 * first upcoming unskipped stop by time.
 */
internal fun onboardNextCall(trip: Trip, advancedPos: AdvancedPosition?, nowSec: Long): StopCall? {
    val activeCalls = trip.callsList.filterNot { it.skipped }
    if (activeCalls.isEmpty()) return null
    val bySeq = activeCalls.associateBy { it.seq }

    when (advancedPos?.state) {
        PositionState.POSITION_STATE_BETWEEN -> {
            advancedPos.nextSeq
                ?.let { bySeq[it] }
                ?.let {
                    return it
                }
            activeCalls
                .firstOrNull { it.seq > advancedPos.seq }
                ?.let {
                    return it
                }
        }
        PositionState.POSITION_STATE_AT -> {
            // If standing at a stop and there is a stop ahead, plan from the next stop once boarding/departing,
            // or from this stop if it hasn't left yet and isn't the final stop.
            val current = bySeq[advancedPos.seq]
            val after = activeCalls.firstOrNull { it.seq > advancedPos.seq }
            if (current != null && after != null) {
                val dep = callExpectedDepSec(current)
                return if (dep != null && nowSec >= dep) after else current
            }
            if (after != null) return after
            if (current != null) return current
        }
        PositionState.POSITION_STATE_BEFORE_START -> {
            return activeCalls.first()
        }
        PositionState.POSITION_STATE_ENDED -> return null
        else -> Unit
    }

    // Fallback by stop times: first unskipped stop not yet reached (preferring stops after origin if departed).
    val firstDep = activeCalls.firstOrNull()?.let(::callExpectedDepSec)
    val searchPool =
        if (firstDep != null && nowSec > firstDep && activeCalls.size > 1) {
            activeCalls.drop(1)
        } else {
            activeCalls
        }
    return searchPool.firstOrNull { call ->
        val t = callExpectedArrSec(call) ?: callExpectedDepSec(call)
        t != null && t >= nowSec
    } ?: activeCalls.lastOrNull()
}

internal fun buildOnboardRef(trip: Trip, advancedPos: AdvancedPosition?, nowSec: Long): OnboardRef {
    val builder = OnboardRef.newBuilder().setTripId(trip.tripId).setServiceDate(trip.serviceDate)
    onboardNextCall(trip, advancedPos, nowSec)?.let { next ->
        builder.setNextSeq(next.seq)
    }
    return builder.build()
}

internal enum class TripStatusKind {
    CANCELLED,
    BEFORE_START,
    AT_STOP,
    BETWEEN_STOPS,
    ENDED,
    UNKNOWN,
}

internal data class TripStatusSummary(
    val kind: TripStatusKind,
    val primaryStopName: String? = null,
    val primaryTimeSec: Long? = null,
    val isLive: Boolean = false,
    val isStaleFeed: Boolean = false,
    val isTimetableOnly: Boolean = false,
    val inaccurate: Boolean = false,
    val congestion: Boolean = false,
)

internal fun computeTripStatusSummary(
    trip: Trip,
    advancedPos: AdvancedPosition?,
    nowSec: Long,
): TripStatusSummary {
    val info: LiveInfo? = if (trip.hasLiveInfo()) trip.liveInfo else null
    val liveState = info?.state?.takeIf { it != LiveState.LIVE_STATE_UNSPECIFIED } ?: trip.live
    val isStale = liveState == LiveState.LIVE_STATE_STALE
    val isTimetable = liveState == LiveState.LIVE_STATE_TIMETABLE || advancedPos?.basis == Basis.BASIS_TIMETABLE
    val isLive = !isStale && (liveState == LiveState.LIVE_STATE_OBSERVED || liveState == LiveState.LIVE_STATE_PREDICTED)
    val inaccurate = info?.inaccurate == true
    val congestion = info?.congestion == true

    if (trip.cancelled) {
        return TripStatusSummary(
            kind = TripStatusKind.CANCELLED,
            isLive = isLive,
            isStaleFeed = isStale,
            isTimetableOnly = isTimetable,
            inaccurate = inaccurate,
            congestion = congestion,
        )
    }

    val calls = trip.callsList
    val bySeq = calls.associateBy { it.seq }
    return when (advancedPos?.state) {
        PositionState.POSITION_STATE_BEFORE_START -> {
            val first = calls.firstOrNull { !it.skipped }
            TripStatusSummary(
                kind = TripStatusKind.BEFORE_START,
                primaryStopName = first?.takeIf { it.hasQuay() }?.quay?.stationName,
                primaryTimeSec = first?.let(::callExpectedDepSec),
                isLive = isLive,
                isStaleFeed = isStale,
                isTimetableOnly = isTimetable,
                inaccurate = inaccurate,
                congestion = congestion,
            )
        }
        PositionState.POSITION_STATE_AT -> {
            val stop = bySeq[advancedPos.seq]
            TripStatusSummary(
                kind = TripStatusKind.AT_STOP,
                primaryStopName = stop?.takeIf { it.hasQuay() }?.quay?.stationName,
                primaryTimeSec = stop?.let(::callExpectedDepSec),
                isLive = isLive,
                isStaleFeed = isStale,
                isTimetableOnly = isTimetable,
                inaccurate = inaccurate,
                congestion = congestion,
            )
        }
        PositionState.POSITION_STATE_BETWEEN -> {
            val next =
                advancedPos.nextSeq?.let { bySeq[it] } ?: calls.firstOrNull { it.seq > advancedPos.seq && !it.skipped }
            TripStatusSummary(
                kind = TripStatusKind.BETWEEN_STOPS,
                primaryStopName = next?.takeIf { it.hasQuay() }?.quay?.stationName,
                primaryTimeSec = next?.let(::callExpectedArrSec),
                isLive = isLive,
                isStaleFeed = isStale,
                isTimetableOnly = isTimetable,
                inaccurate = inaccurate,
                congestion = congestion,
            )
        }
        PositionState.POSITION_STATE_ENDED -> {
            val last = calls.lastOrNull { !it.skipped }
            TripStatusSummary(
                kind = TripStatusKind.ENDED,
                primaryStopName = last?.takeIf { it.hasQuay() }?.quay?.stationName,
                primaryTimeSec = last?.let(::callExpectedArrSec),
                isLive = isLive,
                isStaleFeed = isStale,
                isTimetableOnly = isTimetable,
                inaccurate = inaccurate,
                congestion = congestion,
            )
        }
        else -> {
            val first = calls.firstOrNull { !it.skipped }
            val last = calls.lastOrNull { !it.skipped }
            val firstDep = first?.let(::callExpectedDepSec)
            val lastArr = last?.let(::callExpectedArrSec)
            val inferredKind =
                when {
                    lastArr != null && nowSec > lastArr + 60L -> TripStatusKind.ENDED
                    firstDep != null && nowSec < firstDep -> TripStatusKind.BEFORE_START
                    else -> TripStatusKind.UNKNOWN
                }
            val next = onboardNextCall(trip, null, nowSec)
            TripStatusSummary(
                kind = inferredKind,
                primaryStopName =
                    when (inferredKind) {
                        TripStatusKind.BEFORE_START -> first?.takeIf { it.hasQuay() }?.quay?.stationName
                        TripStatusKind.ENDED -> last?.takeIf { it.hasQuay() }?.quay?.stationName
                        else -> next?.takeIf { it.hasQuay() }?.quay?.stationName
                    },
                primaryTimeSec =
                    when (inferredKind) {
                        TripStatusKind.BEFORE_START -> firstDep
                        TripStatusKind.ENDED -> lastArr
                        else -> next?.let(::callExpectedArrSec)
                    },
                isLive = isLive,
                isStaleFeed = isStale,
                isTimetableOnly = isTimetable,
                inaccurate = inaccurate,
                congestion = congestion,
            )
        }
    }
}
