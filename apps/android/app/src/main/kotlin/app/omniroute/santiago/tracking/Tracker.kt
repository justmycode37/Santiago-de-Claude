package app.omniroute.santiago.tracking

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** A GPS fix as the phone gave it: where, how accurate (m), when (ms), and its course (deg) and speed (m/s) if any. */
data class Fix(val ll: LL, val acc: Double, val t: Long, val bearing: Float? = null, val speed: Float? = null)

/** A place on the trip: the step and how many km into its line. */
internal open class Place(open val i: Int, open val kmIn: Double)

/** A GPS position snapped onto the trip. */
internal data class Snap(
    override val i: Int,
    override val kmIn: Double,
    /** km into the whole trip. */
    val km: Double,
    /** Metres off the line. */
    val d: Double,
    val cost: Double,
    /** On a walk's guessed stretch. */
    val guess: Boolean = false,
) : Place(i, kmIn)

/** GPS progress: the last fix snapped onto the trip, and what it says. */
internal data class Track(
    val snap: Snap,
    val version: Int,
    /** Fixes in a row off the line; two make it `off` (coarse GPS: three, the first OFF_POOR_MS old). */
    val offCount: Int,
    val offAt: Long?,
    /** Off the route, fixes in a row back near it. */
    val backCount: Int,
    val off: Boolean,
    /** You have been on the route at some fix. */
    val onRoute: Boolean,
    val arrived: Boolean,
    /** The step of the ride that has left without you. */
    val missed: Int?,
)

/** Where the live timetable puts you. ended: the last timed step is over. */
internal data class TimedPlace(override val i: Int, override val kmIn: Double, val ended: Boolean = false) :
    Place(i, kmIn)

/**
 * Follows a journey by GPS: the port of trackOnce() in apps/web/src/app/tracking.ts. Each fix is snapped onto the
 * trip's lines within the reach of where you were (at the top speed of the step you were on); somewhere else on the
 * trip is only believed after three fixes agree on it. Leaving the route takes two fixes beyond the tolerance (coarse
 * GPS: three over 8 s); arriving counts within 25 m of the end along the line, or with the fix itself at the
 * destination. Pure: no Android, no clock of its own.
 */
internal class Tracker {
    var track: Track? = null
        private set

    /** The step they have got off from: nothing up to it is where they are any more, however near its line is. */
    var passed = -1

    private var fixAt = 0L
    private var jump: Jump? = null
    private var arrivedFor = false
    private var rodeTo: Pair<Track, Double>? = null

    private data class Jump(val km: Double, val at: Long, val n: Int)

    fun reset() {
        track = null
        fixAt = 0
        jump = null
        arrivedFor = false
        rodeTo = null
    }

    /** For good: arrived on a fix that was itself there. */
    val arrivedForGood: Boolean
        get() = arrivedFor

    /** After the lines changed (a walk rerouted): you are at `snap` on the new ones, on the route. */
    fun rebase(m: TripModel, snap: Snap) {
        val t = track ?: return
        track = t.copy(snap = snap, version = m.version, offCount = 0, offAt = null, backCount = 0, off = false)
        jump = null
    }

    /** A future transfer changing must not reset current GPS progress or erase an off-route warning. */
    fun lineChanged(m: TripModel, first: Int, fix: Fix?, now: Long) {
        val t = track ?: return
        jump = null
        if (t.snap.i < first) {
            track = t.copy(version = m.version)
        } else {
            update(m, fix?.takeIf { now - it.t in 0L until FIX_STALE_MS }, now)
        }
    }

    /** Restores arrival after process death. */
    fun markArrived() {
        arrivedFor = true
    }

    /**
     * One fix. `hold`: asked with the snap, whether the fix is new, its time and the off-route tolerance there, whether
     * "Off the route" waits for now (a walk being rerouted). Returns the new track, or null where GPS says nothing of
     * the trip (no fix, the trip not under way, not yet on its route).
     */
    fun update(
        m: TripModel,
        fix: Fix?,
        now: Long,
        hold: (Snap, Boolean, Long, Double) -> Boolean = { _, _, _, _ -> false },
    ): Track? {
        if (m.steps.isEmpty() || fix == null || fix.acc >= POOR_GPS || !m.live(now)) {
            track = null
            return null
        }
        val tp = timeProgress(m, now)
        val prev = track?.takeIf { !it.off && it.version == m.version }
        val ref = prev?.snap?.km ?: tp?.let { m.km0[it.i] + it.kmIn } ?: 0.0
        val fresh = fix.t > fixAt
        val acc = fix.acc.coerceIn(10.0, 150.0)
        val vmax =
            prev?.let { p -> m.steps.subList(p.snap.i, min(m.steps.size, p.snap.i + 3)).maxOf { it.topSpeed } } ?: 0.0
        val reach = prev?.let {
            Reach(
                Double.NEGATIVE_INFINITY,
                it.snap.km + if (fresh) (vmax * max(0L, fix.t - fixAt) / 1000.0 + 2 * acc + 100) / 1000 else 0.0,
            )
        }
        if (reach == null) jump = null
        val poor = fix.acc > POOR_ACC
        val (best, free) = snapBoth(m, fix.ll, ref, now, reach, if (prev != null) offWeight(fix.acc) else 1.0, passed)
        var s =
            best
                ?: run {
                    track = null
                    return null
                }
        if (reach != null && free != null && abs(free.km - s.km) > 0.2 && free.d + max(25.0, acc / 2) < s.d) {
            val j = jump
            val along =
                if (j != null) (m.steps[free.i].topSpeed * max(0L, fix.t - j.at) / 1000.0 + 2 * acc + 100) / 1000
                else 0.0
            val n =
                when {
                    j == null -> 1
                    fix.t == j.at -> j.n
                    abs(free.km - j.km) <= along -> j.n + 1
                    else -> 1
                }
            jump = Jump(free.km, fix.t, n)
            if (n >= 3) {
                s = free
                jump = null
            }
        } else jump = null
        fixAt = max(fixAt, fix.t)

        fun arrive(t: Snap) =
            Track(
                snap = t.copy(i = m.steps.size - 1, kmIn = m.steps.last().lengthKm, km = m.total, guess = false),
                version = m.version,
                offCount = 0,
                offAt = null,
                backCount = 0,
                off = false,
                onRoute = true,
                arrived = true,
                missed = null,
            )
        if (arrivedFor) return arrive(s).also { track = it }

        val here = m.steps[s.i]
        val onFoot = here is FootStep && !s.guess && here.routed
        val tolAcc = min(fix.acc, 150.0)
        val tol = if (onFoot) max(25.0, tolAcc) + 20 else max(35.0, tolAcc) + 30
        val near = min(s.d, free?.d ?: Double.POSITIVE_INFINITY)
        val was = track
        val onRoute = (was?.onRoute == true) || near <= tol
        // a trip that starts somewhere else: not "off the route" before you have been on it
        if (!onRoute) {
            track = null
            return null
        }
        val wasOff = was?.off == true
        var offCount = if (near > tol) (was?.offCount ?: 0) + (if (fresh) 1 else 0) else 0
        val offAt = if (near > tol) (if ((was?.offCount ?: 0) > 0) was?.offAt else null) ?: fix.t else null
        val backCount = if (wasOff && near <= tol) (was.backCount + if (fresh) 1 else 0) else 0
        if (wasOff && near <= tol && backCount < (if (poor) 2 else 1)) offCount = was.offCount
        val offNow = if (poor) offCount >= 3 && fix.t - (offAt ?: fix.t) >= OFF_POOR_MS else offCount >= 2
        val held = hold(s, fresh, fix.t, tol)
        var t =
            Track(
                snap = s,
                version = m.version,
                offCount = offCount,
                offAt = offAt ?: if (wasOff) was.offAt else null,
                backCount = backCount,
                off = (offNow || (wasOff && offCount > 0)) && !held,
                onRoute = onRoute,
                arrived = false,
                missed = null,
            )
        if (t.off) {
            track = t
            return t
        }

        // Arrived: within 25 m of the trip's end along its line (a trip ending on foot: only past its last ride), or
        // with the fix itself within its accuracy (20–40 m) of the destination or the line's end, once the last ride
        // is (about) over.
        val pastRides = m.steps.subList(s.i, m.steps.size).none { it is RideStep }
        val onFootLast = m.steps.any { it is FootStep && it.final }
        val radius = min(0.04, max(0.02, fix.acc / 1000))
        val dest = m.destination
        val end = m.endPoint
        val there =
            (dest != null && Geo.distKm(fix.ll, dest) < radius) ||
                (end != null && Geo.distKm(fix.ll, end) < max(0.025, radius))
        val lastRide = m.rides.lastOrNull()
        val pullingIn = here === lastRide && here.lengthKm - s.kmIn < 0.025
        val ridden =
            pastRides ||
                (lastRide?.t1 != null && (now >= lastRide.t1!! || (now >= lastRide.t1!! - 60_000 && !pullingIn)))
        if (((pastRides || !onFootLast) && m.total - s.km < 0.025) || (there && ridden)) {
            t = arrive(s).copy(offCount = t.offCount, onRoute = onRoute)
            if (there) arrivedFor = true
        }
        if (!t.arrived) t = t.copy(missed = missedRide(m, t.snap, fix, now))
        track = t
        return t
    }

    /** On board for sure: GPS has you well along a ride, after it has left, not off the route nor left behind. */
    fun boarded(m: TripModel, t: Track, now: Long): Boolean {
        val st = m.steps.getOrNull(t.snap.i) as? RideStep ?: return false
        return !t.off && t.missed == null && !t.arrived && t.snap.kmIn >= BOARDED_KM && st.t0 != null && now >= st.t0!!
    }

    /**
     * Where you are on board: the last fix, or once that is RIDE_STALE_MS old (a tunnel), where the vehicle is by its
     * live times when further on, never back for the same fix. Shown only, never taken as where GPS put you.
     */
    fun ridingPlace(m: TripModel, t: Track, fixTime: Long, now: Long): Place {
        if (now - fixTime <= RIDE_STALE_MS || !boarded(m, t, now)) return t.snap
        val st = m.steps[t.snap.i] as RideStep
        val len = st.lengthKm
        val past = if (st.t1 != null && now >= st.t1!!) len else t.snap.kmIn
        var km = min(max(vehicleKm(st, now) ?: past, past), len)
        rodeTo?.let { (rt, k) -> if (rt === t) km = max(km, k) }
        rodeTo = t to km
        return if (km > t.snap.kmIn) Place(t.snap.i, km) else t.snap
    }

    companion object {
        /** GPS coarser than this (m) is "coarse": more fixes, and longer, before it says much. */
        const val POOR_ACC = 50.0
        /** GPS counts as on below this accuracy (m). */
        const val POOR_GPS = 400.0
        const val OFF_POOR_MS = 8000L
        const val BOARDED_KM = 0.3
        const val RIDE_STALE_MS = 15_000L
        const val AT_STOP_KM = 0.05
        /** When a ride counts as gone without you, from when it was due (ms). */
        const val MISSED_MEASURED = 90_000L
        const val MISSED_FORECAST = 3 * 60_000L
        const val MISSED_TIMETABLE = 8 * 60_000L

        fun offWeight(acc: Double) = min(1.0, max(0.3, 30 / max(1.0, acc)))
    }
}

internal data class Reach(val lo: Double, val hi: Double)

/** Where the live timetable says you are, or null before the trip starts. */
internal fun timeProgress(m: TripModel, now: Long): TimedPlace? {
    var last: TimedPlace? = null
    for ((i, st) in m.steps.withIndex()) {
        val t0 = st.t0 ?: continue
        val t1 = st.t1 ?: continue
        if (now < t0) return last
        val len = st.lengthKm
        if (now >= t1) {
            last = TimedPlace(i, len)
            continue
        }
        var k: Double? = null
        if (st is RideStep) k = vehicleKm(st, now)
        else if (st is FootStep && st.walkMs > 0) k = min(1.0, (now - t0).toDouble() / st.walkMs) * len
        if (k == null) k = ((now - t0).toDouble() / max(1L, t1 - t0)) * len
        return TimedPlace(i, k)
    }
    return last?.copy(ended = true)
}

/**
 * The snap within reach (best), and the best anywhere on the trip (free). Going backwards, boarding before the vehicle
 * has left and leaving `reach` are penalised, so loops and parallel lines stay right.
 */
internal fun snapBoth(
    m: TripModel,
    p: LL,
    ref: Double,
    now: Long,
    reach: Reach?,
    dw: Double,
    passed: Int = -1,
): Pair<Snap?, Snap?> {
    var best: Snap? = null
    var free: Snap? = null
    m.steps.forEachIndexed { i, st ->
        val cs = st.line
        if (cs.isEmpty() || i <= passed) return@forEachIndexed
        val early = if (st is RideStep && st.t0 != null && now < st.t0!! - 60_000) 150.0 else 0.0
        val guesses = (st as? FootStep)?.guessed.orEmpty()
        val wp = (st as? FootStep)?.walkedPoints ?: 0
        val k0 = st.cum.getOrElse(wp) { 0.0 }
        fun guessAt(k: Double) = guesses.any {
            k >= it.start && k <= it.endInclusive && (k > it.start || it.start == k0)
        }
        fun consider(d: Double, kmIn: Double, reachOnly: Boolean = false) {
            val km = m.km0[i] + kmIn
            val cost = d * dw + early + if (km < ref) (ref - km) * 500 else (km - ref) * 20
            val out = if (reach != null) max(0.0, max(reach.lo - km, km - reach.hi)) else 0.0
            val c = cost + if (out > 0) 1000 + out * 2000 else 0.0
            val nearCost = d + early + abs(km - ref) * 2
            val g = guessAt(kmIn)
            if (best == null || c < best!!.cost) best = Snap(i, kmIn, km, d, c, g)
            if (!reachOnly && (free == null || nearCost < free!!.cost)) free = Snap(i, kmIn, km, d, nearCost, g)
        }
        if (cs.size == 1) {
            consider(Geo.distM(p, cs[0]), 0.0)
            return@forEachIndexed
        }
        val cum = st.cum
        for (j in wp until cs.size - 1) {
            val q = Geo.projectOnSeg(p, cs[j], cs[j + 1])
            val k = cum[j] + q.t * (cum[j + 1] - cum[j])
            consider(q.d, k)
            // the fix's foot is out of reach but some of the segment is not: its nearest place within reach
            if (reach != null) {
                val s0 = m.km0[i] + cum[j]
                val s1 = m.km0[i] + cum[j + 1]
                val kk = m.km0[i] + k
                val lo = max(s0, reach.lo)
                val hi = min(s1, reach.hi)
                if (lo <= hi && (kk < lo || kk > hi) && s1 > s0) {
                    val kc = min(hi, max(lo, kk))
                    val pt = Geo.lerp(cs[j], cs[j + 1], (kc - s0) / (s1 - s0))
                    consider(Geo.distM(p, pt), if (kc == s0) cum[j] else kc - m.km0[i], reachOnly = true)
                }
            }
        }
    }
    return best to free
}

/**
 * Still at (or on the way to) the stop of a ride that has left without you? Only once it was measured leaving, or on
 * the way there long enough after its time that it is not just late.
 */
internal fun missedRide(m: TripModel, t: Place, fix: Fix, now: Long): Int? {
    if (now - fix.t > 20_000) return null
    val st = m.steps[t.i]
    val r = (st as? RideStep) ?: (st as? FootStep)?.nextRide?.let { m.steps[it] as? RideStep } ?: return null
    val t0 = r.t0 ?: return null
    if (now < t0 + Tracker.MISSED_MEASURED) return null
    if (st === r && t.kmIn > 0.1) return null // moving along it: on board
    if (rideGoneMeasured(r)) return r.index
    if (if (st === r) t.kmIn <= Tracker.AT_STOP_KM else st.lengthKm - t.kmIn <= Tracker.AT_STOP_KM) return null
    val v = vehicleKm(r, now)
    if (v != null && v <= 0.4) return null
    val wait = if (hasForecast(r.stops.first()) && r.live != null) Tracker.MISSED_FORECAST else Tracker.MISSED_TIMETABLE
    return if (now >= t0 + wait) r.index else null
}
