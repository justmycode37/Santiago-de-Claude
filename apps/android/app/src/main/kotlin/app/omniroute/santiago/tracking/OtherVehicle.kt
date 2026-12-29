package app.omniroute.santiago.tracking

import kante.v1.BBox
import kante.v1.Journey
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min

/**
 * The vehicles around you that may be the one you are on, as candidates for RideDetect: the port of nearTrips() and
 * candidateOf() in apps/web/src/app/pill.ts. Vehicles answers with every vehicle in a box; their positions are worked
 * out from live stop times, so a fast one can be a kilometre off where it really is. They are therefore picked by how
 * near you are to its way (the hop it is on, the one after and the one before), going your way, not by where they are
 * drawn. Pure.
 */
internal object NearbyTrips {
    /** A vehicle picked: its trip, metres from you to its way, and the way it goes (deg). */
    data class Pick(val tripId: String, val serviceDate: String, val d: Double, val heading: Double?)

    /**
     * What picks() found: the trips to ask for (best first), and whether too many go your way right beside you to look
     * at all of them (a station's throat).
     */
    data class Picked(val picks: List<Pick>, val crowded: Boolean)

    /** Half the side of the box to ask about (m): two minutes of travel at your speed, 900 m to 3 km. */
    fun halfFor(speedMs: Double): Double = min(3000.0, max(900.0, speedMs * 120))

    fun boxAround(here: LL, halfM: Double): BBox {
        val sw = GpsFilter.offset(here, -halfM, -halfM)
        val ne = GpsFilter.offset(here, halfM, halfM)
        return BBox.newBuilder().setSouthWest(sw.coord()).setNorthEast(ne.coord()).build()
    }

    // metres from p to a vehicle's way between two stops: its encoded path (precision 5) where it has one, else the
    // straight line
    private fun toHop(p: LL, a: LL, b: LL, path: String?): Double {
        var cs = listOf(a, b)
        if (!path.isNullOrEmpty())
            runCatching { decodeLL(path, 5) }.getOrNull()?.takeIf { it.size > 1 }?.let { cs = it }
        return Geo.projectOnto(cs, Geo.cumKm(cs), p)?.d ?: Double.POSITIVE_INFINITY
    }

    /**
     * The trips of the vehicles around `here` that may be the one you are on, best (nearest its way) first. `heading`:
     * the way you go, when the fixes tell it (vehicles going another way than that are left out); `max`: how many to
     * ask for. Extra journeys (not in the timetable) cannot be planned from on board and are left out.
     */
    fun picks(here: LL, heading: Double?, vehicles: List<Vehicle>, max: Int): Picked {
        val all =
            vehicles
                .filter { !it.extra && it.hasFrom() && it.hasTo() }
                .map { v ->
                    val from = v.from.ll()
                    val to = v.to.ll()
                    val onTo = if (v.hasOnward() && v.onward.hasTo()) v.onward.to.ll() else null
                    val d =
                        listOfNotNull(
                                toHop(here, from, to, v.way.takeIf { v.hasWay() && it.hasPath() }?.path),
                                onTo?.let {
                                    toHop(here, to, it, v.onward.way.takeIf { v.onward.hasWay() && it.hasPath() }?.path)
                                },
                                if (v.hasBehind() && v.behind.hasPath()) toHop(here, from, from, v.behind.path)
                                else null,
                                if (v.hasPoint()) Geo.distM(here, v.point.ll()) else null,
                            )
                            .minOrNull() ?: Double.POSITIVE_INFINITY
                    val standing = from == to
                    val hd: Double? =
                        when {
                            v.hasHeading() -> v.heading.toDouble()
                            standing -> onTo?.let { Geo.bearingDeg(to, it) }
                            else -> Geo.bearingDeg(from, to)
                        }
                    Triple(v, d, hd)
                }
        val ok =
            all.filter { (_, d, hd) ->
                    d <= NEAR_WAY_M && (heading == null || hd == null || Geo.turnDeg(hd, heading) <= MAX_TURN)
                }
                .sortedBy { it.second }
        val picks = ok.take(max).map { (v, d, hd) -> Pick(v.tripId, v.serviceDate, d, hd) }
        return Picked(picks, crowded = ok.count { it.second <= 150 } > max)
    }

    /**
     * Which way the fixes go now (deg): the course the phone gives with the newest fix while it moves (1 m/s at least),
     * else when they moved far enough over the last 20 s to tell (more than both fixes' accuracy, 30 m at least); else
     * null. A coarse fix, hundreds of metres out, says nothing of which way you go.
     */
    fun headingOf(win: List<Fix>): Double? {
        val z = win.lastOrNull() ?: return null
        if (z.acc > 50) return null
        z.bearing?.let { if ((z.speed ?: 0f) >= 1f) return it.toDouble() }
        val a = win.firstOrNull { it.t >= z.t - 20_000 && it.acc <= 50 } ?: return null
        val d = Geo.distM(a.ll, z.ll)
        if (a === z || d < 30 || d <= a.acc + z.acc) return null
        return Geo.bearingDeg(a.ll, z.ll)
    }

    /**
     * A trip of the engine (GetTrip) as a candidate: its way and every stop it stops at today (those it skips left
     * out), their expected times. null: under two stops, or cancelled.
     */
    fun candidateOf(trip: Trip): RideDetect.Candidate? {
        val calls = trip.callsList
        if (calls.size < 2 || trip.cancelled) return null
        var path =
            if (trip.path.isNotEmpty()) runCatching { decodeLL(trip.path) }.getOrNull().orEmpty() else emptyList()
        val kms: DoubleArray
        if (
            trip.pathAtCount == calls.size &&
                path.size > 1 &&
                trip.pathAtList.all { it in path.indices } &&
                trip.pathAtList.zipWithNext().all { (a, b) -> a <= b }
        ) {
            val cum = Geo.cumKm(path)
            kms = DoubleArray(calls.size) { cum[trip.getPathAt(it)] }
        } else {
            path = calls.filter { it.quay.hasPos() }.map { it.quay.pos.ll() }
            if (path.size < 2) return null
            val cum = Geo.cumKm(path)
            // (a call without a position takes the place before it)
            var k = 0
            kms =
                DoubleArray(calls.size) { i ->
                    if (calls[i].quay.hasPos()) cum[min(k++, cum.size - 1)]
                    else if (k > 0) cum[min(k - 1, cum.size - 1)] else 0.0
                }
        }
        val stops = calls.mapIndexedNotNull { i, c ->
            if (c.skipped) null else RideDetect.Stop(c.seq, kms[i], c.arrMs()?.div(1000), c.depMs()?.div(1000))
        }
        if (stops.size < 2) return null
        return RideDetect.Candidate(
            tripKey(trip.tripId, trip.serviceDate),
            planned = false,
            live = calls.any { it.live },
            path = path,
            stops = stops,
        )
    }

    /** A vehicle whose way passes within this far of you (m), and may go up to this many degrees from your way. */
    const val NEAR_WAY_M = 400.0
    const val MAX_TURN = 100.0
}

/** Alternates to the journey: "Looks like you are on the 10: update route?" */
internal class OtherVehicleDetector {
    /** What check() found. */
    data class Check(
        /** Moving like a vehicle. */
        val moving: Boolean = false,
        /** The planned rides settle it (or another trip fits as well): nothing to look around for. */
        val settled: Boolean = false,
        /** The answer over the planned rides and the vehicles around you. */
        val decision: RideDetect.Decision? = null,
        /** The trip named twice in a row, not dismissed, not one the engine had no sensible journey from. */
        val proposal: Proposal? = null,
        /** Something fits (or may): keep looking around often; false: look less often. */
        val hit: Boolean = false,
    )

    data class Proposal(val cand: RideDetect.Candidate, val match: RideDetect.Match)

    private var seen: RideDetect.Seen? = null
    private var lastAt = 0L
    private var last = Check()
    private val dismissed = HashSet<String>()
    private val failed = HashMap<String, Long>()

    /** Forget what was seen (a new trip, or the fixes were lost). */
    fun reset() {
        clockChanged()
        dismissed.clear()
    }

    /** Observation timestamps belonged to the old clock. User dismissals remain intentional. */
    fun clockChanged() {
        seen = null
        lastAt = 0
        last = Check()
        failed.clear()
    }

    /** You said no: leave that vehicle alone for the rest of the trip. */
    fun dismiss(key: String) {
        dismissed += key
    }

    /** The engine had no sensible journey from that trip: not again until `until` (ms). */
    fun failed(key: String, until: Long) {
        failed[key] = until
    }

    /** The same trip may now yield a different journey. Keep vehicles you explicitly declined muted. */
    fun routingChanged() {
        failed.clear()
    }

    fun blocked(key: String, now: Long) = key in dismissed || (failed[key] ?: 0) > now

    /** Whether `key` is a vehicle that was named, then dismissed. */
    fun isDismissed(key: String) = key in dismissed

    /**
     * Which vehicle are you on? `fixes`: the phone's own fixes (not the filtered ones), `planned`: the journey's own
     * rides, `near`: the trips of the vehicles around you (`nearOk`: they were asked for and the answer is in;
     * `crowded`: too many to tell). On a planned ride that fits better than any other trip could beat by RIVAL_S,
     * nothing more is asked. Only two answers in a row (15 s apart or more, of fixes) naming the same trip are
     * believed.
     */
    fun check(
        fixes: List<Fix>,
        planned: List<RideDetect.Candidate>,
        near: List<RideDetect.Candidate>,
        nearOk: Boolean,
        crowded: Boolean,
        now: Long,
    ): Check {
        val win = RideDetect.recentFixes(fixes, now)
        if (RideDetect.motion(win, now) == null) {
            seen = null
            return Check().also { last = it }
        }
        val at = win.last().t
        if (at <= lastAt) return last.copy(proposal = null) // no new fix: a timer tick, not a second answer
        lastAt = at
        val local = RideDetect.decide(fixes, planned, now)
        if (
            (local is RideDetect.Decision.Planned && local.score < RideDetect.RIVAL_S) ||
                local is RideDetect.Decision.Unsure
        ) {
            seen = null
            return Check(moving = true, settled = true, decision = local).also { last = it }
        }
        // A planned journey only covers the portion where you meant to ride. Its complete live trip
        // can still explain later fixes if you stayed on past your stop. A through train changing its
        // trip id is a planned continuation, so that boundary must not prompt an alternative.
        val plannedKeys = planned.associateBy { it.key }
        val others =
            if (nearOk)
                near.filter { candidate ->
                    val mine = plannedKeys[candidate.key] ?: return@filter true
                    !mine.continues &&
                        (candidate.stops.lastOrNull()?.seq ?: 0) > (mine.stops.lastOrNull()?.seq ?: Int.MAX_VALUE)
                }
            else emptyList()
        val d = if (nearOk && crowded) RideDetect.Decision.Unsure else RideDetect.decide(fixes, planned + others, now)
        val hit = d is RideDetect.Decision.Unsure || (d is RideDetect.Decision.Ride && !blocked(d.cand.key, now))
        val (s, sure) = RideDetect.confirm(seen, d, at)
        seen = s
        val proposal =
            if (sure && d is RideDetect.Decision.Ride && !blocked(d.cand.key, now)) {
                val intendedExit = plannedKeys[d.cand.key]?.stops?.lastOrNull()?.seq
                if (intendedExit == null || (d.match.lastSeq >= intendedExit && d.match.nextSeq != null))
                    Proposal(d.cand, d.match)
                else null
            } else null
        return Check(moving = true, decision = d, proposal = proposal, hit = hit).also {
            last = it.copy(proposal = null)
        }
    }

    companion object {
        /**
         * A sensible way there from on board: it gets there no more than half an hour after the journey followed would
         * (or after now, when that one can no longer be made), and it does not have you get off at the next stop only
         * to ride back past where you were (the vehicle goes the wrong way; a change at the next stop onto a train that
         * goes on elsewhere is fine). Staying on a planned trip past its stop is always sensible: getting off and going
         * back is just what to do.
         */
        fun sensible(
            j: Journey,
            m: RideDetect.Match,
            key: String,
            plannedKeys: Set<String>,
            endMs: Long?,
            now: Long,
        ): Boolean {
            if (secs(j.arr) > max(endMs ?: now, now) + 30 * 60_000) return false
            val rides = j.legsList.filter { it.hasRide() }.map { it.ride }
            val first = rides.firstOrNull() ?: return false
            if (key in plannedKeys) return true
            val was = if (first.from.quay.hasPos()) first.from.quay.pos.ll() else return true
            val back =
                rides.size > 1 &&
                    (m.nextSeq == null || first.to.seq <= m.nextSeq) &&
                    (listOf(rides[1].from) + rides[1].intermediateList + rides[1].to).any {
                        it.quay.hasPos() && Geo.distM(it.quay.pos.ll(), was) < 200
                    }
            return !back
        }

        /** The journey of a plan from on board to take: the earliest arrival of those that have a ride. */
        fun best(r: PlanResponse): Journey? =
            r.journeysList.filter { j -> j.legsList.any { it.hasRide() } }.minByOrNull { secs(it.arr) }
    }
}
