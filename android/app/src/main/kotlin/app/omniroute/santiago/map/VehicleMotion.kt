package app.omniroute.santiago.map

import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Motion
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin

/** Kante's time fraction becomes distance after acceleration and braking (src/live.ts wayShare). */
internal fun wayShare(m: Motion, duration: Double, fraction: Double): Double {
    val f = if (fraction.isFinite()) fraction.coerceIn(0.0, 1.0) else 0.0
    if (m.lenM <= 0 || m.accel <= 0 || m.brake <= 0 || duration <= 0 || m.cruise <= 0) return f
    val t = duration * f
    val speed = m.cruise.toDouble()
    val acceleration = speed / m.accel
    val braking = speed / m.brake
    val distance = when {
        t < acceleration -> 0.5 * m.accel * t * t
        t < duration - braking -> speed * (t - acceleration / 2)
        else -> m.lenM - 0.5 * m.brake * (duration - t) * (duration - t)
    }
    return (distance / m.lenM).takeIf { it.isFinite() }?.coerceIn(0.0, 1.0) ?: f
}

private const val M_PER_DEG = 111195.0

/** A way may be clipped to the part near the visible area. Sample that part by distance. */
private class Track(val points: List<Coord>, val way: HopWay) {
    private val distances = DoubleArray(points.size)
    init {
        for (i in 1 until points.size) {
            val a = points[i - 1]
            val b = points[i]
            val dx = (b.lon - a.lon) * cos(Math.toRadians(a.lat))
            distances[i] = distances[i - 1] + M_PER_DEG * hypot(dx, b.lat - a.lat)
        }
    }
    val length = distances.lastOrNull() ?: 0.0
    val valid get() = length > 0.05
    val startsAtStop get() = !way.hasSpan() || way.span.start <= 0
    val endsAtStop get() = !way.hasSpan() || way.span.end >= 1
    fun distance(share: Double): Double {
        if (!way.hasSpan()) return length * share
        val a = way.span.start
        val width = way.span.end - a
        return if (width > 0) length * ((share - a) / width).coerceIn(0.0, 1.0) else 0.0
    }

    /** Beyond a known way continue along its end bearing, for the tail of a train at a platform. */
    fun write(metres: Double, data: DoubleArray, index: Int) {
        var lo = 0
        var hi = points.lastIndex
        val here = metres.coerceIn(0.001, length - 0.001)
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (distances[mid] < here) lo = mid else hi = mid
        }
        val span = distances[hi] - distances[lo]
        val f = if (span > 0) (metres - distances[lo]) / span else 0.0
        val a = points[lo]
        val b = points[hi]
        data[index] = a.lat + (b.lat - a.lat) * f
        data[index + 1] = a.lon + (b.lon - a.lon) * f
    }
}

private fun track(way: HopWay, from: Coord? = null, to: Coord? = null): Track? {
    val decoded = decodePath(way.path, HOP_PRECISION)
    if (decoded.size >= 2 && decoded.all { it.usable() }) {
        Track(decoded, way).takeIf { it.valid }?.let { return it }
    }
    if (from != null && to != null && from.usable() && to.usable() && from != to) {
        return Track(listOf(from, to), HopWay.getDefaultInstance()).takeIf { it.valid }
    }
    return null
}

internal data class Body(val cars: Int, val length: Double, val width: Double)

private val longDistance = setOf("IC", "ICE", "ICN", "IR", "IRE", "EC", "EN", "NJ", "TGV", "RJ", "RJX", "PE", "EXT")
private val postBus = Regex("PostAuto|CarPostal|AutoPostale", RegexOption.IGNORE_CASE)

// Approximate generic vehicle dimensions from the web app's src/live-layout.ts.
private fun body(line: Line): Body = when (line.mode) {
    Mode.MODE_RAIL -> if (line.category.uppercase() in longDistance) Body(12, 300.0, 2.9) else Body(4, 100.0, 2.9)
    Mode.MODE_METRO -> Body(3, 60.0, 2.7)
    Mode.MODE_RACK -> Body(2, 48.0, 2.65)
    Mode.MODE_TRAM -> Body(5, 40.0, 2.4)
    Mode.MODE_FUNICULAR -> Body(1, 25.0, 2.6)
    Mode.MODE_BOAT -> Body(1, 50.0, 9.0)
    Mode.MODE_CABLEWAY, Mode.MODE_LIFT -> Body(1, 8.0, 3.0)
    else -> if (postBus.containsMatchIn(line.operator)) Body(1, 12.0, 2.55) else Body(2, 18.3, 2.55)
}

/** Precompute the three neighbouring hops once per stream update. Frame samples allocate no coordinates. */
internal class VehicleMotion(
    val vehicle: Vehicle,
    private val engineTime: Int?,
    val selected: Boolean = false,
) {
    val body = body(vehicle.line)
    val len = 2 * (body.cars + 2)
    val label = lineLabel(vehicle.line)
    val colors = lineColors(vehicle.line, vehicle.headsign)
    private val previous = track(vehicle.behind)?.takeIf { it.endsAtStop }
    private val current = track(vehicle.way, vehicle.from, vehicle.to)
    private val next = if (vehicle.hasOnward()) track(vehicle.onward.way, vehicle.to, vehicle.onward.to) else null
    private val atStop = vehicle.from == vehicle.to
    private val hasPoint = vehicle.hasPoint() && vehicle.point.usable()
    private val initial = if (hasPoint) vehicle.point else vehicle.from
    private val fallbackBearing = Math.toRadians(vehicle.heading.toDouble().takeIf { it.isFinite() } ?: 0.0)
    private val departure = vehicle.dep.toUInt().toDouble()
    private val arrival = vehicle.arr.toUInt().toDouble()
    private val span = arrival - departure
    private val answer = engineTime?.toUInt()?.toDouble() ?: (departure + max(span, 0.0) * vehicle.frac)
    // With neither a direction nor a way the line badge can still be shown at the reported point.
    val hasDirection = current != null || previous != null || next != null ||
        (vehicle.hasHeading() && vehicle.heading.isFinite())

    /** [out] contains consecutive (latitude, longitude) pairs for MapLibre's bulk projection. */
    fun sample(seconds: Double, out: DoubleArray, start: Int) {
        val now = answer + seconds
        val onward = vehicle.onward
        val onwardStart = onward.dep.toUInt().toDouble()
        val active = next != null && (atStop || now >= arrival) && now >= onwardStart
        val line: Track?
        val behind: Track?
        val ahead: Track?
        val position: Double
        if (active) {
            line = requireNotNull(next)
            behind = if (line.startsAtStop) (current?.takeIf { it.endsAtStop } ?: previous) else null
            ahead = null
            val duration = onward.arr.toUInt().toDouble() - onwardStart
            val frac = if (duration > 0) (now - onwardStart) / duration else 0.0
            position = line.distance(wayShare(line.way.motion, duration, frac))
        } else if (current != null && !atStop) {
            line = current
            behind = if (current.startsAtStop) previous else null
            ahead = if (current.endsAtStop) next?.takeIf { it.startsAtStop } else null
            val elapsed = if (span > 0) seconds / span else 0.0
            position = line.distance(wayShare(line.way.motion, span, vehicle.frac + elapsed))
        } else {
            val leaving = next?.takeIf { it.startsAtStop }
            line = previous ?: leaving
            behind = null
            ahead = if (previous != null) leaving else null
            position = previous?.length ?: 0.0
        }
        if (line != null) {
            if (atStop && !active && hasPoint) {
                out[start] = initial.lat
                out[start + 1] = initial.lon
            } else line.write(position, out, start)
            for (i in 0..body.cars) {
                val at = start + 2 + 2 * i
                val metres = position + body.length * (0.5 - i.toDouble() / body.cars)
                when {
                    metres < 0 && behind != null -> behind.write(behind.length + metres, out, at)
                    metres > line.length && ahead != null -> ahead.write(metres - line.length, out, at)
                    else -> line.write(metres, out, at)
                }
            }
        } else {
            out[start] = initial.lat
            out[start + 1] = initial.lon
            val dy = cos(fallbackBearing) / M_PER_DEG
            val dx = sin(fallbackBearing) / (M_PER_DEG * cos(Math.toRadians(initial.lat)))
            for (i in 0..body.cars) {
                val offset = body.length * (0.5 - i.toDouble() / body.cars)
                out[start + 2 + 2 * i] = initial.lat + offset * dy
                out[start + 3 + 2 * i] = initial.lon + offset * dx
            }
        }
    }
}

/** The vehicle selected from a departures board stays visible outside the live layer's normal zoom range. */
internal fun Trip.mapVehicle(): Vehicle? {
    if (cancelled || !hasPosition() || position.state == PositionState.POSITION_STATE_ENDED ||
        position.state == PositionState.POSITION_STATE_BEFORE_START) return null
    val p = position
    if (!p.point.usable() && (!p.from.usable() || !p.to.usable())) return null
    val v = Vehicle.newBuilder().setLine(line).setHeadsign(headsign).setTripId(tripId).setServiceDate(serviceDate)
        .setLive(live).setFrom(p.from).setTo(p.to).setArr(p.arr).setDep(p.dep).setFrac(p.frac)
        .setWay(p.way).setBasis(p.basis).setNextSeq(p.nextSeq)
    if (p.hasPoint()) v.point = p.point
    if (p.hasHeading()) v.heading = p.heading
    return v.build()
}
