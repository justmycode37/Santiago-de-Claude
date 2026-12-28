package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.ObservedKind
import kante.v1.PositionState
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkKind
import kotlin.math.max
import kotlin.math.min

internal fun Coord.ll() = LL(lat, lon)

internal fun LL.coord(): Coord = app.omniroute.santiago.kante.coord(lat, lon)

internal fun decodeLL(encoded: String, precision: Int = 7): List<LL> = decodePath(encoded, precision).map { it.ll() }

/** uint32 Unix seconds → ms (Java sees uint32 as a signed int). */
internal fun secs(v: Int): Long = Integer.toUnsignedLong(v) * 1000

/** Expected (live, else timetabled) times of a stop call, ms. */
internal fun StopCall.depMs(): Long? =
    when {
        hasDep() -> secs(dep)
        hasAimedDep() -> secs(aimedDep)
        else -> null
    }

internal fun StopCall.arrMs(): Long? =
    when {
        hasArr() -> secs(arr)
        hasAimedArr() -> secs(aimedArr)
        else -> null
    }

internal fun StopCall.aimedDepMs(): Long? = if (hasAimedDep()) secs(aimedDep) else null

internal fun StopCall.aimedArrMs(): Long? = if (hasAimedArr()) secs(aimedArr) else null

internal fun tripKey(tripId: String, date: String) = "$tripId|$date"

internal val RideLeg.key
    get() = tripKey(tripId, serviceDate)

/** A through train can acquire a new trip id while you stay in your seat. Only its last leg is an exit. */
internal fun Journey.exitIndex(start: Int): Int {
    var i = start
    while (i + 1 < legsCount && getLegs(i + 1).hasRide() && getLegs(i + 1).ride.stayOnBoard) i++
    return i
}

/** Can this sequence still be boarded and exited? An intermediate through stop is not an exit. */
internal fun Journey.availableRide(start: Int): Boolean {
    val first = legsList.getOrNull(start)?.takeIf { it.hasRide() }?.ride ?: return false
    if (!first.onboard && !first.stayOnBoard && first.from.skipped) return false
    val end = exitIndex(start)
    return !getLegs(end).ride.to.skipped && (start..end).none { getLegs(it).ride.cancelled }
}

internal val RideStep.cancelled: Boolean
    get() = leg.cancelled || live?.trip?.cancelled == true

/** A skipped stop matters for this instruction only when boarding or alighting there. */
internal fun TripModel.skipsEndpoint(r: RideStep): Boolean =
    (!r.leg.stayOnBoard && !r.leg.onboard && r.leg.from.skipped) ||
        (r.leg.to.skipped && journey.exitIndex(r.index) == r.index)

internal fun TripModel.canAlight(r: RideStep): Boolean {
    if (journey.exitIndex(r.index) != r.index) return false
    var leg = r
    while (true) {
        if (leg.cancelled || skipsEndpoint(leg)) return false
        if (!leg.leg.stayOnBoard) return true
        leg = steps.getOrNull(leg.index - 1) as? RideStep ?: return true
    }
}

/** A trip's answer from GetTrip and when it came (ms, timetable clock). */
internal data class LiveTrip(val trip: Trip, val at: Long)

/**
 * A walk rerouted from where you were: the part already walked (not snapped onto again) and when you get to its end.
 */
internal data class Reroute(val walked: List<LL>, val etaMs: Long, val sPerM: Double = 1 / 1.3)

/**
 * One leg of the journey laid out for tracking: its line in travel order, its cumulative km, and its live times (ms).
 */
internal sealed class Step {
    abstract val index: Int
    abstract val line: List<LL>
    abstract val cum: DoubleArray
    abstract val t0: Long?
    abstract val t1: Long?
    val lengthKm: Double
        get() = if (cum.isEmpty()) 0.0 else cum.last()

    /** The fastest you can move on it (m/s): on foot, running for it, or on board by the line's mode. */
    abstract val topSpeed: Double
}

internal class RideStep(
    override val index: Int,
    val leg: RideLeg,
    /** from, intermediate…, to. */
    val stops: List<StopCall>,
    override val line: List<LL>,
    override val cum: DoubleArray,
    /** How far along the line (km) each of `stops` is. */
    val stopKm: DoubleArray,
    val live: LiveTrip?,
) : Step() {
    override val t0: Long?
        get() = stops.first().depMs()

    override val t1: Long?
        get() = stops.last().arrMs()

    override val topSpeed: Double
        get() =
            when (leg.line.mode) {
                Mode.MODE_RAIL,
                Mode.MODE_RACK -> 70.0
                Mode.MODE_BUS,
                Mode.MODE_TRAM,
                Mode.MODE_BOAT,
                Mode.MODE_CABLEWAY,
                Mode.MODE_FUNICULAR -> 28.0
                else -> 40.0
            }
}

internal class FootStep(
    override val index: Int,
    val walk: Walk,
    override val line: List<LL>,
    override val cum: DoubleArray,
    /** How many of `line`'s points are of a part already walked before a reroute: GPS is not snapped onto them. */
    val walkedPoints: Int,
    /** The engine routed it on real paths (not a straight guess): leaving it shows sooner, and it may be rerouted. */
    val routed: Boolean,
    /** Guessed stretches (km ranges along `line`): a straight line onto the network. */
    val guessed: List<ClosedFloatingPointRange<Double>>,
    override val t0: Long?,
    override val t1: Long?,
    /** How long the walk itself takes (ms); at a change the step goes on until the next ride leaves. */
    val walkMs: Long,
    /** The ride it leads to (step index), if any. */
    val nextRide: Int?,
    val final: Boolean,
    val etaMs: Long?,
) : Step() {
    override val topSpeed: Double
        get() = 7.0
}

internal class TripModel(val journey: Journey, val steps: List<Step>, val version: Int) {
    val km0 = DoubleArray(steps.size)
    val total: Double

    init {
        var t = 0.0
        steps.forEachIndexed { i, st ->
            km0[i] = t
            t += st.lengthKm
        }
        total = t
    }

    val first: Long?
        get() = steps.firstNotNullOfOrNull { it.t0 }

    val end: Long?
        get() = (steps.lastOrNull() as? FootStep)?.etaMs ?: steps.lastOrNull { it.t1 != null }?.t1

    val rides: List<RideStep>
        get() = steps.filterIsInstance<RideStep>()

    /** Where the trip's line ends. */
    val endPoint: LL?
        get() = steps.lastOrNull { it.line.isNotEmpty() }?.line?.last()

    /** The destination as a place: the last walk's end, else the last ride's boarding point. */
    val destination: LL?
        get() =
            when (val z = steps.lastOrNull()) {
                is FootStep -> z.walk.to.takeIf { it.hasPos() }?.pos?.ll()
                is RideStep -> z.stops.last().quay.takeIf { it.hasPos() }?.pos?.ll()
                null -> null
            }

    /** The trip is under way (or about to be): from 30 min before it starts to 30 min after it ends. */
    fun live(now: Long): Boolean {
        val a = first ?: return false
        val z = end ?: a
        return now >= a - 30 * 60_000 && now <= z + 30 * 60_000
    }
}

/** Writes a trip's answer into the ride's stop calls (times, boarding point, skipped), by seq. */
internal fun applyTrip(leg: RideLeg, trip: Trip): RideLeg {
    if (trip.tripId != leg.tripId || trip.serviceDate != leg.serviceDate) return leg
    val bySeq = trip.callsList.associateBy { it.seq }
    fun fresh(c: StopCall) = bySeq[c.seq] ?: c
    return leg.toBuilder()
        .setFrom(fresh(leg.from))
        .setTo(fresh(leg.to))
        .clearIntermediate()
        .addAllIntermediate(leg.intermediateList.map(::fresh))
        .setCancelled(trip.cancelled)
        .setLive(trip.live)
        .build()
}

/**
 * The journey with the live trips written into its rides (unchanged rides keep their objects). What the engine said of
 * it was by the times before: it goes with them.
 */
internal fun applyTrips(journey: Journey, trips: Map<String, LiveTrip>): Journey {
    if (trips.isEmpty()) return journey
    var changed = false
    val legs =
        journey.legsList.map { leg ->
            if (!leg.hasRide()) return@map leg
            val t = trips[leg.ride.key] ?: return@map leg
            val r = applyTrip(leg.ride, t.trip)
            if (r == leg.ride) leg
            else {
                changed = true
                Leg.newBuilder().setRide(r).build()
            }
        }
    if (!changed) return journey
    val b = journey.toBuilder().clearLegs().addAllLegs(legs).clearSaid()
    legs.firstOrNull()?.let { if (it.hasRide()) it.ride.from.depMs()?.let { t -> b.setDep((t / 1000).toInt()) } }
    legs.lastOrNull()?.let { if (it.hasRide()) it.ride.to.arrMs()?.let { t -> b.setArr((t / 1000).toInt()) } }
    return b.build()
}

/** The live trip's measured state at a ride's boarding stop: it left there (or was measured further on). */
internal fun rideGoneMeasured(r: RideStep): Boolean {
    val info = r.live?.trip?.liveInfo ?: return false
    if (!info.hasObservedSeq()) return false
    val seq = r.leg.from.seq
    return info.observedSeq > seq ||
        (info.observedSeq == seq &&
            (info.observedKind == ObservedKind.OBSERVED_KIND_DEP ||
                info.observedKind == ObservedKind.OBSERVED_KIND_ARR_AND_DEP))
}

internal fun hasForecast(c: StopCall): Boolean = c.live

private fun rideStep(i: Int, leg: RideLeg, live: LiveTrip?, decode: (String) -> List<LL>): RideStep {
    val stops = listOf(leg.from) + leg.intermediateList + listOf(leg.to)
    var line = if (leg.path.isNotEmpty()) decode(leg.path) else emptyList()
    val fromPath = line.size >= 2
    if (!fromPath) line = decode(leg.geometry)
    if (line.size < 2) line = stops.filter { it.quay.hasPos() }.map { it.quay.pos.ll() }
    val cum = Geo.cumKm(line)
    val kms = DoubleArray(stops.size)
    if (fromPath && leg.pathAtCount == stops.size && leg.pathAtList.all { it in line.indices }) {
        leg.pathAtList.forEachIndexed { k, v -> kms[k] = cum[v] }
    } else {
        var j0 = 0
        stops.forEachIndexed { k, s ->
            if (!s.quay.hasPos() || line.size < 2) {
                kms[k] = if (k == 0) 0.0 else cum.lastOrNull() ?: 0.0
                return@forEachIndexed
            }
            val p = s.quay.pos.ll()
            var bestD = Double.MAX_VALUE
            var bestJ = j0
            var bestKm = cum.last()
            for (j in j0 until line.size - 1) {
                val q = Geo.projectOnSeg(p, line[j], line[j + 1])
                if (q.d < bestD) {
                    bestD = q.d
                    bestJ = j
                    bestKm = cum[j] + q.t * (cum[j + 1] - cum[j])
                }
                if (q.d < 40) break // the line runs through every stop: the first pass, not a later one nearby
            }
            j0 = bestJ
            kms[k] = bestKm
        }
    }
    return RideStep(i, leg, stops, line, cum, kms, live)
}

/**
 * The first walk keeps the leave time shown in the plan and used by the reminder. Transfers and the last walk start at
 * the previous ride's live arrival. A rerouted walk keeps the part already walked in front of its line and ends at its
 * ETA.
 */
internal fun buildModel(
    journey: Journey,
    trips: Map<String, LiveTrip>,
    reroutes: Map<Int, Reroute>,
    version: Int,
    decode: (String) -> List<LL> = { decodeLL(it) },
): TripModel {
    val legs = journey.legsList
    val rides = arrayOfNulls<RideStep>(legs.size)
    legs.forEachIndexed { i, l -> if (l.hasRide()) rides[i] = rideStep(i, l.ride, trips[l.ride.key], decode) }
    val steps = legs.mapIndexed { i, l ->
        rides[i]
            ?: run {
                val w = l.walk
                val re = reroutes[i]
                var own = decode(w.geometry)
                if (own.isEmpty())
                    own =
                        listOfNotNull(w.from.takeIf { it.hasPos() }?.pos?.ll(), w.to.takeIf { it.hasPos() }?.pos?.ll())
                val walked = re?.walked.orEmpty()
                val line = walked + own
                val cum = Geo.cumKm(line)
                val o = walked.size
                val guessed = ArrayList<ClosedFloatingPointRange<Double>>()
                if (own.size > 1) {
                    val z = o + own.size - 1
                    if (w.approximate) guessed += cum[o]..cum[z]
                    else {
                        if (w.hasApproxStart() && w.approxStart > 0)
                            guessed += cum[o]..cum[o + min(w.approxStart, own.size - 1)]
                        if (w.hasApproxEnd() && w.approxEnd < own.size - 1)
                            guessed += cum[o + max(0, w.approxEnd)]..cum[z]
                    }
                }
                val prev = (i - 1 downTo 0).firstNotNullOfOrNull { rides[it] }
                val next = (i + 1 until legs.size).firstNotNullOfOrNull { rides[it] }
                val durMs = max(0, w.durationS).toLong() * 1000
                val plannedDep = secs(w.dep)
                val t0: Long
                var t1: Long
                when {
                    prev != null && prev.t1 != null -> {
                        // (on from a place on the way: after the stay there)
                        val free =
                            when {
                                w.kind != WalkKind.WALK_KIND_FROM_VIA -> 0
                                next == null && journey.said.hasFreeAt() -> journey.said.freeAt
                                else -> w.dep
                            }
                        t0 = max(prev.t1!!, secs(free))
                        t1 = t0 + durMs
                    }
                    // Once under way: a delay can shrink again. Wait for the ride at the platform.
                    next != null -> {
                        t0 = plannedDep
                        t1 = t0 + durMs
                    }
                    else -> {
                        t0 = plannedDep
                        t1 = secs(w.arr).takeIf { it > 0 } ?: (t0 + durMs)
                    }
                }
                val eta = re?.etaMs?.takeUnless { w.directionsUnavailable }
                if (eta != null) t1 = max(t0, eta)
                val walkMs = t1 - t0
                // at a change you wait on the platform until the next ride leaves
                if (prev != null && next != null) next.t0?.let { t1 = max(t1, it) }
                val routed = !w.approximate && own.size > 1 && (w.hasNetwork() || w.geometry.isNotEmpty())
                FootStep(
                    index = i,
                    walk = w,
                    line = line,
                    cum = cum,
                    walkedPoints = o,
                    routed = routed,
                    guessed = guessed,
                    t0 = t0,
                    t1 = t1,
                    walkMs = walkMs,
                    nextRide = next?.index,
                    final =
                        next == null &&
                            (w.kind == WalkKind.WALK_KIND_EGRESS ||
                                w.kind == WalkKind.WALK_KIND_DIRECT ||
                                prev != null),
                    etaMs = eta,
                )
            }
    }
    return TripModel(journey, steps, version)
}

/**
 * Where a ride's vehicle is (km along the ride's line) at `now`: by the engine's position when it is fresh and on this
 * ride, else from the ride's live stop times. null when it is not on this part of its route.
 */
internal fun vehicleKm(r: RideStep, now: Long): Double? = engineKm(r, now) ?: timedKm(r, now)

private fun engineKm(r: RideStep, now: Long): Double? {
    val live = r.live ?: return null
    if (now - live.at > 180_000) return null
    val pos = live.trip.position ?: return null
    val idx = r.stops.withIndex().associate { (k, c) -> c.seq to k }
    return when (pos.state) {
        PositionState.POSITION_STATE_AT -> {
            val k = idx[pos.seq] ?: return null
            // its departure has passed: the times know better where it is now
            if (pos.hasDep() && now > secs(pos.dep) + 30_000) null else r.stopKm[k]
        }
        PositionState.POSITION_STATE_BETWEEN -> {
            val a = idx[pos.seq] ?: return null
            val b = idx[if (pos.hasNextSeq()) pos.nextSeq else pos.seq + 1] ?: return null
            val frac =
                if (pos.hasDep() && pos.hasArr() && pos.arr != pos.dep) {
                    val f = (now - secs(pos.dep)).toDouble() / (secs(pos.arr) - secs(pos.dep))
                    if (f > 1.05) return null // got there since: by the times
                    f.coerceIn(0.0, 1.0)
                } else pos.frac.toDouble().coerceIn(0.0, 1.0)
            r.stopKm[a] + (r.stopKm[b] - r.stopKm[a]) * frac
        }
        else -> null
    }
}

/** From its live stop times: at a stop while it is due there, else between two in proportion to time. */
internal fun timedKm(r: RideStep, now: Long): Double? {
    data class T(val km: Double, val a: Long, val d: Long)
    val pts =
        r.stops.mapIndexedNotNull { m, c ->
            if (c.skipped) return@mapIndexedNotNull null
            val a = c.arrMs() ?: c.depMs() ?: return@mapIndexedNotNull null
            val d = c.depMs() ?: a
            T(r.stopKm[m], a, d)
        }
    if (pts.size < 2 || now < pts.first().d || now > pts.last().a) return null
    for (n in 0 until pts.size - 1) {
        val p = pts[n]
        val q = pts[n + 1]
        if (now <= p.d) return p.km
        if (now < q.a) return p.km + (q.km - p.km) * ((now - p.d).toDouble() / max(1L, q.a - p.d))
    }
    return pts.last().km
}
