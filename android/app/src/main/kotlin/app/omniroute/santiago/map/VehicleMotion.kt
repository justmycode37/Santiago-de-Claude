package app.omniroute.santiago.map

import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Mode
import kante.v1.Motion
import kante.v1.Onward
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.ln1p
import kotlin.math.max
import kotlin.math.min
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

private fun track(
    way: HopWay, from: Coord? = null, to: Coord? = null, full: List<Coord>? = null,
    startMark: Coord? = null, endMark: Coord? = null,
): Track? {
    fun joined(line: List<Coord>, shape: HopWay): Track? {
        val a = startMark?.takeIf { (!shape.hasSpan() || shape.span.start <= 0) && metres(it, line.first()) <= 5.0 }
        val b = endMark?.takeIf { (!shape.hasSpan() || shape.span.end >= 1) && metres(it, line.last()) <= 5.0 }
        val points = if (a == null && b == null) line else line.toMutableList().apply {
            if (a != null) this[0] = a
            if (b != null) this[lastIndex] = b
        }
        return Track(points, shape).takeIf { it.valid }
    }
    val decoded = decodePath(way.path, HOP_PRECISION)
    if (decoded.size >= 2 && decoded.all { it.usable() }) {
        joined(decoded, way)?.let { return it }
    }
    if (full != null && full.size >= 2 && full.all { it.usable() }) {
        joined(full, way.toBuilder().clearSpan().build())?.let { return it }
    }
    if (from != null && to != null && from.usable() && to.usable() && from != to) {
        return joined(listOf(from, to), HopWay.getDefaultInstance())
    }
    return null
}

// Ease a bus away from its endpoints instead of extending its body into an unmapped street.
private fun easeAtStop(x: Double, half: Double): Double {
    val scale = half / 3
    return if (scale <= 0 || x > scale * 30) max(0.0, x) else scale * ln1p(exp(x / scale))
}

private fun cabWeight(distance: Double) =
    if (distance >= 100.0) 0.0 else (1 + cos(Math.PI * distance / 100.0)) / 2

/** For a trip outside the live viewport the path is precision 7 and indexed by calls, not stop IDs. */
private class TripTracks(trip: Trip, vehicle: Vehicle) {
    private val path = decodePath(trip.path)
    private val calls = trip.callsList
    private val offsets = trip.pathAtList
    private val here = calls.indexOfFirst { it.seq == trip.position.seq }
    private val to = if (vehicle.from == vehicle.to) here else calls.indexOfFirst { it.seq == vehicle.nextSeq }

    private fun segment(first: Int, last: Int): List<Coord>? {
        if (first < 0 || last <= first) return null
        val start = offsets.getOrNull(first) ?: return null
        val end = offsets.getOrNull(last) ?: return null
        if (start < 0 || end <= start || end >= path.size) return null
        return path.subList(start, end + 1)
    }
    val behind = segment((here - 1 downTo 0).firstOrNull { !calls[it].skipped } ?: -1, here)
    val current = segment(here, to)
    val onward = if (vehicle.hasOnward()) segment(to, calls.indexOfFirst { it.seq == vehicle.onward.nextSeq }) else null
}

/** Precompute the three neighbouring hops once per stream update. Frame samples allocate no coordinates. */
internal class VehicleMotion(
    val vehicle: Vehicle,
    private val engineTime: Int?,
    val selected: Boolean = false,
    sourceTrip: Trip? = null,
    val receivedAt: Long? = null,
    details: PlatformDetails? = null,
) {
    val body = VehicleBodies.forLine(vehicle.line)
    val len = 2 * (body.cars + 2)
    val label = lineLabel(vehicle.line)
    val colors = lineColors(vehicle.line, vehicle.headsign)
    val estimate = sourceTrip != null
    private val previous: Track?
    private val current: Track?
    private val next: Track?
    private val atStop = vehicle.from == vehicle.to
    private val road = vehicle.line.mode == Mode.MODE_BUS || vehicle.line.mode == Mode.MODE_ON_DEMAND
    private val originBar = details?.cabMark(vehicle.line, vehicle.from)
    private val targetBar = details?.cabMark(vehicle.line, vehicle.to)
    private val onwardBar = details?.cabMark(vehicle.line, vehicle.onward.to)
    init {
        val trip = sourceTrip?.takeIf { it.path.isNotBlank() }?.let { TripTracks(it, vehicle) }
        previous = track(vehicle.behind, full = trip?.behind, endMark = originBar)?.takeIf { it.endsAtStop }
        current = track(vehicle.way, vehicle.from, vehicle.to, trip?.current, originBar, targetBar)
        next = if (vehicle.hasOnward())
            track(vehicle.onward.way, vehicle.to, vehicle.onward.to, trip?.onward, targetBar, onwardBar)
        else null
    }
    private val hasPoint = vehicle.hasPoint() && vehicle.point.usable()
    private val initial = if (hasPoint) vehicle.point else vehicle.from
    private val fallbackBearing = Math.toRadians(vehicle.heading.toDouble().takeIf { it.isFinite() } ?: 0.0)
    private val departure = vehicle.dep.toUInt().toDouble()
    private val arrival = vehicle.arr.toUInt().toDouble()
    private val span = arrival - departure
    private val answer = engineTime?.takeIf { it != 0 }?.toUInt()?.toDouble()
        ?: (departure + max(span, 0.0) * vehicle.frac)
    private val here = approach(vehicle.to, details)
    private val there = if (next == null) null else approach(vehicle.onward.to, details)
    // With neither a direction nor a way the line badge can still be shown at the reported point.
    val hasDirection = current != null || previous != null || next != null ||
        (vehicle.hasHeading() && vehicle.heading.isFinite())

    private fun approach(point: Coord, details: PlatformDetails?): PlatformApproach? {
        if (!selected || vehicle.line.mode != Mode.MODE_RAIL || !point.usable()) return null
        return details?.signsAt(point)?.let { PlatformApproach(point, it) }
    }

    private fun onwardAt(now: Double) = next != null && (atStop || now >= arrival) &&
        now >= vehicle.onward.dep.toUInt().toDouble()

    fun approachAt(seconds: Double): PlatformApproach? = if (onwardAt(answer + seconds)) there else here

    /**
     * A board trip and the live fleet have independent answer times. Account for time in transit
     * on the engine's clock, falling back to time since receipt when an answer is unstamped.
     */
    fun elapsedAt(engineNow: Double, ageMs: Long): Double =
        if (engineTime != null && engineTime != 0 && engineNow.isFinite()) (engineNow - answer).coerceAtLeast(0.0)
        else ageMs.coerceAtLeast(0L) / 1000.0

    /** Fill MapLibre's bulk projection array. Return true while the body needs frame-rate animation. */
    fun sample(seconds: Double, out: DoubleArray, start: Int): Boolean {
        val now = answer + seconds
        val onward = vehicle.onward
        val onwardStart = onward.dep.toUInt().toDouble()
        val active = onwardAt(now)
        val line: Track?
        val behind: Track?
        val ahead: Track?
        val position: Double
        val moving: Boolean
        if (active) {
            line = requireNotNull(next)
            behind = if (line.startsAtStop) (current?.takeIf { it.endsAtStop } ?: previous) else null
            ahead = null
            val duration = onward.arr.toUInt().toDouble() - onwardStart
            val frac = if (duration > 0) (now - onwardStart) / duration else 0.0
            moving = duration > 0 && frac >= 0 && frac < 1
            position = line.distance(wayShare(line.way.motion, duration, frac))
        } else if (current != null && !atStop) {
            line = current
            behind = if (current.startsAtStop) previous else null
            ahead = if (current.endsAtStop) next?.takeIf { it.startsAtStop } else null
            val elapsed = if (span > 0) seconds / span else 0.0
            val frac = vehicle.frac + elapsed
            moving = span > 0 && frac >= 0 && frac < 1
            position = line.distance(wayShare(line.way.motion, span, frac))
        } else {
            val leaving = next?.takeIf { it.startsAtStop }
            line = previous ?: leaving
            behind = null
            ahead = if (previous != null) leaving else null
            position = previous?.length ?: 0.0
            moving = false
        }
        if (line != null) {
            val half = body.length / 2
            var center = position
            // A marked tram reaches the stop with its cab. Blend over the last and first 100 m
            // so the same surveyed point anchors the arrival, dwell and departure.
            val fromMark = if (active) targetBar else originBar
            val toMark = if (active) onwardBar else targetBar
            if (atStop && !active && targetBar != null) center -= half
            else if (fromMark != null || toMark != null) {
                val a = if (fromMark != null && line.startsAtStop) cabWeight(position) else 0.0
                val b = if (toMark != null && line.endsAtStop) cabWeight(line.length - position) else 0.0
                center -= half * min(1.0, a + b)
            }
            if (road) {
                if (behind == null) center = half + easeAtStop(center - half, half)
                if (ahead == null) {
                    val limit = max(half, line.length - half)
                    center = limit - easeAtStop(limit - center, half)
                }
            }
            if (atStop && !active && hasPoint && targetBar == null && !road) {
                out[start] = initial.lat
                out[start + 1] = initial.lon
            } else if (center < 0 && behind != null) behind.write(behind.length + center, out, start)
            else line.write(center, out, start)
            for (i in 0..body.cars) {
                val at = start + 2 + 2 * i
                val metres = center + body.joint(i)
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
                val offset = body.joint(i)
                out[start + 2 + 2 * i] = initial.lat + offset * dy
                out[start + 3 + 2 * i] = initial.lon + offset * dx
            }
        }
        return moving
    }
}

/** The vehicle selected from a departures board stays visible outside the live layer's normal zoom range. */
internal fun Trip.mapVehicle(): Vehicle? {
    val p = position
    val standing = p.state == PositionState.POSITION_STATE_AT
    if (cancelled || !hasPosition() || (!standing && p.state != PositionState.POSITION_STATE_BETWEEN)) return null
    val here = callsList.firstOrNull { it.seq == p.seq }
    val next = callsList.firstOrNull {
        !it.skipped && if (!standing && p.hasNextSeq()) it.seq == p.nextSeq else it.seq > p.seq
    }
    val from = p.from.takeIf { it.usable() } ?: here?.quay?.pos?.takeIf { it.usable() } ?: p.point
    val to = if (standing) from else p.to.takeIf { it.usable() } ?: next?.quay?.pos ?: p.to
    if (!p.point.usable() && (!from.usable() || !to.usable())) return null
    val leaves = if (p.hasDep()) p.dep else here?.departure
    val arrives = if (p.hasArr()) p.arr else if (standing) here?.arrival else next?.arrival
    val v = Vehicle.newBuilder().setLine(line).setHeadsign(headsign).setTripId(tripId).setServiceDate(serviceDate)
        .setLive(live).setFrom(from).setTo(to).setArr(arrives ?: 0).setDep(leaves ?: 0).setFrac(p.frac)
        .setBasis(p.basis).setNextSeq(next?.seq ?: p.nextSeq).setNextStop(next?.quay?.stationName.orEmpty())
    if (hasLiveInfo()) v.liveInfo = liveInfo
    if (!standing && p.hasWay()) v.way = p.way
    if (p.point.usable()) v.point = p.point
    if (p.hasHeading()) v.heading = p.heading
    val onward = if (standing) next else next?.let { end -> callsList.firstOrNull { !it.skipped && it.seq > end.seq } }
    val onwardDep = if (standing) leaves else next?.departure
    val onwardArr = onward?.arrival
    if (onward != null && onward.quay.pos.usable() && onwardDep != null && onwardArr != null &&
        onwardArr.toUInt() > onwardDep.toUInt()) {
        v.onward = Onward.newBuilder().setNextSeq(onward.seq).setDep(onwardDep).setArr(onwardArr)
            .setTo(onward.quay.pos).build()
    }
    return v.build()
}
