package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.course
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.updated
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.LiveWire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.LiveState
import kante.v1.ObservedKind
import kante.v1.Position
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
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

internal fun tripKey(tripId: String, date: String) = "$tripId|$date"

internal val RideLeg.key
    get() = tripKey(tripId, serviceDate)

/** A through train can acquire a new trip id while you stay in your seat. Only its last leg is an exit. */
internal fun Journey.exitIndex(start: Int): Int {
    val ride = parts().filterIsInstance<Part.Ride>().find { start in it.index until it.index + it.legs.size }
    return ride?.let { it.index + it.legs.lastIndex } ?: start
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

/** A trip's answer from GetTrip and when it came (ms, timetable clock). */
internal data class LiveTrip(val trip: Trip, val at: Long)

/** A walk from where you were: what is behind you of it, and when you get to its end. */
internal data class Reroute(val walked: List<FollowWire.WalkedPiece>, val etaMs: Long? = null)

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
}

internal class FootStep(
    override val index: Int,
    val walk: Walk,
    override val line: List<LL>,
    override val cum: DoubleArray,
    /** How many of `line`'s points are of a part already walked before a reroute: GPS is not snapped onto them. */
    val walkedPoints: Int,
    val behind: List<FollowWire.WalkedPiece>,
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
    /** It leaves no time for the next ride. */
    val missed: Boolean,
) : Step()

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

    fun live(now: Long): Boolean {
        val start = first ?: return false
        val poll = LiveWire.Poll(now = now / 1000.0, start = start / 1000.0, end = (end ?: start) / 1000.0)
        return LiveWire.poll(poll)?.active == true
    }
}

/** Writes a trip's answer into the ride's stop calls (times, boarding point, skipped), by seq. */
internal fun applyTrip(leg: RideLeg, trip: Trip): RideLeg {
    if (trip.tripId != leg.tripId || trip.serviceDate != leg.serviceDate) return leg
    return leg.updated(trip)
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

internal fun rideStep(i: Int, leg: RideLeg, live: LiveTrip?, decode: (String) -> List<LL>): RideStep {
    val stops = listOf(leg.from) + leg.intermediateList + listOf(leg.to)
    val path = if (leg.path.isNotEmpty()) decode(leg.path) else emptyList()
    val hasWay = path.size > 1 && leg.pathAtCount == stops.size && leg.pathAtList.all { it in path.indices }
    val line = if (hasWay) path else stops.places()
    val cum = Geo.cumKm(line)
    val kms = DoubleArray(stops.size) { k -> cum.getOrNull(if (hasWay) leg.getPathAt(k) else k) ?: 0.0 }
    return RideStep(i, leg, stops, line, cum, kms, live)
}

/** One point for each stop. One whose place is not known counts as where the last one is. */
private fun List<StopCall>.places(): List<LL> {
    val known = map { c -> c.quay.takeIf { it.hasPos() }?.pos?.ll() }
    var last = known.firstNotNullOfOrNull { it } ?: return emptyList()
    return known.map { p -> (p ?: last).also { last = it } }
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
    val schedule =
        journey
            .course(setOut = true, etas = reroutes.mapNotNull { (i, r) -> r.etaMs?.let { i to it } }.toMap())
            ?.legs
            .orEmpty()
    val steps = legs.mapIndexed { i, l ->
        rides[i]
            ?: run {
                val w = l.walk
                val re = reroutes[i]
                var own = decode(w.geometry)
                if (own.isEmpty())
                    own =
                        listOfNotNull(w.from.takeIf { it.hasPos() }?.pos?.ll(), w.to.takeIf { it.hasPos() }?.pos?.ll())
                val behind = re?.walked.orEmpty()
                val walked = behind.flatMap { p -> p.points.map { it.ll() } }
                val line = walked + own
                val cum = Geo.cumKm(line)
                val o = walked.size
                val guessed = ArrayList<ClosedFloatingPointRange<Double>>()
                var from = 0
                for (p in behind) {
                    if (p.guess && p.points.size > 1) guessed += cum[from]..cum[from + p.points.lastIndex]
                    from += p.points.size
                }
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
                val timing = schedule.getOrNull(i)
                val t0 = timing?.start?.times(1000)?.toLong() ?: secs(w.dep)
                val t1 = timing?.until?.times(1000)?.toLong() ?: secs(w.arr)
                val eta = timing?.eta?.times(1000)?.toLong()
                val walkMs = ((timing?.finish?.times(1000)?.toLong() ?: t1) - t0).coerceAtLeast(0)
                val routed = !w.approximate && own.size > 1 && (w.hasNetwork() || w.geometry.isNotEmpty())
                FootStep(
                    index = i,
                    walk = w,
                    line = line,
                    cum = cum,
                    walkedPoints = o,
                    behind = behind,
                    routed = routed,
                    guessed = guessed,
                    t0 = t0,
                    t1 = t1,
                    walkMs = walkMs,
                    nextRide = timing?.next,
                    final = timing?.finalWalk == true,
                    etaMs = eta,
                    missed = timing?.missed == true,
                )
            }
    }
    return TripModel(journey, steps, version)
}

private val Trip.isLive
    get() = liveInfo.state == LiveState.LIVE_STATE_OBSERVED || liveInfo.state == LiveState.LIVE_STATE_PREDICTED

private fun Position.input() =
    LiveWire.Position(
        state = stateValue,
        seq = seq,
        nextSeq = if (hasNextSeq()) nextSeq else null,
        frac = frac.toDouble(),
        dep = if (hasDep()) secs(dep) / 1000.0 else null,
        arr = if (hasArr()) secs(arr) / 1000.0 else null,
        t = secs(t) / 1000.0,
        motion =
            way.takeIf { it.hasMotion() }
                ?.motion
                ?.let {
                    LiveWire.HopMotion(
                        accel = it.accel.toDouble(),
                        brake = it.brake.toDouble(),
                        cruise = it.cruise.toDouble(),
                        lenM = it.lenM.toDouble(),
                    )
                },
    )

/** Where a ride's vehicle is, km along the ride's line. null: it is not on this part of its trip. */
internal fun vehicleKm(r: RideStep, now: Long): Double? {
    val at = r.stops.withIndex().associate { (k, c) -> c.seq to k }
    val run =
        r.live
            ?.takeIf { it.trip.hasPosition() }
            ?.let { live ->
                LiveWire.Run(
                    first = 0,
                    age = (now - live.at) / 1000.0,
                    live = live.trip.isLive,
                    position = live.trip.position.input(),
                    calls =
                        live.trip.callsList.map { c ->
                            LiveWire.Passing(
                                seq = c.seq,
                                arr = c.arrMs()?.div(1000.0),
                                dep = c.depMs()?.div(1000.0),
                                skipped = c.skipped,
                                stop = at[c.seq],
                            )
                        },
                )
            }
    val stops =
        r.stops.mapIndexed { k, c ->
            LiveWire.Halt(
                km = r.stopKm[k],
                arr = c.arrMs()?.div(1000.0),
                dep = c.depMs()?.div(1000.0),
                skipped = c.skipped,
            )
        }
    return LiveWire.vehicle(LiveWire.Vehicle(now = now / 1000.0, stops = stops, legs = listOfNotNull(run)))?.km
}
