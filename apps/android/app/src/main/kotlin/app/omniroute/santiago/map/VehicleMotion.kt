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

/** Kante's time fraction becomes distance after acceleration and braking (apps/web/src/live.ts wayShare). */
internal fun wayShare(m: Motion, duration: Double, fraction: Double): Double {
    val f = if (fraction.isFinite()) fraction.coerceIn(0.0, 1.0) else 0.0
    if (m.lenM <= 0 || m.accel <= 0 || m.brake <= 0 || duration <= 0 || m.cruise <= 0) return f
    val t = duration * f
    val speed = m.cruise.toDouble()
    val acceleration = speed / m.accel
    val braking = speed / m.brake
    val distance =
        when {
            t < acceleration -> 0.5 * m.accel * t * t
            t < duration - braking -> speed * (t - acceleration / 2)
            else -> m.lenM - 0.5 * m.brake * (duration - t) * (duration - t)
        }
    return (distance / m.lenM).takeIf { it.isFinite() }?.coerceIn(0.0, 1.0) ?: f
}

internal const val METRES_PER_DEG = 111195.0

/** A way may be clipped to the part near the visible area. Sample that part by distance. */
internal class Track(val points: List<Coord>, val way: HopWay) {
    private val distances = DoubleArray(points.size)

    init {
        for (i in 1 until points.size) {
            val a = points[i - 1]
            val b = points[i]
            val dx = (b.lon - a.lon) * cos(Math.toRadians(a.lat))
            distances[i] = distances[i - 1] + METRES_PER_DEG * hypot(dx, b.lat - a.lat)
        }
    }

    val length = distances.lastOrNull() ?: 0.0
    val valid
        get() = length > 0.05

    val spanStart
        get() = if (way.hasSpan()) way.span.start.toDouble() else 0.0

    val spanEnd
        get() = if (way.hasSpan()) way.span.end.toDouble() else 1.0

    val startsAtStop
        get() = !way.hasSpan() || way.span.start <= 0

    val endsAtStop
        get() = !way.hasSpan() || way.span.end >= 1

    val endPoint: Coord
        get() = points.last()

    fun distance(share: Double): Double {
        if (!way.hasSpan()) return length * share
        val a = way.span.start
        val width = way.span.end - a
        return if (width > 0) length * ((share - a) / width).coerceIn(0.0, 1.0) else 0.0
    }

    /** Metres of clipped path remaining beyond whole-hop distance [share] (apps/web/src/live.ts wayLeft). */
    fun remainingMetres(share: Double): Double {
        val a = spanStart
        val b = spanEnd
        if (share < a) return 0.0
        if (b >= 1.0) return Double.POSITIVE_INFINITY
        return if (b > a) ((b - share) / (b - a)) * length else 0.0
    }

    /** Beyond a known way continue along its end bearing, for the tail of a train at a platform. */
    fun write(metres: Double, data: DoubleArray, index: Int) {
        write(metres, data, index, -1)
    }

    /** Segment-hinted variant returning the matched segment index so monotonic joint loops run in O(1). */
    fun write(metres: Double, data: DoubleArray, index: Int, hint: Int): Int {
        val lastIdx = points.lastIndex
        val here = metres.coerceIn(0.001, length - 0.001)
        val lo: Int
        val hi: Int
        if (hint in 0 until lastIdx && distances[hint] < here && here <= distances[hint + 1]) {
            lo = hint
            hi = hint + 1
        } else if (hint in 1..lastIdx && distances[hint - 1] < here && here <= distances[hint]) {
            lo = hint - 1
            hi = hint
        } else {
            var l = 0
            var h = lastIdx
            while (h - l > 1) {
                val mid = (l + h) ushr 1
                if (distances[mid] < here) l = mid else h = mid
            }
            lo = l
            hi = h
        }
        val span = distances[hi] - distances[lo]
        val f = if (span > 0) (metres - distances[lo]) / span else 0.0
        val a = points[lo]
        val b = points[hi]
        data[index] = a.lat + (b.lat - a.lat) * f
        data[index + 1] = a.lon + (b.lon - a.lon) * f
        return lo
    }
}

/**
 * Immutable hop descriptor pre-built per [VehicleMotion] update so frame-rate `hopAt` and `showVehicle` steps allocate
 * nothing while matching `apps/web/src/live.ts`.
 */
internal class FleetHop(
    val owner: VehicleMotion,
    val hasHop: Boolean,
    val standing: Boolean,
    val from: Coord,
    val to: Coord,
    val nextSeq: Int,
    val dep: Double,
    val arr: Double,
    val hasFrac: Boolean,
    val frac: Double,
    val t: Double?,
    val track: Track?,
    val motionModel: Motion,
    val behind: Track?,
    val ahead: Track?,
    val fromMark: Coord?,
    val toMark: Coord?,
    val point: Coord,
    val hasPoint: Boolean,
    val goesOn: Boolean,
    val onwardPhase: Boolean,
) {
    val wayPath: String
        get() = track?.way?.path.orEmpty()

    val wayLenM: Double = run {
        val mLen = motionModel.lenM.toDouble()
        when {
            mLen > 0.0 -> mLen
            track != null -> track.length / max(1e-6, track.spanEnd - track.spanStart)
            hasHop && from != to -> max(1.0, metres(from, to))
            else -> 0.0
        }
    }
    val pace: Double = if (wayLenM > 0.0) 1.0 / maxOf(arr - dep, wayLenM / 25.0, 1.0) else 1.0

    private var cachedKeptSource: Track? = null
    private var cachedKeptHop: FleetHop? = null

    fun hopFrac(tNow: Double): Double {
        val span = arr - dep
        val raw =
            if (hasFrac && t != null) {
                frac + (if (span > 0.0) (tNow - t) / span else 0.0)
            } else {
                if (span > 0.0) (tNow - dep) / span else if (tNow >= arr) 1.0 else 0.0
            }
        return if (raw.isFinite()) raw.coerceIn(0.0, 1.0) else 0.0
    }

    fun shareAt(tNow: Double): Double = wayShare(motionModel, arr - dep, hopFrac(tNow))

    fun rateAt(tNow: Double): Double = max(0.0, shareAt(tNow + 1.0) - shareAt(tNow))

    /**
     * Keep an earlier answer's way geometry while adopting this answer's times, motion and onward hop
     * (apps/web/src/live.ts keepWay).
     */
    fun withKeptTrack(kept: Track): FleetHop {
        if (kept === track) return this
        if (cachedKeptSource === kept) return requireNotNull(cachedKeptHop)
        return FleetHop(
                owner = owner,
                hasHop = hasHop,
                standing = standing,
                from = from,
                to = to,
                nextSeq = nextSeq,
                dep = dep,
                arr = arr,
                hasFrac = hasFrac,
                frac = frac,
                t = t,
                track = kept,
                motionModel = motionModel,
                behind = behind,
                ahead = ahead,
                fromMark = fromMark,
                toMark = toMark,
                point = point,
                hasPoint = hasPoint,
                goesOn = goesOn,
                onwardPhase = onwardPhase,
            )
            .also {
                cachedKeptSource = kept
                cachedKeptHop = it
            }
    }
}

private fun track(
    way: HopWay,
    from: Coord? = null,
    to: Coord? = null,
    full: List<Coord>? = null,
    startMark: Coord? = null,
    endMark: Coord? = null,
): Track? {
    fun joined(line: List<Coord>, shape: HopWay): Track? {
        val a = startMark?.takeIf { (!shape.hasSpan() || shape.span.start <= 0) && metres(it, line.first()) <= 5.0 }
        val b = endMark?.takeIf { (!shape.hasSpan() || shape.span.end >= 1) && metres(it, line.last()) <= 5.0 }
        val points =
            if (a == null && b == null) line
            else
                line.toMutableList().apply {
                    if (a != null) this[0] = a
                    if (b != null) this[lastIndex] = b
                }
        return Track(points, shape).takeIf { it.valid }
    }
    val decoded = decodePath(way.path, HOP_PRECISION)
    if (decoded.size >= 2 && decoded.all { it.usable() }) {
        joined(decoded, way)?.let {
            return it
        }
    }
    if (full != null && full.size >= 2 && full.all { it.usable() }) {
        joined(full, way.toBuilder().clearSpan().build())?.let {
            return it
        }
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

private fun cabWeight(distance: Double) = if (distance >= 100.0) 0.0 else (1 + cos(Math.PI * distance / 100.0)) / 2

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
    internal val sourceTrip: Trip? = null,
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
    private val hasEndpoints = vehicle.from.usable() && vehicle.to.usable()
    internal val road = vehicle.line.mode == Mode.MODE_BUS || vehicle.line.mode == Mode.MODE_ON_DEMAND
    internal val rail = vehicle.line.mode.onRails()
    private val originBar = details?.cabMark(vehicle.line, vehicle.from)
    private val targetBar = details?.cabMark(vehicle.line, vehicle.to)
    private val onwardBar = details?.cabMark(vehicle.line, vehicle.onward.to)

    init {
        val trip = sourceTrip?.takeIf { it.path.isNotBlank() }?.let { TripTracks(it, vehicle) }
        previous = track(vehicle.behind, full = trip?.behind, endMark = originBar)?.takeIf { it.endsAtStop }
        current = track(vehicle.way, vehicle.from, vehicle.to, trip?.current, originBar, targetBar)
        next =
            if (vehicle.hasOnward())
                track(vehicle.onward.way, vehicle.to, vehicle.onward.to, trip?.onward, targetBar, onwardBar)
            else null
    }

    private val hasPoint = vehicle.hasPoint() && vehicle.point.usable()
    private val initial = if (hasPoint) vehicle.point else vehicle.from
    private val fallbackBearing = Math.toRadians(vehicle.heading.toDouble().takeIf { it.isFinite() } ?: 0.0)
    private val departure = vehicle.dep.toUInt().toDouble()
    private val arrival = vehicle.arr.toUInt().toDouble()
    private val span = arrival - departure
    private val answer =
        engineTime?.takeIf { it != 0 }?.toUInt()?.toDouble() ?: (departure + max(span, 0.0) * vehicle.frac)
    internal val answerTime: Double
        get() = answer

    private val here = approach(vehicle.to, details)
    private val there = if (next == null) null else approach(vehicle.onward.to, details)
    // With neither a direction nor a way the line badge can still be shown at the reported point.
    val hasDirection =
        current != null || previous != null || next != null || (vehicle.hasHeading() && vehicle.heading.isFinite())

    private val initialHop: FleetHop
    private val dwellHop: FleetHop?
    private val onwardHop: FleetHop?

    init {
        val leaving = next?.takeIf { it.startsAtStop }
        initialHop =
            FleetHop(
                owner = this,
                hasHop = hasEndpoints,
                standing = !hasEndpoints || atStop,
                from = vehicle.from,
                to = vehicle.to,
                nextSeq = vehicle.nextSeq,
                dep = departure,
                arr = arrival,
                hasFrac = true,
                frac = vehicle.frac.toDouble(),
                t = answer,
                track = if (!atStop) current else null,
                motionModel = if (!atStop && current != null) current.way.motion else Motion.getDefaultInstance(),
                behind = if (atStop || current?.startsAtStop == true) previous else null,
                ahead = if (atStop || current?.endsAtStop == true) leaving else null,
                fromMark = originBar,
                toMark = targetBar,
                point = initial,
                hasPoint = hasPoint,
                goesOn = false,
                onwardPhase = false,
            )
        if (hasEndpoints && vehicle.hasOnward() && next != null) {
            val stop = if (atStop) vehicle.from else vehicle.to
            val onwardDep = vehicle.onward.dep.toUInt().toDouble()
            val onwardArr = vehicle.onward.arr.toUInt().toDouble()
            val onwardSeq =
                when {
                    vehicle.onward.nextSeq > vehicle.nextSeq -> vehicle.onward.nextSeq
                    vehicle.onward.nextSeq != 0 -> vehicle.onward.nextSeq
                    else -> vehicle.nextSeq + 1
                }
            dwellHop =
                if (atStop) {
                    FleetHop(
                        owner = this,
                        hasHop = true,
                        standing = true,
                        from = stop,
                        to = stop,
                        nextSeq = vehicle.nextSeq,
                        dep = onwardDep,
                        arr = arrival,
                        hasFrac = false,
                        frac = 0.0,
                        t = null,
                        track = null,
                        motionModel = Motion.getDefaultInstance(),
                        behind = previous,
                        ahead = leaving,
                        fromMark = targetBar,
                        toMark = targetBar,
                        point = initial,
                        hasPoint = hasPoint,
                        goesOn = false,
                        onwardPhase = false,
                    )
                } else {
                    val arrivedEnd = current?.takeIf { it.endsAtStop }
                    FleetHop(
                        owner = this,
                        hasHop = true,
                        standing = true,
                        from = stop,
                        to = stop,
                        nextSeq = vehicle.nextSeq,
                        dep = onwardDep,
                        arr = arrival,
                        hasFrac = false,
                        frac = 0.0,
                        t = null,
                        track = null,
                        motionModel = Motion.getDefaultInstance(),
                        behind = arrivedEnd ?: previous,
                        ahead = leaving,
                        fromMark = targetBar,
                        toMark = targetBar,
                        point = arrivedEnd?.endPoint ?: stop,
                        hasPoint = false,
                        goesOn = false,
                        onwardPhase = false,
                    )
                }
            val onwardTo = vehicle.onward.to
            onwardHop =
                FleetHop(
                    owner = this,
                    hasHop = stop.usable() && onwardTo.usable(),
                    standing = stop == onwardTo,
                    from = stop,
                    to = onwardTo,
                    nextSeq = onwardSeq,
                    dep = onwardDep,
                    arr = onwardArr,
                    hasFrac = false,
                    frac = 0.0,
                    t = null,
                    track = if (stop == onwardTo) null else next,
                    motionModel = next.way.motion,
                    behind =
                        if (next.startsAtStop)
                            (if (atStop) previous else (current?.takeIf { it.endsAtStop } ?: previous))
                        else null,
                    ahead = null,
                    fromMark = targetBar,
                    toMark = onwardBar,
                    point = stop,
                    hasPoint = false,
                    goesOn = true,
                    onwardPhase = true,
                )
        } else {
            dwellHop = null
            onwardHop = null
        }
    }

    /** The ways this answer knows, as far as they lead to a stop. */
    internal fun ways(): List<FleetHop> = listOfNotNull(initialHop, onwardHop).filter { it.hasHop && it.track != null }

    private fun approach(point: Coord, details: PlatformDetails?): PlatformApproach? {
        if (!selected || vehicle.line.mode != Mode.MODE_RAIL || !point.usable()) return null
        return details?.signsAt(point)?.let { PlatformApproach(point, it) }
    }

    private fun onwardAt(now: Double) =
        next != null && (atStop || now >= arrival) && now >= vehicle.onward.dep.toUInt().toDouble()

    fun approachAt(seconds: Double): PlatformApproach? = if (onwardAt(answer + seconds)) there else here

    internal fun approachFor(hop: FleetHop): PlatformApproach? = if (hop.onwardPhase) there else here

    /** Active hop at [tNow] on the engine clock without per-frame allocation (apps/web/src/live.ts hopAt). */
    internal fun hopAt(tNow: Double): FleetHop {
        val onward = onwardHop
        if (onward == null || (!atStop && tNow < arrival)) return initialHop
        if (tNow < onward.dep) return dwellHop ?: initialHop
        return onward
    }

    /** Sample only the unshifted geographic point of [hop] at distance [share] into [out] at [start]. */
    internal fun samplePoint(hop: FleetHop, share: Double, prevTrack: Track?, out: DoubleArray, start: Int) {
        if (!hop.standing && hop.track != null) {
            hop.track.write(hop.track.distance(share.coerceIn(0.0, 1.0)), out, start)
            return
        }
        if (road) {
            val leaving = hop.ahead
            if (leaving != null) {
                leaving.write(0.0, out, start)
                return
            }
            val incoming = prevTrack?.takeIf { it.endsAtStop } ?: hop.behind
            if (incoming != null) {
                incoming.write(incoming.length, out, start)
                return
            }
        }
        out[start] = hop.point.lat
        out[start + 1] = hop.point.lon
    }

    /**
     * Write unshifted placement geometry for queue layout into [scratch] (length >= 6): `[0..1]` inset-adjusted centre
     * `(lat, lon)`, `[2..3]` rear `(lat, lon)`, `[4..5]` front `(lat, lon)`. Returns the tram cab stop inset in metres,
     * or [Double.NaN] when no track geometry exists.
     */
    internal fun samplePose(hop: FleetHop, share: Double, prevTrack: Track?, scratch: DoubleArray): Double {
        val line: Track
        val behind: Track?
        val ahead: Track?
        val position: Double
        if (!hop.standing && hop.track != null) {
            line = hop.track
            behind = if (line.startsAtStop) (prevTrack?.takeIf { it.endsAtStop } ?: hop.behind) else null
            ahead = if (line.endsAtStop) hop.ahead else null
            position = line.distance(share.coerceIn(0.0, 1.0))
        } else {
            val incoming = prevTrack?.takeIf { it.endsAtStop } ?: hop.behind
            val leaving = hop.ahead
            line = incoming ?: leaving ?: return Double.NaN
            behind = null
            ahead = if (incoming != null) leaving else null
            position = incoming?.length ?: 0.0
        }
        val half = body.length / 2.0
        val inset = computeStopInset(hop, line, position, half)
        var center = position - inset
        if (road) {
            if (behind == null) center = half + easeAtStop(center - half, half)
            if (ahead == null && !hop.goesOn) {
                val limit = max(half, line.length - half)
                center = limit - easeAtStop(limit - center, half)
            }
        }
        writeAlong(line, behind, ahead, center, scratch, 0)
        writeAlong(line, behind, ahead, center - half, scratch, 2)
        writeAlong(line, behind, ahead, center + half, scratch, 4)
        return inset
    }

    /** Sample centre and all carriage joints for [hop] at distance [share], shifted back by [backM] metres. */
    internal fun sampleBody(
        hop: FleetHop,
        share: Double,
        prevTrack: Track?,
        backM: Double,
        out: DoubleArray,
        start: Int,
    ) {
        val line: Track?
        val behind: Track?
        val ahead: Track?
        val position: Double
        if (!hop.standing && hop.track != null) {
            line = hop.track
            behind = if (line.startsAtStop) (prevTrack?.takeIf { it.endsAtStop } ?: hop.behind) else null
            ahead = if (line.endsAtStop) hop.ahead else null
            position = line.distance(share.coerceIn(0.0, 1.0))
        } else {
            val incoming = prevTrack?.takeIf { it.endsAtStop } ?: hop.behind
            val leaving = hop.ahead
            line = incoming ?: leaving
            behind = null
            ahead = if (incoming != null) leaving else null
            position = incoming?.length ?: 0.0
        }
        if (line != null) {
            val half = body.length / 2.0
            val inset = computeStopInset(hop, line, position, half)
            var center = position - inset - backM
            if (road) {
                if (behind == null) center = half + easeAtStop(center - half, half)
                if (ahead == null && !hop.goesOn) {
                    val limit = max(half, line.length - half)
                    center = limit - easeAtStop(limit - center, half)
                }
            }
            val lineLen = line.length
            var segLine = -1
            var segBehind = -1
            var segAhead = -1
            if (hop.standing && hop.hasPoint && hop.toMark == null && !road && backM <= 0.01) {
                out[start] = hop.point.lat
                out[start + 1] = hop.point.lon
            } else {
                when {
                    center < 0.0 && behind != null ->
                        segBehind = behind.write(behind.length + center, out, start, segBehind)
                    center > lineLen && ahead != null -> segAhead = ahead.write(center - lineLen, out, start, segAhead)
                    else -> segLine = line.write(center, out, start, segLine)
                }
            }
            val cars = body.cars
            for (i in 0..cars) {
                val metres = center + body.joint(i)
                val idx = start + 2 + 2 * i
                when {
                    metres < 0.0 && behind != null ->
                        segBehind = behind.write(behind.length + metres, out, idx, segBehind)
                    metres > lineLen && ahead != null -> segAhead = ahead.write(metres - lineLen, out, idx, segAhead)
                    else -> segLine = line.write(metres, out, idx, segLine)
                }
            }
        } else {
            out[start] = hop.point.lat
            out[start + 1] = hop.point.lon
            val dy = cos(fallbackBearing) / METRES_PER_DEG
            val dx = sin(fallbackBearing) / (METRES_PER_DEG * cos(Math.toRadians(hop.point.lat)))
            for (i in 0..body.cars) {
                val offset = body.joint(i)
                out[start + 2 + 2 * i] = hop.point.lat + offset * dy
                out[start + 3 + 2 * i] = hop.point.lon + offset * dx
            }
        }
    }

    private fun computeStopInset(hop: FleetHop, line: Track, position: Double, half: Double): Double {
        if (hop.standing) return if (hop.toMark != null) half else 0.0
        if (hop.fromMark == null && hop.toMark == null) return 0.0
        val a = if (hop.fromMark != null && line.startsAtStop) cabWeight(position) else 0.0
        val b = if (hop.toMark != null && line.endsAtStop) cabWeight(line.length - position) else 0.0
        return half * min(1.0, a + b)
    }

    private fun writeAlong(line: Track, behind: Track?, ahead: Track?, metres: Double, out: DoubleArray, index: Int) {
        when {
            metres < 0.0 && behind != null -> behind.write(behind.length + metres, out, index)
            metres > line.length && ahead != null -> ahead.write(metres - line.length, out, index)
            else -> line.write(metres, out, index)
        }
    }

    /**
     * A board trip and the live fleet have independent answer times. Account for time in transit on the engine's clock,
     * falling back to time since receipt when an answer is unstamped.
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
            val dy = cos(fallbackBearing) / METRES_PER_DEG
            val dx = sin(fallbackBearing) / (METRES_PER_DEG * cos(Math.toRadians(initial.lat)))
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
    val v =
        Vehicle.newBuilder()
            .setLine(line)
            .setHeadsign(headsign)
            .setTripId(tripId)
            .setServiceDate(serviceDate)
            .setLive(live)
            .setFrom(from)
            .setTo(to)
            .setArr(arrives ?: 0)
            .setDep(leaves ?: 0)
            .setFrac(p.frac)
            .setBasis(p.basis)
            .setNextSeq(next?.seq ?: p.nextSeq)
            .setNextStop(next?.quay?.stationName.orEmpty())
    if (hasLiveInfo()) v.liveInfo = liveInfo
    if (!standing && p.hasWay()) v.way = p.way
    if (p.point.usable()) v.point = p.point
    if (p.hasHeading()) v.heading = p.heading
    val onward = if (standing) next else next?.let { end -> callsList.firstOrNull { !it.skipped && it.seq > end.seq } }
    val onwardDep = if (standing) leaves else next?.departure
    val onwardArr = onward?.arrival
    if (
        onward != null &&
            onward.quay.pos.usable() &&
            onwardDep != null &&
            onwardArr != null &&
            onwardArr.toUInt() > onwardDep.toUInt()
    ) {
        v.onward =
            Onward.newBuilder()
                .setNextSeq(onward.seq)
                .setDep(onwardDep)
                .setArr(onwardArr)
                .setTo(onward.quay.pos)
                .build()
    }
    return v.build()
}
