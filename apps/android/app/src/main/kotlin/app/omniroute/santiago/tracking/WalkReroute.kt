package app.omniroute.santiago.tracking

import kante.v1.Walk
import kotlin.math.max
import kotlin.math.roundToLong

/**
 * A walk rerouted from where you are: the port of apps/web/src/app/walk-reroute.ts. On a walk the engine routed, fixes
 * clearly off its way (several in a row, some seconds apart; more on coarse GPS) ask the engine for the walk again from
 * where you are, as a navigation app reroutes. While that is being made sure of or asked for, "Off the route" waits.
 * The engine decides whether you are on a way at all: an answer that starts with a guess or found no way is not taken
 * (you are off the route as before); no answer leaves the walk as it was. Pure: the caller sends the request
 * (takeAsk()) and hands back the answer.
 */
internal class WalkRerouter {
    /** A request to send: the walk from `from` to where step `step` leads. */
    data class Ask(
        val step: Int,
        val walk: Walk,
        val from: LL,
        val fromKm: Double,
        val heading: Double?,
        val to: LL?,
        val toQuay: String?,
        val limitS: Int?,
        val at: Long,
    )

    private data class LastOn(val step: Int, val walk: Walk, val km: Double, val at: Long)

    private class Candidate(
        val step: Int,
        val walk: Walk,
        var n: Int,
        val firstAt: Long,
        val firstLL: LL,
        val firstD: Double,
        var lastAt: Long,
        var farN: Int,
        var farAt: Long,
        val fromKm: Double,
    )

    private var lastOn: LastOn? = null
    private var cand: Candidate? = null
    private var offSince = 0L
    private var flight: Ask? = null
    private var pending: Ask? = null
    private var waitUntil = 0L
    private var waitFor = ""
    private var refusedAt: Pair<LL, Long>? = null

    /** A reroute is being asked for. */
    val asking: Boolean
        get() = flight != null

    fun reset() {
        lastOn = null
        cand = null
        offSince = 0
        flight = null
        pending = null
        waitUntil = 0
        waitFor = ""
        refusedAt = null
    }

    /** The request to send now, if any (it is then in flight). */
    fun takeAsk(): Ask? = pending.also { pending = null }

    /**
     * A fix followed on the trip, snapped at s (fresh: not counted before), tol: the off-route tolerance there. Answers
     * whether "Off the route" is to be held back for now.
     */
    fun noteFix(
        m: TripModel,
        track: Track?,
        arrivedForGood: Boolean,
        s: Snap,
        fix: Fix,
        fresh: Boolean,
        tol: Double,
        now: Long,
    ): Boolean {
        val st = m.steps.getOrNull(s.i) as? FootStep
        if (st == null) {
            cand = null
            offSince = 0
            return holding(null, fix.ll, track, now)
        }
        val ok = eligible(m, st, track, arrivedForGood, s, fix, now)
        if (ok == null) return holding(st, fix.ll, track, now) // too coarse to tell this time
        if (!ok) {
            cand = null
            offSince = 0
            return holding(st, fix.ll, track, now)
        }
        val acc = fix.acc
        val coarse = acc > COARSE_ACC
        val farN = if (coarse) 3 else 2
        val farMs = if (coarse) 5000L else 2000L
        val needN = if (coarse) 5 else 3
        val needMs = if (coarse) 8000L else 3000L
        val gapMs = if (coarse) 15_000L else 10_000L
        val own = st.line.subList(st.walkedPoints, st.line.size)
        val ownCum = Geo.cumKm(own)
        val done = st.cum.getOrElse(st.walkedPoints) { 0.0 }
        val near = Geo.projectOnto(own, ownCum, fix.ll) ?: return holding(st, fix.ll, track, now)
        if (near.d <= clearTol(acc)) {
            lastOn = LastOn(st.index, st.walk, done + near.km, fix.t)
            cand = null
            offSince = 0
            flight = null
            return holding(st, fix.ll, track, now)
        }
        if (near.d <= enterTol(acc) || !fresh) return holding(st, fix.ll, track, now)
        if (offSince == 0L) offSince = now
        var c = cand
        if (c == null || c.step != st.index || c.walk !== st.walk || fix.t - c.lastAt > gapMs) {
            val on = lastOn
            val fromKm =
                if (
                    on != null &&
                        on.step == st.index &&
                        on.walk === st.walk &&
                        fix.t - on.at < 60_000 &&
                        on.km <= done + near.km
                )
                    on.km
                else done + near.km
            c = Candidate(st.index, st.walk, 0, fix.t, fix.ll, near.d, fix.t, 0, fix.t, fromKm)
            cand = c
        }
        c.n++
        c.lastAt = fix.t
        if (near.d > tol) {
            if (c.farN == 0) c.farAt = fix.t
            c.farN++
        } else c.farN = 0
        val movedM = if (coarse) max(25.0, 0.6 * acc) else 10.0
        val sure =
            (c.farN >= farN && fix.t - c.farAt >= farMs) ||
                (c.n >= needN &&
                    fix.t - c.firstAt >= needMs &&
                    Geo.distM(c.firstLL, fix.ll) >= movedM &&
                    (!coarse || near.d >= c.firstD - 5))
        if (sure && mayAsk(fix.ll, now)) ask(m, st, c, fix, now)
        return holding(st, fix.ll, track, now)
    }

    private fun holding(st: FootStep?, p: LL, track: Track?, now: Long): Boolean {
        if (st == null || track?.off == true) return false
        flight?.let {
            return it.step == st.index && now - it.at < FLIGHT_MS
        }
        val c = cand ?: return false
        if (c.step != st.index || offSince == 0L || now - offSince >= HOLD_MS) return false
        return waitFor == "taken" || now >= waitUntil || movedOn(p, now)
    }

    private fun movedOn(p: LL, now: Long): Boolean {
        val r = refusedAt ?: return false
        return waitFor == "refused" && now - r.second >= 5000 && Geo.distM(r.first, p) >= 30
    }

    private fun mayAsk(p: LL, now: Long) = flight == null && (now >= waitUntil || movedOn(p, now))

    /** true: may be rerouted; false: not; null: all that, but this fix is too coarse to tell. */
    private fun eligible(
        m: TripModel,
        st: FootStep,
        track: Track?,
        arrivedForGood: Boolean,
        s: Snap,
        fix: Fix,
        now: Long,
    ): Boolean? {
        if (s.guess || track?.arrived == true || track?.missed != null || arrivedForGood) return false
        if (now - fix.t > 20_000) return false
        if (!st.routed || st.line.size < 2) return false
        val end = st.line.last()
        if (!((st.lengthKm - s.kmIn) * 1000 > END_M && Geo.distM(fix.ll, end) > END_M)) return false
        return if (fix.acc > 0 && fix.acc <= MAX_ACC) true else null
    }

    private fun ask(m: TripModel, st: FootStep, c: Candidate, fix: Fix, now: Long) {
        val next = st.nextRide?.let { m.steps[it] as? RideStep }
        val dep = next?.t0
        val heading = if ((fix.speed ?: 0f) >= 0.5f) fix.bearing?.toDouble() else null
        val to = st.walk.to
        val a =
            Ask(
                step = st.index,
                walk = st.walk,
                from = fix.ll,
                fromKm = c.fromKm,
                heading = heading,
                to = if (to.hasPos()) to.pos.ll() else st.line.last(),
                toQuay = to.quay.id.takeIf { to.hasQuay() && it.isNotEmpty() },
                limitS = dep?.let { max(0L, (it - now) / 1000).toInt() },
                at = now,
            )
        flight = a
        pending = a
        cand = null
    }

    /**
     * The engine's answer. Taken only for the walk as it was asked for, with you still on that step and the latest fix
     * near the new way; a walk that starts with a guess or found no way: refused (you are off the route). Returns the
     * reroute to apply, or null.
     */
    fun answered(a: Ask, w: Walk, m: TripModel, track: Track?, fix: Fix?, now: Long): Reroute? {
        if (flight !== a) return null
        flight = null
        val st = m.steps.getOrNull(a.step) as? FootStep
        if (
            st == null ||
                st.walk !== a.walk ||
                track == null ||
                track.snap.i != a.step ||
                track.arrived ||
                track.missed != null
        )
            return null
        if (fix == null || now - fix.t > 20_000 || fix.acc <= 0 || fix.acc > MAX_ACC) return null
        val line = decodeLL(w.geometry)
        if (w.approximate || line.size < 2 || (w.hasApproxStart() && w.approxStart > 0)) {
            refused(a.from, now)
            return null
        }
        val near = Geo.projectOnto(line, Geo.cumKm(line), fix.ll) ?: return null
        if (near.d > enterTol(fix.acc)) return null // back on the old way meanwhile
        // the part walked, up to where you left the way (the step's line then goes straight on to where the new way
        // begins: a guess, not snapped onto)
        val walked = cut(st.line, st.cum, a.fromKm)
        waitUntil = now + 10_000
        waitFor = "taken"
        refusedAt = null
        offSince = 0
        val sPerM = if (w.distanceM > 0) w.durationS.toDouble() / w.distanceM else 1 / 1.3
        val eta = fix.t + ((Geo.lengthKm(line) - near.km) * 1000 * sPerM * 1000).roundToLong()
        lastOn = null
        return Reroute(walked = walked.distinctConsecutive(), etaMs = eta, sPerM = sPerM)
    }

    fun failed(a: Ask, refused: Boolean, now: Long) {
        if (flight !== a) return
        flight = null
        if (refused) refused(a.from, now)
        else {
            waitUntil = now + 30_000
            waitFor = "down"
        }
    }

    private fun refused(ll: LL, now: Long) {
        waitUntil = now + 20_000
        waitFor = "refused"
        refusedAt = ll to now
    }

    companion object {
        const val MAX_ACC = 60.0
        const val COARSE_ACC = 30.0
        const val HOLD_MS = 15_000L
        const val FLIGHT_MS = 10_000L
        const val END_M = 30.0

        fun enterTol(acc: Double) = max(20.0, acc) + 12

        fun clearTol(acc: Double) = max(15.0, acc)

        /** The line up to km along it. */
        fun cut(cs: List<LL>, cum: DoubleArray, km: Double): List<LL> {
            if (cs.isEmpty() || km <= 0) return cs.take(1)
            val out = ArrayList<LL>()
            for (j in cs.indices) {
                if (cum[j] <= km) out += cs[j]
                else {
                    Geo.pointAtKm(cs, cum, km)?.let { out += it }
                    break
                }
            }
            return out
        }

        private fun List<LL>.distinctConsecutive(): List<LL> = filterIndexed { i, p -> i == 0 || p != this[i - 1] }
    }
}
