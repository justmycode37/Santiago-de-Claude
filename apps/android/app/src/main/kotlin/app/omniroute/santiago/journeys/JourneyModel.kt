package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.platformKey
import app.omniroute.santiago.transfers.directionsUnavailable
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.AlertKind
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.RideLeg
import kante.v1.SaidChange
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kotlin.math.roundToInt

internal val swissZone: ZoneId = ZoneId.of("Europe/Zurich")
private val clock = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(swissZone)

internal fun swissTime(epoch: Int?): String =
    if (epoch == null) "–:–" else clock.format(Instant.ofEpochSecond(epoch.toLong()))

internal fun swissDate(epoch: Int) = Instant.ofEpochSecond(epoch.toLong()).atZone(swissZone).toLocalDate()

// Keep transfers precise when seconds matter, but don't show 1 min 35 s as 2 min to spare.
internal fun duration(seconds: Int): String {
    if (seconds in 1..59) return "< 1 min"
    val minutes = (seconds.coerceAtLeast(0) / 60.0).roundToInt()
    val hours = minutes / 60
    val remain = minutes % 60
    return when {
        hours == 0 -> "$minutes min"
        remain == 0 -> "$hours h"
        else -> "$hours h " + remain.toString().padStart(2, '0') + " min"
    }
}

/**
 * From one time to another as their clocks show them, so that a length beside two times adds up: 08:00 – 08:23 is 23
 * min, whatever their seconds.
 */
internal fun shownDuration(from: Int, to: Int): String = duration(shownSeconds(from, to))

internal fun shownSeconds(from: Int, to: Int): Int {
    val minutes = Math.floorDiv(to, 60) - Math.floorDiv(from, 60)
    return if (minutes > 0) minutes * 60 else (to - from).coerceIn(0, 59)
}

internal fun exactDuration(seconds: Int): String =
    when {
        seconds < 60 -> seconds.coerceAtLeast(0).toString() + " s"
        seconds in 61..89 -> "1 min " + (seconds - 60) + " s"
        else -> duration(seconds / 60 * 60)
    }

/** To ten metres: nobody walks 183 m to the metre. */
internal fun distance(metres: Int): String =
    if (metres < 995) "${maxOf(10, (metres / 10.0).roundToInt() * 10)} m"
    else String.format(Locale.getDefault(), "%.1f km", metres / 1000.0)

internal val StopCall.arrival: Int?
    get() =
        when {
            hasArr() -> arr
            hasAimedArr() -> aimedArr
            else -> null
        }

internal val StopCall.departure: Int?
    get() =
        when {
            hasDep() -> dep
            hasAimedDep() -> aimedDep
            else -> null
        }

/**
 * When one is there, as it is shown: where one walks at the end, to the nearest minute, so that ride and walk add up
 * (11:32 and 3 min is 11:35).
 */
internal val Journey.shownArr: Int
    get() = if (legsCount > 1 && getLegs(legsCount - 1).hasWalk()) Math.floorDiv(arr + 30, 60) * 60 else arr

/** The time difference rounded to minutes, only if there is actually a forecast to compare. */
internal fun StopCall.delay(boarding: Boolean): Int? {
    if (!live || skipped) return null
    val delta =
        when {
            boarding && hasDep() && hasAimedDep() -> dep - aimedDep
            !boarding && hasArr() && hasAimedArr() -> arr - aimedArr
            else -> return null
        }
    return (delta / 60.0).roundToInt()
}

/** The train of this trip that does run but leaves out by now where one gets on or off, and that stop. */
internal val Journey.leftOut: Pair<RideLeg, String>?
    get() =
        parts()
            .filterIsInstance<Part.Ride>()
            .filter { !it.cancelled }
            // (not where one stays on board, nor where one got on before)
            .firstNotNullOfOrNull { ride ->
                if (ride.from.skipped && !ride.first.onboard) ride.first to ride.from.quay.stationName
                else if (ride.to.skipped) ride.legs.last() to ride.to.quay.stationName else null
            }

internal val Journey.cancelled: Boolean
    get() =
        legsList.any { it.hasRide() && it.ride.cancelled } ||
            alertsList.any { it.kind == AlertKind.ALERT_KIND_CANCELLED }
/**
 * By the times themselves. The engine says so of a change that is a second too short; its word counts only for a change
 * whose way is not known.
 */
internal val Journey.missed: Boolean
    get() {
        val changes = transfers(parts())
        if (changes.any { it.missed }) return true
        val unknown = changes.filter { it.missingPath }
        return alertsList.any { alert ->
            alert.kind == AlertKind.ALERT_KIND_MISSED_CONNECTION &&
                (changes.isEmpty() ||
                    unknown.any { t ->
                        !alert.hasLeg() || alert.leg == t.after.index || t.walks.any { it.index == alert.leg }
                    })
        }
    }
internal val Journey.longWalk: Boolean
    get() = alertsList.any { it.kind == AlertKind.ALERT_KIND_LONG_WALK }
internal val Journey.unknownWalk: Boolean
    get() = legsList.any { it.hasWalk() && it.walk.directionsUnavailable }

/**
 * A place the trip was asked to go through, and how long to stay there. [passing]: the vehicle stops there and one
 * stays on it.
 */
internal data class Stopover(val name: String, val stayS: Int, val passing: StopCall? = null)

/**
 * Groups through trains the same way as engine-journey.ts. Indices always point into the original Journey.legs,
 * including after a through train or a transfer of zero metres.
 */
internal sealed interface Part {
    val index: Int

    data class Foot(override val index: Int, val walk: Walk) : Part

    /** [via]: where this ride goes, or on the way. [change]: what the engine says of the change to it. */
    data class Ride(
        override val index: Int,
        val legs: List<RideLeg>,
        val via: Stopover? = null,
        val change: SaidChange? = null,
    ) : Part {
        val first
            get() = legs.first()

        val from: StopCall
            get() = first.from

        val to: StopCall
            get() = legs.last().to

        val cancelled
            get() = legs.any { it.cancelled }

        /**
         * One stop at the join (of a cancelled train all its stops: it leaves each of them out), with its arrival on
         * one service and departure on the next.
         */
        fun intermediate(): List<StopCall> = buildList {
            legs.forEachIndexed { i, leg ->
                if (i > 0) {
                    val end = legs[i - 1].to
                    val stop = leg.from.toBuilder().clearArr().clearAimedArr()
                    if (end.hasArr()) stop.setArr(end.arr)
                    if (end.hasAimedArr()) stop.setAimedArr(end.aimedArr)
                    if (!stop.skipped || cancelled) add(stop.build())
                }
                for (stop in leg.intermediateList) if (!stop.skipped || cancelled) add(stop)
            }
        }
    }
}

internal fun Journey.parts(): List<Part> =
    withVias(
        buildList {
            var i = 0
            var changes = -1
            val said = saidChanges()
            while (i < legsCount) {
                val index = i
                val leg = getLegs(i++)
                if (leg.hasRide()) {
                    val rides = mutableListOf(leg.ride)
                    while (i < legsCount && getLegs(i).hasRide() && getLegs(i).ride.stayOnBoard) {
                        rides.add(getLegs(i++).ride)
                    }
                    add(Part.Ride(index, rides, change = said.getOrNull(changes++)))
                } else if (leg.hasWalk()) {
                    val w = leg.walk
                    if (
                        w.kind != WalkKind.WALK_KIND_TRANSFER ||
                            w.distanceM > 0 ||
                            w.durationS > 0 ||
                            w.stepsCount > 0 ||
                            w.directionsUnavailable
                    )
                        add(Part.Foot(index, w))
                }
            }
        },
    )

/** Notes on the rides where the trip goes through what it was asked to, one after the other. */
private fun Journey.withVias(parts: List<Part>): List<Part> {
    if (viaCount == 0) return parts
    val out = parts.toMutableList()
    var from = 0
    for (v in viaList) {
        val station = v.station.ifEmpty { v.place.id }
        fun StopCall.isThere() = station.startsWith("st:") && !skipped && quay.stationId == station
        for (i in from..out.lastIndex) {
            val ride = out[i] as? Part.Ride ?: continue
            val walks = out.drop(i + 1).takeWhile { it is Part.Foot }
            val next = out.getOrNull(i + 1 + walks.size) as? Part.Ride
            val isAtEnd =
                ride.to.isThere() ||
                    next?.from?.isThere() == true ||
                    walks.any { (it as Part.Foot).walk.kind == WalkKind.WALK_KIND_TO_VIA }
            val passing = if (isAtEnd) null else ride.intermediate().find { it.isThere() } ?: continue
            val stop = passing ?: ride.to.takeIf { it.isThere() } ?: next?.from?.takeIf { it.isThere() }
            out[i] = ride.copy(via = Stopover(stop?.quay?.stationName ?: v.place.name, v.stayS, passing))
            from = i + 1
            break
        }
    }
    return out
}

/** A train that is split on the way: the part to be in goes to [destination]. */
internal data class TrainSplit(val next: RideLeg, val at: String, val destination: String)

/**
 * As in apps/web/src/train-split.ts: a headsign names all the places the coupled parts go to, with "|" between them.
 */
internal val Part.Ride.split: TrainSplit?
    get() {
        fun key(name: String) =
            name
                .trim()
                .replace(Regex("""\s+\((I|D|F|A)\)$"""), "")
                .replace(Regex("""\s+"""), " ")
                .lowercase(Locale.ROOT)
        for ((before, next) in legs.zipWithNext()) {
            val at = next.from.quay
            if (
                before.line.mode != Mode.MODE_RAIL ||
                    next.line.mode != Mode.MODE_RAIL ||
                    at.stationId.isEmpty() ||
                    at.stationId != before.to.quay.stationId ||
                    at.stationName.isEmpty()
            )
                continue
            val ends = before.headsign.split('|').map(::key)
            if (ends.size > 1 && "" !in ends && ends.distinct().size == ends.size && key(next.headsign) in ends)
                return TrainSplit(next, at.stationName, next.headsign.trim())
        }
        return null
    }

/**
 * By how much shorter than the engine's own walk the time for a change must be to be too short for it: some seconds of
 * delay are no reason.
 */
private const val SHORT_OF_WALK_S = 60

/**
 * A change still fits the engine's own walk ([engineS]; null: it has none for it): both platforms are the planned ones,
 * and the time between the rides as they now run is not a minute shorter than that walk. With too little time by our
 * own walk it is then tight, not missed ("Tight or missed" in docs/journeys.md).
 */
internal fun isAsPlanned(before: StopCall, after: StopCall, gap: Int, engineS: Int?): Boolean {
    fun moved(call: StopCall) =
        platformKey(call.plannedLabel).let { it.isNotEmpty() && it != platformKey(call.quay.label) }
    return engineS != null && gap > 0 && engineS - gap < SHORT_OF_WALK_S && !moved(before) && !moved(after)
}

/** How long the engine says this walk takes; null: it has no such walk. */
internal val Walk.engineSeconds: Int?
    get() = if (hasEngineS()) engineS.takeIf { it >= 0 } else durationS

/** The gap includes the walk, not a stay at a via. Spare time is what remains at the next platform. */
internal data class Transfer(
    val before: Part.Ride,
    val after: Part.Ride,
    val gap: Int,
    val spare: Int,
    val walks: List<Part.Foot>,
    /** How long to stay on the way, at a via. */
    val stayS: Int = 0,
) {
    /** A walk to a via or on from it keeps its own rule: too late for the ride is missed. */
    private val throughVia = walks.any {
        it.walk.kind == WalkKind.WALK_KIND_TO_VIA || it.walk.kind == WalkKind.WALK_KIND_FROM_VIA
    }
    private val engineS =
        walks
            .map { it.walk.engineSeconds }
            .let { all -> if (all.isEmpty() || null in all) null else all.sumOf { it!! } }

    /**
     * With [room] between the rides there is too little time for the walks, which take [walkS], and it is not only by
     * our own measure.
     */
    fun isMissedWith(room: Int, walkS: Int) =
        room < 0 ||
            walkS > room &&
                !(after.change?.stands ?: (!throughVia && isAsPlanned(before.to, after.from, room, engineS)))

    val officialSeconds = walks.firstNotNullOfOrNull { it.walk.officialMinS.takeIf { n -> n > 0 } }
    val missingPath = walks.any { it.walk.directionsUnavailable }
    val missed = gap < 0 || !missingPath && isMissedWith(gap, gap - spare)
    val key
        get() = walks.firstOrNull()?.index ?: after.index
}

internal fun transfers(parts: List<Part>): List<Transfer> = buildList {
    var previous: Part.Ride? = null
    val walks = mutableListOf<Part.Foot>()
    for (part in parts) {
        when (part) {
            is Part.Foot -> if (previous != null) walks.add(part)
            is Part.Ride -> {
                val last = previous
                val arr = last?.to?.arrival
                val dep = part.from.departure
                if (last != null && arr != null && dep != null) {
                    val stay = last.via?.takeIf { it.passing == null }?.stayS ?: 0
                    val gap = dep - arr - stay
                    add(Transfer(last, part, gap, gap - walks.sumOf { it.walk.durationS }, walks.toList(), stay))
                }
                previous = part
                walks.clear()
            }
        }
    }
}
