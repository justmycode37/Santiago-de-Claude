package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.Rules
import kante.v1.Walk
import kotlin.math.max
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

/** Projects fixes on the walk for the on-device rules. Only the caller requests a path. */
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
        val run: Int = 0,
        val id: Long = 0,
    )

    private var state: String? = null
    private var accuracy = 0.0
    private var run = 0
    private var pending: Ask? = null
    var asking = false
        private set

    fun reset() {
        if (state != null) run++
        state = null
        pending = null
        asking = false
    }

    private fun decide(step: Int, version: Int, now: Long, event: JSONObject): JSONObject? {
        val q =
            JSONObject()
                .put("state", state)
                .put("step", step)
                .put("version", version)
                .put("now", now)
                .put("event", event)
        val out = Rules.ask("guidance", q) as? JSONObject
        if (out == null) {
            reset()
            return null
        }
        state = out.getString("state")
        asking = out.getBoolean("asking")
        if (!asking) pending = null
        return out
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
        rawAccuracy: Double = fix.acc,
    ): Boolean {
        val st = m.steps.getOrNull(s.i) as? FootStep
        if (
            st == null ||
                !st.routed ||
                s.guess ||
                track?.arrived == true ||
                track?.missed != null ||
                arrivedForGood ||
                st.line.size - st.walkedPoints < 2
        ) {
            reset()
            return false
        }
        val own = st.line.subList(st.walkedPoints, st.line.size)
        val cum = Geo.cumKm(own)
        val near = Geo.projectOnto(own, cum, fix.ll) ?: return false
        val endM = minOf((st.lengthKm - s.kmIn) * 1000, Geo.distM(fix.ll, own.last()))
        val under =
            if (st.walk.levelsCount == own.size) {
                val j = (1..cum.lastIndex).firstOrNull { cum[it] >= near.km } ?: cum.lastIndex
                minOf(st.walk.getLevels(j - 1).level, st.walk.getLevels(j).level) < 0
            } else false
        // Filtering steadies the position, but cannot turn a coarse fix into evidence of a different street.
        accuracy = max(rawAccuracy, fix.acc).takeIf { it.isFinite() } ?: 0.0
        val sample =
            JSONObject()
                .put("at", fix.t)
                .put("fresh", fresh)
                .put("p", JSONArray().put(fix.ll.lon).put(fix.ll.lat))
                .put("acc", accuracy)
                .put("under", under)
                .put("d", near.d)
                .put("km", st.cum[st.walkedPoints] + near.km)
                .put("tol", max(tol, accuracy + 20))
                .put("endM", endM)
                .put("off", track?.off == true)
        val out = decide(s.i, m.version, now, JSONObject().put("fix", sample)) ?: return false
        if (!out.isNull("fromKm")) {
            pending = ask(m, st, out.getLong("id"), out.getDouble("fromKm"), fix, now)
        }
        return out.getBoolean("hold")
    }

    private fun ask(m: TripModel, st: FootStep, id: Long, fromKm: Double, fix: Fix, now: Long): Ask {
        val next = st.nextRide?.let { m.steps[it] as? RideStep }
        val dep = next?.t0
        val heading = if ((fix.speed ?: 0f) >= 0.5f) fix.bearing?.toDouble() else null
        val to = st.walk.to
        return Ask(
            step = st.index,
            walk = st.walk,
            from = fix.ll,
            fromKm = fromKm,
            heading = heading,
            to = if (to.hasPos()) to.pos.ll() else st.line.last(),
            toQuay = to.quay.id.takeIf { to.hasQuay() && it.isNotEmpty() },
            limitS = dep?.let { max(0L, (it - now) / 1000).toInt() },
            at = now,
            run = run,
            id = id,
        )
    }

    /** A null walk is a failed request. Check it against the current trip just like a successful reply. */
    fun answered(
        a: Ask,
        w: Walk?,
        m: TripModel,
        track: Track?,
        fix: Fix?,
        now: Long,
        refused: Boolean = false,
    ): Reroute? {
        if (a.run != run) return null
        val reply = JSONObject().put("id", a.id)
        fun settle(result: String): Boolean {
            val event = JSONObject().put("reply", reply.put("result", result))
            return decide(a.step, m.version, now, event)?.getBoolean("take") == true
        }
        val st = m.steps.getOrNull(a.step) as? FootStep
        if (
            st == null ||
                st.walk !== a.walk ||
                (track != null && (track.snap.i != a.step || track.arrived || track.missed != null))
        ) {
            settle("drop")
            return null
        }
        val line = w?.let { decodeLL(it.geometry) }.orEmpty()
        if (w == null || w.approximate || line.size < 2 || w.approxStart > 0) {
            settle(if (w != null || refused) "refused" else "down")
            return null
        }
        if (track == null || fix == null) {
            settle("drop")
            return null
        }
        val near = checkNotNull(Geo.projectOnto(line, Geo.cumKm(line), fix.ll))
        val walked = cut(st.line, st.cum, a.fromKm).distinctConsecutive()
        val km = Geo.lengthKm(walked) + Geo.distKm(walked.last(), line.first()) + near.km
        val acc = max(accuracy, fix.acc).takeIf { it.isFinite() } ?: 0.0
        reply.put("at", fix.t).put("acc", acc).put("d", near.d).put("km", km)
        if (!settle("way")) return null
        val sPerM = if (w.distanceM > 0) w.durationS.toDouble() / w.distanceM else 1 / 1.3
        val eta = fix.t + ((Geo.lengthKm(line) - near.km) * 1000 * sPerM * 1000).roundToLong()
        return Reroute(walked = walked, etaMs = eta, sPerM = sPerM)
    }

    companion object {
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
