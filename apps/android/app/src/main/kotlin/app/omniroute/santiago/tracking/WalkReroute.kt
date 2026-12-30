package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.transfers.walkLimit
import kante.v1.Walk
import kante.v1.WalkKind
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
        val out = Rules.ask(RuleName.GUIDANCE, q) as? JSONObject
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

    fun input() = JSONObject().put("state", state)

    fun accept(
        decision: JSONObject?,
        m: TripModel,
        track: Track?,
        fix: Fix?,
        raw: Fix?,
        now: Long,
        marginS: Int,
    ) {
        val step = track?.let { m.steps[it.snap.i] } as? FootStep
        if (decision == null || fix == null || raw == null || step == null) return reset()
        accuracy = max(raw.acc, fix.acc)
        state = decision.getString("state")
        asking = decision.getBoolean("asking")
        if (!asking) pending = null
        if (!decision.isNull("fromKm")) {
            pending = ask(m, step, decision.getLong("id"), decision.getDouble("fromKm"), fix, now, marginS)
        }
    }

    private fun ask(m: TripModel, st: FootStep, id: Long, fromKm: Double, fix: Fix, now: Long, marginS: Int): Ask {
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
            limitS =
                walkLimit(
                    now / 1000.0,
                    dep?.div(1000.0),
                    st.walk.kind == WalkKind.WALK_KIND_TRANSFER,
                    marginS,
                    finalWalk = st.final,
                ),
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
        val piece =
            JSONObject()
                .put("km", Geo.lengthKm(line))
                .put("metres", w.distanceM)
                .put("seconds", w.durationS.takeIf { w.distanceM > 0 })
        val timing =
            JSONObject()
                .put("pieces", JSONArray().put(piece))
                .put("pace", 1.3)
                .put("doneKm", km - near.km)
                .put("onKm", near.km)
                .put("now", now)
                .put("fixAt", fix.t)
        val times = trackingRule("walk", timing) as? JSONObject ?: return null
        return Reroute(walked = walked, etaMs = times.getDouble("eta").roundToLong(), sPerM = times.getDouble("sPerM"))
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
