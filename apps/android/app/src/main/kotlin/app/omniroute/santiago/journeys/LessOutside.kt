package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.CoverKind
import kante.v1.Journey
import kante.v1.OutsideWait
import kante.v1.StopCover
import kante.v1.Walk
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/** What is over somebody who walks or waits. */
internal enum class Cover {
    OPEN,
    ROOF,
    UNDER,
    INDOOR;

    val outside
        get() = this == OPEN || this == ROOF
}

internal data class OutsideSpan(val start: Double, val end: Double, val cover: Cover)

/** [indoorWalk]: to the nearest place indoors (s), where the wait is long enough to go there and back. */
internal data class StopWait(val seconds: Int, val cover: Cover, val indoorWalk: Int?)

/** [seconds] and [beforeLeg] (the waits) as the engine says them; [spans]: the stretches, to draw them. */
internal data class Exposure(val seconds: Double, val spans: List<OutsideSpan>, val beforeLeg: Map<Int, StopWait>)

private fun angle(a: Coord, b: Coord): Double {
    // Great-circle distance without the common scale factor. Only distance ratios are needed.
    val y = sin(Math.toRadians(b.lat - a.lat) / 2)
    val x = sin(Math.toRadians(b.lon - a.lon) / 2)
    return asin(sqrt(y * y + cos(Math.toRadians(a.lat)) * cos(Math.toRadians(b.lat)) * x * x).coerceAtMost(1.0))
}

private fun MutableList<OutsideSpan>.walkSpans(walk: Walk) {
    val start = walk.dep.toDouble()
    val end = walk.arr.toDouble()
    if (end <= start) return
    val points =
        if (walk.approximate) emptyList()
        else
            try {
                decodePath(walk.geometry)
            } catch (_: IllegalArgumentException) {
                emptyList()
            }
    val lengths = DoubleArray((points.size - 1).coerceAtLeast(0)) { angle(points[it], points[it + 1]) }
    val total = lengths.sum()
    if (total <= 0) {
        add(OutsideSpan(start, end, Cover.OPEN))
        return
    }
    val kinds = arrayOfNulls<CoverKind>(lengths.size)
    for (covered in walk.coveredList) {
        val from = covered.from.coerceIn(0, kinds.size)
        val to = covered.to.coerceIn(from, kinds.size)
        kinds.fill(covered.kind, from, to)
    }
    fun level(index: Int) = walk.levelsList.getOrNull(index)?.level ?: 0f
    var t = start
    for (i in lengths.indices) {
        val cover =
            when {
                kinds[i] == CoverKind.COVER_KIND_INDOORS -> Cover.INDOOR
                kinds[i] == CoverKind.COVER_KIND_UNDERPASS || level(i) + level(i + 1) < 0f -> Cover.UNDER
                kinds[i] == CoverKind.COVER_KIND_ARCADE || kinds[i] == CoverKind.COVER_KIND_PASSAGE -> Cover.ROOF
                else -> Cover.OPEN
            }
        val next = t + (end - start) * lengths[i] / total
        val previous = lastOrNull()
        if (previous?.cover == cover && previous.end == t) this[lastIndex] = previous.copy(end = next)
        else if (next > t) add(OutsideSpan(t, next, cover))
        t = next
    }
}

private fun OutsideWait.toStopWait() =
    StopWait(
        secs,
        when (cover) {
            StopCover.STOP_COVER_ROOF -> Cover.ROOF
            StopCover.STOP_COVER_UNDERGROUND -> Cover.UNDER
            StopCover.STOP_COVER_INDOORS -> Cover.INDOOR
            else -> Cover.OPEN
        },
        refugeS.takeIf { refuge },
    )

/** Where one waits from [start] on. A minute before the ride leaves one is back at the stop. */
private fun MutableList<OutsideSpan>.waitSpans(start: Int, wait: StopWait) {
    val end = start + wait.seconds
    fun add(a: Int, b: Int, kind: Cover) {
        if (a < b) add(OutsideSpan(a.toDouble(), b.toDouble(), kind))
    }
    val refuge = wait.indoorWalk ?: return add(start, end, wait.cover)
    add(start, start + refuge, Cover.OPEN)
    add(start + refuge, end - refuge - 60, Cover.INDOOR)
    add(end - refuge - 60, end - 60, Cover.OPEN)
    add(end - 60, end, wait.cover)
}

/** How long one is outside (docs/less-outside.md). Null: the engine has not said. */
internal fun exposure(journey: Journey): Exposure? {
    if (!journey.hasOutside()) return null
    val waits = journey.outside.waitsList.associate { it.ride to it.toStopWait() }
    val spans = mutableListOf<OutsideSpan>()
    val beforeLeg = mutableMapOf<Int, StopWait>()
    var end: Int? = null
    var ride = 0
    for (part in journey.parts()) {
        when (part) {
            is Part.Foot -> {
                spans.walkSpans(part.walk)
                end = part.walk.arr
            }
            is Part.Ride -> {
                waits[ride++]?.let { wait ->
                    beforeLeg[part.index] = wait
                    end?.let { spans.waitSpans(it, wait) }
                }
                end = part.to.arrival
            }
        }
    }
    return Exposure(journey.outside.secs, spans, beforeLeg)
}
