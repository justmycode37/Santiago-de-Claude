package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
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

    fun input(marginS: Int) = JSONObject().put("state", state).put("marginS", marginS)

    fun accept(
        decision: JSONObject?,
        m: TripModel,
        track: Track?,
        fix: Fix?,
        raw: Fix?,
        now: Long,
    ) {
        if (decision == null) return reset()
        state = decision.getString("state")
        asking = decision.getBoolean("asking")
        if (!asking) pending = null
        if (raw != null && fix != null) accuracy = max(raw.acc, fix.acc)
        val budget = decision.optJSONObject("budget") ?: return
        val step = track?.let { m.steps[it.snap.i] } as? FootStep ?: return reset()
        if (fix == null) return reset()
        pending =
            ask(
                step,
                decision.getLong("id"),
                decision.getDouble("fromKm"),
                fix,
                now,
                if (budget.isNull("limitS")) null else budget.getInt("limitS"),
            )
    }

    private fun ask(st: FootStep, id: Long, fromKm: Double, fix: Fix, now: Long, limit: Int?): Ask {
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
            limitS = limit,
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
        val st = m.steps.getOrNull(a.step) as? FootStep
        val line = w?.let { decodeLL(it.geometry) }
        val walked = st?.let { cut(it.line, it.cum, a.fromKm).distinctConsecutive() }.orEmpty()
        val gap = if (walked.isNotEmpty() && !line.isNullOrEmpty()) Geo.distKm(walked.last(), line.first()) else 0.0
        fun point(p: LL) = JSONArray().put(p.lat).put(p.lon)
        val answer =
            JSONObject()
                .put("id", a.id)
                .put("current", track?.snap?.i)
                .put("superseded", st?.walk !== a.walk)
                .put("arrived", track?.arrived == true)
                .put("missed", track?.missed != null)
                .put("refused", refused)
                .put("approximate", w?.approximate == true)
                .put("start", w?.approxStart)
                .put("line", line?.let { JSONArray(it.map(::point)) })
                .put("point", fix?.ll?.let(::point))
                .put("at", fix?.t)
                .put("acc", fix?.let { max(accuracy, it.acc).takeIf(Double::isFinite) })
                .put("doneKm", Geo.lengthKm(walked) + gap)
        val out = decide(a.step, m.version, now, JSONObject().put("answer", answer))
        val anchor = out?.optJSONObject("anchor") ?: return null
        if (line == null || fix == null) return null
        val piece =
            JSONObject()
                .put("km", Geo.lengthKm(line))
                .put("metres", w.distanceM)
                .put("seconds", w.durationS.takeIf { w.distanceM > 0 })
        val timing =
            JSONObject()
                .put("pieces", JSONArray().put(piece))
                .put("pace", 1.3)
                .put("doneKm", Geo.lengthKm(walked) + gap)
                .put("onKm", anchor.getDouble("onKm"))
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
