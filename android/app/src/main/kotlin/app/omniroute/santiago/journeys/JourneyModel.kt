package app.omniroute.santiago.journeys

import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.AlertKind
import kante.v1.Journey
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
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

/** From one time to another as their clocks show them, so that a length beside two times adds up: 08:00 – 08:23 is 23 min, whatever their seconds. */
internal fun shownDuration(from: Int, to: Int): String = duration(shownSeconds(from, to))
internal fun shownSeconds(from: Int, to: Int): Int {
    val minutes = Math.floorDiv(to, 60) - Math.floorDiv(from, 60)
    return if (minutes > 0) minutes * 60 else (to - from).coerceIn(0, 59)
}

internal fun exactDuration(seconds: Int): String = when {
    seconds < 60 -> seconds.coerceAtLeast(0).toString() + " s"
    seconds in 61..89 -> "1 min " + (seconds - 60) + " s"
    else -> duration(seconds / 60 * 60)
}

/** To ten metres: nobody walks 183 m to the metre. */
internal fun distance(metres: Int): String = if (metres < 995) "${maxOf(10, (metres / 10.0).roundToInt() * 10)} m"
    else String.format(Locale.getDefault(), "%.1f km", metres / 1000.0)

internal val StopCall.arrival: Int? get() = when {
    hasArr() -> arr
    hasAimedArr() -> aimedArr
    else -> null
}

internal val StopCall.departure: Int? get() = when {
    hasDep() -> dep
    hasAimedDep() -> aimedDep
    else -> null
}

/** The time difference rounded to minutes, only if there is actually a forecast to compare. */
internal fun StopCall.delay(boarding: Boolean): Int? {
    if (!live || skipped) return null
    val delta = when {
        boarding && hasDep() && hasAimedDep() -> dep - aimedDep
        !boarding && hasArr() && hasAimedArr() -> arr - aimedArr
        else -> return null
    }
    return (delta / 60.0).roundToInt()
}

/** The stop to get on or off at that a train of this trip, which does run, leaves out by now. */
internal val Journey.leftOut: String? get() = parts().filterIsInstance<Part.Ride>().filter { !it.cancelled }
    // (not where one stays on board, nor where one got on before)
    .firstNotNullOfOrNull { ride -> ride.from.takeIf { it.skipped && !ride.first.onboard } ?: ride.to.takeIf { it.skipped } }?.quay?.stationName

internal val Journey.cancelled: Boolean get() = legsList.any { it.hasRide() && it.ride.cancelled } ||
    alertsList.any { it.kind == AlertKind.ALERT_KIND_CANCELLED }
internal val Journey.missed: Boolean get() =
    alertsList.any { it.kind == AlertKind.ALERT_KIND_MISSED_CONNECTION }
internal val Journey.longWalk: Boolean get() = alertsList.any { it.kind == AlertKind.ALERT_KIND_LONG_WALK }
internal val Journey.unknownWalk: Boolean get() = legsList.any { it.hasWalk() && it.walk.directionsUnavailable }

/** Groups through trains the same way as engine-journey.ts. Indices always point into the
 * original Journey.legs, including after a through train or a transfer of zero metres. */
internal sealed interface Part {
    val index: Int
    data class Foot(override val index: Int, val walk: Walk) : Part
    data class Ride(override val index: Int, val legs: List<RideLeg>) : Part {
        val first get() = legs.first()
        val from: StopCall get() = first.from
        val to: StopCall get() = legs.last().to
        val cancelled get() = legs.any { it.cancelled }

        /** One stop at the join, with its arrival on one service and departure on the next. */
        fun intermediate(): List<StopCall> = buildList {
            legs.forEachIndexed { i, leg ->
                if (i > 0) {
                    val end = legs[i - 1].to
                    val stop = leg.from.toBuilder().clearArr().clearAimedArr()
                    if (end.hasArr()) stop.setArr(end.arr)
                    if (end.hasAimedArr()) stop.setAimedArr(end.aimedArr)
                    if (!stop.skipped) add(stop.build())
                }
                for (stop in leg.intermediateList) if (!stop.skipped) add(stop)
            }
        }
    }
}

internal fun Journey.parts(): List<Part> = buildList {
    var i = 0
    while (i < legsCount) {
        val index = i
        val leg = getLegs(i++)
        if (leg.hasRide()) {
            val rides = mutableListOf(leg.ride)
            while (i < legsCount && getLegs(i).hasRide() && getLegs(i).ride.stayOnBoard) {
                rides.add(getLegs(i++).ride)
            }
            add(Part.Ride(index, rides))
        } else if (leg.hasWalk()) {
            val w = leg.walk
            if (w.kind != WalkKind.WALK_KIND_TRANSFER || w.distanceM > 0 || w.durationS > 0 ||
                w.stepsCount > 0 || w.directionsUnavailable)
                add(Part.Foot(index, w))
        }
    }
}

/** The gap includes the walk. Spare time is what remains at the next platform. */
internal data class Transfer(
    val before: Part.Ride, val after: Part.Ride, val gap: Int, val spare: Int,
    val walks: List<Part.Foot>,
) {
    val officialSeconds = walks.firstNotNullOfOrNull { it.walk.officialMinS.takeIf { n -> n > 0 } }
    val missingPath = walks.any { it.walk.directionsUnavailable }
    val missed = gap < 0 || !missingPath && spare < 0
    val key get() = walks.firstOrNull()?.index ?: after.index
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
                    val gap = dep - arr
                    add(Transfer(last, part, gap, gap - walks.sumOf { it.walk.durationS }, walks.toList()))
                }
                previous = part
                walks.clear()
            }
        }
    }
}
