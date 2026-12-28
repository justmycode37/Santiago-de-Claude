package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.CoverKind
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.RideLeg
import kante.v1.Walk
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Mirrors apps/web/src/outside.ts. Only open and roofed stretches count toward the minutes shown. Underground costs
 * less than walking outdoors when comparing two routes.
 */
internal enum class Cover(val weight: Double) {
    OPEN(1.0),
    ROOF(.5),
    UNDER(.25),
    INDOOR(0.0);

    val outside
        get() = this == OPEN || this == ROOF
}

internal data class Shelter(val cover: Cover, val refugeSeconds: Int?)

internal data class OutsideSpan(val start: Double, val end: Double, val cover: Cover)

internal data class StopWait(val seconds: Int, val cover: Cover, val indoorWalk: Int?)

internal data class Exposure(
    val spans: List<OutsideSpan>,
    val beforeLeg: Map<Int, StopWait>,
    val riskSeconds: Double,
    val riskCost: Double,
) {
    val seconds = spans.sumOf { if (it.cover.outside) it.end - it.start else 0.0 }
    val cost = spans.sumOf { it.cover.weight * (it.end - it.start) }
}

// shelter.js contains a station id delta followed by a comma-separated list of point suffixes,
// cover codes and the optional walk to an indoor refuge. Stop-wide entries have no suffix.
internal fun parseShelters(raw: String): Map<String, Shelter> {
    val result = mutableMapOf<String, Shelter>()
    var station = 0
    for (row in raw.splitToSequence(';')) {
        val delta = row.substringBefore(' ').toIntOrNull() ?: continue
        station += delta
        for (point in row.substringAfter(' ', "").splitToSequence(',')) {
            val i = point.indexOfFirst { it in 'a'..'z' }
            if (i < 0) continue
            val key = if (i == 0) station.toString() else "$station:" + point.take(i)
            val cover =
                when (point[i]) {
                    'r' -> Cover.ROOF
                    'u' -> Cover.UNDER
                    'i' -> Cover.INDOOR
                    else -> Cover.OPEN
                }
            result[key] = Shelter(cover, point.substring(i + 1).toIntOrNull())
        }
    }
    return result
}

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

// Measured against Ist-Daten in engine/tools/outside/RESULTS.md.
private fun missProbability(spare: Int): Double =
    when {
        spare < 30 -> .49
        spare < 60 -> .32
        spare < 120 -> .20
        spare < 240 -> .12
        spare < 480 -> .06
        else -> .03
    }

private fun headway(ride: RideLeg): Int =
    if (ride.headwayS > 0) minOf(ride.headwayS, 1800)
    else
        when (ride.line.mode) {
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> 450
            Mode.MODE_BUS -> 600
            Mode.MODE_RAIL -> if (ride.line.category.uppercase() in setOf("S", "SN")) 900 else 1800
            else -> 900
        }

internal fun exposure(journey: Journey, shelters: Map<String, Shelter> = JourneyData.shelters): Exposure {
    val spans = mutableListOf<OutsideSpan>()
    val waits = mutableMapOf<Int, StopWait>()
    var risk = 0.0
    var coldRisk = 0.0
    var end: Int? = null
    var firstRide = true
    for (part in journey.parts()) {
        if (part is Part.Foot) {
            spans.walkSpans(part.walk)
            end = part.walk.arr
            continue
        }
        if (part !is Part.Ride) continue
        val atStop = end
        val departure = part.from.departure
        if (atStop != null && departure != null) {
            val id = part.from.quay.id.removePrefix("ch:1:sloid:")
            val shelter = shelters[id] ?: shelters[id.substringBefore(':')]
            val cover = shelter?.cover ?: Cover.OPEN
            // Time waiting in a standing vehicle is warm. At a long wait there may be time to
            // go inside and walk back with one minute left to board.
            val until = minOf(departure, part.from.arrival ?: departure)
            val seconds = until - atStop
            if (seconds > 0) {
                val refuge = shelter?.refugeSeconds?.takeIf { cover != Cover.INDOOR && seconds >= 2 * it + 60 }
                waits[part.index] = StopWait(seconds, cover, refuge)
                fun add(a: Int, b: Int, kind: Cover) {
                    if (a < b) spans.add(OutsideSpan(a.toDouble(), b.toDouble(), kind))
                }
                if (refuge == null) add(atStop, until, cover)
                else {
                    add(atStop, atStop + refuge, Cover.OPEN)
                    add(atStop + refuge, until - refuge - 60, Cover.INDOOR)
                    add(until - refuge - 60, until - 60, Cover.OPEN)
                    add(until - 60, until, cover)
                }
            }
            if (!firstRide) {
                val penalty = missProbability(departure - atStop) * headway(part.first)
                risk += penalty
                coldRisk += penalty * cover.weight
            }
        }
        firstRide = false
        end = part.to.arrival
    }
    return Exposure(spans, waits, risk, coldRisk)
}
